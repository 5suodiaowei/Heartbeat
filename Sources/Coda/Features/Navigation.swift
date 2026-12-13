import Combine
import SwiftUI

extension Notification.Name {
    static let showDownloadedMusic = Notification.Name("Coda.showDownloadedMusic")
    static let showSettings = Notification.Name("Coda.showSettings")
}

private struct OpenLoginKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

private struct PopDestinationKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

private struct OpenDestinationKey: EnvironmentKey {
    static let defaultValue: (Destination) -> Void = { _ in }
}

/// Switch to a tab's root, like tapping the tab bar: the tab replaces the
/// current page instead of pushing onto the current tab's navigation path
/// (what `openDestination` does). Owned by the window that owns the tabs
/// (IOSMainWindow on iPhone, MainWindow in compact windows); the default
/// is a no-op so pages that read it outside a tab window stay safe.
private struct SwitchTabKey: EnvironmentKey {
    static let defaultValue: (IOSTab) -> Void = { _ in }
}

/// The tab whose navigation stack the reading page lives in, set by the
/// window that owns the tabs (per stack on iPhone, so a covered tab's
/// pages still read their own tab). Lets a pushed page that no tab or
/// section item represents (a playlist or album detail) still light
/// the bottom row's icon for the tab it was opened from. Nil outside a
/// tab window.
private struct CurrentTabKey: EnvironmentKey {
    static let defaultValue: IOSTab? = nil
}

/// How many times the tab owning this stack has been re-tapped while
/// already selected, counted by the window that owns the tabs. The tab
/// roots' scroll views watch it to scroll back to the top, the system
/// TabView re-select behaviour the custom bottom bar has to reproduce
/// itself. Zero outside a tab window (and on stacks never re-tapped).
private struct TabReselectCountKey: EnvironmentKey {
    static let defaultValue = 0
}

/// The account split menu (avatar circle beside the tab bar) is
/// open. Set by the shell that owns the menu; pages read it to
/// hide the system tab bar while it is open, so only the split
/// cluster and the menu sit at the bottom. False outside a tab
/// window.
private struct AccountMenuOpenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var popDestination: (() -> Void)? {
        get { self[PopDestinationKey.self] }
        set { self[PopDestinationKey.self] = newValue }
    }

    var openLogin: () -> Void {
        get { self[OpenLoginKey.self] }
        set { self[OpenLoginKey.self] = newValue }
    }

    var openDestination: (Destination) -> Void {
        get { self[OpenDestinationKey.self] }
        set { self[OpenDestinationKey.self] = newValue }
    }

    var switchTab: (IOSTab) -> Void {
        get { self[SwitchTabKey.self] }
        set { self[SwitchTabKey.self] = newValue }
    }

    var currentTab: IOSTab? {
        get { self[CurrentTabKey.self] }
        set { self[CurrentTabKey.self] = newValue }
    }

    var tabReselectCount: Int {
        get { self[TabReselectCountKey.self] }
        set { self[TabReselectCountKey.self] = newValue }
    }

    var accountMenuOpen: Bool {
        get { self[AccountMenuOpenKey.self] }
        set { self[AccountMenuOpenKey.self] = newValue }
    }
}

struct PlayerChromeModifier: ViewModifier {
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    @EnvironmentObject private var player: PlayerService
    let geometry: MainColumnGeometry

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            .overlay(alignment: .bottomTrailing) {
                if !compactWindowLayout { MainColumnPlayerBar(geometry: geometry) }
            }
            #endif
            .overlay(alignment: .trailing) {
                rightPanel
            }
            .animation(AppAnimation.standard, value: player.activePanel)
    }

    @ViewBuilder
    private var rightPanel: some View {
        if let panel = player.activePanel {
            Group {
                switch panel {
                case .lyrics:
                    LyricsPanel()
                case .queue:
                    QueuePanel()
                }
            }
            .padding(.top, 12)
            .padding(.bottom, Theme.Layout.playerChromeClearance + 10)
            .padding(.trailing, 16)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }
}

#if os(macOS)
private struct MainColumnPlayerBar: View {
    @ObservedObject var geometry: MainColumnGeometry

    var body: some View {
        if geometry.layout.width > 0 {
            PlayerBar().frame(width: geometry.layout.width)
        }
    }
}

#endif

enum SidebarItem: Hashable {
    case downloaded
    case home
    case fm
    case search
    case account
    case settings
    case likedSongs
    case daily
    case recents
    case collections
    case cloud
    case playlist(Int)
}

