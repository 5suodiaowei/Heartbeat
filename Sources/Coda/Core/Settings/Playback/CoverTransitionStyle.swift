// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Cover transition on song change, chosen on the player-appearance
/// settings page. `normal` is the plain crossfade; `ripple` is the
/// original fixed-parameter ripple; `ripple2` is the same ripple with
/// user-adjustable strength / density / duration / softness sliders.
/// The background transition is unaffected by this choice.
enum CoverTransitionStyle: String, CaseIterable, Identifiable {
    case normal
    case ripple
    case ripple2

    var id: String { rawValue }

    var title: String {
        switch self {
        case .normal:
            String(localized: "正常")
        case .ripple:
            String(localized: "水波纹")
        case .ripple2:
            String(localized: "水波纹2.0")
        }
    }
}
