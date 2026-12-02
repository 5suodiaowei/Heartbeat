#if os(iOS)
import Foundation

extension ListenTogetherStore {
    func startMonitoring() {
        monitorTask?.cancel()
        monitorTask = Task { @MainActor [weak self] in
            await self?.monitorSession()
        }
    }

    private func monitorSession() async {
        var tick = 0
        while !Task.isCancelled, isInRoom {
            tick += 1
            await pollServer(
                includesHeartbeat: tick == 1 || tick.isMultiple(of: 5)
            )
            guard isInRoom, !Task.isCancelled else { return }
            do {
                try await Task.sleep(for: .seconds(pollDelaySeconds()))
            } catch {
                return
            }
        }
    }

    /// 连续同步失败时拉长轮询间隔（1s → 2s → 4s → 8s → 16s → 30s 封顶），
    /// 断网时不再每秒空转请求；恢复成功后计数清零，间隔回到 1s。
    private func pollDelaySeconds() -> Double {
        guard consecutiveSyncFailures > 0 else { return 1 }
        return min(pow(2.0, Double(consecutiveSyncFailures - 1)), 30)
    }

    private func pollServer(
        includesHeartbeat: Bool
    ) async {
        let session = sessionRevision
        do {
            try await synchronizeFromServer(initial: false)
            guard isInRoom, sessionRevision == session else { return }

            // 房间是否已结束每轮都查：之前只在每 5 轮查一次，
            // 房主解散后这边最长要 5 秒才弹“房间已结束”。
            try await refreshRoomStatus()
            guard isInRoom, sessionRevision == session else { return }

            if includesHeartbeat {
                try await sendHeartbeat()
            }

            guard sessionRevision == session else { return }
            consecutiveSyncFailures = 0
            lastSyncDate = .now
            // 凭证可能轮换过：每轮同步成功都把退房用的快照换成当前账号最新
            // 的那份。退出登录时已存账号已被 forgetCurrent() 删掉，退房只能
            // 靠这份快照；只在建房/手动刷新时记一次，轮换后就会被服务端忽略。
            roomOwnerCookies = NeteaseClient.shared.authenticationCookies()
            // 刚进房、服务端指令还没被验证过时不亮绿灯：只有确认跟上了
            // 房间的最新播放，才算“已同步”。
            if !awaitingInitialVerification {
                connectionState = .connected
            }
        } catch is CancellationError {
            return
        } catch ListenTogetherSessionError.invalidPlaybackState {
            // 目标歌在本机拉不到（下架/无版权/取不到详情），不是断网：
            // 别计入连续同步失败，否则每轮都失败、攒够 10 次就把人踢出
            // 房间——其实网络没问题。保持轮询，房主切歌后自动恢复。
            guard !Task.isCancelled, sessionRevision == session else { return }
            connectionState = .reconnecting
        } catch {
            guard !Task.isCancelled, sessionRevision == session else { return }
            consecutiveSyncFailures += 1
            if consecutiveSyncFailures >= 2 {
                connectionState = .reconnecting
            }
            // 断网时一直轮询没有意义：连续失败到上限就停掉本机同步并提示，
            // 用户可手动重新加入。
            if consecutiveSyncFailures >= Self.maxConsecutiveSyncFailures,
               isInRoom {
                clearSession(notice: String(localized: "网络连接失败，已停止同步一起听房间。"))
            }
        }
    }

    func refreshRoomStatus() async throws {
        guard let expectedRoom = room else { return }
        let session = sessionRevision
        let status = try await NeteaseAPI.listenTogetherRoomStatus()
        try Task.checkCancellation()
        guard sessionRevision == session else { return }
        guard status.isInRoom else {
            clearSession(notice: String(localized: "一起听房间已结束。"))
            return
        }
        guard let updatedRoom = status.roomInfo else { return }
        guard updatedRoom.id == expectedRoom.id else {
            clearSession(notice: String(localized: "网易云账号已进入另一个一起听房间。"))
            return
        }
        room = updatedRoom
        if let localUserID {
            isHost = updatedRoom.creatorID == String(localUserID)
        }
    }

