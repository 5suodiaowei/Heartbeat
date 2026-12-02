#if os(iOS)
import Foundation

struct PendingListenTogetherTransportReport: Equatable {
    let type: ListenTogetherCommandType
    let formerSongID: Int?
    let targetSongID: Int
    let isPlaying: Bool
    let progressMilliseconds: Int64
}

extension ListenTogetherStore {
    func playerTransportDidChange(
        type: ListenTogetherCommandType,
        formerSongID: Int?
    ) {
        guard isInRoom, operation != .leaving,
              let targetSongID = player.currentTrack?.id else { return }
        localChangeRevision += 1
        let pending = pendingTransportReport
        let preservesTrackChange = pending?.type == .goTo
            && pending?.targetSongID == targetSongID
        let isPlaying: Bool
        switch type {
        case .play: isPlaying = true
        case .pause: isPlaying = false
        default: isPlaying = player.listenTogetherReportedPlaying
        }
        pendingTransportReport = PendingListenTogetherTransportReport(
            type: preservesTrackChange ? .goTo : type,
            formerSongID: preservesTrackChange ? pending?.formerSongID : formerSongID,
            targetSongID: targetSongID,
            isPlaying: isPlaying,
            progressMilliseconds: Int64((player.listenTogetherEstimatedProgress * 1_000).rounded())
        )
        guard transportReportTask == nil else { return }
        let session = sessionRevision
        transportReportTask = Task { @MainActor [weak self] in
            await self?.sendPendingTransportReports(session: session)
        }
    }

    /// 一条上报最多重发这么多次：断网时别无限空转；丢掉的是旧指令，
    /// 下一次本地播放操作或心跳会重新上报最新状态。
    private static let maxTransportReportAttempts = 5

    private func sendPendingTransportReports(session: Int) async {
        defer {
            if sessionRevision == session {
                transportReportTask = nil
            }
        }
        // 40ms 内攒一下再发：一次发完再发下一个，新的盖过旧的，不会乱序。
        var attempts = 0
        var attemptedReport: PendingListenTogetherTransportReport?
        while !Task.isCancelled, sessionRevision == session,
              pendingTransportReport != nil {
            do {
                try await Task.sleep(for: .milliseconds(40))
                guard sessionRevision == session, operation != .leaving,
                      let pending = pendingTransportReport else { return }
                // 新的盖过旧的：换了一条就重记次数。
                if pending != attemptedReport {
                    attempts = 0
                    attemptedReport = pending
                }
                try await sendCommand(
                    type: pending.type,
                    formerSongID: pending.formerSongID,
                    targetSongID: pending.targetSongID,
                    isPlaying: pending.isPlaying,
                    progressMilliseconds: pending.progressMilliseconds
                )
                // 发成功才清掉：发的时候来了新指令，只清刚发完的这一条。
                if pendingTransportReport == pending {
                    pendingTransportReport = nil
                }
                attempts = 0
                attemptedReport = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, sessionRevision == session else { return }
                connectionState = .reconnecting
                attempts += 1
                if attempts >= Self.maxTransportReportAttempts {
                    // 一直发不出去就丢掉这条旧指令，别无限重发；
                    // 但发的时候来了新指令，那条还没发过，留着继续发。
                    if pendingTransportReport == attemptedReport {
                        pendingTransportReport = nil
                        return
                    }
                    attempts = 0
                    attemptedReport = nil
                } else {
                    // 退避一下再重发（40ms 循环本身也会再等一轮）。
                    try? await Task.sleep(for: .milliseconds(500 * attempts))
                }
            }
        }
    }

    func playerQueueDidChange() {
        guard isInRoom, operation != .leaving else { return }
        localChangeRevision += 1
        queueReportTask?.cancel()
        queueReportRevision += 1
        let session = sessionRevision
        let revision = queueReportRevision
        queueReportTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.sessionRevision == session,
                   self.queueReportRevision == revision {
                    self.queueReportTask = nil
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self,
                      self.sessionRevision == session,
                      self.operation != .leaving else { return }
                try await self.sendPlaylistSnapshot()
            } catch {
                guard !Task.isCancelled, let self,
                      self.sessionRevision == session else { return }
                self.connectionState = .reconnecting
            }
        }
    }

    func sendPlaylistSnapshot() async throws {
        guard let room,
              let localUserID else {
            throw ListenTogetherSessionError.missingAccount
        }
        let displaySongIDs = player.listenTogetherDisplaySongIDs
        guard !displaySongIDs.isEmpty else {
            throw ListenTogetherSessionError.noCurrentSong
        }
        let randomSongIDs = player.listenTogetherRandomSongIDs
        clientSequence += 1
        try await NeteaseAPI.reportListenTogetherPlaylist(
            roomID: room.id,
            userID: localUserID,
            version: clientSequence,
            displaySongIDs: displaySongIDs,
            randomSongIDs: randomSongIDs.isEmpty
                ? displaySongIDs
                : randomSongIDs
        )
    }

    func sendCurrentPlaybackCommand(
        type: ListenTogetherCommandType
    ) async throws {
        guard let songID = player.currentTrack?.id else {
            throw ListenTogetherSessionError.noCurrentSong
        }
        try await sendCommand(
            type: type,
            formerSongID: songID,
            targetSongID: songID
        )
    }

    private func sendCommand(
        type: ListenTogetherCommandType,
        formerSongID: Int?,
        targetSongID: Int,
        isPlaying: Bool? = nil,
        progressMilliseconds: Int64? = nil
    ) async throws {
        guard let room else { return }
        clientSequence += 1
        locallyReportedCommandSequences.append(clientSequence)
        if locallyReportedCommandSequences.count > 16 {
            locallyReportedCommandSequences.removeFirst()
        }
        try await NeteaseAPI.reportListenTogetherCommand(
            roomID: room.id,
            commandType: type,
            progressMilliseconds: progressMilliseconds ?? Int64(
                (player.listenTogetherEstimatedProgress * 1_000).rounded()
            ),
            isPlaying: isPlaying ?? player.listenTogetherReportedPlaying,
            formerSongID: formerSongID,
            targetSongID: targetSongID,
            clientSequence: clientSequence
        )
    }

    func sendHeartbeat() async throws {
        guard let room,
              let songID = player.currentTrack?.id else {
            return
        }
        try await NeteaseAPI.sendListenTogetherHeartbeat(
            roomID: room.id,
            songID: songID,
            isPlaying: player.listenTogetherReportedPlaying,
            progressMilliseconds: Int64(
                (player.listenTogetherEstimatedProgress * 1_000).rounded()
            )
        )
    }

    func commandOriginatedLocally(_ command: ListenTogetherPlayCommand?) -> Bool {
        guard let command,
              let localUserID,
              command.userID == String(localUserID),
              let sequence = Int(exactly: command.clientSequence) else { return false }
        return locallyReportedCommandSequences.contains(sequence)
    }
}
#endif
