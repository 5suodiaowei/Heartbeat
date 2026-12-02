#if os(iOS)
import Combine
import Foundation

/// 一起听房间的连接状态。
enum ListenTogetherConnectionState: Equatable {
    case idle
    case connected
    case reconnecting

    var title: String {
        switch self {
        case .idle:
            String(localized: "未连接")
        case .connected:
            String(localized: "已同步")
        case .reconnecting:
            String(localized: "正在重新连接")
        }
    }

    var systemImage: String {
        switch self {
        case .idle:
            "circle"
        case .connected:
            "checkmark.circle.fill"
        case .reconnecting:
            "arrow.trianglehead.2.clockwise.rotate.90"
        }
    }
}

enum ListenTogetherOperation: Equatable {
    case creating
    case joining
    case leaving

    var title: String {
        switch self {
        case .creating:
            String(localized: "正在创建")
        case .joining:
            String(localized: "正在加入")
        case .leaving:
            String(localized: "正在退出")
        }
    }
}

enum ListenTogetherSessionError: LocalizedError {
    case noCurrentSong
    case roomUnavailable(String?)
    case missingRoom
    case missingAccount
    case invalidPlaybackState
    case roomMismatch

    var errorDescription: String? {
        switch self {
        case .noCurrentSong:
            String(localized: "请先播放一首歌曲，再发起一起听。")
        case .roomUnavailable(let status):
            if status?.uppercased() == "FULL" {
                String(localized: "一起听房间人数已满。")
            } else {
                String(localized: "该一起听房间当前无法加入。")
            }
        case .missingRoom:
            String(localized: "网易云音乐没有返回有效的一起听房间。")
        case .missingAccount:
            String(localized: "无法读取当前网易云账号，请重新登录后再试。")
        case .invalidPlaybackState:
            String(localized: "一起听房间暂时没有可同步的播放内容。")
        case .roomMismatch:
            String(localized: "接受邀请后返回的房间与邀请不一致，请重试。")
        }
    }
}

/// 网易云「一起听」房间：建房/进房/退房/解散、每秒轮询同步、上报本地播放与歌单操作、心跳、断线重连。
/// 完整移植 ListenTogetherStore（原实现用 @Observable，Heartbeat 目标 iOS 16，
/// 所以这里用 ObservableObject + @Published）。
@MainActor
final class ListenTogetherStore: ObservableObject {
    @Published var room: ListenTogetherRoom?
    @Published var isHost = false
    @Published var connectionState: ListenTogetherConnectionState = .idle
    @Published private(set) var operation: ListenTogetherOperation?
    @Published var lastSyncDate: Date?
    @Published var errorMessage: String?
    @Published var noticeMessage: String?

    var isInRoom: Bool {
        room != nil
    }

    var isBusy: Bool {
        operation != nil
    }

    var invitationURL: URL? {
        guard let room,
              let inviterID = localUserID.map(String.init)
                ?? nonEmpty(room.creatorID),
              let songID = player.currentTrack?.id else {
            return nil
        }
        var components = URLComponents(
            string: "https://st.music.163.com/listen-together/share/"
        )
        components?.queryItems = [
            URLQueryItem(name: "songId", value: String(songID)),
            URLQueryItem(name: "roomId", value: room.id),
            URLQueryItem(name: "inviterId", value: inviterID),
        ]
        return components?.url
    }

    let player: PlayerService

    var localUserID: Int?

    /// 建房/进房/恢复时那个账号的登录凭证（MUSIC_U + __csrf）。换号/退出时
    /// 共享 client 里的 cookie 已经换了，退房还得用这份旧凭证发才会被
    /// 服务端认（见 leaveRoomOnServer）。
    /// 退出登录时尤其靠它：AccountStore.logout() 先调 forgetCurrent() 删掉
    /// 已存账号，accountDidChange 跑到时已找不到旧账号的存档，只能用这份
    /// 快照——所以每轮同步成功都会把它换成最新的一份（见 pollServer），
    /// 不能只在建房时记一次，否则凭证轮换后服务端会直接忽略退房请求。
    var roomOwnerCookies: [String: String]?

