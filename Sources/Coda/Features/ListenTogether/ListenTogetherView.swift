import SwiftUI

#if os(iOS)

/// 网易云「一起听」房间页：创建房间 / 粘贴邀请加入 / 房间内看同步状态、成员、邀请、退出。
/// 由 NavigationLink(value: Destination.listenTogether) 推入当前 tab 的导航栈，
/// 所以不自带 NavigationStack（与听歌识曲页同款）。
struct ListenTogetherView: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var listenTogether: ListenTogetherStore

    @State private var invitationText: String
    @State private var showsLeaveConfirmation = false

    init(invitationText: String = "") {
        _invitationText = State(initialValue: invitationText)
    }

    var body: some View {
        Form {
            if let room = listenTogether.room {
                activeRoomContent(room)
            } else {
                inactiveContent
            }
        }
        .navigationTitle(String(localized: "一起听"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let operation = listenTogether.operation {
                ToolbarItem(placement: .primaryAction) {
                    ProgressView()
                        .accessibilityLabel(operation.title)
                }
            }
        }
        .disabled(listenTogether.isBusy)
        .confirmationDialog(
            listenTogether.isHost
                ? String(localized: "要结束这个一起听房间吗？")
                : String(localized: "要退出这个一起听房间吗？"),
            isPresented: $showsLeaveConfirmation
        ) {
            Button(
                listenTogether.isHost
                    ? String(localized: "结束房间")
                    : String(localized: "退出房间"),
                role: .destructive
            ) {
                ButtonHaptics.tap()
                Task {
                    await listenTogether.leaveRoom()
                }
            }
        } message: {
            Text(
                listenTogether.isHost
                    ? String(localized: "房间内所有人的播放同步都会停止。")
                    : String(localized: "之后可使用新的邀请重新加入。")
            )
        }
        .alert(
            String(localized: "一起听出现问题"),
            isPresented: Binding(
                get: { listenTogether.errorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        listenTogether.dismissError()
                    }
                }
            )
        ) {
            Button(String(localized: "好"), role: .cancel) {
                ButtonHaptics.tap()
                listenTogether.dismissError()
            }
        } message: {
            Text(
                listenTogether.errorMessage
                    ?? String(localized: "操作未完成，请稍后重试。")
            )
        }
    }

    @ViewBuilder
    private var inactiveContent: some View {
        Section {
            VStack(spacing: 14) {
                ListenTogetherIcon(height: 44)

                Text(String(localized: "和朋友一起听歌"))
                    .font(.title3.weight(.semibold))

                Text(String(localized: "创建房间，或使用朋友分享的邀请加入房间。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowBackground(Color.clear)
        }

        if account.isNeteaseLoggedIn {
            Section {
                Button {
                    ButtonHaptics.tap()
                    Task {
                        await listenTogether.createRoom()
                    }
                } label: {
                    Label(
                        String(localized: "发起一起听"),
                        systemImage: "person.2.badge.plus"
                    )
                }
                .disabled(player.currentTrack == nil)
            } header: {
                Text(String(localized: "创建房间"))
            } footer: {
                if player.currentTrack == nil {
                    Text(String(localized: "请先播放一首歌曲，再发起一起听。"))
                } else {
                    Text(String(localized: "开始播放歌曲后，即可邀请朋友同步播放。"))
                }
            }

            Section {
                TextField(
                    String(localized: "粘贴邀请链接或房间号"),
                    text: $invitationText,
                    axis: .vertical
                )
                .lineLimit(2...4)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Button {
                    ButtonHaptics.tap()
                    Task {
                        await listenTogether.joinRoom(
                            invitationText: invitationText
                        )
                    }
                } label: {
                    Label(
                        String(localized: "加入房间"),
                        systemImage: "rectangle.portrait.and.arrow.right"
                    )
                }
                .disabled(
                    invitationText.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
                )
            } header: {
                Text(String(localized: "加入房间"))
            } footer: {
                Text(String(localized: "请粘贴一起听邀请链接或房间号。"))
            }
        } else {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "需要登录"))
                        .font(.headline)
                    Text(String(localized: "登录网易云音乐后即可创建或加入房间。"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
            }
        }
    }

    @ViewBuilder
    private func activeRoomContent(
        _ room: ListenTogetherRoom
    ) -> some View {
        Section(String(localized: "正在播放")) {
            if let track = player.currentTrack {
                HStack(spacing: 12) {
                    trackArtwork(track)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.name)
                            .font(.headline)
                            .lineLimit(1)
                        Text(track.artistNames)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
            } else {
                Label(
                    String(localized: "等待开始播放"),
                    systemImage: "music.note"
                )
                .foregroundStyle(.secondary)
            }
        }

        Section(String(localized: "房间同步")) {
            ListenTogetherSyncStatusView()
        }

        Section {
            ListenTogetherMemberRows(room: room)
        } header: {
            Text(String(localized: "房间成员"))
        } footer: {
            Text(String(localized: "\(room.users.count) 人在线"))
        }

        Section {
            LabeledContent(String(localized: "房间号"), value: room.id)
                .textSelection(.enabled)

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
            }
        } header: {
            Text(String(localized: "邀请"))
        } footer: {
            Text(String(localized: "把邀请分享给朋友，他们就能加入这个房间。"))
        }

        Section {
            Button(
                listenTogether.isHost
                    ? String(localized: "结束房间")
                    : String(localized: "退出房间"),
                systemImage: "rectangle.portrait.and.arrow.right",
                role: .destructive
            ) {
                ButtonHaptics.tap()
                showsLeaveConfirmation = true
            }
        }
    }

    private func trackArtwork(_ track: Track) -> some View {
        AsyncImage(url: track.album.picUrl?.resizedImageURL(160)) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            default:
                Image(systemName: "music.note")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 52, height: 52)
        .background(.quaternary, in: .rect(cornerRadius: 8))
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}
#endif
