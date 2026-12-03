// @ts-check

export const PROTOCOL_VERSION = 1;
export const BINARY_KIND_JPEG = 0x01;
export const BINARY_HEADER_SIZE = 5;
export const MAX_BUFFERED_BYTES = 2 * 1024 * 1024;
export const HELPER_WS_URL = 'ws://127.0.0.1:47800';

/**
 * @typedef {Object} WireMessage
 * @property {number} v
 * @property {'hello'|'state'|'play'|'pause'|'seek'|'close'|'hotkey'|'error'} type
 * @property {string} [token]
 * @property {'control'|'frames'} [role]
 * @property {number} [skipSeconds]
 * @property {boolean} [paused]
 * @property {number} [currentTime]
 * @property {number|null} [duration]
 * @property {number} [width]
 * @property {number} [height]
 * @property {boolean} [pipActive]
 * @property {boolean} [keepAlive]
 * @property {number} [delta]
 * @property {'toggle'|'play_pause'|'seek_back'|'seek_forward'} [action]
 * @property {string} [reason]
 * @property {string} [code]
 * @property {string} [message]
 */

/**
 * @param {number} frameId
 * @param {Uint8Array} jpegBytes
 * @returns {Uint8Array}
 */
export function encodeBinaryFrame(frameId, jpegBytes) {
  const out = new Uint8Array(BINARY_HEADER_SIZE + jpegBytes.byteLength);
  const view = new DataView(out.buffer);
  view.setUint8(0, BINARY_KIND_JPEG);
  view.setUint32(1, frameId >>> 0, false);
  out.set(jpegBytes, BINARY_HEADER_SIZE);
  return out;
}

/**
 * @param {ArrayBuffer | Uint8Array} input
 * @returns {{ kind: number, frameId: number, payload: Uint8Array }}
 */
export function decodeBinaryFrame(input) {
  const bytes = input instanceof Uint8Array ? input : new Uint8Array(input);
  if (bytes.byteLength < BINARY_HEADER_SIZE) {
    throw new Error(`Binary frame too short: ${bytes.byteLength}`);
  }
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const kind = view.getUint8(0);
  if (kind !== BINARY_KIND_JPEG) {
    throw new Error(`Unknown binary kind: ${kind}`);
  }
  const frameId = view.getUint32(1, false);
  const payload = bytes.subarray(BINARY_HEADER_SIZE);
  return { kind, frameId, payload };
}

/**
 * @param {Omit<WireMessage, 'v'> & { v?: number }} msg
 * @returns {string}
 */
export function encodeTextMessage(msg) {
  return JSON.stringify({ v: PROTOCOL_VERSION, ...msg });
}

/**
 * @param {string} raw
 * @returns {WireMessage}
 */
export function decodeTextMessage(raw) {
  const parsed = JSON.parse(raw);
  if (!parsed || typeof parsed !== 'object' || parsed.v !== PROTOCOL_VERSION || typeof parsed.type !== 'string') {
    throw new Error('Invalid wire message');
  }
  return /** @type {WireMessage} */ (parsed);
}

/**
 * @typedef {Object} VideoCandidate
 * @property {number} index
 * @property {boolean} playing
 * @property {number} visibleArea
 * @property {number} readyState
 */

/**
 * Picks the best video candidate: playing first, then largest visible area.
 * @param {VideoCandidate[]} candidates
 * @returns {VideoCandidate | null}
 */
export function selectBestVideo(candidates) {
  const valid = candidates.filter((c) => c.readyState > 0 && c.visibleArea > 0);
  if (valid.length === 0) return null;
  const sorted = [...valid].sort((a, b) => {
    if (a.playing !== b.playing) return a.playing ? -1 : 1;
    return b.visibleArea - a.visibleArea;
  });
  return sorted[0];
}

/**
 * @typedef {'native'|'chromium_fallback'|'blocked'} PipMode
 */

/**
 * Decides the PiP mode and user-facing toast message in strict fallback order.
 * @param {{ hasDrm: boolean, securityError: boolean, helperReachable: boolean, disablePictureInPicture: boolean, helperLaunched?: boolean }} state
 * @returns {{ mode: PipMode, toast: string | null }}
 */
export function decidePipMode(state) {
  if (state.hasDrm) {
    if (state.disablePictureInPicture) {
      return { mode: 'blocked', toast: 'This site blocks Picture-in-Picture' };
    }
    return { mode: 'chromium_fallback', toast: 'DRM content — using browser PiP' };
  }
  if (state.securityError) {
    if (state.disablePictureInPicture) {
      return { mode: 'blocked', toast: 'This site blocks Picture-in-Picture' };
    }
    return { mode: 'chromium_fallback', toast: 'Cross-origin video — using browser PiP' };
  }
  if (!state.helperReachable) {
    if (state.disablePictureInPicture) {
      return { mode: 'blocked', toast: 'This site blocks Picture-in-Picture' };
    }
    return { mode: 'chromium_fallback', toast: 'Launch pip Helper for native PiP' };
  }
  return { mode: 'native', toast: null };
}
