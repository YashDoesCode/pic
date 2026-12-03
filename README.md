# pip

Open any playing browser video in the native macOS Picture-in-Picture (PiP) floating window with `Option+X`, while keeping frames flowing even when the browser tab is in the background, minimized, or behind another fullscreen app. On DRM-protected sites (Netflix, Prime Video), `pip` automatically falls back to Chromium's built-in PiP with a non-intrusive toast.

## Install & Setup

### 1. Build and launch `pip Helper`
```bash
cd helper
chmod +x Scripts/package_app.sh
./Scripts/package_app.sh release
open "pip Helper.app"
```
1. Click the **pip** icon in the macOS menu bar and choose **Copy Pairing Token**.
2. Optionally enable **Launch at Login** from the same menu.

### 2. Load the extension in Chrome / Dia / Arc / Brave / Edge
1. Open `chrome://extensions` (or `dia://extensions` / `arc://extensions`).
2. Enable **Developer mode**.
3. Click **Load unpacked** (or drag and drop the `extension/` folder).
4. Open the extension's **Options** page, paste your pairing token, and click **Save**.

## Shortcuts

| Shortcut | Action |
|---|---|
| `Option + X` | Toggle native PiP for the active or audible playing video (falls back to Chromium PiP if `pip Helper` isn't running) |
| `Ctrl + Option + ←` | Seek backward by the configured skip interval (default `10s`) while PiP is active |
| `Ctrl + Option + →` | Seek forward by the configured skip interval (default `10s`) while PiP is active |
| `Ctrl + Option + Space` | Play / pause while PiP is active |

## DRM & Protected Content

`pip` never bypasses DRM or EME. When `video.mediaKeys !== null` (e.g., Netflix, Prime Video) or frame capture throws a `SecurityError`, `pip` falls back to `video.requestPictureInPicture()` (Chromium's built-in PiP) and shows a brief toast. If the site blocks Picture-in-Picture (`disablePictureInPicture`), `pip` shows `"This site blocks Picture-in-Picture"`.

## Manifest Permissions Justification

- `scripting`: Injects `content.js` on demand into the target tab (`allFrames: true`) when `Option+X` is pressed.
- `storage`: Persists the pairing token, skip interval, and helper connection status in `chrome.storage.local`.
- `tabs`: Identifies an audible playing tab or the active tab of the last-focused window.
- `<all_urls>` (host permission): Allows `chrome.scripting.executeScript` to inspect `<video>` elements across any site and embedded iframe.

## Troubleshooting

- **"Launch pip Helper for native PiP" toast**: Make sure `pip Helper.app` is running in the menu bar and the pairing token in the extension Options matches **Copy Pairing Token**.
- **"Invalid pairing token"**: Re-copy the token from the `pip Helper` menu bar and save it again in Options.
- **No network calls**: `pip` makes zero external network requests; all traffic stays on `127.0.0.1:47800`.
