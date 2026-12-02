import Foundation

@MainActor
final class StorageSpaceModel: ObservableObject {
    @Published private(set) var snapshot: StorageUsageSnapshot?
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoadedUsage = false
    @Published var activeOperation: StorageCleanupAction?
    @Published var confirmation: StorageCleanupAction?
    @Published var operationMessage: String?
    @Published var errorMessage: String?
    private let reader: StorageUsageReader
    private let audio: OfflineStore
    private let images: ImageCache
    private let accountScope: @MainActor () -> String?

    init(reader: StorageUsageReader? = nil, audio: OfflineStore = .shared, images: ImageCache = .shared,
         accountScope: @escaping @MainActor () -> String? = { AccountStore.shared.offlineScope }) {
        self.audio = audio
        self.images = images
        let musicCaches = Self.musicCacheDirectories
        self.reader = reader ?? StorageUsageReader(
            roots: CodaPaths.storageRoots + [images.directory, Bundle.main.bundleURL] + musicCaches,
            imageDirectory: images.directory, musicCacheDirectories: musicCaches,
            downloadDirectory: audio.directory.appendingPathComponent("downloads"),
            volumeURL: CodaPaths.applicationSupport, appDataLocations: Self.appDataLocations)
        self.accountScope = accountScope
    }

    /// The song cache the player on this platform actually writes to.
    static var musicCacheDirectories: [URL] {
        // Decrypted Qishui songs are played from the temporary folder.
        #if os(macOS)
        [CodaDirectories.caches("Audio"), QishuiAudio.directory]
        #else
        [AudioCache.shared.directory, QishuiAudio.directory]
        #endif
    }

    /// Where each kind of app data lives. Paths not listed count as `.other`.
    static var appDataLocations: [AppDataLocation] {
        let support = CodaPaths.applicationSupport
        let network = CodaPaths.networkCache
        func at(_ kind: AppDataKind, _ base: URL, _ names: String...) -> [AppDataLocation] {
            names.map { AppDataLocation(kind: kind, url: base.appendingPathComponent($0)) }
        }
        #if os(iOS)
        let temporary = [AppDataLocation(kind: .temporary, url: FileManager.default.temporaryDirectory)]
        #else
        let temporary: [AppDataLocation] = []
        #endif
        return temporary
            + at(.library, support, "playlists", "platform-catalog.json")
            + at(.networkCache, network, "Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData")
            + at(.analysis, support, "Analysis")
            + at(.models, support, "Models")
            + at(.diagnostics, support, "Diagnostics", "seamtraces", "taps", "automix-feedback.jsonl")
            + at(.offlineIndex, support, "Offline")
            + at(.account, support, "cookies.json", "account-snapshot.json", "device-id")
            + [AppDataLocation(kind: .application, url: Bundle.main.bundleURL)]
    }

    /// Files written this recently may belong to a song that is playing or a
    /// download in flight, so clearing leaves them for the next time.
    static let inUseWindow: TimeInterval = 10 * 60

    var isBusy: Bool { activeOperation != nil }

    // MARK: - MeloX-style usage, mapped onto Heartbeat's snapshot

    /// Downloaded songs plus auto-cached played songs: both are songs on
    /// disk, which is what MeloX's "下载与自动缓存" row counts.
    var downloadsBytes: Int64 {
        guard let snapshot else { return 0 }
        return snapshot[.downloads] + snapshot[.musicCache]
    }

    /// URLCache files plus the image cache: MeloX's "网络与图片缓存"
    /// clears both together, so they are measured together too.
    var networkCacheBytes: Int64 {
        guard let snapshot else { return 0 }
        return (snapshot.appData[.networkCache] ?? 0) + snapshot[.imageCache]
    }

    var temporaryFilesBytes: Int64 {
        snapshot?.appData[.temporary] ?? 0
    }

    /// The download index (index.sqlite + metadata), MeloX's "本地数据库".
    var databaseBytes: Int64 {
        snapshot?.appData[.offlineIndex] ?? 0
    }

    var totalManagedBytes: Int64 {
        downloadsBytes + networkCacheBytes + temporaryFilesBytes + databaseBytes
    }

    var reclaimableCacheBytes: Int64 {
        networkCacheBytes + temporaryFilesBytes
    }

    var deviceTotalBytes: Int64? { snapshot?.device?.total }
    var deviceAvailableBytes: Int64? { snapshot?.device?.available }

    /// User downloads only: what "删除所有下载" actually removes.
    var downloadedBytes: Int64 {
        snapshot?[.downloads] ?? 0
    }

    var downloadsSongCount: Int {
        DownloadManager.shared.downloadedTrackIDs.count + DownloadManager.shared.cachedTrackIDs.count
    }

    /// User downloads only: what "删除所有下载" actually removes.
    var downloadedSongCount: Int {
        DownloadManager.shared.downloadedTrackIDs.count
    }

    var hasActiveDownloads: Bool {
        !DownloadManager.shared.pendingJobs.isEmpty
    }

