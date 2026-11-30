import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageModel = StorageSpaceModel()
    @State private var pendingStorageDeletion: StorageItem?
    @State private var automaticCacheLimitMB: Int?
    @State private var showsDisclaimer = false
    @StateObject private var customSourcesPresentation = CustomSourcesPresentation()
    #if os(iOS)
    /// Edit mode for the whole Form; only the custom-source section turns it on, to reorder.
    @State private var editMode: EditMode = .inactive
    #endif
    #if DEBUG
    @State private var showsOnboardingPreview = false
    #endif

    /// iPhone presents settings in a sheet with its own stack; Mac and iPad
    /// show them in the main content column and push shared destinations.
    private enum SettingsPage: Hashable {
        case licenses
        case storage
    }

    private var usesMainColumn: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }

    var body: some View {
        settingsForm
            .accessibilityIdentifier("settingsForm")
            // The iPhone settings sheet is hosted by its own view
            // controller, so the root `.preferredColorScheme` (IOSMainWindow)
            // does not reach it live: switching the theme changed the pages
            // behind the sheet, but the sheet itself stayed on the scheme
            // it opened with until it was closed and reopened. Applying it
            // here makes the sheet own the override and follow theme
            // changes immediately. Harmless on Mac/iPad, where the window
            // already applies the same value.
            .preferredColorScheme(settings.appearance.colorScheme)
    }

    private var settingsForm: some View {
        Form {
            Group {
                MusicAccountsSection(presentation: accountsPresentation)
                #if DEBUG
                TemporarySettingsSection(showOnboarding: { showsOnboardingPreview = true })
                #endif
                #if os(macOS)

                AutoMixSettingsSection()
                #endif

                Section("音源") {
                    Toggle("官方源", isOn: $settings.enableOfficialSource)
                    Text("关闭后先走导入的自定义音源；自定义音源没有时，再用当前登录账号的平台源")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Text("VIP歌曲需官方会员")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }

                CustomSourcesSection(presentation: customSourcesPresentation)

                #if os(macOS)
                Section("外观") {
                    Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
                    if settings.showDesktopLyrics {
                        Toggle("桌面歌词水平居中", isOn: $settings.desktopLyricsCentered)
                    }
                    Text("在屏幕上悬浮显示当前歌词，可拖动调整位置")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                Section("主题模式") {
                    Picker("主题模式", selection: $settings.appearance) {
                        ForEach(AppAppearance.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                #if os(iOS)
                Section("播放") {
                    Toggle("允许与其他应用同时播放", isOn: $settings.allowMixWithOtherApps)
                    Text("开启后，打开其他应用的音频不会打断正在播放的歌曲。")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Toggle("自动续播", isOn: $settings.autoResumeAfterInterruption)
                    Text("开启后，被打断结束时自动继续播放。")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                Section("存储空间") {
                    SongCacheControls(automaticLimitMB: automaticCacheLimitMB)

                    NavigationLink(value: SettingsPage.storage) {
                        HStack {
                            Label("存储详情", systemImage: "internaldrive")
                            Spacer()
                            Text(storageModel.snapshot.map { ByteCountFormatter.string(fromByteCount: $0.appBytes, countStyle: .file) } ?? "—")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .pageFormNavigationRow()
                }

                #if os(macOS)
                Section("通用") {
                    NavigationLink(value: Destination.shortcuts) {
                        Label("快捷键", systemImage: "keyboard")
                    }
                    .pageFormNavigationRow()
                }
                #endif

                if account.provider == .netease { SyncSettingsSection() }

                if usesMainColumn {
                    AboutSections(licensesRoute: Destination.openSourceLicenses, showsDisclaimer: $showsDisclaimer)
                } else {
                    AboutSections(licensesRoute: SettingsPage.licenses, showsDisclaimer: $showsDisclaimer)
                }
            }
            .pageFormRows()
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
        // Host presentations on the Form, never on a Section: iOS dismisses them when the List re-renders.
        .modifier(MusicAccountsPresenter(presentation: accountsPresentation))
        .modifier(CustomSourcesPresenter(presentation: customSourcesPresentation))
        #if os(iOS)
        // Only while reordering custom sources: native grips, as in the play queue.
        .environment(\.editMode, $editMode)
        #endif
        .storageSpaceHost(model: storageModel, automaticLimitMB: $automaticCacheLimitMB)
        .sheet(isPresented: $showsDisclaimer) { DisclaimerView() }
        #if DEBUG
        .sheet(isPresented: $showsOnboardingPreview) {
            // Preview: never changes the accepted disclaimer version or completion state.
            OnboardingView(onDeclineDisclaimer: { showsOnboardingPreview = false },
                           onFinish: { showsOnboardingPreview = false })
        }
        #endif
        .navigationDestination(for: SettingsPage.self) { page in
            switch page {
            case .licenses:
                OpenSourceLicensesView()
            case .storage:
                // On iPhone the sheet's openDestination closes settings first.
                StorageSpaceDetailView(model: storageModel, pendingDeletion: $pendingStorageDeletion) {
                    openDestination(.downloaded)
                }
            }
        }
    }

}
