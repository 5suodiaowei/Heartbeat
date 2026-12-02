// SPDX-License-Identifier: GPL-3.0-only
// Adapted from upstream a41ea0e1 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.

#if os(iOS) || CODA_STREAMING_TESTS
import AVFoundation

/// The 10-band graphic equalizer, as a pair of `AVAudioUnitEQ` nodes attached
/// to the playback deck's `AudioPlayer`.
///
/// The nodes are created fresh on every `attach(to:)` because the deck builds
/// a new player for each track; `update(configuration:)` then moves the live
/// gains without rebuilding anything, so dragging a slider changes the sound
/// of the song that is already playing.
@MainActor
final class AudioEqualizerProcessor {
    private var configuration: AudioEqualizerConfiguration
    private var equalizer: AVAudioUnitEQ?

    init(configuration: AudioEqualizerConfiguration) {
        self.configuration = configuration
    }

    func attach(to player: AudioPlayer) {
        let equalizer = AVAudioUnitEQ(numberOfBands: AudioEqualizerBand.count)
        self.equalizer = equalizer
        for (band, frequency) in zip(equalizer.bands, AudioEqualizerBand.allCases) {
            band.filterType = .parametric
            band.frequency = Float(frequency.centerFrequency)
            band.bandwidth = 1.4
            band.bypass = false
        }
        update(configuration: configuration)
        player.attach(nodes: [equalizer])
    }

    func update(configuration: AudioEqualizerConfiguration) {
        self.configuration = configuration
        equalizer?.bypass = !configuration.isEnabled
        equalizer?.globalGain = Float(configuration.preamp)
        if let equalizer {
            for (band, gain) in zip(equalizer.bands, configuration.bandGains) {
                band.gain = Float(gain)
            }
        }
    }
}
#endif
