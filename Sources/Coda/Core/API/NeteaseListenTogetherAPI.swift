import Foundation

/// 网易云「一起听」的播放指令类型（房间播放指令 `commandType`）。
enum ListenTogetherCommandType: String {
    case play = "PLAY"
    case pause = "PAUSE"
    case next = "NEXT"
    case previous = "PREV"
    case goTo = "GOTO"
    case progress = "PROGRESS"
}

extension NeteaseAPI {
    // 路径写法注意：Heartbeat 的 NeteaseClient.eapi/weapi 路径都不带 `/api` 前缀
    //（eapi 自己在加密和 URL 里拼 `/api`，weapi 拼 `/weapi`），所以这里的路径是
    // `/listen/together/...`。上游写的是带 `/api` 的完整路径，直接照抄会 404
    //（实测：weapi 不去掉 `/api` 前缀返回 code 404「接口未找到！」）。

    /// eapi 请求 + 解码，与 NeteaseAPI.swift 里私有的 eapi<T> 同款流程。
    private static func listenTogetherEAPI<T: Decodable>(
        _ type: T.Type, _ path: String, _ payload: [String: Any] = [:]
    ) async throws -> T {
        try MusicProviderContext.shared.requireNetease()
        let ticket = MusicProviderContext.shared.ticket
        let data = try await client.eapi(path, payload)
        try MusicProviderContext.shared.check(ticket)
        return try client.decoded(T.self, from: data)
    }

    static func createListenTogetherRoom() async throws -> ListenTogetherRoomPayload {
        let response: ListenTogetherRoomResponse = try await listenTogetherEAPI(
            ListenTogetherRoomResponse.self,
            "/listen/together/room/create",
            ["refer": "songplay_more"]
        )
        guard let data = response.data,
              let room = data.roomInfo,
              !room.id.isEmpty else {
            throw NeteaseAPIError.business(
                code: response.code,
                message: String(localized: "网易云音乐没有返回有效的一起听房间。")
            )
        }
        return data
    }

    static func listenTogetherRoomStatus() async throws -> ListenTogetherRoomStatus {
        let path = "/listen/together/status/get"
        // 文档明确用 weapi；CFNetwork 偶尔收到空 body 时回退到 eapi
        //（回退到 eapi；eapi 同样能答这条路，未登录时返回 301）。
        do {
            try MusicProviderContext.shared.requireNetease()
            let ticket = MusicProviderContext.shared.ticket
            let data = try await client.weapi(path)
            try MusicProviderContext.shared.check(ticket)
            do {
                let response = try client.decoded(
                    ListenTogetherRoomStatusResponse.self, from: data)
                guard let status = response.data else {
                    throw NeteaseAPIError.business(
                        code: response.code,
                        message: String(localized: "网易云音乐没有返回有效的一起听房间。")
                    )
                }
                return status
            } catch {
                guard data.isEmpty else { throw error }
                let fallback: ListenTogetherRoomStatusResponse = try await listenTogetherEAPI(
                    ListenTogetherRoomStatusResponse.self, path)
                guard let status = fallback.data else {
                    throw NeteaseAPIError.business(
                        code: fallback.code,
                        message: String(localized: "网易云音乐没有返回有效的一起听房间。")
                    )
                }
                return status
            }
        }
    }

    static func checkListenTogetherRoom(roomID: String) async throws -> ListenTogetherRoomCheck {
        let response: ListenTogetherRoomCheckResponse = try await listenTogetherEAPI(
            ListenTogetherRoomCheckResponse.self,
            "/listen/together/room/check",
            ["roomId": roomID]
        )
        guard let data = response.data else {
            throw NeteaseAPIError.business(
                code: response.code,
                message: String(localized: "网易云音乐没有返回有效的一起听房间。")
            )
        }
        return data
    }

    static func acceptListenTogetherInvitation(
        roomID: String, inviterID: String
    ) async throws -> ListenTogetherRoomPayload {
        let response: ListenTogetherRoomResponse = try await listenTogetherEAPI(
            ListenTogetherRoomResponse.self,
            "/listen/together/play/invitation/accept",
            [
                "refer": "inbox_invite",
                "roomId": roomID,
                "inviterId": inviterID,
            ]
        )
        guard let data = response.data else {
            throw NeteaseAPIError.business(
                code: response.code,
                message: String(localized: "网易云音乐没有返回有效的一起听房间。")
            )
        }
        return data
    }

