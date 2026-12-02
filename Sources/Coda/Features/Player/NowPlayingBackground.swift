// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// MeloX's version reads `AppSettings` from the environment; this one
// reads Heartbeat's `SettingsManager`. The flowing-light style is Coda's
// Metal fluid background (see NowPlayingFluidBackground.swift), with the
// colour and speed sliders wired into its shader uniforms and motion
// clock; the blurred-artwork style is unchanged.

import SwiftUI

/// Player background, switching on the `playerBackgroundStyle` setting:
/// flowing light (Coda's fluid background) or blurred artwork.
struct NowPlayingBackground: View {
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.accessibilityReduceMotion)
    private var accessibilityReduceMotion
    @Environment(\.self) private var environmentValues
    /// `accessibilityDimFlashingLights` is iOS 17+; the app still supports
    /// iOS 16, where the setting doesn't exist, so it reads as false there.
    private var accessibilityDimFlashingLights: Bool {
        if #available(iOS 17.0, *) {
            return environmentValues.accessibilityDimFlashingLights
        } else {
            return false
        }
    }
    @Environment(\.isLuminanceReduced)
    private var isLuminanceReduced
    @Environment(\.scenePhase) private var scenePhase

    let artworkURL: URL?
    let isPlaying: Bool
    /// Freeze the animation on its last frame (a Menu is open over it).
    var frozen: Bool = false

    /// Artwork image and extracted colours for the fluid background,
    /// loaded from the artwork URL.
    @State private var fluidArtwork: PlatformImage?
    @State private var fluidColors = ArtworkColors.fallback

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

                Color.black.opacity(backgroundVeilOpacity)

                LinearGradient(
                    colors: legibilityGradientColors,
                    startPoint: .top,
                    endPoint: .bottom
                )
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
                colors: fluidColors,
                playing: isPlaying && !frozen,
                saturation: effectiveSaturation,
                speed: settings.playerBackgroundMotionIntensity
            )
            .frame(
                width: size.width,
                height: size.height
            )
            .overlay {
                NowPlayingRhythmicVignette(
                    pulse: vignettePulse
                )
            }

        case .blurredArtwork:
            blurredArtworkBackground(in: size)
        }
    }

    @ViewBuilder
    private func blurredArtworkBackground(
        in size: CGSize
    ) -> some View {
        AsyncImage(url: artworkURL) { phase in
            if case .success(let image) = phase {
                image
                    .resizable()
                    .scaledToFill()
                    .frame(
                        width: size.width,
                        height: size.height
                    )
                    .clipped()
                    .scaleEffect(1.0)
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
        }
    }

    /// Slider value (0.4...1.2) remapped so the direction reads
    /// clearly: the raw value is too narrow on dark artwork — the
    /// low end still looks coloured and the high end barely more
    /// vivid, which reads as the slider working backwards. Squaring
    /// keeps 100% at 1.0, pulls the low end to near-grey (0.16) and
    /// pushes the high end to clearly vivid (1.44). Bigger slider =
    /// more colour, smaller = greyer.
    private var effectiveSaturation: Double {
        let value = settings.playerBackgroundSaturation
        return value * value
    }

    private var backgroundVeilOpacity: Double {
        switch settings.playerBackgroundStyle {
        case .flowingLight:
            0.02
        case .blurredArtwork:
            0.10
        }
    }

    private var legibilityGradientColors: [Color] {
        switch settings.playerBackgroundStyle {
        case .flowingLight:
            [
                .black.opacity(0.015),
                .black.opacity(0.05),
                .black.opacity(0.36),
            ]
        case .blurredArtwork:
            [
                .black.opacity(0.04),
                .black.opacity(0.12),
                .black.opacity(0.48),
            ]
        }
    }

    private var fluidArtworkTaskID: FluidArtworkTaskID {
        FluidArtworkTaskID(
            artworkURL: artworkURL,
            usesFlowingLight:
                settings.playerBackgroundStyle
                    == .flowingLight
        )
    }

    /// Bass-band level as the beat pulse for the rhythmic vignette.
    /// The fluid background itself already follows the music's onsets;
    /// the vignette is the extra darkening the "重拍暗角" switch controls.
    private var vignettePulse: Double {
        guard settings.playerBackgroundBeatEffectsEnabled,
              isPlaying,
              !frozen,
              !accessibilityReduceMotion,
              !accessibilityDimFlashingLights,
              !isLuminanceReduced,
              scenePhase == .active
        else {
            return 0
        }
        return Double(PlaybackAudioSpectrumSnapshot.live.low)
    }

    private func loadFluidArtwork() async {
        guard settings.playerBackgroundStyle
            == .flowingLight else {
            return
        }
        guard let artworkURL else {
            fluidArtwork = nil
            fluidColors = .fallback
            return
        }
        guard let image = await ImageCache.shared.image(for: artworkURL),
              !Task.isCancelled
        else {
            fluidArtwork = nil
            fluidColors = .fallback
            return
        }
        fluidArtwork = image
        fluidColors = ArtworkPalette.extract(
            from: image,
            cacheKey: artworkURL.absoluteString
        )
    }
}

private struct FluidArtworkTaskID: Equatable {
    let artworkURL: URL?
    let usesFlowingLight: Bool
}
