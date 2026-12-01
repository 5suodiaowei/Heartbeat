// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 4934cc9 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
// MeloX publishes this from its own spectrum analyzer; Heartbeat reads
// the six background bands of its existing AudioSpectrum instead.

import Foundation

/// Four-band spectrum snapshot the player backgrounds drive from:
/// low / mid / high / overall, each 0...1.
struct PlaybackAudioSpectrumSnapshot: Equatable, Sendable {
    static let zero = PlaybackAudioSpectrumSnapshot(
        low: 0,
        mid: 0,
        high: 0,
        overall: 0
    )

    let low: Float
    let mid: Float
    let high: Float
    let overall: Float

    /// Current snapshot from Heartbeat's live spectrum. The six
    /// background bands split 2/2/2 into low/mid/high.
    static var live: PlaybackAudioSpectrumSnapshot {
        let spectrum = AudioSpectrum.shared
        let low = max(spectrum.backgroundLevel(at: 0), spectrum.backgroundLevel(at: 1))
        let mid = max(spectrum.backgroundLevel(at: 2), spectrum.backgroundLevel(at: 3))
        let high = max(spectrum.backgroundLevel(at: 4), spectrum.backgroundLevel(at: 5))
        return PlaybackAudioSpectrumSnapshot(
            low: low,
            mid: mid,
            high: high,
            overall: max(low, max(mid, high))
        )
    }
}
