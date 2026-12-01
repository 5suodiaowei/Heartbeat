// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// MeloX reads its shaders from the app bundle's default library, and so
// does Heartbeat: `ShaderLibrary` resolves its functions against the
// default library, which is where the target's compiled .metal lands.
// (There is no `ShaderLibrary(bundle:)` initializer in this SDK.)
// NOTE: the .metal file must stay listed in the iOS app target's sources
// (ios/project.yml + ios/Heartbeat.xcodeproj) — that is what puts it in
// the app bundle's default.metallib. The copy compiled inside the
// CodaCore SwiftPM target does NOT reach the default library, so without
// the app-target entry the Apple Music style silently renders as plain
// dark blurred artwork and the shader (rotation, saturation, audio
// response) has no effect at all.

import SwiftUI

@available(iOS 17, macOS 14, *)
enum AppleMusicBackdropShader {
    static func rotation(
        size: CGSize,
        time: TimeInterval,
        spectrum: PlaybackAudioSpectrumSnapshot,
        saturation: Double,
        blackScrimAlpha: Double,
        motionIntensity: Double
    ) -> Shader {
        ShaderLibrary.appleMusicBackdropRotation(
            .float2(size),
            .float(time),
            .float4(
                spectrum.low,
                spectrum.mid,
                spectrum.high,
                spectrum.overall
            ),
            .float(saturation),
            .float(blackScrimAlpha),
            .float(motionIntensity)
        )
    }

    static func pinch(
        size: CGSize,
        time: TimeInterval,
        pinchMix: Float,
        meshIndex: Int
    ) -> Shader {
        ShaderLibrary.appleMusicBackdropPinch(
            .float2(size),
            .float(time),
            .float(pinchMix),
            .float(Float(meshIndex))
        )
    }
}
