import SwiftUI

#if os(iOS)

struct ListenTogetherMemberRows: View {
    let room: ListenTogetherRoom

    @ViewBuilder
    var body: some View {
        if room.users.isEmpty {
            Label(
                String(localized: "正在载入房间成员"),
                systemImage: "person.2"
            )
            .foregroundStyle(.secondary)
        } else {
            ForEach(room.users) { user in
                ListenTogetherMemberRow(
                    user: user,
                    // creatorID 解不出是 "" 时不能直接比：以前成员 id 解不出
                    // 也是 ""，"" == "" 全员命中，人人都标“房主”。
                    // 成员 id 现在解不出会给唯一占位（见 ListenTogetherUser），
                    // 这里再要求 creatorID 非空才认，双重保证只有真房主亮标。
                    isHost: !room.creatorID.isEmpty && user.id == room.creatorID
                )
            }
        }
    }
}

struct ListenTogetherMembersView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var listenTogether: ListenTogetherStore

    var body: some View {
        NavigationStack {
            List {
                if let room = listenTogether.room {
                    Section {
                        ListenTogetherMemberRows(room: room)
                    } header: {
                        Text(String(localized: "\(room.users.count) 人在线"))
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "person.2.slash")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                        Text(String(localized: "这个一起听房间已结束。"))
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            }
            .navigationTitle(String(localized: "房间成员"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    invitationShareButton
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) {
                        ButtonHaptics.tap()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .frame(minWidth: 300, minHeight: 340)
    }

    @ViewBuilder
    private var invitationShareButton: some View {
        if let invitationURL = listenTogether.invitationURL {
            ShareLink(
                item: invitationURL,
                subject: Text(String(localized: "一起听邀请")),
                message: Text(String(localized: "来 Heartbeat 加入我的一起听房间。"))
            ) {
                Label(
                    String(localized: "邀请好友"),
                    systemImage: "square.and.arrow.up"
                )
            }
            .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
        } else {
            Button(
                String(localized: "邀请好友"),
                systemImage: "square.and.arrow.up"
            ) {ButtonHaptics.tap() }
            .disabled(true)
            .accessibilityHint(String(localized: "请先播放可分享的歌曲，再邀请朋友。"))
        }
    }
}

private struct ListenTogetherMemberRow: View {
    let user: ListenTogetherUser
    let isHost: Bool

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: user.avatarURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    Image(systemName: "person.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 40, height: 40)
            .background(.quaternary, in: .circle)
            .clipShape(.circle)
            .accessibilityHidden(true)

            Text(user.nickname)
                .lineLimit(1)

            Spacer()

            if isHost {
                Text(String(localized: "房主"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
#endif