    /// 服务端说这个账号已经在一个房间里，但本机还没进：先记下来、等用户决定，
    /// 不要直接进房——直接进房会立刻同步房间播放，把本机正在放的歌一把拉到
    /// 房间的歌上（见 restoreSession / joinPendingRoom）。
    @Published var pendingRoom: ListenTogetherRoom?
    var pendingRoomUserID: Int?
    var clientSequence = 0

    /// 本机刚上报的播放指令序列号。轮询拉回的回显不能盖过已经播过去的进度。
    var locallyReportedCommandSequences: [Int] = []

    var monitorTask: Task<Void, Never>?
    var queueReportTask: Task<Void, Never>?
    var queueReportRevision = 0
    var transportReportTask: Task<Void, Never>?
    var pendingTransportReport: PendingListenTogetherTransportReport?
    var sessionRevision = 0
    var localChangeRevision = 0
    var synchronizingSession: Int?
    var lastPlaylistSignature: String?
    var lastCommandSignature: String?
    var consecutiveSyncFailures = 0

    /// 刚进房/刚恢复时，服务端指令还没被验证过：没印证上之前不亮“已同步”绿灯。
    var awaitingInitialVerification = false

    /// 连续同步失败这么多次就放弃轮询，停掉本机同步并提示（断网时不再无限每秒请求）。
    static let maxConsecutiveSyncFailures = 10

    init(player: PlayerService = .shared) {
        self.player = player
        player.onListenTogetherTransport = { [weak self] type, formerSongID in
            self?.playerTransportDidChange(type: type, formerSongID: formerSongID)
        }
        player.onListenTogetherQueueEdit = { [weak self] in
            self?.playerQueueDidChange()
        }
    }

    func accountDidChange(hasCredentials: Bool) async {
        // 账号变了：之前那个账号的待加入提示作废，新账号在不在房间要重新问服务端。
        pendingRoom = nil
        pendingRoomUserID = nil
        if isInRoom {
            // 换号/退出/切平台：先替旧账号向服务端退房，再清本机状态，
            // 否则服务端还留着旧账号的房间（幽灵房间）。
            // 注意：跑到这里时共享 client 里的 cookie 往往已经换了——换号
            // 时是新账号的，退出时已经清了——所以退房不用共享 client，改
            // 用旧账号的凭证单独发（见 leaveRoomOnServer）。
            // 失败不弹提示：本机照常清会话。
            await leaveRoomOnServer()
            clearSession()
        }
        guard hasCredentials else { return }
        await restoreSession()
    }

    /// 只向服务端发退房请求，不动本机状态（供换号/退出时调用）。
    private func leaveRoomOnServer() async {
        guard let room else { return }
        do {
            // 房主是解散，客人是退出（见 leaveRoom）：换号时也一样，客人走
            // 客人退出的口子，不直接调解散。
            if let credentials = roomOwnerCredentials() {
                if isHost {
                    try await endRoomAsRoomOwner(roomID: room.id, credentials: credentials)
                } else {
                    try await leaveRoomAsGuestAsRoomOwner(roomID: room.id, credentials: credentials)
                }
            } else if isHost {
                try await NeteaseAPI.endListenTogetherRoom(roomID: room.id)
            } else {
                try await NeteaseAPI.leaveListenTogetherRoomAsGuest(roomID: room.id)
            }
        } catch {
            // 旧账号凭证失效/已退登，服务端收不到这次退房：吞掉，
            // 本机仍清掉会话。
        }
    }

    /// 旧账号的凭证：先找换号前刚存下的那个账号（MusicAccountManager.select /
    /// browseAsGuest 在换凭证前会先 rememberCurrent，存的正是换号前那份），
    /// 再找建房/进房时存下的那份。两份都没有才返回 nil，调用方回退到共享
    /// client（切平台时它里面还是旧账号的 cookie，能用；换号/退出时它已经
    /// 换了，发出去会被服务端忽略）。
    /// 注意退出登录那条路：logout() 先调 forgetCurrent() 删了已存账号，
    /// 所以这里第一份永远找不到，只能靠第二份——它由每轮同步成功刷新
    /// （见 pollServer），不是建房时那份可能已轮换的旧快照。
    private func roomOwnerCredentials() -> [String: String]? {
        if let localUserID {
            let saved = MusicAccountManager.shared.accounts.first {
                $0.provider == .netease && $0.userID == String(localUserID)
            }
            if let credentials = saved?.credentials,
               credentials["MUSIC_U"]?.isEmpty == false {
                return credentials
            }
        }
        if let roomOwnerCookies,
           roomOwnerCookies["MUSIC_U"]?.isEmpty == false {
            return roomOwnerCookies
        }
        return nil
    }

