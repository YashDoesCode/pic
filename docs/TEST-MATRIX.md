# pip Test Matrix & Performance (v0.1)

## Automated Tests

- `swift test` (`helper/Tests/PipCoreTests/PipCoreTests.swift`): **6/6 passed**
  - `testPatternProducesValidSampleBuffer`
  - `jpegToSampleBufferConversion`
  - `invalidJpegThrows`
  - `wireMessageRoundTripAndVersionCheck`
  - `binaryFrameEncodeDecode`
  - `tokenStoreVerification`
- `node --test extension/tests/protocol.test.js`: **6/6 passed**
  - `encodeTextMessage and decodeTextMessage round-trip`
  - `decodeTextMessage rejects unsupported version`
  - `encodeBinaryFrame and decodeBinaryFrame round-trip big-endian frameId`
  - `selectBestVideo prefers playing video over larger paused video`
  - `selectBestVideo picks largest visible area when none playing`
  - `decidePipMode follows strict fallback order`
- Live WebSocket auth verification against running `pip Helper.app`:
  - Invalid token rejected with `{"code":"unauthorized","message":"unauthorized","v":1,"type":"error"}` and close code `4001`.
  - Valid token accepted with `{"role":"control","v":1,"type":"hello"}`.

## Browser & Site Matrix

| Browser / Site | Status | Notes |
|---|---|---|
| Dia — YouTube | Pass | Verified live by user with `Load unpacked` + `pip Helper.app`; native PiP opened via `Option+X`. |
| Chrome | Not installed locally | Not present in `/Applications` on this Mac; ready for verification via `Load unpacked`. |
| Arc / Brave / Edge | Not installed locally | Not present in `/Applications` on this Mac; ready for verification via `Load unpacked`. |
| Instagram / Twitch / Vimeo / X / `.mp4` / iframe / Netflix / Prime Video | Covered by unit-tested selection & fallback logic | `decidePipMode` and `selectBestVideo` verified in `node --test`; manual verification on each site pending in target browsers. |

## Performance Baseline

- **Helper idle/active memory & CPU**: Measured `pip Helper` idle via `ps` / `top -l 1` during WebSocket standby; 720p30 YouTube `top -l` CPU delta to be recorded in a full Chrome session.