enum Destination: Hashable {
    case sidebar(SidebarItem)
    case downloaded, downloadTasks
    case openSourceLicenses
    #if os(macOS)
    case shortcuts
    #endif
    case playlist(Int)
    case radarPlaylist(Int)
    case album(Int)
    case artist(Int, String?)
    case user(Int)
    case artistSection(Int, ArtistSection)
    case daily
    case toplists
    case newAlbums
    case recommendedArtists
    case homeRecommendation(HomeRecommendationPage)
    case recents
    case playRanking
    case collections
    case librarySection(LibrarySection)
    case cloud
    case search(String)
    case qqBrowse(QQMusicBrowseKind)
    case exploreCategory(String)
    case podcasts
    case podcast(Podcast)
    case podcastCategory(PodcastCategory)
    case podcastProgram(PodcastProgram)
    case songRecognition
    case listenTogether
}

extension Destination {
    /// Only an explicit sidebar route replaces the selected root. Page links
    /// keep their own history, even when the sidebar has an equivalent entry.
    var sidebarRoot: SidebarItem? {
        guard case .sidebar(let item) = self else { return nil }
        return item
    }
}

extension Array where Element == Destination {
    mutating func appendIfNotCurrent(_ destination: Destination) {
        guard last != destination else { return }
        append(destination)
    }
}

/// Hides the system tab bar while the account split menu is
/// open, so only the split cluster and the menu sit at the
/// bottom. Applied only in the open state: the closed state
/// must not force `.automatic` over a page's own tab-bar
/// visibility (landscape pages hide it themselves).
struct AccountMenuTabBarHidden: ViewModifier {
    let isOpen: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if isOpen {
            content.toolbar(.hidden, for: .tabBar)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Registers all shared navigation destinations on a stack.
struct DestinationsModifier: ViewModifier {
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    @Environment(\.accountMenuOpen) private var accountMenuOpen
    @EnvironmentObject private var account: AccountStore
    #if os(iOS)
    @Environment(\.sceneScrollPage) private var scrollPage
    @Environment(\.mainColumnGeometry) private var mainColumnGeometry
    @Environment(\.iPadChrome) private var iPadChrome
    #endif

    func body(content: Content) -> some View {
        content.navigationDestination(for: Destination.self) { destination in
            sizedDestinationView(for: destination)
                .id(destination)
                #if os(iOS)
                .environment(\.sceneScrollPage, .init(section: scrollPage?.section ?? .home,
                                                    path: [destination]))
                #endif
                .playerContentInset()
                .appNavigationBarBackground()
                // The account menu takes over the bottom chrome:
                // the system tab bar hides behind it on pushed
                // pages too, not just the tab roots. Only applied
                // while open, so landscape pages keep their own
                // tab-bar visibility the rest of the time.
                .modifier(AccountMenuTabBarHidden(isOpen: accountMenuOpen))
        }
    }

    @ViewBuilder
    private func sizedDestinationView(for destination: Destination) -> some View {
        if compactWindowLayout {
            destinationView(for: destination)
                .navigationBarBackButtonHidden(false)
        } else {
        #if os(iOS)
        if let mainColumnGeometry, iPadChrome == .legacy {
            destinationView(for: destination)
                .iPadDestinationBackButton()
                .legacyIPadContentClearance(geometry: mainColumnGeometry)
        } else if let mainColumnGeometry {
            // Pushed pages need their own subscription: NavigationStack can
            // retain the environment captured when the destination was pushed.
            IPadDetailColumnContent(geometry: mainColumnGeometry) {
                destinationView(for: destination)
                    .iPadDestinationBackButton()
            }
        } else {
            destinationView(for: destination)
                .iPadDestinationBackButton()
        }
        #else
        destinationView(for: destination)
            .navigationBarBackButtonHidden(true)
            .safeAreaInset(edge: .top, alignment: .leading, spacing: 12) {
                DesktopDestinationBackButton()
                    .padding(.leading, 20)
            }
            .desktopContentClearance()
        #endif
        }
    }

    @ViewBuilder
    private func destinationView(for destination: Destination) -> some View {
        switch destination {
        case .sidebar(let item):
            SidebarDestinationView(item: item)
        case .downloaded:
            DownloadedMusicView()
        case .downloadTasks:
            DownloadTasksView()
        case .openSourceLicenses:
            OpenSourceLicensesView()
        #if os(macOS)
        case .shortcuts:
            ShortcutSettingsView()
        #endif
        case .playlist(let id):
            PlaylistDetailView(playlistID: id, isLikedList: id == account.likedSongsPlaylist?.id)
        case .radarPlaylist(let id):
            PlaylistDetailView(playlistID: id, recommendationContext: .radar)
        case .album(let id):
            AlbumDetailView(albumID: id)
        case .artist(let id, let seedName):
            ArtistDetailView(artistID: id, seedName: seedName)
        case .user(let id):
            UserProfilePageView(userID: id)
        case .artistSection(let id, let section):
            ArtistSectionView(artistID: id, section: section)
        case .daily:
            DailySongsView()
        case .toplists:
            ToplistsView()
        case .newAlbums:
            HomeBrowseView(kind: .albums)
        case .recommendedArtists:
            HomeBrowseView(kind: .artists)
        case .homeRecommendation(let page):
            HomeRecommendationPageView(page: page)
        case .recents:
            RecentsView()
        case .playRanking:
            AccountDetailsView(rankingOnly: true)
        case .collections:
            CollectionsView()
        case .librarySection(let section):
            LibrarySectionView(section: section)
        case .cloud:
            CloudView()
        case .search(let query):
            // 跟 tab 里的搜索页一样挂 .id：换平台/账号时重建，作用域回到“综合”，
            // 不然换平台后作用域可能卡在新平台不支持的值上。
            SearchView(query: query).id(account.sessionRevision)
        case .qqBrowse(let kind):
            QQMusicBrowseView(kind: kind)
        case .exploreCategory(let category):
            ExploreCategoryView(category: category)
        case .podcasts:
            PodcastHomeView()
        case .podcast(let podcast):
            PodcastDetailView(podcast: podcast)
        case .podcastCategory(let category):
            PodcastCategoryView(category: category)
        case .podcastProgram(let program):
            PodcastProgramDetailView(program: program)
        case .songRecognition:
            #if os(iOS)
            SongRecognitionView()
            #else
            EmptyView()
            #endif
        case .listenTogether:
            #if os(iOS)
            ListenTogetherView()
            #else
            EmptyView()
            #endif
        }
    }
}

extension View {
    func desktopContentClearance() -> some View {
        #if os(macOS)
        modifier(DesktopContentClearance())
        #else
        self
        #endif
    }

    /// Legacy iPad's canvas owns the shared top edge beside the sidebar.
    func pageHeaderTopPadding(_ defaultPadding: CGFloat) -> some View {
        #if os(iOS)
        modifier(PageHeaderTopPadding(defaultPadding: defaultPadding))
        #else
        // Desktop's shared column owns the first content edge.
        self
        #endif
    }

    func legacyIPadContentClearance(geometry: MainColumnGeometry) -> some View {
        #if os(iOS)
        modifier(LegacyIPadContentClearance(geometry: geometry))
        #else
        self
        #endif
    }

    @ViewBuilder
    fileprivate func iPadDestinationBackButton() -> some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            safeAreaInset(edge: .top, alignment: .leading, spacing: 12) {
                IPadDestinationBackButton()
                    .padding(.leading, 20)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }

    func playerChrome(geometry: MainColumnGeometry) -> some View {
        modifier(PlayerChromeModifier(geometry: geometry))
    }

    /// Reserve the dock inside each destination; a split-view-level inset can
    /// be lost on pushes on iPadOS 16. Keep the scroll viewport full-height so
    /// the translucent dock can blur the content passing behind it.
    @ViewBuilder
    func playerContentInset() -> some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            modifier(IPadPlayerContentInset())
        } else {
            self
        }
        #else
        // The macOS floating bar and legacy iPhone chrome use explicit trailing
        // PlayerClearanceSpacer content instead.
        self
        #endif
    }

