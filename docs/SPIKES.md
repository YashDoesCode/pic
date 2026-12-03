# pip Spikes (v0.1)

## Spike A: Native PiP from `pip Helper`

- **Tested**: Built `pip Helper.app` (Swift 6, `LSUIElement = true`, sandboxed with `com.apple.security.app-sandbox` and `com.apple.security.network.server`, ad-hoc signed) and ran `AVSampleBufferDisplayLayer` + `AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer:playbackDelegate:))` with a 30 fps generated BGRA `IOSurface`-backed `CVPixelBuffer` test pattern.
- **Window size & placement results**:
  - `--window=tiny` (`1x1` at `(100, 100)`, `alpha = 1.0`): `isPictureInPicturePossible = 1`, `didStartPiP` in `165 ms`, `didTransitionToRenderSize 1x0`.
  - `--window=1x1-alpha` (`1x1` at `(100, 100)`, `alpha = 0.01`): `isPictureInPicturePossible = 1`, `didStartPiP` in `121 ms`, `didTransitionToRenderSize 1x0`.
  - `--window=offscreen` (`16x9` at `(-10000, -10000)`, `alpha = 0.01`): `isPictureInPicturePossible = 1`, `didStartPiP` in `122 ms`, `didTransitionToRenderSize 16x9`.
- **Decision**: Use an invisible offscreen `16x9` host window at `(-10000, -10000)` with `alphaValue = 0.01`. It starts native PiP in ~120 ms without appearing on screen and preserves a 16:9 initial aspect ratio.
- **Skip buttons**: On macOS, `AVPictureInPictureSampleBufferPlaybackDelegate` exposes `skipByInterval(_:completion:)`, which receives a system `CMTime` interval when triggered. The standard macOS PiP HUD does not provide user-configurable skip interval UI, so `pip Helper` also registers `Ctrl+Option+←` / `Ctrl+Option+→` while PiP is active to seek by the user's configured `skipSeconds` (default `10`).

## Spike B: Transport

- **Tested**: Loaded `extension/` in Dia (Chromium 158) and triggered `Option+X` on YouTube (`https://www.youtube.com`).
- **Result**: Direct `ws://127.0.0.1:47800` WebSocket connection from the content script succeeded and native PiP opened without requiring an extension-origin relay iframe.
- **Decision**: Keep direct `ws://127.0.0.1:47800` in `content.js` (no `"offscreen"` permission or relay iframe needed).

## Spike C: Background Capture

- **Approach**: `video.captureStream()` -> `MediaStreamTrackProcessor` -> `VideoFrame` -> `OffscreenCanvas` -> JPEG (`quality: 0.8`, max width `1280`) -> binary WebSocket message, with `requestVideoFrameCallback` + canvas `drawImage` fallback when `captureStream` is unavailable, and > 2 MB `bufferedAmount` frame dropping.
- **Result**: Verified working in Dia; `captureStream` + `MediaStreamTrackProcessor` keeps frames flowing independently of `requestAnimationFrame` throttling.
