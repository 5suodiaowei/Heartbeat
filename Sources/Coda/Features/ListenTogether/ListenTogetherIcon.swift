import SwiftUI

#if os(iOS)

/// 一起听的新图标：两颗穿插的心 + 一条心电图线（峰顶处左实右影）。
/// 红版用在工具栏、邀请卡、房间页和三点菜单；白版用在播放页徽标。
/// 图标是 Assets.xcassets 里的矢量 SVG（ListenTogetherIcon / ListenTogetherIconWhite），
/// 颜色直接画在图里，不跟随前景色。
struct ListenTogetherIcon: View {
    enum Style {
        case red
        case white
    }

    var style: Style = .red
    /// 图标的显示高度（pt）；宽度按 SVG 画布 861:606 的比例自适应。
    var height: CGFloat = 24

    var body: some View {
        Image(style == .red ? "ListenTogetherIcon" : "ListenTogetherIconWhite")
            .resizable()
            .aspectRatio(CGSize(width: 861, height: 606), contentMode: .fit)
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

#endif