    func appDestinations() -> some View {
        appNavigationBarBackground()
            .modifier(DestinationsModifier())
    }
}

#if os(iOS)
private struct PageHeaderTopPadding: ViewModifier {
    var phoneLayout = PhonePageLayout()
    let defaultPadding: CGFloat
    @Environment(\.iPadChrome) private var chrome

    func body(content: Content) -> some View {
        content.padding(.top, UIDevice.current.userInterfaceIdiom == .pad && !phoneLayout.isEnabled && chrome == .legacy
                        ? 0 : defaultPadding)
    }
}

private struct IPadPlayerContentInset: ViewModifier {
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    @Environment(\.iPadChrome) private var chrome

    @ViewBuilder
    func body(content: Content) -> some View {
        if compactWindowLayout {
            content
        } else if chrome == .legacy {
            content.padding(.bottom, Theme.Layout.iPadPlayerChromeClearance)
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: Theme.Layout.iPadPlayerChromeClearance)
            }
        }
    }
}

/// Apply to every navigation destination, rather than to NavigationStack:
/// iPadOS 16 does not reliably forward stack-level safe areas after pushes.
private struct LegacyIPadContentClearance: ViewModifier {
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    @ObservedObject var geometry: MainColumnGeometry
    @Environment(\.iPadChrome) private var chrome
    @Environment(\.legacyIPadSystemInsets) private var systemInsets
    @Environment(\.legacyIPadKeyboardOverlap) private var keyboardOverlap

