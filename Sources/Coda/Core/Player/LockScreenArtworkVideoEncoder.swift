#if os(iOS)
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import ImageIO

/// Turns cover art into the 1440×1920 video the iOS 26 Lock Screen wants.
///
/// Static covers only: cropped to 3:4 around the face/saliency
/// anchor (`ArtworkFraming`, shared with the player background)
/// and encoded as a two-frame, one-second H.264 loop (two
/// identical frames, no invented motion).
///
/// Everything here runs on iOS 26 only (the feature's availability gate),
/// which also covers the iOS 18 AVFoundation APIs used below
/// (`inputPixelBufferReceiver`, the configuration-based video composition,
/// and the async `AVAssetExportSession.export(to:as:)`).
@available(iOS 26.0, *)
actor LockScreenArtworkVideoEncoder {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let size = CGSize(width: 1_440, height: 1_920)

    func previewData(from data: Data) throws -> Data {
        try Task.checkCancellation()
        guard let image = CIImage(
            data: data,
            options: [.applyOrientationProperty: true]
        ), let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw URLError(.cannotDecodeContentData)
        }
        // Same face/saliency framing as the player background: the
        // crop window is centred on the anchor instead of the middle,
        // so a face at the cover's edge survives the 3:4 crop.
        let detection = framedDetection(data: data)
        guard let preview = context.pngRepresentation(
            of: cropped(image, detection: detection),
            format: .RGBA8,
            colorSpace: colorSpace,
            options: [:]
        ) else {
            throw URLError(.cannotDecodeContentData)
        }
        return preview
    }

    func encode(previewData: Data, to url: URL) async throws {
        try Task.checkCancellation()
        guard let image = CIImage(data: previewData) else {
            throw URLError(.cannotDecodeContentData)
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        defer {
            if writer.status != .completed { writer.cancelWriting() }
        }
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 4_000_000,
                    AVVideoExpectedSourceFrameRateKey: 2,
                    AVVideoMaxKeyFrameIntervalKey: 2,
                ],
                // Tag the video BT.709: untagged, the system can
                // interpret it as BT.601 limited-range and the
                // fullscreen cover visibly shifts colour (a flash)
                // when it replaces the sRGB preview image.
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ]
        )
        guard writer.canAdd(input) else { throw URLError(.cannotCreateFile) }
        let receiver = writer.inputPixelBufferReceiver(
            for: input,
            pixelBufferAttributes: nil
        )
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        // Two identical frames make a one-second loop, without encoding
        // continuously or inventing motion that is not in the cover.
        for frame in 0..<2 {
            try Task.checkCancellation()
            let buffer = try pixelBuffer(for: image)
            try await receiver.append(
                buffer,
                with: CMTime(value: Int64(frame), timescale: 2)
            )
        }
        receiver.finish()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else {
            throw writer.error ?? URLError(.cannotWriteToFile)
        }
    }

    private func cropped(_ image: CIImage, detection: ArtworkFraming.Detection) -> CIImage {
        let bounds = image.extent
        let rect = ArtworkFraming.cropRect(
            imageSize: bounds.size,
            targetAspect: size.width / size.height,
            detection: detection
        )
        // cropRect is top-left origin; a CIImage extent is
        // bottom-left origin, so the y axis is flipped here.
        let ciRect = CGRect(
            x: bounds.minX + rect.minX,
            y: bounds.minY + (bounds.height - rect.maxY),
            width: rect.width,
            height: rect.height
        )
        let scale = size.width / rect.width
        return image
            .cropped(to: ciRect)
            .transformed(by: CGAffineTransform(
                translationX: -ciRect.minX,
                y: -ciRect.minY
            ))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Framing detection for a static cover. The result is cached
    /// under the cover bytes' hash, so a cover is analysed once even
    /// though previewData runs on every preparation. Vision gets a
    /// small orientation-corrected thumbnail — the anchor is
    /// normalised, so the thumbnail's resolution does not matter.
    /// The player background may already have analysed this cover
    /// under its URL key (its bytes are the full-resolution cover,
    /// not these resized bytes, so the hash above cannot hit it):
    /// `ArtworkFramingDedup` matches by thumbnail content instead,
    /// so the second Vision pass is skipped either way round.
    private func framedDetection(data: Data) -> ArtworkFraming.Detection {
        let key = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
        if let cached = ArtworkFraming.detection(forKey: key) {
            return cached
        }
        guard let cgImage = visionImage(from: data) else {
            return .center
        }
        if let cached = ArtworkFramingDedup.detection(matching: cgImage) {
            return cached
        }
        let detection = ArtworkFraming.detect(in: cgImage, cacheKey: key)
        ArtworkFramingDedup.store(detection, for: cgImage)
        return detection
    }

    private func visionImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_024,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func pixelBuffer(for image: CIImage) throws -> CVReadOnlyPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(size.width),
            Int(size.height),
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw URLError(.cannotCreateFile)
        }
        context.render(image, to: buffer)
        return CVReadOnlyPixelBuffer(unsafeBuffer: buffer)
    }
}
#endif