    /// Row sizes, nil when the underlying measurement is unavailable so the
    /// view shows "—" instead of a stale 0.
    var downloadsByteCount: Int64? {
        guard let snapshot, !snapshot.unavailableCategories.contains(.downloads),
              !snapshot.unavailableCategories.contains(.musicCache) else { return nil }
        return downloadsBytes
    }

    var networkByteCount: Int64? {
        guard let snapshot, !snapshot.unavailableCategories.contains(.appData),
              !snapshot.unavailableCategories.contains(.imageCache) else { return nil }
        return networkCacheBytes
    }

    var musicCacheByteCount: Int64? {
        guard let snapshot, !snapshot.unavailableCategories.contains(.musicCache) else { return nil }
        return snapshot[.musicCache]
    }

    var temporaryByteCount: Int64? {
        guard let snapshot, !snapshot.unavailableCategories.contains(.appData) else { return nil }
        return temporaryFilesBytes
    }

    var databaseByteCount: Int64? {
        guard let snapshot, !snapshot.unavailableCategories.contains(.appData) else { return nil }
        return databaseBytes
    }

    private var analysisBytes: Int64 {
        snapshot?.appData[.analysis] ?? 0
    }

    func perform(_ action: StorageCleanupAction) async {
        guard activeOperation == nil else { return }
        activeOperation = action
        operationMessage = nil
        defer { activeOperation = nil }
        do {
            switch action {
            case .allCaches:
                let networkBytes = networkCacheBytes
                let temporaryBytes = temporaryFilesBytes + analysisBytes
                try await clearNetworkAndImageCaches()
                try await clearTemporaryFiles()
                operationMessage = String(localized: "已清理约 \(ByteCountFormatter.string(fromByteCount: networkBytes + temporaryBytes, countStyle: .file))")
            case .networkCache:
                let byteCount = networkCacheBytes
                try await clearNetworkAndImageCaches()
                operationMessage = String(localized: "已清理 \(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)) 网络与图片缓存")
            case .temporaryFiles:
                let byteCount = temporaryFilesBytes + analysisBytes
                try await clearTemporaryFiles()
                operationMessage = String(localized: "已清理 \(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)) 临时文件")
            case .musicCache:
                let byteCount = snapshot?[.musicCache] ?? 0
                try await clearMusicCache()
                operationMessage = String(localized: "已清理 \(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)) 歌曲缓存")
            case .repairDownloads:
                let result = try await DownloadManager.shared.repairStorage()
                if result.repairedAnything {
                    var parts: [String] = []
                    if result.missingRecords > 0 { parts.append(String(localized: "已清理 \(result.missingRecords) 条缺失记录")) }
                    if result.unregisteredFiles > 0 { parts.append(String(localized: "已删除 \(result.unregisteredFiles) 个未登记文件")) }
                    operationMessage = parts.joined(separator: "，")
                } else {
                    operationMessage = String(localized: "没有发现问题")
                }
            case .optimizeDatabase:
                try await OfflineStore.shared.vacuum()
                operationMessage = String(localized: "本地数据库已压缩")
            case .allDownloads:
                let count = DownloadManager.shared.downloadedTrackIDs.count
                await DownloadManager.shared.cancelAll()
                let ids = DownloadManager.shared.downloadedTrackIDs
                let deleted = await DownloadManager.shared.deleteLocalAudio(trackIDs: ids)
                guard deleted else {
                    throw StorageCleanupError(message: DownloadManager.shared.errorMessage ?? String(localized: "部分数据未能删除"))
                }
                operationMessage = String(localized: "已删除 \(count) 首本地歌曲")
            }
            await reload()
        } catch {
            errorMessage = error.localizedDescription
            await reload()
        }
    }

    /// MeloX's network-cache clear: the URLCache entries and files, plus the
    /// image cache (Heartbeat's artwork cache). The song cache and downloads
    /// are deliberately untouched here; they belong to the downloads row.
    private func clearNetworkAndImageCaches() async throws {
        try await clearKind(.networkCache)
        try await images.clear()
    }

    /// MeloX's temporary-files clear: the tmp folder (keeping files written
    /// in the last 10 minutes and the Qishui audio folder) plus the AutoMix
    /// analysis cache, which MeloX clears alongside it.
    private func clearTemporaryFiles() async throws {
        try await clearKind(.temporary)
        try await clearKind(.analysis)
    }

    /// The song cache is not part of MeloX's cleanup set — MeloX's auto-cache
    /// lives in Downloads — but Heartbeat stores it separately, so it gets
    /// its own button. Removes the player cache plus decrypted Qishui audio
    /// older than the in-use window, then refreshes the cached-track list.
    private func clearMusicCache() async throws {
        do {
            #if os(macOS)
            await EngineAudioCache.shared.removeAll()
            #else
            try await AudioCache.shared.clear()
            #endif
            let cutoff = Date().addingTimeInterval(-Self.inUseWindow)
            let failed = await Task.detached(priority: .userInitiated) {
                Self.remove([QishuiAudio.directory], keepingModifiedAfter: cutoff)
            }.value
            if failed { throw StorageCleanupError(message: String(localized: "部分数据未能删除")) }
            await DownloadManager.shared.refreshCachedTracks()
        } catch let error as StorageCleanupError {
            throw error
        } catch {
            throw StorageCleanupError(message: String(localized: "缓存清除失败"))
        }
    }

