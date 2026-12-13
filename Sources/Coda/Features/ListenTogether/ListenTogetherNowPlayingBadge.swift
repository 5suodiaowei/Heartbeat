import SwiftUI

#if os(iOS)

/// 在房里时，播放器页歌名旁显示的一起听小徽标，点开看房间成员。
struct ListenTogetherNowPlayingBadge: View {
    @EnvironmentObject private var listenTogether: ListenTogetherStore

    @State private var showsMembers = false

    var body: some View {
        if let room = listenTogether.room {
            Button {
                ButtonHaptics.tap()
                showsMembers = true
            } label: {
                Label {
                    Text(String(localized: "一起听"))
                } icon: {
                    ListenTogetherIcon(style: .white, height: 14)
                }
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .foregroundStyle(.white)
                    .background(.white.opacity(0.14), in: .capsule)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(
                String(localized: "房间内有 \(room.users.count) 人")
            )
            .accessibilityHint(String(localized: "查看一起听房间中的所有成员"))
            .popover(isPresented: $showsMembers) {
                ListenTogetherMembersView()
            }
        }
    }
}
#endif
