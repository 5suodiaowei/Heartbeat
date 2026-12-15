// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Splash cover-wall layout, chosen under 设置 → 外观.
/// `classic` is the original tilted drifting wall (full-screen,
/// title and button over it); `perspective` is the strongly
/// tilted-back road-like wall with the logo badge at its foot;
/// `waterfall` is a three-column masonry wall that scrolls up,
/// then tilts back into a perspective floor under the title.
/// Cover sourcing is the same for all three (recent when logged
/// in, hot when logged out).
enum SplashStyle: String, CaseIterable, Identifiable {
    case classic
    case perspective
    case waterfall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic:
            String(localized: "经典")
        case .perspective:
            String(localized: "透视")
        case .waterfall:
            String(localized: "瀑布")
        }
    }
}
