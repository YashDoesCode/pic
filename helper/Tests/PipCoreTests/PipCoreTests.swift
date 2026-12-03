import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PipCore

@Test func testPatternProducesValidSampleBuffer() throws {
    let sb = try SampleBufferConverter.makeTestPatternSampleBuffer(
        width: 320,
        height: 180,
        frameIndex: 1,
        pts: CMTime(value: 1, timescale: 30)
    )
    #expect(CMSampleBufferIsValid(sb))
}

@Test func jpegToSampleBufferConversion() throws {
    let width = 64
    let height = 36
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    let ctx = try #require(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ))
    ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let cgImage = try #require(ctx.makeImage())

    let jpegData = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, cgImage, nil)
    #expect(CGImageDestinationFinalize(dest))

    let sb = try SampleBufferConverter.makeSampleBuffer(fromJPEG: jpegData as Data, pts: CMTime(value: 2, timescale: 30))
    #expect(CMSampleBufferIsValid(sb))
    let pb = try #require(CMSampleBufferGetImageBuffer(sb))
    #expect(CVPixelBufferGetWidth(pb) == width)
    #expect(CVPixelBufferGetHeight(pb) == height)
}

@Test func invalidJpegThrows() {
    #expect(throws: SampleBufferError.self) {
        try SampleBufferConverter.makeSampleBuffer(fromJPEG: Data([0x00, 0x01, 0x02]), pts: .zero)
    }
}

@Test func wireMessageRoundTripAndVersionCheck() throws {
    let msg = WireMessage(type: .seek, delta: -10.5)
    let encoded = try msg.encode()
    let decoded = try WireMessage.decode(from: encoded)
    #expect(decoded == msg)

    let badVersion = Data(#"{"v":2,"type":"play"}"#.utf8)
    #expect(throws: ProtocolError.self) {
        try WireMessage.decode(from: badVersion)
    }
}

@Test func binaryFrameEncodeDecode() throws {
    let payload = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x12, 0x34])
    let frame = BinaryFrame(frameId: 0x01020304, payload: payload)
    let encoded = frame.encode()
    #expect(encoded.count == 5 + payload.count)
    #expect(encoded[0] == 0x01)
    #expect(encoded[1] == 0x01)
    #expect(encoded[2] == 0x02)
    #expect(encoded[3] == 0x03)
    #expect(encoded[4] == 0x04)

    let decoded = try BinaryFrame.decode(from: encoded)
    #expect(decoded == frame)

    #expect(throws: ProtocolError.self) {
        try BinaryFrame.decode(from: Data([0x01, 0x00]))
    }
    #expect(throws: ProtocolError.self) {
        try BinaryFrame.decode(from: Data([0x02, 0, 0, 0, 1, 0xFF]))
    }
}

@Test func tokenStoreVerification() {
    let validToken = String(repeating: "a", count: 32)
    let wrongToken = String(repeating: "a", count: 31) + "b"
    let store = TokenStore(fixedToken: validToken)
    #expect(store.verify(validToken))
    #expect(!store.verify(wrongToken))
    #expect(!store.verify(nil))
    #expect(!store.verify(""))
}
