// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// MeloX reads the playing state and spectrum from its PlayerStore and
// times the animation from the player's estimated progress. Heartbeat
// has no such store, so this view takes `isPlaying` and `frozen`
// (a Menu is open over it) from the caller, reads the live spectrum
// from Heartbeat's AudioSpectrum, and times the animation from the
// TimelineView date — which holds still while the view is paused or
// frozen, so the mesh freezes on its last frame instead of jumping.

import SwiftUI

@available(iOS 17, macOS 14, *)
struct NowPlayingAppleMusicBackground: View {
    @Environment(\.accessibilityDimFlashingLights)
    private var accessibilityDimFlashingLights
    @Environment(\.accessibilityReduceMotion)
    private var accessibilityReduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.scenePhase) private var scenePhase

    let artworkURL: URL?
    let isBehindLyrics: Bool
    let motionIntensity: Double
    let saturation: Double
    let audioResponseEnabled: Bool
    let isPlaying: Bool
    /// Freeze the animation on its last frame (a Menu is open over it).
    let frozen: Bool

    @State private var meshIndex = Int.random(in: 0..<5)
    @State private var pinchMix: Float
    /// Origin for the shader clock (see `animationTime`).
    @State private var animationOrigin = Date()

    init(
        artworkURL: URL?,
        isBehindLyrics: Bool,
        motionIntensity: Double,
        saturation: Double,
        audioResponseEnabled: Bool,
        isPlaying: Bool,
        frozen: Bool = false
    ) {
        self.artworkURL = artworkURL
        self.isBehindLyrics = isBehindLyrics
        self.motionIntensity = motionIntensity
        self.saturation = saturation
        self.audioResponseEnabled = audioResponseEnabled
        self.isPlaying = isPlaying
        self.frozen = frozen
        _pinchMix = State(initialValue: isBehindLyrics ? 1 : 0)
    }

    var body: some View {
        GeometryReader { proxy in
            TimelineView(
                .animation(
                    minimumInterval:
                        isBehindLyrics
                        ? 1.0 / 120.0
                        : 1.0 / 60.0,
                    paused: pausesAnimation
                )
            ) { context in
                let spectrum = effectiveSpectrum

                ZStack {
                    Color(
                        red: 0.18,
                        green: 0.18,
                        blue: 0.18
                    )

                    artwork(in: proxy.size)
                        .layerEffect(
                            AppleMusicBackdropShader.rotation(
                                size: proxy.size,
                                time: animationTime(
                                    at: context.date
                                ),
                                spectrum: spectrum,
                                saturation: saturation,
                                blackScrimAlpha:
                                    colorScheme == .dark
                                    ? 0.5
                                    : 0.35,
                                motionIntensity:
                                    effectiveMotionIntensity
                            ),
                            maxSampleOffset: proxy.size
                        )
                        .blur(radius: 80, opaque: true)
                        .layerEffect(
                            AppleMusicBackdropShader.pinch(
                                size: proxy.size,
                                time: animationTime(
                                    at: context.date
                                ) * effectiveMotionIntensity,
                                pinchMix: pinchMix,
                                meshIndex: meshIndex
                            ),
                            maxSampleOffset: proxy.size
                        )

                    Color.white.opacity(0.1)

                    LinearGradient(
                        colors: [
                            .black.opacity(0),
                            .black,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .opacity(0.4)
                }
                .frame(
                    width: proxy.size.width,
                    height: proxy.size.height
                )
                .clipped()
            }
        }
        .onChange(of: isBehindLyrics) { _, newValue in
            withAnimation(
                accessibilityReduceMotion
                    ? nil
                    : .timingCurve(
                        0.42,
                        0,
                        0.58,
                        1,
                        duration: 0.4
                    )
            ) {
                pinchMix = newValue ? 1 : 0
            }
        }
    }

    @ViewBuilder
    private func artwork(in size: CGSize) -> some View {
        AsyncImage(
            url: artworkURL,
            transaction: Transaction(
                animation: accessibilityReduceMotion
                    ? nil
                    : .timingCurve(
                        0,
                        0,
                        0.3,
                        1,
                        duration: 0.8
                    )
            )
        ) { phase in
            if case .success(let image) = phase {
                image
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Color(
                    red: 0.18,
                    green: 0.18,
                    blue: 0.18
                )
            }
        }
        .id(artworkURL)
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private var pausesAnimation: Bool {
        accessibilityReduceMotion
            || isLuminanceReduced
            || scenePhase != .active
            || !isPlaying
            || frozen
    }

    private var effectiveSpectrum:
        PlaybackAudioSpectrumSnapshot {
        guard audioResponseEnabled,
              !accessibilityReduceMotion,
              !accessibilityDimFlashingLights,
              !isLuminanceReduced else {
            return .zero
        }
        return .live
    }

    /// Squared so the speed slider reads clearly: the raw 0.4...1.4
    /// range only changes the rotation rate 3.5x and the mesh turns
    /// so slowly that the direction is unreadable. Squaring keeps
    /// 100% at 1.0, makes the low end nearly still and the high end
    /// clearly turning. Bigger slider = faster rotation. It also
    /// drives the pinch warp below (same squared value), so the warp
    /// follows the speed slider too.
    private var effectiveMotionIntensity: Double {
        motionIntensity * motionIntensity
    }

    private func animationTime(
        at date: Date
    ) -> TimeInterval {
        // Relative time, not absolute: the shader takes `time` as a
        // 32-bit float, and the absolute reference time (~8e8 s) is
        // quantised to 64 s steps in float32, so the rotation and the
        // pinch warp froze for a minute at a time and then jumped —
        // the speed slider looked dead. Time since this view appeared
        // stays small, so the rotation is smooth and scales with the
        // speed slider. (MeloX does not hit this: it times the shader
        // from the song position, a small number.)
        date.timeIntervalSince(animationOrigin)
    }
}
