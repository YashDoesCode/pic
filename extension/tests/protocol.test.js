// @ts-check
import test from 'node:test';
import assert from 'node:assert/strict';
import {
  BINARY_KIND_JPEG,
  decodeBinaryFrame,
  decodeTextMessage,
  decidePipMode,
  encodeBinaryFrame,
  encodeTextMessage,
  selectBestVideo,
} from '../shared/protocol.js';

test('encodeTextMessage and decodeTextMessage round-trip', () => {
  const raw = encodeTextMessage({ type: 'seek', delta: -10 });
  const parsed = decodeTextMessage(raw);
  assert.equal(parsed.v, 1);
  assert.equal(parsed.type, 'seek');
  assert.equal(parsed.delta, -10);
});

test('decodeTextMessage rejects unsupported version', () => {
  assert.throws(() => decodeTextMessage('{"v":2,"type":"play"}'));
});

test('encodeBinaryFrame and decodeBinaryFrame round-trip big-endian frameId', () => {
  const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0xaa, 0xbb]);
  const encoded = encodeBinaryFrame(0x12345678, jpeg);
  assert.equal(encoded.byteLength, 5 + jpeg.byteLength);
  assert.equal(encoded[0], BINARY_KIND_JPEG);
  assert.equal(encoded[1], 0x12);
  assert.equal(encoded[2], 0x34);
  assert.equal(encoded[3], 0x56);
  assert.equal(encoded[4], 0x78);

  const decoded = decodeBinaryFrame(encoded);
  assert.equal(decoded.kind, BINARY_KIND_JPEG);
  assert.equal(decoded.frameId, 0x12345678);
  assert.deepEqual(Array.from(decoded.payload), Array.from(jpeg));
});

test('selectBestVideo prefers playing video over larger paused video', () => {
  const winner = selectBestVideo([
    { index: 0, playing: false, visibleArea: 1920 * 1080, readyState: 4 },
    { index: 1, playing: true, visibleArea: 640 * 360, readyState: 4 },
  ]);
  assert.equal(winner?.index, 1);
});

test('selectBestVideo picks largest visible area when none playing', () => {
  const winner = selectBestVideo([
    { index: 0, playing: false, visibleArea: 300 * 200, readyState: 4 },
    { index: 1, playing: false, visibleArea: 800 * 450, readyState: 4 },
    { index: 2, playing: true, visibleArea: 0, readyState: 4 },
  ]);
  assert.equal(winner?.index, 1);
});

test('decidePipMode follows strict fallback order', () => {
  assert.deepEqual(
    decidePipMode({
      hasDrm: true,
      securityError: false,
      helperReachable: true,
      disablePictureInPicture: false,
    }),
    { mode: 'chromium_fallback', toast: 'DRM content — using browser PiP' }
  );

  assert.deepEqual(
    decidePipMode({
      hasDrm: false,
      securityError: true,
      helperReachable: true,
      disablePictureInPicture: false,
    }),
    { mode: 'chromium_fallback', toast: 'Cross-origin video — using browser PiP' }
  );

  assert.deepEqual(
    decidePipMode({
      hasDrm: false,
      securityError: false,
      helperReachable: false,
      disablePictureInPicture: false,
    }),
    { mode: 'chromium_fallback', toast: 'Launch pip Helper for native PiP' }
  );

  assert.deepEqual(
    decidePipMode({
      hasDrm: true,
      securityError: false,
      helperReachable: false,
      disablePictureInPicture: true,
    }),
    { mode: 'blocked', toast: 'This site blocks Picture-in-Picture' }
  );

  assert.deepEqual(
    decidePipMode({
      hasDrm: false,
      securityError: false,
      helperReachable: true,
      disablePictureInPicture: false,
    }),
    { mode: 'native', toast: null }
  );
});
