// SPDX-License-Identifier: GPL-3.0-only
// Adapted from Upstream 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// The upstream version reads `AppSettings` from the environment; this one
// reads Heartbeat's `SettingsManager`. The flowing-light style is Coda's
// Metal fluid background (see NowPlayingFluidBackground.swift), with the
// colour slider wired into its shader saturation; the motion clock runs
// at Coda's fixed speed; the blurred-artwork style adds a dark-corner
// vignette and a bottom legibility gradient over the blurred cover, so
// white controls stay readable on bright artwork.

import CoreGraphics
import QuartzCore
import SwiftUI

/// Player background, switching on the `playerBackgroundStyle` setting:
/// flowing light (Coda's fluid background) or blurred artwork.
struct NowPlayingBackground: View {
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.accessibilityReduceMotion)
    private var accessibilityReduceMotion
    @Environment(\.colorScheme)
    private var colorScheme

    let artworkURL: URL?
    let isPlaying: Bool
    /// Freeze the animation on its last frame (a Menu is open over it).
    var frozen: Bool = false

    /// Artwork image and extracted colours for the fluid background,
    /// loaded from the artwork URL. The palette transition interpolates
    /// the colours over 0.8s on a song change instead of jumping.
    @State private var fluidArtwork: PlatformImage?
    @State private var paletteTransition = ArtworkPaletteTransition()

    /// Artwork image and face/saliency framing anchor for the
    /// blurred-artwork style, loaded from the artwork URL. The crop
    /// window is centred on the anchor (a face, the most salient
    /// region, or the centre) instead of always centre-cropping, so
    /// a face at the edge of the cover stays in frame.
    ///
    /// The background itself is static; only the song-change switch
    /// animates. On a switch the outgoing cover stays as an opaque
    /// layer underneath (`previousBlurredArtwork`) while the new
    /// cover fades in over it, so the background dissolves instead
    /// of jumping — the same switch the flowing-light background
    /// makes in its shader. `blurredArtworkOpacity` is the incoming
    /// layer's opacity; it is 1 whenever no dissolve is in flight.
    @State private var blurredArtwork: PlatformImage?
    @State private var blurredAnchor = ArtworkFraming.Detection.center
    @State private var blurredArtworkURL: URL?
    @State private var previousBlurredArtwork: PlatformImage?
    @State private var previousBlurredAnchor = ArtworkFraming.Detection.center
    @State private var blurredArtworkOpacity: Double = 1
    /// Bumped whenever a dissolve starts or is superseded, so the
    /// deferred animation/cleanup of an older switch can tell it is
    /// stale and do nothing.
    @State private var blurredTransitionID = 0
    /// When the in-flight dissolve finishes; a new cover arriving
    /// before then retargets the dissolve instead of restarting it.
    @State private var blurredTransitionEndsAt: CFTimeInterval = 0
    /// Whether the blurred style was already on screen at the last
    /// load, so entering the style (which has its own 0.55s switch
    /// animation) does not also start a dissolve.
    @State private var blurredStyleActive = false

    /// Song-change dissolve duration, matching the flowing-light
    /// background's 0.6s blend.
    private static let blurredCrossfadeDuration: TimeInterval = 0.6

    init(
        artworkURL: URL?,
        isPlaying: Bool,
        frozen: Bool = false
    ) {
        self.artworkURL = artworkURL
        self.isPlaying = isPlaying
        self.frozen = frozen
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black

                backgroundContent(in: proxy.size)
                    .transition(.opacity)
            }
            .frame(
                width: proxy.size.width,
                height: proxy.size.height
            )
            .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .animation(
            accessibilityReduceMotion
                ? nil
                : .easeInOut(duration: 0.55),
            value: settings.playerBackgroundStyle
        )
        .task(id: fluidArtworkTaskID) {
            await loadFluidArtwork()
        }
        .task(id: blurredArtworkTaskID) {
            await loadBlurredArtwork()
        }
    }

    @ViewBuilder
    private func backgroundContent(
        in size: CGSize
    ) -> some View {
        switch settings.playerBackgroundStyle {
        case .flowingLight:
            NowPlayingFluidBackground(
                artwork: fluidArtwork,
                artworkKey: artworkURL?.absoluteString,
                paletteTransition: paletteTransition,
                playing: isPlaying && !frozen,
                saturation: flowingLightSaturation
            )
            .frame(
                width: size.width,
                height: size.height
            )

        case .blurredArtwork:
            blurredArtworkBackground(in: size)
        }
    }

    @ViewBuilder
    private func blurredArtworkBackground(
        in size: CGSize
    ) -> some View {
        if blurredArtwork != nil || previousBlurredArtwork != nil {
            // During a song-change dissolve the outgoing cover sits
            // opaque underneath and the new cover fades in over it,
            // so the composite is a true crossfade with no dip
            // toward the black behind. The vignette and legibility
            // gradient overlay the composite once, not each layer,
            // so the dissolve does not darken midway.
            ZStack {
                if let previousBlurredArtwork {
                    blurredArtworkLayer(
                        previousBlurredArtwork,
                        anchor: previousBlurredAnchor,
                        in: size
                    )
                }
                if let blurredArtwork {
                    blurredArtworkLayer(
                        blurredArtwork,
                        anchor: blurredAnchor,
                        in: size
                    )
                    .opacity(blurredArtworkOpacity)
                }
            }
            .overlay {
                RadialGradient(
                    gradient: Gradient(stops: [
                        .init(color: vignetteColor.opacity(0), location: 0.5),
                        .init(color: vignetteColor.opacity(0.5), location: 1.0),
                    ]),
                    center: .center,
                    startRadius: min(size.width, size.height) * 0.5,
                    endRadius: max(size.width, size.height) * 0.7
                )
            }
            // Bottom legibility gradient: bright artwork stays bright
            // up top, but the controls row sits on a dark base.
            .overlay {
                LinearGradient(
                    colors: [
                        .black.opacity(0.04),
                        .black.opacity(0.12),
                        .black.opacity(0.48),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    /// One static blurred-cover layer: the face/saliency-framed
    /// dual crop with the blur and saturation settings applied.
    /// Each dissolve layer is blurred on its own, so what fades is
    /// the finished background, exactly as it looks at rest.
    private func blurredArtworkLayer(
        _ image: PlatformImage,
        anchor: ArtworkFraming.Detection,
        in size: CGSize
    ) -> some View {
        // Face/saliency-aware framing, matching the lock screen:
        // both windows are centred on the same anchor (a face,
        // the most salient region, or the centre), so the subject
        // is framed identically on both. The lock-screen video is
        // 3:4, so its window is 75% of the cover wide and shows
        // the whole person; the old code cropped the player
        // background to the tall phone screen (~0.46), which kept
        // only a 46% slice and cut the person in half. A 3:4
        // window cannot fill a tall screen, so the player lays
        // it over a full-screen backdrop: the backdrop is the
        // view-aspect crop (fills the screen, same as before),
        // the foreground is the 3:4 window fitted to the view
        // width and centred vertically. Both layers get the same
        // blur and saturation below, so the seam between them
        // stays invisible.
        let viewCrop = ArtworkFraming.cropRect(
            imageSize: image.size,
            targetAspect: size.width / max(size.height, 1),
            detection: anchor
        )
        let lockCrop = ArtworkFraming.cropRect(
            imageSize: image.size,
            targetAspect: 3.0 / 4.0,
            detection: anchor
        )
        return ZStack {
            croppedArtworkImage(
                image, crop: viewCrop, in: size
            )
            croppedArtworkImage(
                image, crop: lockCrop, in: size,
                fitWidth: true
            )
        }
        .blur(
            radius:
                CGFloat(
                    settings
                        .playerBackgroundBlur
                )
        )
        .saturation(
            effectiveSaturation
        )
    }

    /// Renders `crop` of the cover into `size`. By default the crop
    /// is scaled to fill the view (width-matched, the old behaviour).
    /// With `fitWidth` the crop is scaled to the view width and
    /// centred vertically instead — the lock-screen 3:4 window on a
    /// tall phone screen, leaving the top and bottom to the layer
    /// behind it.
    private func croppedArtworkImage(
        _ image: PlatformImage,
        crop: CGRect,
        in size: CGSize,
        fitWidth: Bool = false
    ) -> some View {
        let scale = size.width / max(crop.width, 1)
        let scaledCropHeight = crop.height * scale
        let yOffset =
            fitWidth
            ? (size.height - scaledCropHeight) / 2 - crop.minY * scale
            : -crop.minY * scale
        return Image(platformImage: image)
            .resizable()
            .frame(
                width: image.size.width * scale,
                height: image.size.height * scale
            )
            .offset(
                x: -crop.minX * scale,
                y: yOffset
            )
            .frame(
                width: size.width,
                height: size.height,
                alignment: .topLeading
            )
            .clipped()
    }

    /// Slider value (0...2.0) remapped so the direction reads
    /// clearly: the raw value is too narrow on dark artwork — the
    /// low end still looks coloured and the high end barely more
    /// vivid, which reads as the slider working backwards. Squaring
    /// keeps 100% at 1.0, pulls the low end to grey (0) and pushes
    /// the high end to clearly vivid (4.0). Bigger slider =
    /// more colour, smaller = greyer.
    private var effectiveSaturation: Double {
        let value = settings.playerBackgroundSaturation
        return value * value
    }

    /// Vignette colour for the blurred-artwork style: dark corners in
    /// dark mode, light corners in light mode.
    private var vignetteColor: Color {
        colorScheme == .dark ? .black : .white
    }

    /// Flowing-light saturation, squared the same way as
    /// `effectiveSaturation`; 100% is Coda's saturation.
    private var flowingLightSaturation: Double {
        let value = settings.flowingLightSaturation
        return value * value
    }

    private var fluidArtworkTaskID: FluidArtworkTaskID {
        FluidArtworkTaskID(
            artworkURL: artworkURL,
            usesFlowingLight:
                settings.playerBackgroundStyle
                    == .flowingLight
        )
    }

    private func loadFluidArtwork() async {
        guard settings.playerBackgroundStyle
            == .flowingLight else {
            return
        }
        guard let artworkURL else {
            fluidArtwork = nil
            paletteTransition.transition(to: .fallback, at: CACurrentMediaTime(), allowsAnimation: !accessibilityReduceMotion)
            return
        }
        guard let image = await ImageCache.shared.image(for: artworkURL),
              !Task.isCancelled
        else {
            fluidArtwork = nil
            paletteTransition.transition(to: .fallback, at: CACurrentMediaTime(), allowsAnimation: !accessibilityReduceMotion)
            return
        }
        fluidArtwork = image
        paletteTransition.transition(
            to: ArtworkPalette.extract(
                from: image,
                cacheKey: artworkURL.absoluteString
            ),
            at: CACurrentMediaTime(),
            allowsAnimation: !accessibilityReduceMotion
        )
    }

    /// Loads the cover for the blurred-artwork style through the
    /// same image cache the fluid style uses, then runs the
    /// face/saliency framing analysis on it (cached per cover, so a
    /// song change to a known cover costs no Vision pass). The
    /// analysis itself is deduplicated against the Lock Screen
    /// encoder through `ArtworkFramingDedup` (see below): the two
    /// sides key `ArtworkFraming`'s cache differently (URL here,
    /// cover-bytes hash there), so without it the same cover was
    /// analysed twice. Vision runs off the main thread; only the
    /// CGImage — which is Sendable — crosses into the detached task.
    /// The previous cover stays visible until the new one is ready,
    /// so a song change never flashes to black while the cover loads.
    private func loadBlurredArtwork() async {
        guard settings.playerBackgroundStyle
            == .blurredArtwork else {
            blurredStyleActive = false
            return
        }
        // Entering the style already animates via the 0.55s style
        // switch, so the first cover installed after entering goes
        // in directly; only song changes while the style is on
        // screen dissolve.
        let enteringStyle = !blurredStyleActive
        blurredStyleActive = true
        guard let artworkURL else {
            clearBlurredArtwork()
            return
        }
        // Same cover as the one already showing (same album): no
        // switch, no dissolve; just make sure the framing anchor
        // is up to date.
        if blurredArtworkURL == artworkURL,
           let existing = blurredArtwork {
            await updateBlurredAnchor(for: existing, artworkURL: artworkURL)
            return
        }
        guard let image = await ImageCache.shared.image(for: artworkURL) else {
            if !Task.isCancelled {
                clearBlurredArtwork()
            }
            return
        }
        guard !Task.isCancelled else { return }
        installBlurredArtwork(
            image,
            artworkURL: artworkURL,
            // Frozen (a menu is open over the background): switch
            // directly so the menu's live blur is not recomputed
            // for every frame of a dissolve.
            animated: !enteringStyle && !accessibilityReduceMotion && !frozen
        )
        await updateBlurredAnchor(for: image, artworkURL: artworkURL)
    }

    /// Puts a newly loaded cover on screen. Animated installs keep
    /// the outgoing cover opaque underneath and fade the new one
    /// in over 0.6s; the first cover, entering the style, and
    /// reduced motion install directly. The previous cover stays
    /// visible until the new one has loaded (the caller only
    /// installs after the load), so a song change never flashes
    /// to black while the cover loads.
    private func installBlurredArtwork(
        _ image: PlatformImage,
        artworkURL: URL,
        animated: Bool
    ) {
        let now = CACurrentMediaTime()
        guard animated, let outgoing = blurredArtwork else {
            // Direct install; also cancels any dissolve still in
            // flight so its deferred steps do nothing.
            blurredTransitionID += 1
            previousBlurredArtwork = nil
            previousBlurredAnchor = .center
            blurredArtwork = image
            blurredAnchor = .center
            blurredArtworkURL = artworkURL
            blurredArtworkOpacity = 1
            blurredTransitionEndsAt = 0
            return
        }
        if previousBlurredArtwork != nil,
           now < blurredTransitionEndsAt {
            // Rapid skip mid-dissolve: keep the outgoing layer and
            // the running fade, retarget the incoming layer at the
            // newest cover. The screen never jumps back to the old
            // song's colour, no extra layers stack up, and the
            // already-scheduled cleanup still removes the outgoing
            // layer when the fade ends.
            blurredArtwork = image
            blurredAnchor = .center
            blurredArtworkURL = artworkURL
            return
        }
        previousBlurredArtwork = outgoing
        previousBlurredAnchor = blurredAnchor
        blurredArtwork = image
        blurredAnchor = .center
        blurredArtworkURL = artworkURL
        blurredArtworkOpacity = 0
        blurredTransitionID += 1
        let transitionID = blurredTransitionID
        blurredTransitionEndsAt = now + Self.blurredCrossfadeDuration
        // Start the fade on the next main-loop turn, once the
        // incoming layer has committed at opacity 0; animating in
        // the same turn would coalesce with the reset and not fade.
        DispatchQueue.main.async {
            guard transitionID == blurredTransitionID else { return }
            withAnimation(
                .easeInOut(duration: Self.blurredCrossfadeDuration)
            ) {
                blurredArtworkOpacity = 1
            }
        }
        // Drop the outgoing layer once the fade is done. It is
        // fully covered by then, so removing it changes nothing
        // on screen; the generation check keeps a superseded
        // switch's cleanup from removing a newer layer.
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.blurredCrossfadeDuration + 0.1
        ) {
            guard transitionID == blurredTransitionID else { return }
            previousBlurredArtwork = nil
            previousBlurredAnchor = .center
        }
    }

    /// No cover to show (none, or the load failed): clear both
    /// layers so the previous song's background is not left up.
    private func clearBlurredArtwork() {
        blurredTransitionID += 1
        blurredArtwork = nil
        blurredAnchor = .center
        blurredArtworkURL = nil
        previousBlurredArtwork = nil
        previousBlurredAnchor = .center
        blurredArtworkOpacity = 1
        blurredTransitionEndsAt = 0
    }

    /// Runs the face/saliency framing analysis for a cover already
    /// on screen and applies the anchor when it lands. The cover
    /// shows centre-cropped meanwhile; under the blur the anchor
    /// shift is invisible.
    private func updateBlurredAnchor(
        for image: PlatformImage,
        artworkURL: URL
    ) async {
        guard let cgImage = image.cgImageRef else { return }
        let anchor = await Task.detached {
            if let cached = ArtworkFramingDedup.detection(matching: cgImage) {
                return cached
            }
            let detection = ArtworkFraming.detect(in: cgImage, cacheKey: artworkURL.absoluteString)
            ArtworkFramingDedup.store(detection, for: cgImage)
            return detection
        }.value
        guard !Task.isCancelled,
              self.artworkURL == artworkURL,
              blurredArtworkURL == artworkURL else { return }
        blurredAnchor = anchor
    }

    private var blurredArtworkTaskID: BlurredArtworkTaskID {
        BlurredArtworkTaskID(
            artworkURL: artworkURL,
            usesBlurredArtwork:
                settings.playerBackgroundStyle
                    == .blurredArtwork
        )
    }
}

private struct BlurredArtworkTaskID: Equatable {
    let artworkURL: URL?
    let usesBlurredArtwork: Bool
}

private struct FluidArtworkTaskID: Equatable {
    let artworkURL: URL?
    let usesFlowingLight: Bool
}

/// Cross-call-site dedup for face/saliency framing, shared by the
/// player background and the Lock Screen video encoder.
///
/// Both sides already share `ArtworkFraming`'s cache, but they key it
/// differently — the background by cover URL, the encoder by cover-bytes
/// hash — so the same cover was analysed twice, once per key. The keys
/// cannot be unified exactly: the background loads the full-resolution
/// cover while the encoder gets a CDN-resized variant, so neither side
/// has the other's bytes or URL. This layer matches covers by content
/// instead: a 32×32 RGB thumbnail of the decoded image. Two variants
/// of the same cover land within a few levels of each other; different
/// covers are far apart. A hit reuses the earlier Vision result; a miss
/// runs Vision exactly as before and records the result here.
/// `ArtworkFraming`'s own cache (keys, LRU, eviction) is untouched —
/// this is purely additive, and a detection is aspect-independent
/// (normalised anchor), so reusing it across cover variants does not
/// change the framing.
enum ArtworkFramingDedup {
    private static let thumbnailSize = 32
    /// Mean per-channel difference (0–255) below which two thumbnails
    /// count as the same cover.
    private static let matchThreshold: Double = 4
    private static let maximumEntries = 64

    private static let lock = NSLock()
    /// (thumbnail signature, detection), most recent last.
    private static var entries: [(signature: [UInt8], detection: ArtworkFraming.Detection)] = []

    /// A cached detection for a cover whose thumbnail matches `cgImage`,
    /// or nil. A hit moves the entry to the most-recent end.
    static func detection(matching cgImage: CGImage) -> ArtworkFraming.Detection? {
        guard let signature = signature(for: cgImage) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let index = entries.firstIndex(where: {
            meanAbsoluteDifference($0.signature, signature) <= matchThreshold
        }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.detection
    }

    /// Records `detection` for `cgImage`'s cover, evicting the oldest
    /// entries past the cap. A re-record replaces the matching entry
    /// instead of duplicating it.
    static func store(_ detection: ArtworkFraming.Detection, for cgImage: CGImage) {
        guard let signature = signature(for: cgImage) else { return }
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll(where: {
            meanAbsoluteDifference($0.signature, signature) <= matchThreshold
        })
        entries.append((signature: signature, detection: detection))
        while entries.count > maximumEntries {
            entries.removeFirst()
        }
    }

    /// 32×32 RGB thumbnail bytes, drawn the same way on every call (same
    /// size, colour space and bitmap layout as `ArtworkPalette`'s tiny
    /// bitmap) so two decodes of the same cover produce near-identical
    /// bytes. Alpha is dropped: covers are opaque, and premultiplied
    /// alpha would only scale the colour channels.
    private static func signature(for cgImage: CGImage) -> [UInt8]? {
        let pixelCount = thumbnailSize * thumbnailSize
        var rawData = [UInt8](repeating: 0, count: pixelCount * 4)
        guard let context = CGContext(
            data: &rawData,
            width: thumbnailSize,
            height: thumbnailSize,
            bitsPerComponent: 8,
            bytesPerRow: thumbnailSize * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: thumbnailSize, height: thumbnailSize))
        var rgb = [UInt8]()
        rgb.reserveCapacity(pixelCount * 3)
        for pixel in 0..<pixelCount {
            rgb.append(rawData[pixel * 4])
            rgb.append(rawData[pixel * 4 + 1])
            rgb.append(rawData[pixel * 4 + 2])
        }
        return rgb
    }

    private static func meanAbsoluteDifference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return .infinity }
        var total: Int = 0
        for index in lhs.indices {
            total += abs(Int(lhs[index]) - Int(rhs[index]))
        }
        return Double(total) / Double(lhs.count)
    }
}