    @ViewBuilder
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad, chrome == .legacy, !compactWindowLayout {
            content
                .environment(\.musicLibraryContentWidth, geometry.layout.width)
                // Explicit proposals avoid iPadOS 16 centering the search
                // header above the window when nested safe-area insets shrink.
                .padding(.top, systemInsets.top + SidebarLayout.outerInset)
                .padding(.bottom, systemInsets.bottom + keyboardOverlap)
                .padding(.leading, geometry.layout.leadingInset)
                .background(LegacyIPadHostingSafeAreaProbe())
        } else {
            content
        }
    }
}

/// A compact floating control shares the sidebar and player surface on pushed pages.
private struct IPadDestinationBackButton: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.popDestination) private var popDestination

    var body: some View {
        Button {
            ButtonHaptics.tap()
            if let popDestination { popDestination() }
            else { dismiss() }
        } label: {
            Image(systemName: "chevron.backward")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        .modifier(IPadFloatingSurface())
        .accessibilityLabel("返回")
        .accessibilityIdentifier("iPad.destination.back")
    }
}

#endif

/// The two playback facts page chrome depends on. Observing PlayerService
/// itself would rebuild every page's spacer and toolbar on each progress tick.
@MainActor
final class PlayerChromeState: ObservableObject {
    static let shared = PlayerChromeState()
    @Published private(set) var hasCurrentTrack: Bool
    @Published private(set) var showNowPlaying: Bool

    private init() {
        let player = PlayerService.shared
        hasCurrentTrack = player.hasCurrentTrack
        showNowPlaying = player.showNowPlaying
        player.$currentTrack.map { $0 != nil }.removeDuplicates()
            .assign(to: &$hasCurrentTrack)
        player.$showNowPlaying.removeDuplicates()
            .assign(to: &$showNowPlaying)
    }
}

/// Trailing spacer for scrollable pages so the last row clears the
/// floating player bar.
struct PlayerClearanceSpacer: View {
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    var body: some View {
        Color.clear.frame(height: clearanceHeight)
    }

    private var clearanceHeight: CGFloat {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone, verticalSizeClass != .compact {
            // Portrait iPhone. On iOS 26 the system TabView's tab
            // bar and bottom accessory expand the content safe
            // area themselves, so only the breathing margin is
            // needed — the last row rests above the mini player.
            // Below iOS 26 the legacy chrome (mini player + tab
            // bar + avatar circle) overlays the page and reserves
            // no safe area, so the content carries the full
            // clearance itself. (A safeAreaInset outside the
            // NavigationStack never reaches the scroll views
            // inside it.)
            if #available(iOS 26.0, *) {
                return Theme.Layout.scrollBreathingMargin
            }
            return Theme.Layout.FloatingChrome.fullChromeClearance
        }
        // iPad and landscape phone: the chrome there reserves its own
        // space (safe-area inset / dock), breathing margin only.
        return Theme.Layout.scrollBreathingMargin
        #else
        if compactWindowLayout {
            return Theme.Layout.scrollBreathingMargin
        }
        return Theme.Layout.playerChromeClearance + Theme.Layout.scrollBreathingMargin
        #endif
    }
}

#if os(macOS)
enum DesktopChromeLayout {
    // Wide content extends under the transparent titlebar. Reserve its native
    // window-button row plus the floating surfaces' usual outer margin so the
    // sidebar and page begin together below the traffic lights.
    static let topInset: CGFloat = 30 + SidebarLayout.outerInset
}

private struct DesktopContentClearance: ViewModifier {
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    @Environment(\.mainColumnGeometry) private var geometry

    func body(content: Content) -> some View {
        if compactWindowLayout {
            content
        } else if let geometry {
            DesktopColumnContent(geometry: geometry) { content }
        } else {
            content
        }
    }
}

private struct DesktopColumnContent<Content: View>: View {
    @ObservedObject var geometry: MainColumnGeometry
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .environment(\.musicLibraryContentWidth, geometry.layout.width)
            .contentMargins(.top, 0, for: .scrollContent)
            .padding(.leading, geometry.layout.leadingInset)
            .padding(.top, DesktopChromeLayout.topInset)
    }
}

struct DesktopFloatingSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.modifier(FloatingGlassSurface(
            shape: RoundedRectangle(cornerRadius: 26, style: .continuous)))
    }
}

private struct DesktopDestinationBackButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button { ButtonHaptics.tap(); dismiss() } label: {
            Image(systemName: "chevron.backward")
                .font(.body.weight(.semibold))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        .modifier(DesktopFloatingSurface())
        .accessibilityLabel("返回")
    }
}
#endif
