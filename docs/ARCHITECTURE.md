# pip Architecture (v0.1)

`pip` lets you pop any playing browser video into the native macOS Picture-in-Picture (PiP) floating window with a global shortcut (`Option+X`), while keeping frames flowing when the browser tab is backgrounded, minimized, or behind a fullscreen app.

## System Diagram

```mermaid
flowchart LR
  subgraph Browser["Chromium Browser (Chrome / Dia / Arc / Brave / Edge)"]
    SW["MV3 Service Worker\n(Control WS + Tab Picker + Commands)"]
    CS["Content Script (allFrames)\n(Video Picker + Capture + Shadow DOM Toast)"]
    CS -->|Primary: captureStream -> MediaStreamTrackProcessor\nFallback: requestVideoFrameCallback -> OffscreenCanvas JPEG| WS_F["Frames WebSocket\n(ws://127.0.0.1:47800)"]
    SW <-->|Control JSON + Heartbeat| WS_C["Control WebSocket\n(ws://127.0.0.1:47800)"]
    SW -->|chrome.scripting.executeScript| CS
  end

  subgraph Helper["pip Helper (macOS Menu-Bar App, LSUIElement)"]
    HK["Carbon Global Hotkeys\n(Option+X, Ctrl+Option+Arrows/Space)"]
    SRV["NWListener + NWProtocolWebSocket\n(127.0.0.1:47800, Token Auth)"]
    DEC["JPEG -> CVPixelBuffer (BGRA IOSurface)\n-> CMSampleBuffer"]
    PIP["AVSampleBufferDisplayLayer\n+ AVPictureInPictureController"]

    HK --> SRV
    WS_C <--> SRV
    WS_F --> SRV
    SRV --> DEC --> PIP
    PIP -->|play / pause / seek / close| SRV
  end
```

## Components

### 1. macOS Helper (`helper/` — `pip Helper`)
- **Menu-bar-only AppKit app (`LSUIElement = true`)**: No Dock icon. Built with Swift 6 as a SwiftPM package and packaged into `pip Helper.app` without Xcode.
- **Sandbox & Entitlements**: `com.apple.security.app-sandbox` and `com.apple.security.network.server` only. Ad-hoc signed for local v0.1 builds.
- **Launch at Login**: Uses `SMAppService.mainApp` to register/unregister as a login item from the menu bar menu.
- **Global Hotkeys (Carbon `RegisterEventHotKey`)**:
  - `Option+X` (configurable from menu bar) is registered globally without requiring Accessibility permissions.
  - While PiP is active, extra hotkeys are registered and then unregistered when PiP closes: `Ctrl+Option+←` (seek `-N` s), `Ctrl+Option+→` (seek `+N` s), and `Ctrl+Option+Space` (play/pause).