    static func listenTogetherPlayback(roomID: String) async throws -> ListenTogetherPlaybackPayload {
        let response: ListenTogetherPlaybackResponse = try await listenTogetherEAPI(
            ListenTogetherPlaybackResponse.self,
            "/listen/together/sync/playlist/get",
            ["roomId": roomID]
        )
        guard let data = response.data else {
            throw NeteaseAPIError.business(
                code: response.code,
                message: String(localized: "网易云音乐没有返回一起听播放状态。")
            )
        }
        return data
    }

    static func reportListenTogetherPlaylist(
        roomID: String,
        userID: Int,
        version: Int,
        displaySongIDs: [Int],
        randomSongIDs: [Int],
        commandType: String = "REPLACE"
    ) async throws {
        let playlist = try listenTogetherJSONString([
            "commandType": commandType,
            "version": [
                [
                    "userId": userID,
                    "version": version,
                ],
            ],
            "anchorSongId": "",
            "anchorPosition": -1,
            "randomList": randomSongIDs.map(String.init),
            "displayList": displaySongIDs.map(String.init),
        ])
        let response: ListenTogetherActionResponse = try await listenTogetherEAPI(
            ListenTogetherActionResponse.self,
            "/listen/together/sync/list/command/report",
            [
                "roomId": roomID,
                "playlistParam": playlist,
            ]
        )
        try validateListenTogetherAction(response)
    }

    static func reportListenTogetherCommand(
        roomID: String,
        commandType: ListenTogetherCommandType,
        progressMilliseconds: Int64,
        isPlaying: Bool,
        formerSongID: Int?,
        targetSongID: Int,
        clientSequence: Int
    ) async throws {
        let command = try listenTogetherJSONString([
            "commandType": commandType.rawValue,
            "progress": max(progressMilliseconds, 0),
            "playStatus": isPlaying ? "PLAY" : "PAUSE",
            "formerSongId": String(formerSongID ?? -1),
            "targetSongId": String(targetSongID),
            "clientSeq": clientSequence,
        ])
        let response: ListenTogetherActionResponse = try await listenTogetherEAPI(
            ListenTogetherActionResponse.self,
            "/listen/together/play/command/report",
            [
                "roomId": roomID,
                "commandInfo": command,
            ]
        )
        try validateListenTogetherAction(response)
    }

    @discardableResult
    static func sendListenTogetherHeartbeat(
        roomID: String,
        songID: Int,
        isPlaying: Bool,
        progressMilliseconds: Int64
    ) async throws -> Int? {
        let response: ListenTogetherActionResponse = try await listenTogetherEAPI(
            ListenTogetherActionResponse.self,
            "/listen/together/heartbeat",
            [
                "roomId": roomID,
                "songId": songID,
                "playStatus": isPlaying ? "PLAY" : "PAUSE",
                "progress": max(progressMilliseconds, 0),
            ]
        )
        try validateListenTogetherAction(response)
        return response.data?.timeSpan
    }

    /// 退房/解散房间。注意：目前公开的网易云一起听接口里没有单独的
    /// “客人退出（不解散）”接口，只有这一条 `/listen/together/end/v2`
    ///（NeteaseCloudMusicApi 的 listen_together_end、MeloX 对照表里也
    /// 只有这一条），房主和客人都走这里。客人调用会不会把房间解散、还是
    /// 只把自己移出，由服务端决定，仍需双机实测确认——不要自己编一条新接口。
    static func endListenTogetherRoom(roomID: String) async throws {
        let response: ListenTogetherActionResponse = try await listenTogetherEAPI(
            ListenTogetherActionResponse.self,
            "/listen/together/end/v2",
            ["roomId": roomID]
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
    /// `/listen/together/end/v2`（见 endListenTogetherRoom）。单拎出来是
    /// 为了以后万一找到真正的退出接口，只改这一处。
    static func leaveListenTogetherRoomAsGuest(roomID: String) async throws {
        try await endListenTogetherRoom(roomID: roomID)
    }

    private static func validateListenTogetherAction(
        _ response: ListenTogetherActionResponse
    ) throws {
        if response.data?.result == false
            || response.data?.success == false {
            throw NeteaseAPIError.business(
                code: response.code,
                message: response.message ?? String(localized: "网易云音乐未完成一起听操作。")
            )
        }
    }

    private static func listenTogetherJSONString(
        _ object: [String: Any]
    ) throws -> String {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw NeteaseAPIError.decoding("listenTogetherJSONString")
        }
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys]
        )
        guard let string = String(data: data, encoding: .utf8) else {
            throw NeteaseAPIError.decoding("listenTogetherJSONString")
        }
        return string
    }
}
