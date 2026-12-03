# pip Wire Protocol (v1)

All communication between the Chrome extension and `pip Helper` uses WebSocket on `ws://127.0.0.1:47800`.

## Connection & Authentication

1. Every client connects to `ws://127.0.0.1:47800`.
2. **First message requirement**: Immediately upon opening, the client MUST send a `hello` JSON text frame containing the pairing `token` and its `role` (`"control"` or `"frames"`).
3. If the first frame is not valid `hello` JSON, has `v !== 1`, or has a missing/incorrect `token`, the helper immediately closes the WebSocket with close code `4001` (`Unauthorized`).
4. The pairing token MUST NEVER be logged by either side.

## Text Messages (JSON)

Every text frame is UTF-8 JSON with `"v": 1` and `"type"`:

| `type` | Direction | Fields | Description |
|---|---|---|---|
| `hello` | Client -> Helper, Helper -> Client | `v: 1`, `type: "hello"`, `token?: string`, `role: "control" \| "frames"`, `skipSeconds?: number`, `paused?: boolean`, `currentTime?: number`, `duration?: number \| null`, `width?: number`, `height?: number` | Authenticates the connection (client) and acknowledges readiness (helper, without echoing token). |
| `state` | Bidirectional | `v: 1`, `type: "state"`, `paused?: boolean`, `currentTime?: number`, `duration?: number \| null`, `width?: number`, `height?: number`, `skipSeconds?: number`, `pipActive?: boolean`, `keepAlive?: boolean` | Syncs video playback state, helper settings (`skipSeconds`), or acts as a 20 s SW keep-alive ping. |
| `play` | Helper -> Client | `v: 1`, `type: "play"` | User clicked Play in native PiP or pressed `Ctrl+Option+Space`. |
| `pause` | Helper -> Client | `v: 1`, `type: "pause"` | User clicked Pause in native PiP or pressed `Ctrl+Option+Space`. |
| `seek` | Helper -> Client | `v: 1`, `type: "seek"`, `delta: number` | User clicked Skip or pressed `Ctrl+Option+←/→`; `delta` is signed seconds (e.g. `-10`, `+10`). |
| `close` | Bidirectional | `v: 1`, `type: "close"`, `reason?: string` | Closes the active PiP session and stops frame capture. |
| `hotkey` | Helper -> Control | `v: 1`, `type: "hotkey"`, `action: "toggle" \| "play_pause" \| "seek_back" \| "seek_forward"`, `delta?: number` | Emitted when a global hotkey fires on macOS. |
| `error` | Bidirectional | `v: 1`, `type: "error"`, `code: string`, `message: string` | Reports a protocol or runtime error (e.g. `unauthorized`, `capture_failed`). |

## Binary Messages (Video Frames)

Sent on the `frames` WebSocket from Extension -> Helper:

```
Offset  Size (bytes)  Type              Description
0       1             uint8             Message kind (0x01 = JPEG video frame)
1       4             uint32 big-endian Monotonic frame ID
5       N             bytes             Raw JPEG payload (max width 1280, quality 0.8)
```

### Backpressure Rule

- Before sending a binary frame, the sender checks `ws.bufferedAmount`.
- If `ws.bufferedAmount > 2_097_152` (2 MB), the frame is dropped immediately (`VideoFrame.close()` is still called) so latency never queues up.
