// @ts-check
(() => {
  const globalAny = /** @type {any} */ (window);
  if (globalAny.__pipInitialized) return;
  globalAny.__pipInitialized = true;

  const HELPER_WS_URL = 'ws://127.0.0.1:47800';
  const MAX_BUFFERED_BYTES = 2 * 1024 * 1024;
  const MAX_WIDTH = 1280;
  const JPEG_QUALITY = 0.8;

  /** @type {WebSocket | null} */
  let framesWs = null;
  /** @type {HTMLVideoElement | null} */
  let activeVideo = null;
  /** @type {MediaStream | null} */
  let activeStream = null;
  /** @type {ReadableStreamDefaultReader<any> | null} */
  let trackReader = null;
  /** @type {number | null} */
  let rvfcHandle = null;
  /** @type {OffscreenCanvas | null} */
  let offscreenCanvas = null;
  /** @type {OffscreenCanvasRenderingContext2D | null} */
  let offscreenCtx = null;
  /** @type {HTMLCanvasElement | null} */
  let fallbackCanvas = null;
  /** @type {CanvasRenderingContext2D | null} */
  let fallbackCtx = null;
  let frameId = 0;
  let capturing = false;
  let encodingFrame = false;

  /**
   * @param {HTMLVideoElement} video
   * @returns {number}
   */
  function getVisibleArea(video) {
    const rect = video.getBoundingClientRect();
    const vw = window.innerWidth || document.documentElement.clientWidth;
    const vh = window.innerHeight || document.documentElement.clientHeight;
    const xOverlap = Math.max(0, Math.min(rect.right, vw) - Math.max(rect.left, 0));
    const yOverlap = Math.max(0, Math.min(rect.bottom, vh) - Math.max(rect.top, 0));
    return xOverlap * yOverlap;
  }

  /**
   * @returns {HTMLVideoElement | null}
   */
  function findBestVideoInFrame() {
    const videos = Array.from(document.querySelectorAll('video'));
    const candidates = videos
      .map((video, index) => ({
        video,
        index,
        playing: !video.paused && !video.ended && video.readyState > 2,
        visibleArea: getVisibleArea(video),
        readyState: video.readyState,
      }))
      .filter((c) => c.readyState > 0 && c.visibleArea > 0);

    if (candidates.length === 0) return null;
    candidates.sort((a, b) => {
      if (a.playing !== b.playing) return a.playing ? -1 : 1;
      return b.visibleArea - a.visibleArea;
    });
    return candidates[0].video;
  }

  globalAny.__pipProbeVideo = () => {
    if (capturing && activeVideo) {
      return {
        active: true,
        playing: !activeVideo.paused && !activeVideo.ended,
        visibleArea: getVisibleArea(activeVideo),
        readyState: activeVideo.readyState,
      };
    }
    const best = findBestVideoInFrame();
    if (!best) return null;
    return {
      active: false,
      playing: !best.paused && !best.ended && best.readyState > 2,
      visibleArea: getVisibleArea(best),
      readyState: best.readyState,
    };
  };

  /**
   * Shows a rounded macOS-style toast inside an isolated Shadow DOM, auto-dismissing after 3s.
   * @param {string} message
   */
  function showToast(message) {
    const existing = document.getElementById('pip-extension-toast-host');
    if (existing) existing.remove();

    const host = document.createElement('div');
    host.id = 'pip-extension-toast-host';
    host.style.cssText =
      'position:fixed;top:20px;right:20px;z-index:2147483647;pointer-events:none;';
    const shadow = host.attachShadow({ mode: 'closed' });

    const style = document.createElement('style');
    style.textContent = `
      .toast {
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
        font-size: 13px;
        font-weight: 500;
        color: #f5f5f7;
        background: rgba(28, 28, 30, 0.88);
        backdrop-filter: blur(18px);
        -webkit-backdrop-filter: blur(18px);
        border: 1px solid rgba(255, 255, 255, 0.14);
        border-radius: 12px;
        padding: 10px 14px;
        box-shadow: 0 8px 24px rgba(0, 0, 0, 0.32);
        opacity: 0;
        transform: translateY(-6px);
        transition: opacity 160ms ease, transform 160ms ease;
      }
      .toast.show {
        opacity: 1;
        transform: translateY(0);
      }
    `;

    const box = document.createElement('div');
    box.className = 'toast';
    box.textContent = message;
    shadow.appendChild(style);
    shadow.appendChild(box);
    (document.body || document.documentElement).appendChild(host);

    requestAnimationFrame(() => {
      box.classList.add('show');
    });

    setTimeout(() => {
      box.classList.remove('show');
      setTimeout(() => host.remove(), 200);
    }, 3000);
  }

  /**
   * @param {HTMLVideoElement} video
   * @param {string} reasonToast
   */
  async function tryChromiumPiP(video, reasonToast) {
    if (video.disablePictureInPicture) {
      showToast('This site blocks Picture-in-Picture');
      return;
    }
    try {
      if (document.pictureInPictureElement === video) {
        await document.exitPictureInPicture();
      } else {
        await video.requestPictureInPicture();
        showToast(reasonToast);
      }
    } catch {
      showToast('This site blocks Picture-in-Picture');
    }
  }

  /**
   * @param {number} width
   * @param {number} height
   * @returns {{ targetW: number, targetH: number }}
   */
  function scaledSize(width, height) {
    if (width <= MAX_WIDTH) return { targetW: width, targetH: height };
    const ratio = MAX_WIDTH / width;
    return { targetW: MAX_WIDTH, targetH: Math.max(2, Math.round(height * ratio)) };
  }

  /**
   * @param {Blob} blob
   */
  async function sendJpegBlob(blob) {
    const ws = framesWs;
    if (!ws || ws.readyState !== WebSocket.OPEN) return;
    if (ws.bufferedAmount > MAX_BUFFERED_BYTES) return;
    const buf = await blob.arrayBuffer();
    if (!framesWs || framesWs.readyState !== WebSocket.OPEN) return;
    if (framesWs.bufferedAmount > MAX_BUFFERED_BYTES) return;

    frameId = (frameId + 1) >>> 0;
    const out = new Uint8Array(5 + buf.byteLength);
    const view = new DataView(out.buffer);
    view.setUint8(0, 0x01);
    view.setUint32(1, frameId, false);
    out.set(new Uint8Array(buf), 5);
    framesWs.send(out);
  }

  function sendStateUpdate() {
    if (!framesWs || framesWs.readyState !== WebSocket.OPEN || !activeVideo) return;
    const dur = Number.isFinite(activeVideo.duration) ? activeVideo.duration : null;
    framesWs.send(
      JSON.stringify({
        v: 1,
        type: 'state',
        paused: activeVideo.paused,
        currentTime: activeVideo.currentTime,
        duration: dur,
      })
    );
  }

  function onVideoEvent() {
    sendStateUpdate();
  }

  function detachVideoListeners() {
    if (!activeVideo) return;
    activeVideo.removeEventListener('play', onVideoEvent);
    activeVideo.removeEventListener('pause', onVideoEvent);
    activeVideo.removeEventListener('seeked', onVideoEvent);
    activeVideo.removeEventListener('ended', onVideoEvent);
  }

  function stopCapture() {
    capturing = false;
    encodingFrame = false;
    detachVideoListeners();

    if (rvfcHandle !== null && activeVideo && typeof activeVideo.cancelVideoFrameCallback === 'function') {
      try {
        activeVideo.cancelVideoFrameCallback(rvfcHandle);
      } catch {
        // Ignore
      }
      rvfcHandle = null;
    }

    if (trackReader) {
      trackReader.cancel().catch(() => {});
      trackReader = null;
    }

    if (activeStream) {
      for (const track of activeStream.getTracks()) {
        track.stop();
      }
      activeStream = null;
    }

    if (framesWs) {
      try {
        if (framesWs.readyState === WebSocket.OPEN) {
          framesWs.send(JSON.stringify({ v: 1, type: 'close', reason: 'stop_capture' }));
        }
        framesWs.close();
      } catch {
        // Ignore
      }
      framesWs = null;
    }

    activeVideo = null;
  }

  /**
   * @param {HTMLVideoElement} video
   */
  async function runCaptureStreamPipeline(video) {
    // @ts-ignore
    const stream = typeof video.captureStream === 'function' ? video.captureStream() : video.mozCaptureStream?.();
    if (!stream) {
      throw new Error('captureStream_unavailable');
    }
    const videoTrack = stream.getVideoTracks()[0];
    if (!videoTrack) {
      for (const t of stream.getTracks()) t.stop();
      throw new Error('no_video_track');
    }

    // @ts-ignore
    if (typeof MediaStreamTrackProcessor === 'undefined') {
      for (const t of stream.getTracks()) t.stop();
      throw new Error('mstp_unavailable');
    }

    activeStream = stream;
    // @ts-ignore
    const processor = new MediaStreamTrackProcessor({ track: videoTrack });
    const reader = processor.readable.getReader();
    trackReader = reader;

    while (capturing) {
      const { value: frame, done } = await reader.read();
      if (done || !frame) break;

      const ws = framesWs;
      if (!capturing || !ws || ws.readyState !== WebSocket.OPEN || ws.bufferedAmount > MAX_BUFFERED_BYTES || encodingFrame) {
        frame.close();
        continue;
      }

      encodingFrame = true;
      try {
        const w = frame.displayWidth || video.videoWidth || 640;
        const h = frame.displayHeight || video.videoHeight || 360;
        const { targetW, targetH } = scaledSize(w, h);
        if (!offscreenCanvas || offscreenCanvas.width !== targetW || offscreenCanvas.height !== targetH) {
          offscreenCanvas = new OffscreenCanvas(targetW, targetH);
          offscreenCtx = offscreenCanvas.getContext('2d');
        }
        if (offscreenCtx && offscreenCanvas) {
          offscreenCtx.drawImage(frame, 0, 0, targetW, targetH);
          frame.close();
          const blob = await offscreenCanvas.convertToBlob({ type: 'image/jpeg', quality: JPEG_QUALITY });
          await sendJpegBlob(blob);
        } else {
          frame.close();
        }
      } catch {
        try {
          frame.close();
        } catch {
          // Ignore
        }
      } finally {
        encodingFrame = false;
      }
    }
  }

  /**
   * @param {HTMLVideoElement} video
   */
  function runFallbackRvfcPipeline(video) {
    const step = async () => {
      if (!capturing || activeVideo !== video) return;
      const ws = framesWs;
      if (ws && ws.readyState === WebSocket.OPEN && ws.bufferedAmount <= MAX_BUFFERED_BYTES && !encodingFrame) {
        const w = video.videoWidth || 640;
        const h = video.videoHeight || 360;
        const { targetW, targetH } = scaledSize(w, h);
        encodingFrame = true;
        try {
          if (typeof OffscreenCanvas !== 'undefined') {
            if (!offscreenCanvas || offscreenCanvas.width !== targetW || offscreenCanvas.height !== targetH) {
              offscreenCanvas = new OffscreenCanvas(targetW, targetH);
              offscreenCtx = offscreenCanvas.getContext('2d');
            }
            if (offscreenCtx && offscreenCanvas) {
              offscreenCtx.drawImage(video, 0, 0, targetW, targetH);
              const blob = await offscreenCanvas.convertToBlob({ type: 'image/jpeg', quality: JPEG_QUALITY });
              await sendJpegBlob(blob);
            }
          } else {
            if (!fallbackCanvas || fallbackCanvas.width !== targetW || fallbackCanvas.height !== targetH) {
              fallbackCanvas = document.createElement('canvas');
              fallbackCanvas.width = targetW;
              fallbackCanvas.height = targetH;
              fallbackCtx = fallbackCanvas.getContext('2d');
            }
            if (fallbackCtx && fallbackCanvas) {
              fallbackCtx.drawImage(video, 0, 0, targetW, targetH);
              const blob = await new Promise((resolve) =>
                fallbackCanvas?.toBlob(resolve, 'image/jpeg', JPEG_QUALITY)
              );
              if (blob) await sendJpegBlob(blob);
            }
          }
        } finally {
          encodingFrame = false;
        }
      }
      if (capturing && typeof video.requestVideoFrameCallback === 'function') {
        rvfcHandle = video.requestVideoFrameCallback(step);
      }
    };

    if (typeof video.requestVideoFrameCallback === 'function') {
      rvfcHandle = video.requestVideoFrameCallback(step);
    }
  }

  /**
   * @param {HTMLVideoElement} video
   * @param {string} token
   * @param {number} skipSeconds
   */
  async function startNativePiP(video, token, skipSeconds) {
    if (video.mediaKeys !== null) {
      await tryChromiumPiP(video, 'DRM content — using browser PiP');
      return;
    }

    stopCapture();
    activeVideo = video;
    capturing = true;

    const ws = new WebSocket(HELPER_WS_URL);
    ws.binaryType = 'arraybuffer';
    framesWs = ws;

    ws.addEventListener('open', async () => {
      const dur = Number.isFinite(video.duration) ? video.duration : null;
      ws.send(
        JSON.stringify({
          v: 1,
          type: 'hello',
          token,
          role: 'frames',
          skipSeconds,
          paused: video.paused,
          currentTime: video.currentTime,
          duration: dur,
          width: video.videoWidth,
          height: video.videoHeight,
        })
      );

      video.addEventListener('play', onVideoEvent);
      video.addEventListener('pause', onVideoEvent);
      video.addEventListener('seeked', onVideoEvent);
      video.addEventListener('ended', onVideoEvent);

      try {
        await runCaptureStreamPipeline(video);
      } catch (err) {
        if (err && err.name === 'SecurityError') {
          const target = video;
          stopCapture();
          await tryChromiumPiP(target, 'Cross-origin video — using browser PiP');
          return;
        }
        if (capturing) {
          runFallbackRvfcPipeline(video);
        }
      }
    });

    ws.addEventListener('message', (event) => {
      if (typeof event.data !== 'string' || !activeVideo) return;
      let msg;
      try {
        msg = JSON.parse(event.data);
      } catch {
        return;
      }
      if (msg.v !== 1) return;

      if (msg.type === 'play') {
        activeVideo.play().catch(() => {});
      } else if (msg.type === 'pause') {
        activeVideo.pause();
      } else if (msg.type === 'seek' && typeof msg.delta === 'number') {
        const next = Math.max(0, activeVideo.currentTime + msg.delta);
        activeVideo.currentTime = Number.isFinite(activeVideo.duration)
          ? Math.min(activeVideo.duration, next)
          : next;
      } else if (msg.type === 'hotkey' && msg.action === 'play_pause') {
        if (activeVideo.paused) {
          activeVideo.play().catch(() => {});
        } else {
          activeVideo.pause();
        }
      } else if (msg.type === 'close') {
        stopCapture();
      }
    });

    ws.addEventListener('close', () => {
      if (capturing) {
        stopCapture();
      }
    });

    ws.addEventListener('error', async () => {
      if (capturing && framesWs === ws) {
        const target = video;
        stopCapture();
        await tryChromiumPiP(target, 'Launch pip Helper for native PiP');
      }
    });
  }

  chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
    if (message?.type === 'PIP_STOP') {
      stopCapture();
      sendResponse({ ok: true });
      return false;
    }

    if (message?.type === 'PIP_START') {
      const video = findBestVideoInFrame();
      if (!video) {
        sendResponse({ ok: false, reason: 'no_video' });
        return false;
      }

      if (video.mediaKeys !== null) {
        tryChromiumPiP(video, 'DRM content — using browser PiP');
        sendResponse({ ok: true, mode: 'drm_fallback' });
        return false;
      }

      if (!message.helperReachable || !message.token) {
        tryChromiumPiP(video, 'Launch pip Helper for native PiP');
        sendResponse({ ok: true, mode: 'helper_unreachable' });
        return false;
      }

      startNativePiP(video, message.token, message.skipSeconds || 10);
      sendResponse({ ok: true, mode: 'native' });
      return false;
    }

    return false;
  });
})();
