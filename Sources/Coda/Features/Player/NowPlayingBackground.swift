// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// MeloX's version reads `AppSettings` from the environment; this one
// reads Heartbeat's `SettingsManager`. The Apple Music backdrop needs
// iOS 17+ (SwiftUI shaders) and flowing light needs iOS 18+
// (MeshGradient); below those the blurred-artwork style is used instead,
// so the setting still shows a background on the iOS 16 target.

import SwiftUI

/// Player background, switching on the `playerBackgroundStyle` setting:
/// Apple Music (shader mesh), flowing light (cover palette mesh), or
/// blurred artwork. Replaces the old Coda Metal fluid background.
struct NowPlayingBackground: View {
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.accessibilityReduceMotion)
    private var accessibilityReduceMotion

    let artworkURL: URL?
    let songID: Int
    let isBehindLyrics: Bool
    let isPlaying: Bool
    /// Freeze the animation on its last frame (a Menu is open over it).
    var frozen: Bool = false

    @State private var flowingLightPalette:
        ArtworkFlowingLightPalette

    init(
        artworkURL: URL?,
        songID: Int,
        isBehindLyrics: Bool,
        isPlaying: Bool,
        frozen: Bool = false
    ) {
        self.artworkURL = artworkURL
        self.songID = songID
        self.isBehindLyrics = isBehindLyrics
        self.isPlaying = isPlaying
        self.frozen = frozen
        _flowingLightPalette = State(
            initialValue:
                ArtworkAccentColorProvider
                    .cachedDetailAssets(
                        for: artworkURL
                    )?
                    .flowingLightPalette
                    ?? .fallback
        )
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
        .task(id: paletteTaskID) {
            await loadFlowingLightPalette()
        }
    }

    @ViewBuilder
    private func backgroundContent(
        in size: CGSize
    ) -> some View {
        switch settings.playerBackgroundStyle {
        case .appleMusicBackdrop:
            if #available(iOS 17, macOS 14, *) {
                NowPlayingAppleMusicBackground(
                    artworkURL: artworkURL,
                    isBehindLyrics: isBehindLyrics,
                    motionIntensity:
                        settings.playerBackgroundMotionIntensity,
                    saturation:
                        effectiveSaturation,
                    audioResponseEnabled:
                        settings
                            .playerBackgroundAudioResponseEnabled,
                    isPlaying: isPlaying,
                    frozen: frozen
                )
                .frame(
                    width: size.width,
                    height: size.height
                )
            } else {
                blurredArtworkBackground(in: size)
            }

        case .flowingLight:
            if #available(iOS 18, macOS 15, *) {
                NowPlayingFlowingLightBackground(
                    palette: flowingLightPalette,
                    songID: songID,
                    motionIntensity:
                        settings.playerBackgroundMotionIntensity,
                    saturation:
                        effectiveSaturation,
                    beatEffectsEnabled:
                        settings
                            .playerBackgroundBeatEffectsEnabled,
                    isPlaying: isPlaying,
                    frozen: frozen
                )
                .frame(
                    width: size.width,
                    height: size.height
                )
            } else {
                blurredArtworkBackground(in: size)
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
                    .scaleEffect(1.35)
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
        case .appleMusicBackdrop:
            0
        case .flowingLight:
            0.02
        case .blurredArtwork:
            0.10
        }
    }

    private var legibilityGradientColors: [Color] {
        switch settings.playerBackgroundStyle {
        case .appleMusicBackdrop:
            [
                .clear,
                .clear,
            ]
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

    private var paletteTaskID:
        NowPlayingBackgroundPaletteTaskID {
        NowPlayingBackgroundPaletteTaskID(
            artworkURL: artworkURL,
            usesFlowingLight:
                settings.playerBackgroundStyle
                    == .flowingLight
        )
    }

    private func loadFlowingLightPalette() async {
        guard settings.playerBackgroundStyle
            == .flowingLight else {
            return
        }
        let assets =
            await ArtworkAccentColorProvider
                .shared
                .detailAssets(
                    for: artworkURL,
                    fallbackPrefersDarkAppearance: true
                )
        guard !Task.isCancelled,
              assets.flowingLightPalette
                != flowingLightPalette else {
            return
        }
        withAnimation(
            accessibilityReduceMotion
                ? nil
                : .easeInOut(duration: 0.8)
        ) {
            flowingLightPalette =
                assets.flowingLightPalette
        }
    }
}

private struct NowPlayingBackgroundPaletteTaskID:
    Equatable {
    let artworkURL: URL?
    let usesFlowingLight: Bool
}
