import SwiftUI

/// The song-cache switch and its size limit, kept inline in Settings.
/// Everything else about storage lives behind the storage detail page.
@MainActor
struct SongCacheControls: View {
    var automaticLimitMB: Int?
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        #if os(macOS)
        LabeledContent {
            Picker("歌曲缓存上限", selection: $settings.audioCacheLimit) {
                Text("512 MB").tag(Int64(512) << 20)
                Text("2 GB").tag(Int64(2) << 30)
                Text("8 GB").tag(Int64(8) << 30)
                Text("不限").tag(Int64(0))
            }
            .onChange(of: settings.audioCacheLimit) { _ in ButtonHaptics.tap() }
            .labelsHidden()
            .fixedSize()
        } label: {
            Label("歌曲缓存上限", systemImage: "slider.horizontal.3")
        }
        #else
        Toggle(isOn: $settings.enableAudioCache) {
            Label("歌曲缓存", systemImage: "slider.horizontal.3")
        }
        .onChange(of: settings.enableAudioCache) { _ in ButtonHaptics.tap() }
        if settings.enableAudioCache {
            Picker(selection: cacheLimitSelection) {
                if let automaticLimitMB {
                    Text("自动（\(formatStorageBytes(Int64(automaticLimitMB) * 1_000_000))）").tag(0)
                } else {
                    Text("自动").tag(0)
                }
                ForEach(manualCacheLimitsMB, id: \.self) { megabytes in
                    Text(formatStorageBytes(Int64(megabytes) * 1_000_000)).tag(megabytes)
                }
            } label: {
                Label("上限", systemImage: "arrow.up.to.line")
            }
            // Open tick, simultaneous so the menu still opens; selection
            // ticks in the binding setter above.
            .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
        }
        #endif
    }

    #if os(iOS)
    /// Tag 0 is the automatic limit; the rest are megabytes.
    private var cacheLimitSelection: Binding<Int> {
        Binding(get: { settings.audioCacheAutomatic ? 0 : settings.audioCacheSizeMB },
                set: { value in
                    ButtonHaptics.tap()
                    if value == 0 { settings.audioCacheAutomatic = true }
                    else { settings.audioCacheAutomatic = false; settings.audioCacheSizeMB = value }
                })
    }
    private var manualCacheLimitsMB: [Int] {
        var sizes = [500, 1_000, 2_000, 5_000, 10_000]
        // A size chosen on the old slider stays selectable until it is changed.
        if !settings.audioCacheAutomatic, !sizes.contains(settings.audioCacheSizeMB) {
            sizes.append(settings.audioCacheSizeMB)
            sizes.sort()
        }
        return sizes
    }
    #endif
}

private func formatStorageBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// The storage breakdown, opened from Settings > 存储空间 > 存储详情.
/// Upstream-style: overview, items, cache cleanup and destructive sections.
@MainActor
struct StorageSpaceDetailView: View {
    @ObservedObject var model: StorageSpaceModel
    let onManageDownloads: () -> Void

