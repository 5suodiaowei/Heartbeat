// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Whole-page player layout, chosen on the player-appearance settings
/// page. `classic` is the existing player; `era` is the decades player
/// (vinyl / cassette / CD / iPod dialled by year).
enum PlayerStyle: String, CaseIterable, Identifiable {
    case classic
    case era

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic:
            String(localized: "经典")
        case .era:
            String(localized: "年代穿越")
        }
    }
}
