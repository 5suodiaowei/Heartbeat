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
    @State private var blurredArtwork: PlatformImage?
    @State private var blurredAnchor = ArtworkFraming.Detection.center

    /// The artwork URL the background actually renders. It follows
    /// `artworkURL` with a short settle delay: while the Cover Flow is
    /// being flipped, the centred cover changes several times a second,
    /// and every change re-renders two full-screen images through a
    /// blur (plus a Vision framing pass per new cover) — that work
    /// competes with the carousel spring for GPU/CPU time and is what
    /// drops frames mid-flip. The backdrop is heavily blurred and sits
    /// behind the covers, so a 0.2s lag while flipping is invisible;
    /// once the row settles the backdrop lands on the same cover it
    /// would have shown anyway. Seeded from `artworkURL` in init so
    /// the first paint is immediate, with no delay.
    @State private var settledArtworkURL: URL?
    /// Pending settle-delay task, cancelled whenever a newer cover
    /// arrives before it fires.
    @State private var backdropSettleTask: Task<Void, Never>?

    init(
        artworkURL: URL?,
        isPlaying: Bool,
        frozen: Bool = false
    ) {
        self.artworkURL = artworkURL
        self.isPlaying = isPlaying
        self.frozen = frozen
        _settledArtworkURL = State(initialValue: artworkURL)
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
            await loadFluidArtwork(for: settledArtworkURL)
        }
        .task(id: blurredArtworkTaskID) {
            await loadBlurredArtwork(for: settledArtworkURL)
        }
        // Settle the backdrop behind the Cover Flow selection (see
        // `settledArtworkURL`): the task ids above only move once the
        // selection has been still for 0.2s, so a fling through ten
        // covers re-blurs the background once at the end instead of
        // once per cover. A slow drag still follows cover by cover —
        // the delay only ever fires between changes.
        .onChange(of: artworkURL) { newURL in
            backdropSettleTask?.cancel()
            guard newURL != settledArtworkURL else { return }
            backdropSettleTask = Task {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
                settledArtworkURL = newURL
            }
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
                artworkKey: settledArtworkURL?.absoluteString,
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
        if let blurredArtwork {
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
            // blur, saturation, vignette and legibility gradient
            // below, so the seam between them stays invisible.
            let viewCrop = ArtworkFraming.cropRect(
                imageSize: blurredArtwork.size,
                targetAspect: size.width / max(size.height, 1),
                detection: blurredAnchor
            )
            let lockCrop = ArtworkFraming.cropRect(
                imageSize: blurredArtwork.size,
                targetAspect: 3.0 / 4.0,
                detection: blurredAnchor
            )
            ZStack {
                croppedArtworkImage(
                    blurredArtwork, crop: viewCrop, in: size
                )
                croppedArtworkImage(
                    blurredArtwork, crop: lockCrop, in: size,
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
            artworkURL: settledArtworkURL,
            usesFlowingLight:
                settings.playerBackgroundStyle
                    == .flowingLight
        )
    }

    private func loadFluidArtwork(for url: URL?) async {
        guard settings.playerBackgroundStyle
            == .flowingLight else {
            return
        }
        guard let url else {
            fluidArtwork = nil
            paletteTransition.transition(to: .fallback, at: CACurrentMediaTime(), allowsAnimation: !accessibilityReduceMotion)
            return
        }
        guard let image = await ImageCache.shared.image(for: url),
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
                cacheKey: url.absoluteString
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
    private func loadBlurredArtwork(for url: URL?) async {
        guard settings.playerBackgroundStyle
            == .blurredArtwork else {
            return
        }
        guard let url else {
            blurredArtwork = nil
            blurredAnchor = .center
            return
        }
        guard let image = await ImageCache.shared.image(for: url) else {
            if !Task.isCancelled {
                blurredArtwork = nil
                blurredAnchor = .center
            }
            return
        }
        guard !Task.isCancelled else { return }
        // 先把图放出来，跟封面同时出现；人脸取景检测在后台跑，
        // 好了再更新裁剪锚点（模糊背景下这点位移看不出来）。
        blurredArtwork = image
        blurredAnchor = .center
        guard let cgImage = image.cgImageRef else { return }
        let anchor = await Task.detached {
            if let cached = ArtworkFramingDedup.detection(matching: cgImage) {
                return cached
            }
            let detection = ArtworkFraming.detect(in: cgImage, cacheKey: url.absoluteString)
            ArtworkFramingDedup.store(detection, for: cgImage)
            return detection
        }.value
        // The old check here compared the URL to itself (always true),
        // so a slow Vision pass could apply its anchor to a newer
        // cover. Check against the settled URL this load was for.
        guard !Task.isCancelled, settledArtworkURL == url else { return }
        blurredAnchor = anchor
    }

    private var blurredArtworkTaskID: BlurredArtworkTaskID {
        BlurredArtworkTaskID(
            artworkURL: settledArtworkURL,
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