    var body: some View {
        List {
            overviewSection
            storageItemsSection
            cacheCleanupSection
            maintenanceSection
            destructiveSection
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .navigationTitle("存储空间")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .pageFormStyle()
        .nativeTabBarScrolling()
        .refreshable {
            await model.reload()
        }
        .toolbar {
            ToolbarItem(placement: refreshToolbarPlacement) {
                Button {
                    ButtonHaptics.tap()
                    Task { await model.reload() }
                } label: {
                    if model.isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(model.isLoading || model.isBusy)
                .accessibilityLabel("重新统计存储空间")
            }
        }
        .task {
            await model.reload()
        }
        .alert(
            "存储操作失败",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        model.errorMessage = nil
                    }
                }
            )
        ) {
            Button("确定", role: .cancel) {
                ButtonHaptics.tap()
                model.errorMessage = nil
            }
        } message: {
            Text(model.errorMessage ?? "未知错误")
        }
    }

    #if os(iOS)
    private var refreshToolbarPlacement: ToolbarItemPlacement { .topBarTrailing }
    #else
    private var refreshToolbarPlacement: ToolbarItemPlacement { .primaryAction }
    #endif

    private var overviewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "internaldrive.fill")
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Heartbeat 管理的内容")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        if model.hasLoadedUsage {
                            Text(formatStorageBytes(model.totalManagedBytes))
                                .font(.title2.weight(.semibold))
                                .contentTransition(.numericText())
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }

                deviceCapacityView
            }
            .padding(.vertical, 6)

            LabeledContent("可重新生成的缓存", value: formatStorageBytes(model.reclaimableCacheBytes))

            if let operationMessage = model.operationMessage {
                Label(operationMessage, systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if model.snapshot?.partial == true {
                Text("部分存储信息不可用")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("总览")
        } footer: {
            #if os(iOS)
            Text("统计包含下载、本地数据库、网络缓存、锁屏封面缓存和临时播放文件，不包含 App 本体与系统管理的其他空间。")
            #else
            Text("统计包含下载、本地数据库、网络缓存和临时播放文件，不包含 App 本体与系统管理的其他空间。")
            #endif
        }
    }

    @ViewBuilder
    private var deviceCapacityView: some View {
        if let total = model.deviceTotalBytes,
           let available = model.deviceAvailableBytes,
           total > 0 {
            let used = max(total - available, 0)

            ProgressView(
                value: Double(used),
                total: Double(total)
            )
            .tint(Theme.accent)

            HStack {
                Text("设备已使用 \(formatStorageBytes(used))")
                Spacer()
                Text("可用 \(formatStorageBytes(available))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var storageItemsSection: some View {
        Section("存储项目") {
            Button(action: { ButtonHaptics.tap(); onManageDownloads() }) {
                HStack {
                    storageUsageRow(
                        title: "下载与自动缓存",
                        subtitle: "\(model.downloadsSongCount) 首歌",
                        systemImage: "arrow.down.circle.fill",
                        byteCount: model.downloadsByteCount
                    )
                    DisclosureChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            storageUsageRow(
                title: "网络与图片缓存",
                subtitle: "封面与网络响应，可按需重新获取",
                systemImage: "photo.stack",
                byteCount: model.networkByteCount
            )

            #if os(iOS)
            if #available(iOS 26.0, *) {
                storageUsageRow(
                    title: "锁屏全屏封面",
                    subtitle: "iOS 26 全屏封面视频，可按需重新生成",
                    systemImage: "rectangle.inset.filled",
                    byteCount: model.lockScreenArtworkByteCount
                )
            }
            #endif

            storageUsageRow(
                title: "临时播放文件",
                subtitle: "歌词附件",
                systemImage: "waveform.path",
                byteCount: model.temporaryByteCount
            )

            storageUsageRow(
                title: "本地数据库",
                subtitle: "下载记录与自动缓存计数",
                systemImage: "cylinder.split.1x2",
                byteCount: model.databaseByteCount
            )
        }
    }

    private var cacheCleanupSection: some View {
        Section {
            cleanupButton(
                action: .allCaches,
                title: "清理所有可重建缓存",
                subtitle: "网络、图片、锁屏封面和非活动临时文件",
                systemImage: "eraser",
                byteCount: model.reclaimableCacheBytes
            )

            cleanupButton(
                action: .networkCache,
                title: "清理网络与图片缓存",
                subtitle: "之后浏览时会按需重新获取",
                systemImage: "photo.on.rectangle.angled",
                byteCount: model.networkCacheBytes
            )

            cleanupButton(
                action: .temporaryFiles,
                title: "清理临时播放文件",
                subtitle: "保留正在使用的文件",
                systemImage: "waveform",
                byteCount: model.temporaryFilesBytes
            )

            #if os(iOS)
            if #available(iOS 26.0, *) {
                cleanupButton(
                    action: .lockScreenArtwork,
                    title: "清理锁屏封面缓存",
                    subtitle: "正在锁屏上显示的封面不会被删除",
                    systemImage: "rectangle.inset.filled",
                    byteCount: model.lockScreenArtworkByteCount
                )
            }
            #endif

            cleanupButton(
                action: .musicCache,
                title: "清理歌曲缓存",
                subtitle: "最近播放的歌曲缓存",
                systemImage: "music.note",
                byteCount: model.musicCacheByteCount
            )
        } header: {
            Text("缓存清理")
        } footer: {
            Text("缓存清理不会删除已下载歌曲、收藏、账号信息或播放队列。正在使用的文件可能会被保留或立即重新生成。")
        }
    }

    /// 上游的 维护 section. Two of its three rows have Heartbeat
    /// equivalents: the download store self-heals on open, so the repair
    /// re-runs that healing and drops unretained records whose files are
    /// gone; the database is a plain SQLite file, so it takes a VACUUM.
    /// 上游的 third row, 重置自动缓存计数, has no equivalent here:
    /// Heartbeat caches every played song at once and evicts by file date,
    /// it never counts plays to decide what to cache.
    private var maintenanceSection: some View {
        Section {
            cleanupButton(
                action: .repairDownloads,
                title: "修复下载存储",
                subtitle: "清除缺失记录与未登记文件",
                systemImage: "wrench.and.screwdriver.fill",
                byteCount: nil
            )

            cleanupButton(
                action: .optimizeDatabase,
                title: "压缩本地数据库",
                subtitle: "回收已删除记录留下的空间",
                systemImage: "cylinder.split.1x2",
                byteCount: model.databaseByteCount
            )
        } header: {
            Text("维护")
        }
    }

    private var destructiveSection: some View {
        Section {
            Button(role: .destructive) {
                ButtonHaptics.tap()
                model.confirmation = .allDownloads
            } label: {
                operationLabel(
                    action: .allDownloads,
                    title: "删除所有下载",
                    subtitle: "同时取消正在进行的下载任务",
                    systemImage: "trash",
                    byteCount: model.downloadedBytes
                )
            }
            .disabled(
                model.isBusy
                    || (model.downloadedSongCount == 0 && !model.hasActiveDownloads)
            )
            .confirmationDialog(
                StorageCleanupAction.allDownloads.title,
                isPresented: confirmationIsPresented(for: .allDownloads),
                titleVisibility: .visible
            ) {
                Button(
                    StorageCleanupAction.allDownloads.confirmButtonTitle,
                    role: .destructive
                ) {
                    ButtonHaptics.tap()
                    Task { await model.perform(.allDownloads) }
                }
                Button("取消", role: .cancel) {ButtonHaptics.tap() }
            } message: {
                Text(StorageCleanupAction.allDownloads.confirmationMessage)
            }
        } header: {
            Text("危险操作")
        } footer: {
            Text("删除的歌曲文件无法恢复，但不会影响各平台的收藏和歌单。")
        }
    }

    private func storageUsageRow(
        title: String,
        subtitle: String,
        systemImage: String,
        byteCount: Int64?
    ) -> some View {
        LabeledContent {
            Text(byteCount.map(formatStorageBytes) ?? "—")
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(.tint)
            }
        }
    }

    private func cleanupButton(
        action: StorageCleanupAction,
        title: String,
        subtitle: String,
        systemImage: String,
        byteCount: Int64?
    ) -> some View {
        Button {
            ButtonHaptics.tap()
            model.confirmation = action
        } label: {
            operationLabel(
                action: action,
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                byteCount: byteCount
            )
        }
        .disabled(model.isBusy)
        .confirmationDialog(
            action.title,
            isPresented: confirmationIsPresented(for: action),
            titleVisibility: .visible
        ) {
            Button(
                action.confirmButtonTitle,
                role: .destructive
            ) {
                ButtonHaptics.tap()
                Task { await model.perform(action) }
            }
            Button("取消", role: .cancel) {ButtonHaptics.tap() }
        } message: {
            Text(action.confirmationMessage)
        }
    }

    private func operationLabel(
        action: StorageCleanupAction,
        title: String,
        subtitle: String,
        systemImage: String,
        byteCount: Int64?
    ) -> some View {
        HStack(spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: systemImage)
            }

            Spacer(minLength: 8)

            if model.activeOperation == action {
                ProgressView()
                    .controlSize(.small)
            } else if let byteCount {
                Text(formatStorageBytes(byteCount))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        }
        .contentShape(Rectangle())
    }

    private func confirmationIsPresented(
        for action: StorageCleanupAction
    ) -> Binding<Bool> {
        Binding(
            get: { model.confirmation == action },
            set: { isPresented in
                if !isPresented,
                   model.confirmation == action {
                    model.confirmation = nil
                }
            }
        )
    }
}

/// Keeps the storage snapshot fresh and enforces the song-cache limit when
/// the inline controls in Settings change. Hosted on the Settings Form.
@MainActor
private struct StorageSpaceHost: ViewModifier {
    @ObservedObject var model: StorageSpaceModel
    @Binding var automaticLimitMB: Int?
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task(id: scenePhase) {
                if scenePhase == .active, !model.isBusy {
                    await model.reload()
                }
            }
            #if os(macOS)
            .onChange(of: settings.audioCacheLimit) { _, _ in
                Task { await model.reload() }
            }
            #else
            .task(id: [settings.enableAudioCache ? (settings.audioCacheAutomatic ? -1 : settings.audioCacheSizeMB) : 0]) {
                guard settings.enableAudioCache else { await DownloadManager.shared.refreshCachedTracks(); return }
                let limit = await settings.effectiveAudioCacheSizeMB(refresh: true)
                automaticLimitMB = settings.audioCacheAutomatic ? limit : nil
                try? await AudioCache.shared.enforce(maximumSizeMB: limit)
                await DownloadManager.shared.refreshCachedTracks()
                await model.reload()
            }
            #endif
    }
}

extension View {
    func storageSpaceHost(model: StorageSpaceModel, automaticLimitMB: Binding<Int?>) -> some View {
        modifier(StorageSpaceHost(model: model, automaticLimitMB: automaticLimitMB))
    }
}
