import CoreGraphics
import Foundation
import OSLog
import Vision

/// Face/saliency-aware framing for artwork: where to point the crop
/// window so the subject stays in frame instead of being cut by a
/// centre crop (a face at the edge of a square cover is half gone
/// once the cover is cropped to a tall screen).
///
/// Two callers share this helper: the player Apple Music background
/// (`NowPlayingBackground`) and the Lock Screen static-video encoder
/// (`LockScreenArtworkVideoEncoder`). Both get the same detection for
/// the same cover; only the target aspect differs.
///
/// All points and rects are unit coordinates with the origin at the
/// **top-left** corner (Vision's bottom-left origin is flipped on the
/// way in), so the same value works for SwiftUI layout and — after a
/// y-flip by the caller — for a `CIImage` extent.
enum ArtworkFraming {
    enum Source {
        case face
        case saliency
        case center
    }

    /// Framing info for one cover. The primary `point` is the face
    /// centre, the saliency centre, or (0.5, 0.5). With two or more
    /// faces, `faceUnion` is the union of every face rect and
    /// `largestFaceCenter` the centre of the biggest face, so the
    /// crop-window decision (union first, largest face when the union
    /// does not fit) can be made at crop time, when the target aspect
    /// is known.
    struct Detection {
        var point: CGPoint
        var source: Source
        var faceUnion: CGRect?
        var largestFaceCenter: CGPoint?

        static let center = Detection(
            point: CGPoint(x: 0.5, y: 0.5),
            source: .center,
            faceUnion: nil,
            largestFaceCenter: nil
        )
    }

    private static let logger = Logger(
        subsystem: "com.5suodiaowei.heartbeat",
        category: "ArtworkFraming"
    )

    // Detection results are cached per cover, like ArtworkPalette's
    // colour cache: one Vision pass per cover, then the anchor is
    // reused for every later song change to the same cover.
    private static let cacheLock = NSLock()
    private static var cache: [String: Detection] = [:]
    /// Insertion order of `cache` keys, most recent last. The cache
    /// holds at most 200 covers; when it overflows, eviction drops
    /// the oldest key here instead of clearing the whole cache.
    private static var order: [String] = []