    /// 以房间主人的身份调 `/listen/together/end/v2`：不用共享 client——换号
    /// 后它里面已经是新账号的 cookie；改用一次性的 client + 旧账号的凭证发，
    /// 和 NeteaseAPI.logout(detachedCookies:) 同款做法。当前平台已经切走也
    /// 不影响：这次请求的身份只来自旧凭证，不来自当前平台。
    private func endRoomAsRoomOwner(roomID: String, credentials: [String: String]) async throws {
        let response: ListenTogetherActionResponse = try await detachedListenTogetherEAPI(
            ListenTogetherActionResponse.self,
            "/listen/together/end/v2",
            ["roomId": roomID],
            credentials: credentials
        )
        if response.data?.success == false
            || response.data?.result == false {
            throw NeteaseAPIError.business(
                code: response.code,
                message: response.message ?? String(localized: "网易云音乐未能结束一起听房间。")
            )
        }
    }

    /// 客人退出房间：目前没有单独的客人退出接口，与解散共用
    /// `/listen/together/end/v2`（见 NeteaseListenTogetherAPI.leaveListenTogetherRoomAsGuest）。
    /// 单拎出来是为了以后万一找到真正的退出接口，只改这一处。
    private func leaveRoomAsGuestAsRoomOwner(roomID: String, credentials: [String: String]) async throws {
        try await endRoomAsRoomOwner(roomID: roomID, credentials: credentials)
    }

    /// 在一次性 NeteaseClient 上发一起听 eapi 请求：身份只来自传进来的旧凭证，
    /// 不碰共享 client、不看当前平台。路径和返回校验与
    /// NeteaseListenTogetherAPI.endListenTogetherRoom 完全一致。
    private func detachedListenTogetherEAPI<T: Decodable>(
        _ type: T.Type,
        _ path: String,
        _ payload: [String: Any] = [:],
        credentials: [String: String]
    ) async throws -> T {
        let client = NeteaseClient(configuration: .ephemeral, persistsCookies: false)
        client.setCookies(credentials)
        let data = try await client.eapi(path, payload, absorbResponseCookies: false)
        return try client.decoded(T.self, from: data)
    }

    func createRoom() async {
        guard !isBusy, !isInRoom else { return }
        // 建房需要正在放一首网易云的歌 + 登录了网易云（房间歌单只能是网易云 song id）。
        guard MusicProviderContext.shared.current == .netease,
              let track = player.currentTrack,
              (track.platformSong?.source.rawValue ?? "netease") == "netease" else {
            errorMessage = String(localized: "请先在网易云账号下播放一首网易云歌曲，再发起一起听。")
            return
        }
        guard let localUserID = AccountStore.shared.authenticatedAccountID else {
            errorMessage = ListenTogetherSessionError.missingAccount.localizedDescription
            return
        }

        operation = .creating
        errorMessage = nil
        noticeMessage = nil
        defer { operation = nil }

        do {
            let payload = try await NeteaseAPI.createListenTogetherRoom()
            guard let createdRoom = payload.roomInfo else {
                throw ListenTogetherSessionError.missingRoom
            }

            establishSession(
                room: createdRoom,
                localUserID: localUserID
            )
            do {
                try await sendPlaylistSnapshot()
                try await sendCurrentPlaybackCommand(type: .goTo)
                try await sendHeartbeat()
            } catch is CancellationError {
                startMonitoring()
                return
            } catch {
                connectionState = .reconnecting
                errorMessage = String(localized: "房间已创建，但首次同步失败：\(error.localizedDescription)")
            }
            startMonitoring()
        } catch is CancellationError {
            return
        } catch {
            if isInRoom {
                clearSession()
            }
            errorMessage = error.localizedDescription
        }
    }

