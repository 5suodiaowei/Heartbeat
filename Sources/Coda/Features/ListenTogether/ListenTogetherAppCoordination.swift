import SwiftUI

#if os(iOS)

/// 挂在 app 根视图上：网易云账号变化时清掉房间会话（换号/退出就不再同步），
/// 有新登录、服务端说这个账号已经在一个房间里时，先弹窗问用户要不要加入，
/// 不直接进房（直接进房会把本机正在放的歌拉到房间的歌上）；房间结束的通知在这里弹。
struct ListenTogetherAppCoordinationModifier: ViewModifier {
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var listenTogether: ListenTogetherStore

    /// `.task(id:)` 要一个 Equatable 的 id，元组不能直接当 id 用。
    private struct AccountIdentity: Equatable {
        let sessionRevision: UUID
        let provider: MusicProvider
        let isLoggedIn: Bool
    }

    func body(content: Content) -> some View {
        content
            // sessionRevision 覆盖登录/退出/换号；provider 覆盖切平台；
            // isLoggedIn 覆盖只调 bootstrap 的登录/退出——它们不碰
            // sessionRevision，不加这个，退出后房间会话收不到通知、登录后
            // 也不会去问服务端有没有房间。
            .task(id: AccountIdentity(sessionRevision: account.sessionRevision, provider: account.provider, isLoggedIn: account.isLoggedIn)) {
                await listenTogether.accountDidChange(
                    hasCredentials: hasCredentials
                )
            }
            .alert(
                String(localized: "一起听"),
                isPresented: noticePresented
            ) {
                Button(String(localized: "好"), role: .cancel) {
                    ButtonHaptics.tap()
                    listenTogether.dismissNotice()
                }
            } message: {
                Text(
                    listenTogether.noticeMessage
                        ?? String(localized: "一起听状态已更新。")
                )
            }
            .alert(
                String(localized: "一起听"),
                isPresented: pendingRoomPresented
            ) {
                Button(String(localized: "加入")) {
                    ButtonHaptics.tap()
                    Task {
                        await listenTogether.joinPendingRoom()
                    }
                }
                Button(String(localized: "暂不加入"), role: .cancel) {
                    ButtonHaptics.tap()
                    listenTogether.dismissPendingRoom()
                }
            } message: {
                Text(String(localized: "你已在一个一起听房间里，是否加入？"))
            }
    }

    private var hasCredentials: Bool {
        account.provider == .netease && account.isLoggedIn
    }

    private var noticePresented: Binding<Bool> {
        Binding(
            get: { listenTogether.noticeMessage != nil },
            set: { isPresented in
                if !isPresented {
                    listenTogether.dismissNotice()
                }
            }
        )
    }

    private var pendingRoomPresented: Binding<Bool> {
        Binding(
            get: { listenTogether.pendingRoom != nil },
            set: { isPresented in
                if !isPresented {
                    listenTogether.dismissPendingRoom()
                }
            }
        )
    }
}

extension View {
    func coordinateListenTogether() -> some View {
        modifier(ListenTogetherAppCoordinationModifier())
    }
}
#endif
