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
        let lockScreenArtwork = [AppDataLocation(kind: .lockScreenArtwork, url: CodaPaths.lockScreenArtworks)]
        #else
        let temporary: [AppDataLocation] = []
        let lockScreenArtwork: [AppDataLocation] = []
        #endif
        return temporary + lockScreenArtwork
            + at(.library, support, "playlists", "platform-catalog.json")
            + at(.networkCache, network, "Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData")
            + at(.diagnostics, support, "Diagnostics", "seamtraces", "taps")
            + at(.offlineIndex, support, "Offline")
            + at(.account, support, "cookies.json", "account-snapshot.json", "device-id")
            + [AppDataLocation(kind: .application, url: Bundle.main.bundleURL)]
    }

    /// Files written this recently may belong to a song that is playing, so
    /// the song-cache clear leaves them for the next time. Only the Qishui
    /// song-cache clear still uses this window; the temp clear has its own
    /// much shorter one below, because ten minutes kept every file from a
    /// playback session and the button could not clean anything right
    /// after playing.
    static let inUseWindow: TimeInterval = 10 * 60

    /// The temp clear keeps files touched this recently. A download
    /// write in flight keeps updating its mtime, so anything older
    /// is not being written right now and is safe to delete.
    static let tempInUseWindow: TimeInterval = 60

    var isBusy: Bool { activeOperation != nil }

    // MARK: - usage, mapped onto Heartbeat's snapshot

    /// Downloaded songs plus auto-cached played songs: both are songs on
    /// disk, which is what 上游的 "下载与自动缓存" row counts.
    var downloadsBytes: Int64 {
        guard let snapshot else { return 0 }
        return snapshot[.downloads] + snapshot[.musicCache]
    }

    /// URLCache files plus the image cache: 上游的 "网络与图片缓存"
    /// clears both together, so they are measured together too.
    var networkCacheBytes: Int64 {
        guard let snapshot else { return 0 }
        return (snapshot.appData[.networkCache] ?? 0) + snapshot[.imageCache]
    }

    var temporaryFilesBytes: Int64 {
        snapshot?.appData[.temporary] ?? 0
    }

    /// The iOS 26 Lock Screen fullscreen-artwork videos. Zero on macOS,
    /// where the feature does not exist.
    var lockScreenArtworkBytes: Int64 {
        snapshot?.appData[.lockScreenArtwork] ?? 0
    }

    /// The download index (index.sqlite + metadata), 上游的 "本地数据库".
    var databaseBytes: Int64 {
        snapshot?.appData[.offlineIndex] ?? 0
    }

    var totalManagedBytes: Int64 {
        downloadsBytes + networkCacheBytes + temporaryFilesBytes + databaseBytes + lockScreenArtworkBytes
    }

    var reclaimableCacheBytes: Int64 {
        networkCacheBytes + temporaryFilesBytes + lockScreenArtworkBytes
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

    var lockScreenArtworkByteCount: Int64? {
        guard let snapshot, !snapshot.unavailableCategories.contains(.appData) else { return nil }
        return lockScreenArtworkBytes
    }

    var databaseByteCount: Int64? {
        guard let snapshot, !snapshot.unavailableCategories.contains(.appData) else { return nil }
        return databaseBytes
    }

    func perform(_ action: StorageCleanupAction) async {
        guard activeOperation == nil else { return }
        activeOperation = action
        operationMessage = nil
        defer { activeOperation = nil }
        // Bytes the clear calls actually deleted. The message is
        // computed after the reload below, but NOT from the snapshot
        // delta between clear and reload: caches regrow in between,
        // so the delta under-reports — and a zero or negative delta
        // used to be reported as "still in use, kept" even when files
        // had just been deleted. The temp clear keeps recently
        // touched files and the lock-screen clear spares the video on
        // screen, so those are already reflected in what the clear
        // calls return.
        var cleanedBytes: Int64?
        do {
            switch action {
            case .allCaches:
                let network = try await clearNetworkAndImageCaches()
                let temporary = try await clearTemporaryFiles()
                let lockScreen = try await clearLockScreenArtwork()
                cleanedBytes = network + temporary + lockScreen
            case .networkCache:
                cleanedBytes = try await clearNetworkAndImageCaches()
            case .temporaryFiles:
                let keptBytes = temporaryFilesBytes
                let deleted = try await clearTemporaryFiles()
                operationMessage = deleted > 0
                    ? String(localized: "已清理 \(ByteCountFormatter.string(fromByteCount: deleted, countStyle: .file)) 临时文件")
                    : keptBytes > 0
                        ? String(localized: "没有清理到临时文件，\(ByteCountFormatter.string(fromByteCount: keptBytes, countStyle: .file)) 正在使用，已保留")
                        : String(localized: "没有可清理的临时文件")
            case .lockScreenArtwork:
                cleanedBytes = try await clearLockScreenArtwork()
            case .musicCache:
                cleanedBytes = try await clearMusicCache()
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
            // The byte-reporting actions get their message here, from
            // what the clear calls actually deleted. The other actions
            // already set theirs above.
            if operationMessage == nil, let cleaned = cleanedBytes {
                switch action {
                case .allCaches:
                    operationMessage = cleaned > 0
                        ? String(localized: "已清理 \(ByteCountFormatter.string(fromByteCount: cleaned, countStyle: .file))")
                        : String(localized: "没有可清理的缓存")
                case .networkCache:
                    operationMessage = cleaned > 0
                        ? String(localized: "已清理 \(ByteCountFormatter.string(fromByteCount: cleaned, countStyle: .file)) 网络与图片缓存")
                        : String(localized: "没有可清理的网络与图片缓存")
                case .lockScreenArtwork:
                    operationMessage = cleaned > 0
                        ? String(localized: "已清理 \(ByteCountFormatter.string(fromByteCount: cleaned, countStyle: .file)) 锁屏封面缓存")
                        : String(localized: "没有可清理的锁屏封面缓存")
                case .musicCache:
                    operationMessage = cleaned > 0
                        ? String(localized: "已清理 \(ByteCountFormatter.string(fromByteCount: cleaned, countStyle: .file)) 歌曲缓存")
                        : String(localized: "没有可清理的歌曲缓存")
                default:
                    break
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            await reload()
        }
    }

    /// network-cache clear: the URLCache entries and files, plus the
    /// image cache (Heartbeat's artwork cache). The song cache and downloads
    /// are deliberately untouched here; they belong to the downloads row.
    /// Returns the bytes actually deleted, measured around the clear.
    private func clearNetworkAndImageCaches() async throws -> Int64 {
        let networkDeleted = try await clearKind(.networkCache)
        let imagesBefore = Self.allocatedSize(ofDirectory: images.directory)
        try await images.clear()
        let imagesAfter = Self.allocatedSize(ofDirectory: images.directory)
        return networkDeleted + max(0, imagesBefore - imagesAfter)
    }

    /// temporary-files clear: the tmp folder (keeping files touched in the
    /// last minute and the Qishui audio folder). Returns the bytes
    /// actually deleted, so the message reports the real result.
    private func clearTemporaryFiles() async throws -> Int64 {
        try await clearKind(.temporary)
    }

    /// Lock Screen fullscreen-artwork clear: the cached videos, except the
    /// one currently showing on the Lock Screen (the store spares it, so
    /// clearing never drops the video that is playing). No-op on macOS
    /// and below iOS 26, where the feature does not exist.
    /// Returns the bytes actually deleted.
    private func clearLockScreenArtwork() async throws -> Int64 {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            return await LockScreenArtworkStore.shared.clearCache()
        }
        #endif
        return 0
    }

    /// The song cache is not part of cleanup set — auto-cache
    /// lives in Downloads — but Heartbeat stores it separately, so it gets
    /// its own button. Removes the player cache plus decrypted Qishui audio
    /// older than the in-use window, then refreshes the cached-track list.
    /// Returns the bytes actually deleted, measured around the clear.
    private func clearMusicCache() async throws -> Int64 {
        do {
            #if os(macOS)
            let before = await EngineAudioCache.shared.totalUsageBytes()
            await EngineAudioCache.shared.removeAll()
            let audioDeleted = max(0, before - (await EngineAudioCache.shared.totalUsageBytes()))
            #else
            let before = Self.allocatedSize(ofDirectory: AudioCache.shared.directory)
            try await AudioCache.shared.clear()
            let audioDeleted = max(0, before - Self.allocatedSize(ofDirectory: AudioCache.shared.directory))
            #endif
            let cutoff = Date().addingTimeInterval(-Self.inUseWindow)
            let (failed, qishuiDeleted) = await Task.detached(priority: .userInitiated) {
                Self.remove([QishuiAudio.directory], keepingModifiedAfter: cutoff)
            }.value
            if failed { throw StorageCleanupError(message: String(localized: "部分数据未能删除")) }
            await DownloadManager.shared.refreshCachedTracks()
            return audioDeleted + qishuiDeleted
        } catch let error as StorageCleanupError {
            throw error
        } catch {
            throw StorageCleanupError(message: String(localized: "缓存清除失败"))
        }
    }

    /// Deletes one rebuildable kind of app data. Folders are emptied rather
    /// than removed, so stores that created them at launch keep writing.
    /// Returns the bytes actually deleted.
    private func clearKind(_ kind: AppDataKind) async throws -> Int64 {
        if kind == .networkCache { URLCache.shared.removeAllCachedResponses() }
        let urls = Self.appDataLocations.filter { $0.kind == kind }.map(\.url)
        let keepAfter: Date? = kind == .temporary ? Date().addingTimeInterval(-Self.tempInUseWindow) : nil
        let (failed, deletedBytes) = await Task.detached(priority: .userInitiated) {
            Self.remove(urls, keepingModifiedAfter: keepAfter, sparing: kind == .temporary ? [QishuiAudio.directory] : [])
        }.value
        if failed { throw StorageCleanupError(message: String(localized: "部分数据未能删除")) }
        return deletedBytes
    }

    /// Empties folders and removes files. With a cutoff, recently written
    /// files are kept, and folders are entered rather than removed whole.
    /// Returns whether anything failed, and the bytes actually deleted
    /// (allocated size, the same measure the storage page shows).
    nonisolated static func remove(_ urls: [URL], keepingModifiedAfter cutoff: Date? = nil, sparing: [URL] = []) -> (failed: Bool, deletedBytes: Int64) {
        let manager = FileManager.default
        let spared = Set(sparing.map(\.standardizedFileURL.path))
        var failed = false
        var deletedBytes: Int64 = 0
        func size(of url: URL) -> Int64 {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
            if !isDirectory.boolValue {
                return Self.allocatedSize(of: url)
            }
            var total: Int64 = 0
            guard let enumerator = manager.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [], errorHandler: nil) else { return total }
            for case let file as URL in enumerator {
                if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
                total += Self.allocatedSize(of: file)
            }
            return total
        }
        func delete(_ target: URL) {
            let bytes = size(of: target)
            do {
                try manager.removeItem(at: target)
                deletedBytes += bytes
            } catch {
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
        return (failed, deletedBytes)
    }

    /// One file's allocated size, the same measure the storage reader
    /// shows, so a clear reports the same number the row drops by.
    nonisolated private static func allocatedSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        let values = try? url.resourceValues(forKeys: keys)
        return Int64(max(0, values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? values?.fileSize ?? 0))
    }

    /// Allocated bytes under a file or directory (0 when it does not
    /// exist), the same measure the storage reader shows. Used to
    /// measure what a clear actually removed, around the clear itself.
    nonisolated static func allocatedSize(ofDirectory url: URL) -> Int64 {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue { return allocatedSize(of: url) }
        var total: Int64 = 0
        guard let enumerator = manager.enumerator(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [], errorHandler: nil
        ) else { return total }
        for case let file as URL in enumerator {
            if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            total += allocatedSize(of: file)
        }
        return total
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
    case lockScreenArtwork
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
        case .lockScreenArtwork: String(localized: "清理锁屏封面缓存？")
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
        case .allCaches:
            #if os(iOS)
            String(localized: "将清除可重新生成的网络、图片、锁屏封面和非活动临时文件，不会影响收藏、账号数据或播放队列。")
            #else
            String(localized: "将清除可重新生成的网络、图片和非活动临时文件，不会影响收藏、账号数据或播放队列。")
            #endif
        case .networkCache: String(localized: "封面和网络响应会在之后使用时重新获取。")
        case .temporaryFiles: String(localized: "将清理歌词附件等临时内容；正在使用的文件会保留或按需重新生成。")
        case .lockScreenArtwork: String(localized: "将删除已缓存的锁屏全屏封面视频，之后播放时会按需重新生成；正在锁屏上显示的封面不会被删除。")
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