    func joinRoom(invitationText: String) async {
        guard !isBusy, !isInRoom else { return }

        operation = .joining
        errorMessage = nil
        noticeMessage = nil
        defer { operation = nil }

        do {
            let invitation = try ListenTogetherInvitation(
                text: invitationText
            )
            guard let localUserID = AccountStore.shared.authenticatedAccountID else {
                throw ListenTogetherSessionError.missingAccount
            }
            let roomCheck = try await NeteaseAPI.checkListenTogetherRoom(
                roomID: invitation.roomID
            )
            guard roomCheck.isJoinable else {
                throw ListenTogetherSessionError.roomUnavailable(
                    roomCheck.status
                )
            }

            let payload = try await NeteaseAPI.acceptListenTogetherInvitation(
                roomID: invitation.roomID,
                // 纯房间号进来的邀请没有 inviterId，这里传空串；
                // 服务端是否接受，待真机实测。
                inviterID: invitation.inviterID
            )
            let joinedRoom: ListenTogetherRoom
            if let acceptedRoom = payload.roomInfo {
                // accept 回来的房间必须就是邀请的那个房间：不核对就可能
                // 静默进错房间。
                guard acceptedRoom.id == invitation.roomID else {
                    throw ListenTogetherSessionError.roomMismatch
                }
                joinedRoom = acceptedRoom
            } else {
                let status = try await NeteaseAPI.listenTogetherRoomStatus()
                guard status.isInRoom,
                      let statusRoom = status.roomInfo,
                      statusRoom.id == invitation.roomID else {
                    throw ListenTogetherSessionError.missingRoom
                }
                joinedRoom = statusRoom
            }

            await enterRoom(joinedRoom, localUserID: localUserID)
        } catch is CancellationError {
            return
        } catch {
            if isInRoom {
                clearSession()
            }
            errorMessage = error.localizedDescription
        }
    }

    /// 用户在“已在一个房间里”弹窗上点了“加入”：先核对房间还在、还是同一个，
    /// 再进房。进房会同步房间播放——这时是用户自己点的，不算静默拉歌。
    func joinPendingRoom() async {
        guard !isBusy, !isInRoom,
              let room = pendingRoom,
              let localUserID = pendingRoomUserID else { return }
        // 点弹窗的这会儿账号又换了：这个提示是上个账号的，作废。
        guard AccountStore.shared.authenticatedAccountID == localUserID else {
            pendingRoom = nil
            pendingRoomUserID = nil
            return
        }
        pendingRoom = nil
        pendingRoomUserID = nil

        operation = .joining
        errorMessage = nil
        noticeMessage = nil
        defer { operation = nil }

        do {
            let status = try await NeteaseAPI.listenTogetherRoomStatus()
            guard status.isInRoom,
                  let currentRoom = status.roomInfo,
                  currentRoom.id == room.id else {
                errorMessage = String(localized: "一起听房间已结束。")
                return
            }
            await enterRoom(currentRoom, localUserID: localUserID)
        } catch is CancellationError {
            return
        } catch {
            if isInRoom {
                clearSession()
            }
            errorMessage = error.localizedDescription
        }
    }

    func dismissPendingRoom() {
        pendingRoom = nil
        pendingRoomUserID = nil
    }

    /// 进房后的公共收尾：建会话、首次同步房间播放、开始轮询。joinRoom 和
    /// joinPendingRoom 共用。
    private func enterRoom(_ room: ListenTogetherRoom, localUserID: Int) async {
        establishSession(
            room: room,
            localUserID: localUserID,
            needsInitialVerification: true
        )
        do {
            try await synchronizeFromServer(initial: true)
            try await sendHeartbeat()
        } catch is CancellationError {
            startMonitoring()
            return
        } catch {
            connectionState = .reconnecting
            errorMessage = String(localized: "已加入房间，正在等待播放状态：\(error.localizedDescription)")
        }
        startMonitoring()
    }

    func leaveRoom() async {
        guard !isBusy, let room else { return }

        operation = .leaving
        errorMessage = nil
        var leaveError: Error?
        do {
            // 房主是解散，客人是退出：目前公开的接口里没有单独的客人退出
            // 接口，两边共用 /listen/together/end/v2（见
            // NeteaseListenTogetherAPI.leaveListenTogetherRoomAsGuest）。
            if isHost {
                try await NeteaseAPI.endListenTogetherRoom(roomID: room.id)
            } else {
                try await NeteaseAPI.leaveListenTogetherRoomAsGuest(roomID: room.id)
            }
        } catch is CancellationError {
            operation = nil
            return
        } catch {
            leaveError = error
        }

        clearSession()
        operation = nil
        if let leaveError {
            noticeMessage = String(localized: "已停止本机同步，但网易云房间退出请求失败：\(leaveError.localizedDescription)")
        }
    }