- **WebSocket Server (`NWListener` + `NWProtocolWebSocket`)**:
  - Binds exclusively to `127.0.0.1:47800`.
  - Requires a pairing token (generated on first launch, stored in the app's sandbox container, displayed in the menu bar menu, never logged) in the first `hello` message. Invalid or missing tokens close the connection immediately.
  - Supports a persistent `control` connection from the extension service worker and a single active `frames` session at a time.
- **Native PiP Rendering**:
  - Decodes incoming JPEG frames into `IOSurface`-backed BGRA `CVPixelBuffer`s, wraps them in `CMSampleBuffer`s (`kCMSampleAttachmentKey_DisplayImmediately`), and enqueues them onto `AVSampleBufferDisplayLayer.sampleBufferRenderer`.
  - Attaches `AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer:playbackDelegate:))`.
  - Implements `AVPictureInPictureSampleBufferPlaybackDelegate` to forward play/pause/skip/close actions back to the extension and reflect page state via `invalidatePlaybackState()`.

### 2. Chrome MV3 Extension (`extension/` — `pip`)
- **Service Worker (`background.js`)**:
  - Maintains a `control` WebSocket to `ws://127.0.0.1:47800` with exponential backoff reconnects and a 20 s keep-alive interval (Chrome 116+ resets the 30 s SW idle timer on active WebSocket traffic).
  - Handles `hotkey` events from the helper: picks the target tab (first audible tab with playing video, otherwise active tab of the last-focused window) and injects `content.js` with `allFrames: true`.
  - Registers `chrome.commands` fallback shortcut (`Alt+X` / `Option+X` on macOS). When the helper is not running, Chrome's command fires and triggers Chromium's built-in PiP with a toast: `"Launch pip Helper for native PiP"`.
- **Content Script (`content.js`)**:
  - Chooses the target `<video>` element across injected frames: playing videos first, then largest visible area.
  - **Fallback order**:
    1. DRM detected (`video.mediaKeys !== null`) -> `video.requestPictureInPicture()` + Shadow DOM toast.
    2. Capture throws `SecurityError` (cross-origin / tainted) -> `video.requestPictureInPicture()` + Shadow DOM toast.
    3. Helper unreachable -> `video.requestPictureInPicture()` + Shadow DOM toast.
    4. Site blocks Chromium PiP (`disablePictureInPicture` or error) -> Shadow DOM toast `"This site blocks Picture-in-Picture"`.
  - **Frame pipeline**:
    - Primary: `video.captureStream()` -> `MediaStreamTrackProcessor` -> `VideoFrame` -> `OffscreenCanvas` -> JPEG (`quality: 0.8`, max width `1280`) -> binary WebSocket frame.
    - Fallback: `requestVideoFrameCallback` + canvas `drawImage` when `captureStream()` is unavailable.
    - Backpressure: Drops frames whenever `ws.bufferedAmount > 2 * 1024 * 1024` (2 MB) to prevent latency buildup.
  - **Shadow DOM Toast**: Rounded macOS-style overlay inside a closed/isolated Shadow DOM root, auto-dismissed after 3 s.
- **Options Page (`options.html` / `options.js`)**:
  - Configures pairing token, skip seconds (`N`, default `10`), and displays connection status and shortcut reference.

## Official Documentation & Convention Choices

- **Chrome Commands API** ([developer.chrome.com/docs/extensions/reference/api/commands](https://developer.chrome.com/docs/extensions/reference/api/commands)):
  > On macOS, `"Option"` / `"Alt"` in `suggested_key.mac` maps to the Option key, and extension shortcuts must include `Ctrl` or `Alt`.
  - *Choice*: Declare `"suggested_key": { "default": "Alt+X", "mac": "Alt+X" }` in `manifest.json` as the fallback shortcut when the helper is not running.
- **Chrome Scripting API** ([developer.chrome.com/docs/extensions/reference/api/scripting](https://developer.chrome.com/docs/extensions/reference/api/scripting)):
  > `allFrames: true` injects into the main frame and all subframes, and cannot be combined with `frameIds`.
  - *Choice*: Use `chrome.scripting.executeScript({ target: { tabId, allFrames: true }, files: ["content.js"] })` with `"scripting"` permission and `"<all_urls>"` host permission.
- **MV3 Service Worker WebSockets & Lifecycle** ([developer.chrome.com/docs/extensions/how-to/web-platform/websockets](https://developer.chrome.com/docs/extensions/how-to/web-platform/websockets), [service-workers/lifecycle](https://developer.chrome.com/docs/extensions/develop/concepts/service-workers/lifecycle)):
  > Starting in Chrome 116, sending or receiving WebSocket messages resets the 30-second service worker idle timer; declare `"minimum_chrome_version": "116"` and send periodic keep-alive traffic every ~20 s. Persist state in `chrome.storage.local`.
- **Media Capture & PiP Web APIs** ([HTMLMediaElement.captureStream](https://developer.mozilla.org/en-US/docs/Web/API/HTMLMediaElement/captureStream), [MediaStreamTrackProcessor](https://developer.mozilla.org/en-US/docs/Web/API/MediaStreamTrackProcessor), [HTMLVideoElement.requestPictureInPicture](https://developer.mozilla.org/en-US/docs/Web/API/HTMLVideoElement/requestPictureInPicture)):
  > `captureStream()` returns a `MediaStream` of the element's rendered media; `MediaStreamTrackProcessor` exposes a `ReadableStream` of `VideoFrame`s; `requestPictureInPicture()` requires `readyState > HAVE_NOTHING` and user activation.
- **Apple AVKit / AVFoundation / Network / ServiceManagement** ([AVPictureInPictureController](https://developer.apple.com/documentation/avkit/avpictureinpicturecontroller), [AVPictureInPictureSampleBufferPlaybackDelegate](https://developer.apple.com/documentation/avkit/avpictureinpicturesamplebufferplaybackdelegate), [AVSampleBufferDisplayLayer](https://developer.apple.com/documentation/avfoundation/avsamplebufferdisplaylayer), [NWProtocolWebSocket](https://developer.apple.com/documentation/network/nwprotocolwebsocket), [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)):
  > Use `AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer:playbackDelegate:)`, `SMAppService.mainApp` for login items, and `NWProtocolWebSocket.Options()` on `NWParameters.tcp` bound to `127.0.0.1:47800`.

## Deviations from Initial Architecture

*(None yet; any discovered during Spikes A–C will be recorded here.)*