    /// Deletes one rebuildable kind of app data. Folders are emptied rather
    /// than removed, so stores that created them at launch keep writing.
    private func clearKind(_ kind: AppDataKind) async throws {
        if kind == .networkCache { URLCache.shared.removeAllCachedResponses() }
        let urls = Self.appDataLocations.filter { $0.kind == kind }.map(\.url)
        let keepAfter: Date? = kind == .temporary ? Date().addingTimeInterval(-Self.inUseWindow) : nil
        let failed = await Task.detached(priority: .userInitiated) {
            Self.remove(urls, keepingModifiedAfter: keepAfter, sparing: kind == .temporary ? [QishuiAudio.directory] : [])
        }.value
        if failed { throw StorageCleanupError(message: String(localized: "部分数据未能删除")) }
    }

    /// Empties folders and removes files. With a cutoff, recently written
    /// files are kept, and folders are entered rather than removed whole.
    nonisolated static func remove(_ urls: [URL], keepingModifiedAfter cutoff: Date? = nil, sparing: [URL] = []) -> Bool {
        let manager = FileManager.default
        let spared = Set(sparing.map(\.standardizedFileURL.path))
        var failed = false
        func delete(_ target: URL) {
            do { try manager.removeItem(at: target) } catch {
                if (error as NSError).code != NSFileNoSuchFileError { failed = true }
            }
        }
        func empty(_ directory: URL) {
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
            for child in (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? [] {
                guard !spared.contains(child.standardizedFileURL.path) else { continue }
                let info = try? child.resourceValues(forKeys: Set(keys))
                guard let cutoff else { delete(child); continue }
                if info?.isDirectory == true, info?.isSymbolicLink != true {
                    empty(child)
                    if (try? manager.contentsOfDirectory(atPath: child.path))?.isEmpty == true { try? manager.removeItem(at: child) }
                } else if (info?.contentModificationDate ?? .distantFuture) < cutoff {
                    delete(child)
                }
            }
        }
        for url in urls {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue { empty(url) } else { delete(url) }
        }
        return failed
    }

    func reload() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false; hasLoadedUsage = true }
        do {
            let files = try await audio.storageFiles()
            snapshot = await reader.read(audioFiles: files, accountScope: accountScope())
        } catch {
            // Image usage remains useful when the audio index cannot be read.
            var result = await reader.read(audioFiles: [], accountScope: accountScope())
            result.partial = true
            result.unavailableCategories = [.musicCache, .downloads, .appData]
            snapshot = result
        }
    }
}

enum StorageCleanupAction: String, Identifiable {
    case allCaches
    case networkCache
    case temporaryFiles
    case musicCache
    case repairDownloads
    case optimizeDatabase
    case allDownloads
    var id: String { rawValue }

    var title: String {
        switch self {
        case .allCaches: String(localized: "清理所有可重建缓存？")
        case .networkCache: String(localized: "清理网络与图片缓存？")
        case .temporaryFiles: String(localized: "清理临时播放文件？")
        case .musicCache: String(localized: "清理歌曲缓存？")
        case .repairDownloads: String(localized: "修复下载存储？")
        case .optimizeDatabase: String(localized: "压缩本地数据库？")
        case .allDownloads: String(localized: "删除所有下载？")
        }
    }

    var confirmButtonTitle: String {
        switch self {
        case .allDownloads: String(localized: "删除所有下载")
        case .repairDownloads: String(localized: "修复")
        default: String(localized: "立即清理")
        }
    }

    var confirmationMessage: String {
        switch self {
        case .allCaches: String(localized: "将清除可重新生成的网络、图片和非活动临时文件，不会影响收藏、账号数据或播放队列。")
        case .networkCache: String(localized: "封面和网络响应会在之后使用时重新获取。")
        case .temporaryFiles: String(localized: "将清理自动混音分析、歌词附件等临时内容；正在使用的文件会保留或按需重新生成。")
        case .musicCache: String(localized: "将清除最近播放歌曲的本地缓存，不含已下载歌曲；之后播放时会重新获取。")
        case .repairDownloads: String(localized: "将清除缺失的下载记录与未登记的文件，不会删除正常下载。")
        case .optimizeDatabase: String(localized: "将回收已删除记录留下的空间，不会删除任何数据。")
        case .allDownloads: String(localized: "所有已下载歌曲和正在进行的下载任务都将从本机移除，此操作无法撤销。")
        }
    }
}

private struct StorageCleanupError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}