    func refresh() async {
        guard !isBusy, isInRoom else { return }
        do {
            try await refreshRoomStatus()
            guard isInRoom else { return }
            try await synchronizeFromServer(initial: false)
            try await sendHeartbeat()
            // 服务端指令还没验证过时不亮绿灯（见
            // ListenTogetherStore+Synchronization）。
            if !awaitingInitialVerification {
                connectionState = .connected
            }
            consecutiveSyncFailures = 0
            lastSyncDate = .now
            // 凭证可能轮换过：手动刷新成功时，把退房用的快照换成当前账号最新的那份。
            roomOwnerCookies = NeteaseClient.shared.authenticationCookies()
        } catch is CancellationError {
            return
        } catch {
            connectionState = .reconnecting
            errorMessage = error.localizedDescription
        }
    }

    func dismissError() {
        errorMessage = nil
    }

    func dismissNotice() {
        noticeMessage = nil
    }

    func establishSession(
        room: ListenTogetherRoom,
        localUserID: Int,
        needsInitialVerification: Bool = false
    ) {
        sessionRevision += 1
        monitorTask?.cancel()
        queueReportTask?.cancel()
        queueReportTask = nil
        transportReportTask?.cancel()
        transportReportTask = nil
        pendingTransportReport = nil
        self.room = room
        self.localUserID = localUserID
        isHost = room.creatorID == String(localUserID)
        clientSequence = 0
        locallyReportedCommandSequences = []
        lastPlaylistSignature = nil
        lastCommandSignature = nil
        consecutiveSyncFailures = 0
        // 刚进房/刚恢复：服务端指令还没验证过，先不亮“已同步”绿灯，
        // 等初次同步印证上再亮；房主建房是本机状态本身，不用等。
        awaitingInitialVerification = needsInitialVerification
        connectionState = needsInitialVerification ? .idle : .connected
        lastSyncDate = nil
        // 进了任何一个房间，之前那个“已在一个房间里”的待确认提示就作废了。
        pendingRoom = nil
        pendingRoomUserID = nil
        // 记下这个房间主人的登录凭证：换号/退出时共享 client 里的 cookie 已经
        // 换了，退房还得用这份旧凭证发（见 leaveRoomOnServer）。
        roomOwnerCookies = NeteaseClient.shared.authenticationCookies()
        player.beginListenTogetherSession()
    }

    func clearSession(notice: String? = nil) {
        sessionRevision += 1
        monitorTask?.cancel()
        monitorTask = nil
        queueReportTask?.cancel()
        queueReportTask = nil
        transportReportTask?.cancel()
        transportReportTask = nil
        pendingTransportReport = nil
        room = nil
        localUserID = nil
        roomOwnerCookies = nil
        isHost = false
        clientSequence = 0
        locallyReportedCommandSequences = []
        lastPlaylistSignature = nil
        lastCommandSignature = nil
        consecutiveSyncFailures = 0
        awaitingInitialVerification = false
        connectionState = .idle
        lastSyncDate = nil
        player.endListenTogetherSession()
        if let notice {
            noticeMessage = notice
        }
    }

    private func restoreSession() async {
        guard !isInRoom, pendingRoom == nil else { return }
        do {
            guard let localUserID = AccountStore.shared.authenticatedAccountID else {
                return
            }
            let status = try await NeteaseAPI.listenTogetherRoomStatus()
            guard status.isInRoom,
                  let restoredRoom = status.roomInfo,
                  !restoredRoom.id.isEmpty else {
                return
            }

            // 只记下来、不直接进房：直接进房会立刻同步房间播放，把本机正在放
            // 的歌一把拉到房间的歌上。用户在弹窗里点了“加入”才真的进
            // （joinPendingRoom）。
            pendingRoom = restoredRoom
            pendingRoomUserID = localUserID
        } catch is CancellationError {
            return
        } catch {
            // 没有进行中的服务端会话是正常的启动状态。
            return
        }
    }

    private func nonEmpty(_ value: String) -> String? {
        value.isEmpty ? nil : value
    }
}
#endif