    /// Cached detection only; nil when this cover has not been
    /// analysed yet. Lets callers skip decoding an image for Vision
    /// when the answer is already known.
    static func detection(forKey key: String) -> Detection? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let detection = cache[key] else { return nil }
        // A hit is a use: move the key to the most-recent end so the
        // next eviction drops a cover nobody asked for lately.
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
            order.append(key)
        }
        return detection
    }

    /// Analyses the image (face, then saliency, then centre) and
    /// caches the result under `cacheKey`. A cache hit returns
    /// without running Vision.
    static func detect(in cgImage: CGImage, cacheKey: String) -> Detection {
        cacheLock.lock()
        if let cached = cache[cacheKey] {
            if let index = order.firstIndex(of: cacheKey) {
                order.remove(at: index)
                order.append(cacheKey)
            }
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let detection = computeDetection(in: cgImage)
        cacheLock.lock()
        if let index = order.firstIndex(of: cacheKey) {
            order.remove(at: index)
        }
        order.append(cacheKey)
        cache[cacheKey] = detection
        // Evict the oldest covers, one at a time, instead of wiping
        // the whole cache once it passes 200 entries.
        while cache.count > 200, let oldest = order.first {
            order.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        cacheLock.unlock()
        return detection
    }

    /// The crop window for `imageSize` at `targetAspect` (width /
    /// height), centred on the detection anchor and clamped inside
    /// the image. The window always has exactly the target aspect,
    /// so callers can scale it to their output size without further
    /// cropping.
    static func cropRect(
        imageSize: CGSize,
        targetAspect: CGFloat,
        detection: Detection
    ) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              targetAspect > 0 else {
            return CGRect(origin: .zero, size: imageSize)
        }
        let imageAspect = imageSize.width / imageSize.height
        let cropSize: CGSize
        if imageAspect > targetAspect {
            // Image wider than the window: crop width, full height.
            cropSize = CGSize(
                width: imageSize.height * targetAspect,
                height: imageSize.height
            )
        } else {
            // Image taller than the window: crop height, full width.
            cropSize = CGSize(
                width: imageSize.width,
                height: imageSize.width / targetAspect
            )
        }
        var anchor = detection.point
        if let union = detection.faceUnion {
            // Several faces: centre on the whole group so every face
            // stays in frame — but only when the group actually fits
            // the window. Faces far apart make a union wider or
            // taller than the window; then the biggest face wins.
            let unionSize = CGSize(
                width: union.width * imageSize.width,
                height: union.height * imageSize.height
            )
            if unionSize.width <= cropSize.width,
               unionSize.height <= cropSize.height {
                anchor = CGPoint(x: union.midX, y: union.midY)
            } else if let largest = detection.largestFaceCenter {
                anchor = largest
            }
        }
        let originX = min(
            max(anchor.x * imageSize.width - cropSize.width / 2, 0),
            imageSize.width - cropSize.width
        )
        let originY = min(
            max(anchor.y * imageSize.height - cropSize.height / 2, 0),
            imageSize.height - cropSize.height
        )
        return CGRect(origin: CGPoint(x: originX, y: originY), size: cropSize)
    }

    private static func computeDetection(in cgImage: CGImage) -> Detection {
        // 1. Faces. The largest face is the main subject; with several
        // faces the union is kept so cropRect can try to hold them all.
        do {
            let request = VNDetectFaceRectanglesRequest()
            try VNImageRequestHandler(cgImage: cgImage, options: [:])
                .perform([request])
            if let faces = request.results, !faces.isEmpty {
                let boxes = faces.map { flipToTopLeft($0.boundingBox) }
                guard let largest = boxes.max(by: {
                    $0.width * $0.height < $1.width * $1.height
                }) else { return .center }
                if boxes.count == 1 {
                    let centre = center(of: largest)
                    return Detection(
                        point: centre,
                        source: .face,
                        faceUnion: nil,
                        largestFaceCenter: centre
                    )
                }
                let union = boxes.dropFirst().reduce(boxes[0]) {
                    $0.union($1)
                }
                return Detection(
                    point: center(of: union),
                    source: .face,
                    faceUnion: union,
                    largestFaceCenter: center(of: largest)
                )
            }
        } catch {
            logger.error(
                "Face detection failed: \(String(describing: error), privacy: .public)"
            )
        }
        // 2. No face: the most salient region (brightest, most
        // contrasted, most central object Vision finds).
        do {
            let request = VNGenerateAttentionBasedSaliencyImageRequest()
            try VNImageRequestHandler(cgImage: cgImage, options: [:])
                .perform([request])
            // `salientObjects` has no defined order (Apple docs), so
            // neither "first" nor "largest" is the most salient one:
            // Vision scores each object with `confidence`, and the
            // highest-confidence object is the one that stands out.
            // (Faces above keep the largest-face rule: the biggest
            // face is the main subject, and the union covers groups.)
            if let result = request.results?.first,
               let salient = result.salientObjects?.max(by: {
                   $0.confidence < $1.confidence
               }) {
                let box = flipToTopLeft(salient.boundingBox)
                return Detection(
                    point: center(of: box),
                    source: .saliency,
                    faceUnion: nil,
                    largestFaceCenter: nil
                )
            }
        } catch {
            logger.error(
                "Saliency detection failed: \(String(describing: error), privacy: .public)"
            )
        }
        // 3. Neither: centre crop, exactly the old behaviour.
        return .center
    }

    /// Vision rects use a bottom-left origin; framing uses top-left.
    private static func flipToTopLeft(_ rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX,
            y: 1 - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    private static func center(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }
}
