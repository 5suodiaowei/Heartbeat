// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// MeloX drives the beat vignette from its beat-analysis timeline
// (Onset/Beat/Downbeat) and times the mesh from the player's estimated
// progress. Heartbeat has no beat-analysis pipeline, so the vignette
// follows the live bass-band level instead, and the mesh is timed from
// the TimelineView date. The caller passes the song id, the playing
// state and `frozen` (a Menu is open over it) instead of a PlayerStore.

import SwiftUI

@available(iOS 18, macOS 15, *)
struct NowPlayingFlowingLightBackground: View {
    @Environment(\.accessibilityDimFlashingLights)
    private var accessibilityDimFlashingLights
    @Environment(\.accessibilityReduceMotion)
    private var accessibilityReduceMotion
    @Environment(\.isLuminanceReduced)
    private var isLuminanceReduced
    @Environment(\.scenePhase) private var scenePhase

    let palette: ArtworkFlowingLightPalette
    let songID: Int
    let motionIntensity: Double
    let saturation: Double
    let beatEffectsEnabled: Bool
    let isPlaying: Bool
    /// Freeze the animation on its last frame (a Menu is open over it).
    let frozen: Bool
    /// Origin for the mesh clock (see `playbackTime` below).
    @State private var animationOrigin = Date()

    var body: some View {
        let colors = meshColors
        let luminousColor = color(
            from: palette.luminousRGB
        )

        TimelineView(
            .animation(
                minimumInterval: 1.0 / 20.0,
                paused: pausesAnimation
            )
        ) { context in
            // Relative time, not absolute: the mesh phase is
            // `playbackTime * slope`, and the absolute reference time
            // (~8e8 s) makes the phase so large that any speed change
            // teleports the mesh to an unrelated configuration instead
            // of smoothly changing the drift rate — dragging the speed
            // slider reads as nothing happening. Time since this view
            // appeared (reset on song change, like MeloX's
            // song-position clock) stays small, so the mesh speeds up
            // smoothly. (MeloX times the mesh from the song position,
            // a small number.)
            let playbackTime = accessibilityReduceMotion
                ? 0
                : context.date.timeIntervalSince(animationOrigin)
            let vignettePulse = vignettePulse

            ZStack {
                MeshGradient(
                    width: ArtworkFlowingLightPalette.gridDimension,
                    height: ArtworkFlowingLightPalette.gridDimension,
                    points: meshPoints(
                        at: playbackTime
                    ),
                    colors: colors
                )
                .saturation(
                    max(saturation, 0)
                )
                .contrast(1.02)
                .scaleEffect(1.03)

                flowingLightFields(
                    at: playbackTime,
                    luminousColor: luminousColor,
                    secondaryColor: colors[5]
                )

                NowPlayingRhythmicVignette(
                    pulse: vignettePulse
                )
            }
        }
        .onChange(of: songID) { _, _ in
            animationOrigin = Date()
        }
    }

    private var pausesAnimation: Bool {
        accessibilityReduceMotion
            || isLuminanceReduced
            || scenePhase != .active
            || !isPlaying
            || frozen
    }

    private var allowsBeatEffects: Bool {
        beatEffectsEnabled
            && isPlaying
            && !accessibilityReduceMotion
            && !accessibilityDimFlashingLights
            && !isLuminanceReduced
            && scenePhase == .active
            && !frozen
    }

    private var meshColors: [Color] {
        palette.displayColorsRGB.map(color(from:))
    }

    private func color(
        from rgb: SIMD3<Double>
    ) -> Color {
        Color(
            red: rgb.x,
            green: rgb.y,
            blue: rgb.z
        )
    }

    /// Bass-band level as the beat pulse. No beat timeline exists in
    /// Heartbeat, so the vignette breathes with the low end instead of
    /// with detected onsets.
    private var vignettePulse: Double {
        guard allowsBeatEffects else {
            return 0
        }
        return Double(PlaybackAudioSpectrumSnapshot.live.low)
    }