    func synchronizeFromServer(initial: Bool) async throws {
        guard let room, operation != .leaving else { return }
        let session = sessionRevision
        // 只拦重入的同步，不拦本地上报：上报任务（transport 最多 5 次带退避
        // 重发、queue 每次 350ms 防抖）以前也拦在这里，网络一慢、重试一多，
        // 每秒的轮询就一直取不到数，远端同步被本地上报饿死。现在同步独立跑，
        // 一致性本来就由下面的 localChangeRevision 比对和
        // commandOriginatedLocally 回显过滤保证，不靠“上报不在跑”来保证。
        guard synchronizingSession != session else { return }
        synchronizingSession = session
        defer {
            if synchronizingSession == session {
                synchronizingSession = nil
            }
        }
        let revision = localChangeRevision
        let payload = try await NeteaseAPI.listenTogetherPlayback(roomID: room.id)
        try Task.checkCancellation()
        guard sessionRevision == session, localChangeRevision == revision,
              operation != .leaving else { return }

        let playlistSignature = signature(for: payload.playlist)
        let commandSignature = signature(for: payload.playCommand)
        let playlistChanged = playlistSignature != lastPlaylistSignature
        let commandChanged = commandSignature != lastCommandSignature

        // 还没验证上时，每轮都记一轮“等不到可验证指令”（见文件底部
        // staleVerificationRounds 的说明）；验证成功时清零。
        if awaitingInitialVerification {
            Self.noteUnverifiedRound(session: session)
        }

        // 旧指令等了多轮还不见房主的新指令，大概率是冻住了——房主只是
        // 在听歌，不会再发新指令。下面拿到可验证的指令就正常用它，
        // 拿不到才按房间歌单兜底（staleFallback），不再永远卡在
        // “正在重新连接”。
        let staleWaitExceeded = awaitingInitialVerification
            && Self.staleVerificationRounds(session: session) >= Self.maxStaleVerificationRounds
            && !(payload.playlist?.playbackSongIDs.isEmpty ?? true)

        guard initial || playlistChanged || commandChanged || staleWaitExceeded else { return }
        if staleWaitExceeded {
            // 这轮的兜底机会就用掉：不管这轮验不验证得上，都重记，
            // 免得下轮又立刻再跳一次。
            Self.resetStaleVerificationRounds()
        }

        let serverCommand = payload.playCommand
        // 刚进房还没验证过时，只认能被房间歌单印证的指令：服务端存的最后一条
        // 指令可能是房主自然切歌后还没来得及上报的旧指令，直接套用会把刚进房
        // 的人拉回上一首歌、拉到错误的进度。印证办法：指令的目标歌曲必须在
        // 房间歌单里（歌单为空时无法印证，也按旧指令处理）。
        var commandIsStale = false
        if awaitingInitialVerification, let serverCommand {
            let playlistSongIDs = payload.playlist?.playbackSongIDs ?? []
            if let targetSongID = serverCommand.targetSongNumericID {
                commandIsStale = !playlistSongIDs.contains(targetSongID)
            }
        }
        // 一直没有可用指令（没有指令、或是本机刚上报的回显），且等了多轮
        // 也没等来房主的新指令：同样按房间歌单兜底。
        let noUsableCommand = serverCommand == nil
            || commandOriginatedLocally(serverCommand)
        let staleFallback = staleWaitExceeded
            && (commandIsStale || noUsableCommand)
        // 兜底这轮不认那条旧指令：目标按没有指令时的取法（房间歌单第一首），
        // 播放状态按本机当前状态；房主发来新指令时会正常套用、把这边纠回来。
        let command = staleFallback ? nil : serverCommand
        let appliesTransport = initial || staleFallback || (
            commandChanged && command != nil && !commandOriginatedLocally(command)
        )
        if !appliesTransport, !playlistChanged {
            lastCommandSignature = commandSignature
            return
        }

        var songIDs = payload.playlist?.playbackSongIDs ?? []
        if songIDs.isEmpty {
            songIDs = player.listenTogetherDisplaySongIDs
        }
        // 初次同步没有服务端指令时，跟房间歌单的第一首而不是本机正在放的歌：
        // 刚进房的人本机可能在放完全不同的歌，那不是房间的状态。
        // 兜底轮也一样：按房间歌单第一首同步。
        let targetSongID = (appliesTransport ? command?.targetSongNumericID : nil)
            ?? (initial || staleFallback ? songIDs.first : player.currentTrack?.id)
            ?? songIDs.first
        guard let targetSongID else {
            throw ListenTogetherSessionError.invalidPlaybackState
        }
        if !songIDs.contains(targetSongID) {
            songIDs.append(targetSongID)
        }

        let songs: [Track]
        if songIDs == player.listenTogetherDisplaySongIDs {
            songs = player.playNextList + player.queue
        } else {
            songs = try await loadSongsPreservingOrder(ids: songIDs)
        }
        try Task.checkCancellation()
        guard sessionRevision == session, localChangeRevision == revision,
              operation != .leaving else { return }
        guard songs.contains(where: { $0.id == targetSongID }) else {
            // 目标歌在本机拉不到（下架/无版权/取不到详情）：不是断网，
            // 不要抛错——抛错会按同步失败计、攒够 10 次就踢人。
            // 只同步歌单、不跳播放，下轮房主切歌后自动恢复。
            player.synchronizeListenTogetherQueue(songs: songs)
            lastPlaylistSignature = playlistSignature
            lastCommandSignature = commandSignature
            connectionState = .reconnecting
            return
        }

        // 进度印证：指令进度超过目标歌曲时长，说明这条指令不是当前这首歌
        // 的实时状态（旧指令），不跳播放。初次验证时防的是进房前留下的旧
        // 指令；之后每轮都查，房主切歌后晚到的旧指令也一样跳过。
        if !commandIsStale,
           let command,
           let target = songs.first(where: { $0.id == targetSongID }),
           target.duration > 0,
           command.progressMilliseconds > Int64((target.duration + 2) * 1_000) {
            commandIsStale = true
        }

        if commandIsStale {
            // 旧指令：只同步歌单，不跳播放、不改播放状态；状态保持
            // “正在重新连接”，等下一轮拿到新指令再验证；多轮都等不到
            // 时由上面的 staleFallback 按房间歌单兜底。
            player.synchronizeListenTogetherQueue(songs: songs)
            lastPlaylistSignature = playlistSignature
            lastCommandSignature = commandSignature
            connectionState = .reconnecting
            return
        }

        if appliesTransport {
            let shouldPlay = command?.shouldPlay ?? player.listenTogetherReportedPlaying
            let progress = command.map { TimeInterval($0.progressMilliseconds) / 1_000 }
                ?? player.listenTogetherEstimatedProgress
            await player.synchronizeListenTogetherPlayback(
                songs: songs,
                targetSongID: targetSongID,
                progress: progress,
                isPlaying: shouldPlay,
                adoptsRoomPlayMode: initial || staleFallback,
                playMode: payload.playlist?.playMode
            )
        } else {
            player.synchronizeListenTogetherQueue(songs: songs)
        }
        guard sessionRevision == session, operation != .leaving else { return }
        lastPlaylistSignature = playlistSignature
        lastCommandSignature = commandSignature
        if awaitingInitialVerification {
            // 这轮套用的指令已通过印证（或没有指令可印证，只有歌单），
            // 现在才算真正跟上了房间：清掉“待验证”，亮绿灯。
            awaitingInitialVerification = false
            connectionState = .connected
            lastSyncDate = .now
            Self.resetStaleVerificationRounds()
        }
    }

