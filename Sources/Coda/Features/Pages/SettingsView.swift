import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageModel = StorageSpaceModel()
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
        #if os(iOS)
        case playbackAudio
        case playerAppearance
        case skylineLyrics
        #endif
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
            .preferredColorScheme(settings.appearance.preferredColorScheme)
            #if os(iOS)
            // The modifier above still doesn't reliably *clear* the
            // override when the value goes back to `nil` (follow system):
            // switching from a fixed theme to follow-system leaves the
            // sheet on the scheme it opened with. Same class of bug as
            // macOS #94, where the native chrome is driven via
            // `NSApp.appearance` instead — so drive the sheet host's
            // `overrideUserInterfaceStyle` explicitly as well. The two
            // agree on the value, so they can't fight; this one just
            // guarantees the reset to `.unspecified` actually lands.
            .background {
                SettingsAppearanceOverride(colorScheme: settings.appearance.preferredColorScheme)
            }
            #endif
    }

    private var settingsForm: some View {
        Form {
            Group {
                MusicAccountsSection(presentation: accountsPresentation)
                #if DEBUG
                TemporarySettingsSection(showOnboarding: { showsOnboardingPreview = true })
                #endif

                CustomSourcesSection(presentation: customSourcesPresentation)

                #if os(macOS)
                Section("外观") {
                    Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
                    .onChange(of: settings.showDesktopLyrics) { _ in ButtonHaptics.tap() }
                    if settings.showDesktopLyrics {
                        Toggle("桌面歌词水平居中", isOn: $settings.desktopLyricsCentered)
                        .onChange(of: settings.desktopLyricsCentered) { _ in ButtonHaptics.tap() }
                    }
                    Text("在屏幕上悬浮显示当前歌词，可拖动调整位置")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                #if os(iOS)
                Section("播放") {
                    NavigationLink(value: SettingsPage.playbackAudio) {
                        Label("播放与音频", systemImage: "speaker.wave.2")
                    }
                    .pageFormNavigationRow()
                    NavigationLink(value: SettingsPage.playerAppearance) {
                        Label("播放器界面", systemImage: "paintbrush")
                    }
                    .pageFormNavigationRow()
                    NavigationLink(value: SettingsPage.skylineLyrics) {
                        Label("全屏天际歌词", systemImage: "rectangle.landscape.rotate")
                    }
                    .pageFormNavigationRow()
                }
                #endif

                Section {
                    Picker(selection: $settings.appearance) {
                        ForEach(AppAppearance.allCases) { mode in
                            // Text only: a Label option would also show its
                            // icon next to the selected value on the right.
                            Text(mode.title)
                                .tag(mode)
                        }
                    } label: {
                        Label("主题", systemImage: "circle.lefthalf.filled")
                    }
                    // Open tick: simultaneous, so the tap still reaches the
                    // picker and its menu opens; selection ticks via onChange
                    // (re-picking the current mode only ticks on open).
                    .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
                    .onChange(of: settings.appearance) { _ in ButtonHaptics.tap() }
                    #if os(iOS)
                    Toggle(isOn: $settings.splashCoverWallEnabled) {
                        Label("开屏封面墙", systemImage: "photo.on.rectangle.angled")
                    }
                    .onChange(of: settings.splashCoverWallEnabled) { _ in ButtonHaptics.tap() }
                    Picker(selection: $settings.splashStyle) {
                        ForEach(SplashStyle.allCases) { style in
                            Text(style.title)
                                .tag(style)
                        }
                    } label: {
                        Label("开屏样式", systemImage: "photo.stack")
                    }
                    .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
                    .onChange(of: settings.splashStyle) { _ in ButtonHaptics.tap() }
                    #endif
                } header: {
                    #if os(iOS)
                    Text("外观")
                    #else
                    Text("主题模式")
                    #endif
                }

                Section("存储空间") {
                    SongCacheControls(automaticLimitMB: automaticCacheLimitMB)

                    NavigationLink(value: SettingsPage.storage) {
                        HStack {
                            Label("存储详情", systemImage: "internaldrive")
                            Spacer()
                            Text(storageModel.snapshot.map { _ in ByteCountFormatter.string(fromByteCount: storageModel.totalManagedBytes, countStyle: .file) } ?? "—")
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
            // Push haptic lives here, not on the rows: a tap gesture on a
            // NavigationLink inside a Form swallows the list-row selection
            // that drives the push, so the rows must stay gesture-free
            // (the settings sheet stack has no path-depth observer like
            // the main tab stacks). Returning from a deeper page re-fires
            // onAppear, which doubles as the back-tap tick.
            switch page {
            case .licenses:
                OpenSourceLicensesView()
                    .onAppear { ButtonHaptics.tap() }
            case .storage:
                // On iPhone the sheet's openDestination closes settings first.
                StorageSpaceDetailView(model: storageModel) {
                    openDestination(.downloaded)
                }
                .onAppear { ButtonHaptics.tap() }
            #if os(iOS)
            case .playbackAudio:
                PlaybackAudioSettingsView()
                    .onAppear { ButtonHaptics.tap() }
            case .playerAppearance:
                PlayerAppearanceSettingsView()
                    .onAppear { ButtonHaptics.tap() }
            case .skylineLyrics:
                SkylineLyricsSettingsView()
                    .onAppear { ButtonHaptics.tap() }
            #endif
            }
        }
    }

}

#if os(iOS)
/// Drives the Settings sheet host's `overrideUserInterfaceStyle` directly.
/// SwiftUI's `.preferredColorScheme` doesn't reliably clear the override
/// when the value goes back to `nil` (follow system) inside a presented
/// sheet, so the sheet keeps the scheme it opened with. Setting the style
/// on the hosting-controller chain explicitly makes every transition take
/// effect live, including back to follow-system (`.unspecified`).
private struct SettingsAppearanceOverride: UIViewControllerRepresentable {
    var colorScheme: ColorScheme?

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        let style: UIUserInterfaceStyle
        if colorScheme == .light {
            style = .light
        } else if colorScheme == .dark {
            style = .dark
        } else {
            style = .unspecified
        }
        // The representable's controller is a child of the sheet's page
        // host; walk up to the presented controller so the whole sheet,
        // navigation bar included, follows the setting. A presented
        // controller has no `parent`, so the walk stops at the sheet host
        // and never reaches the app's main window.
        var controller: UIViewController? = uiViewController.parent ?? uiViewController
        while let current = controller {
            current.overrideUserInterfaceStyle = style
            controller = current.parent
        }
    }
}
#endif
