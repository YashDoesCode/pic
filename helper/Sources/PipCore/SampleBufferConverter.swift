import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO

public enum SampleBufferError: Error, Sendable {
    case invalidJPEGData
    case pixelBufferCreationFailed(CVReturn)
    case formatDescriptionFailed(OSStatus)
    case sampleBufferCreationFailed(OSStatus)
}

public enum SampleBufferConverter {
    /// Decodes JPEG bytes into an IOSurface-backed BGRA `CMSampleBuffer` marked for immediate display.
    public static func makeSampleBuffer(fromJPEG data: Data, pts: CMTime) throws -> CMSampleBuffer {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw SampleBufferError.invalidJPEGData
        }
        let pixelBuffer = try makePixelBuffer(from: cgImage)
        return try makeSampleBuffer(from: pixelBuffer, pts: pts)
    }

    /// Generates an IOSurface-backed BGRA test pattern `CMSampleBuffer` for spikes and diagnostics.
    public static func makeTestPatternSampleBuffer(width: Int = 640, height: Int = 360, frameIndex: Int, pts: CMTime) throws -> CMSampleBuffer {
        let pixelBuffer = try createIOSurfacePixelBuffer(width: width, height: height)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            let barOffset = (frameIndex * 8) % max(width, 1)
            for y in 0..<height {
                let row = ptr.advanced(by: y * bytesPerRow)
                for x in 0..<width {
                    let px = row.advanced(by: x * 4)
                    let isBar = abs(x - barOffset) < 20
                    // BGRA
                    px[0] = isBar ? 255 : UInt8((x * 255) / max(width, 1))
                    px[1] = isBar ? 255 : UInt8((y * 255) / max(height, 1))
                    px[2] = isBar ? 255 : 40
                    px[3] = 255
                }
            }
        }
        return try makeSampleBuffer(from: pixelBuffer, pts: pts)
    }

    private static func createIOSurfacePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw SampleBufferError.pixelBufferCreationFailed(status)
        }
        return buffer
    }

    private static func makePixelBuffer(from cgImage: CGImage) throws -> CVPixelBuffer {
        let width = cgImage.width
        let height = cgImage.height
        let pixelBuffer = try createIOSurfacePixelBuffer(width: width, height: height)

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw SampleBufferError.pixelBufferCreationFailed(kCVReturnAllocationFailed)
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw SampleBufferError.pixelBufferCreationFailed(kCVReturnError)
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixelBuffer
    }

    private static func makeSampleBuffer(from pixelBuffer: CVPixelBuffer, pts: CMTime) throws -> CMSampleBuffer {
        var formatDesc: CMVideoFormatDescription?
        let fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDesc
        )
        guard fmtStatus == noErr, let format = formatDesc else {
            throw SampleBufferError.formatDescriptionFailed(fmtStatus)
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let buffer = sampleBuffer else {
            throw SampleBufferError.sampleBufferCreationFailed(sbStatus)
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }
        return buffer
    }
}