    private func loadSongsPreservingOrder(
        ids: [Int]
    ) async throws -> [Track] {
        var loadedByID: [Int: Track] = [:]
        for track in player.playNextList + player.queue {
            loadedByID[track.id] = track
        }
        let missingIDs = ids.filter { loadedByID[$0] == nil }
        var start = 0
        while start < missingIDs.count {
            try Task.checkCancellation()
            let end = min(start + 100, missingIDs.count)
            let page = try await NeteaseAPI.songDetails(
                ids: Array(missingIDs[start..<end])
            )
            for track in page.songs {
                loadedByID[track.id] = track
            }
            start = end
        }
        return ids.compactMap { loadedByID[$0] }
    }

    private func signature(
        for playlist: ListenTogetherPlaylistSnapshot?
    ) -> String? {
        guard let playlist else { return nil }
        let ids = playlist.playbackSongIDs.map(String.init).joined(
            separator: ","
        )
        let versions = playlist.versions.map {
            "\($0.userID):\($0.version)"
        }.joined(separator: ",")
        return "\(playlist.playMode ?? "")|\(ids)|\(versions)"
    }

    private func signature(
        for command: ListenTogetherPlayCommand?
    ) -> String? {
        guard let command else { return nil }
        return [
            String(command.serverSequence),
            String(command.clientSequence),
            command.userID ?? "",
            command.commandType ?? "",
            command.targetSongID ?? "",
            String(command.progressMilliseconds),
            command.playStatus ?? "",
        ].joined(separator: "|")
    }

    /// 初次验证兜底：连续多轮等不到可验证的服务端指令，就不再死等旧指令，
    /// 改按房间歌单同步（见 synchronizeFromServer 里的 staleFallback）。
    /// 只有 3 轮宽限：房主刚切歌、服务端记录还没更新时，新指令一般一两秒
    /// 内就到；房主只是在听歌时，旧指令会一直冻在那里等不到。
    /// 用 static 存而不用实例属性，是因为本文件是 extension、加不了
    /// stored property；应用里只有一个 ListenTogetherStore 实例，
    /// 再按 sessionRevision 分桶，会话一切换就重记，不会串会话。
    private static let maxStaleVerificationRounds = 3
    private static var staleVerificationState: (session: Int, rounds: Int)?

    /// 还没验证上的一轮：记一轮，会话换了就重记。
    private static func noteUnverifiedRound(session: Int) {
        if let state = staleVerificationState, state.session == session {
            staleVerificationState = (session: session, rounds: state.rounds + 1)
        } else {
            staleVerificationState = (session: session, rounds: 1)
        }
    }

    private static func staleVerificationRounds(session: Int) -> Int {
        guard let state = staleVerificationState,
              state.session == session else { return 0 }
        return state.rounds
    }

    private static func resetStaleVerificationRounds() {
        staleVerificationState = nil
    }
}
#endif