    private func meshPoints(
        at playbackTime: TimeInterval
    ) -> [SIMD2<Float>] {
        let intensity = min(
            max(motionIntensity, 0),
            1.6
        )
        let travel = min(intensity * 1.25, 1.75)
        let motion = FlowingLightMotionField(
            songID: songID
        )
        // The speed slider has to read as a speed change: MeloX's
        // 0.15 slope only moves the drift rate ~30% across the whole
        // 0.4–1.4 range, so dragging it looked like nothing. 0.45
        // keeps the same slow ambient feel but makes the range
        // genuinely perceptible (0.58–1.03 rad/s).
        let phase =
            playbackTime
                * (0.40 + intensity * 0.45)

        let topX = boundedPoint(
            0.5
                + motion.value(
                    at: phase,
                    channel: 0
                )
                    * 0.14
                    * travel
        )
        let leftY = boundedPoint(
            0.5
                + motion.value(
                    at: phase,
                    channel: 1
                )
                    * 0.13
                    * travel
        )
        let centerX = boundedPoint(
            0.5
                + motion.value(
                    at: phase,
                    channel: 2
                )
                    * 0.18
                    * travel
        )
        let centerY = boundedPoint(
            0.5
                + motion.value(
                    at: phase,
                    channel: 3
                )
                    * 0.18
                    * travel
        )
        let rightY = boundedPoint(
            0.5
                + motion.value(
                    at: phase,
                    channel: 4
                )
                    * 0.14
                    * travel
        )
        let bottomX = boundedPoint(
            0.5
                + motion.value(
                    at: phase,
                    channel: 5
                )
                    * 0.15
                    * travel
        )

        return [
            SIMD2(0, 0),
            SIMD2(topX, 0),
            SIMD2(1, 0),
            SIMD2(0, leftY),
            SIMD2(centerX, centerY),
            SIMD2(1, rightY),
            SIMD2(0, 1),
            SIMD2(bottomX, 1),
            SIMD2(1, 1),
        ]
    }

    private func boundedPoint(_ value: Double) -> Float {
        Float(min(max(value, 0.16), 0.84))
    }

    private func flowingLightFields(
        at playbackTime: TimeInterval,
        luminousColor: Color,
        secondaryColor: Color
    ) -> some View {
        let intensity = min(
            max(motionIntensity, 0),
            1.6
        )
        let travel = min(intensity * 2, 2.4)
        let motion = FlowingLightMotionField(
            songID: songID
        )
        // Same widening as the mesh phase above, so the light fields
        // speed up with the mesh instead of lagging behind it.
        let phase =
            playbackTime
                * (0.36 + intensity * 0.36)
        let primaryCenter = unitPoint(
            x:
                0.50
                    + motion.value(
                        at: phase,
                        channel: 6
                    )
                        * 0.30
                        * travel,
            y:
                0.38
                    + motion.value(
                        at: phase,
                        channel: 7
                    )
                        * 0.22
                        * travel
        )
        let secondaryCenter = unitPoint(
            x:
                0.50
                    + motion.value(
                        at: phase,
                        channel: 8
                    )
                        * 0.31
                        * travel,
            y:
                0.62
                    + motion.value(
                        at: phase,
                        channel: 9
                    )
                        * 0.23
                        * travel
        )
        let shadowCenter = unitPoint(
            x:
                0.50
                    + motion.value(
                        at: phase,
                        channel: 10
                    )
                        * 0.34
                        * travel,
            y:
                0.52
                    + motion.value(
                        at: phase,
                        channel: 11
                    )
                        * 0.27
                        * travel
        )
        let breathing =
            1
                + motion.value(
                    at: phase,
                    channel: 12
                ) * 0.10

        return NowPlayingFlowingLightFields(
            primaryCenter: primaryCenter,
            secondaryCenter: secondaryCenter,
            shadowCenter: shadowCenter,
            luminousColor: luminousColor,
            secondaryColor: secondaryColor,
            expansion: breathing
        )
    }

    private func unitPoint(
        x: Double,
        y: Double
    ) -> UnitPoint {
        UnitPoint(
            x: min(max(x, -0.5), 1.5),
            y: min(max(y, -0.5), 1.5)
        )
    }
}
