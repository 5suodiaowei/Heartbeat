import SwiftUI

/// 综合页（单曲 / 歌手 / 专辑 / 歌单分区）+ 各分类页，
/// 作用域是内容里的分段选择器（综合 / 单曲 / 歌手 / 专辑 / 歌单）。
/// 搜索框保持系统 .searchable 不变（样式跟现在一样），不做内联输入框；
/// 没有关键词 chips，没有热门推荐；浏览类别保持原样。
/// 播客没有搜索入口，播客仍可从浏览类别的“播客”卡片进。
@MainActor
final class SearchViewModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case all = "综合"
        case songs = "单曲"
        case artists = "歌手"
        case albums = "专辑"
        case playlists = "歌单"

        var id: String { rawValue }
    }

    static func supports(_ tab: Tab, provider: MusicProvider) -> Bool {
        switch tab {
        case .all: return true
        case .songs: return provider.supports(.searchSongs)
        case .artists: return provider.supports(.searchArtists)
        case .albums: return provider.supports(.searchAlbums)
        case .playlists: return provider.supports(.searchPlaylists)
        }
    }

    private func searchSupported(_ keyword: String, _ type: NeteaseAPI.SearchType, _ limit: Int, _ offset: Int) async throws -> NeteaseAPI.SearchResult {
        let feature: MusicServiceFeature
        switch type {
        case .songs: feature = .searchSongs
        case .artists: feature = .searchArtists
        case .albums: feature = .searchAlbums
        case .playlists: feature = .searchPlaylists
        case .djRadios:
            // Podcasts are not searched here; return an empty result.
            return .init(songs: nil, albums: nil, artists: nil, playlists: nil, songCount: nil, albumCount: nil, artistCount: nil, playlistCount: nil)
        }
        guard MusicProviderContext.shared.current.supports(feature) else {
            return .init(songs: nil, albums: nil, artists: nil, playlists: nil, songCount: nil, albumCount: nil, artistCount: nil, playlistCount: nil)
        }
        return try await search(keyword, type, limit, offset)
    }

    private struct CardPage {
        var offset: Int
        var hasMore: Bool
    }

    private struct Snapshot {
        let songs: [Track]
        let artists: [ArtistSummary]
        let albums: [AlbumSummary]
        let playlists: [PlaylistSummary]
        let songOffset: Int
        let hasMoreSongs: Bool
        let cardPages: [Tab: CardPage]
    }
    private var snapshots: [Tab: Snapshot] = [:]
    private var generation = UUID()
    @Published var errorMessage: String?
    var query: String
    @Published var tab: Tab = .all
    @Published var songs: [Track] = []
    @Published var artists: [ArtistSummary] = []
    @Published var albums: [AlbumSummary] = []
    @Published var playlists: [PlaylistSummary] = []
    @Published var isLoading = false
    @Published var loadedTabs: Set<Tab> = []

    typealias Loader = (String, NeteaseAPI.SearchType, Int, Int) async throws -> NeteaseAPI.SearchResult
    @Published private(set) var isLoadingMoreSongs = false
    @Published private(set) var hasMoreSongs = false
    @Published private(set) var songPageError: String?
    private var songOffset = 0
    private var cardPages: [Tab: CardPage] = [:]
    @Published private var loadingCards: Set<Tab> = []
    @Published private var cardErrors: [Tab: String] = [:]
    private let search: Loader

    init(query: String, search: @escaping Loader = { try await NeteaseAPI.search($0, type: $1, limit: $2, offset: $3) }) {
        self.query = query
        self.search = search
    }

    func setQuery(_ newQuery: String) {
        guard newQuery != query else { return }
        generation = UUID()
        isLoading = false
        errorMessage = nil
        query = newQuery
        isLoadingMoreSongs = false
        hasMoreSongs = false
        songPageError = nil
        songOffset = 0
        cardPages = [:]
        loadingCards = []
        cardErrors = [:]
        loadedTabs.removeAll()
        snapshots = [:]
        songs = []
        artists = []
        albums = []
        playlists = []
    }

    func load(tab: Tab) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        #if os(iOS)
        // 搜索框里是一起听邀请链接时不走普通搜索：结果区已被邀请卡片代替，
        // 搜链接文本只是浪费一次请求。在发请求的地方拦，比只在 .task 里拦
        // 更稳——重试入口走同一条路，也一样跳过。
        if MusicProviderContext.shared.current == .netease,
           ListenTogetherLinkParser.parse(query) != nil {
            return
        }
        #endif
        isLoadingMoreSongs = false
        songPageError = nil
        loadingCards = []
        cardErrors = [:]
        if let saved = snapshots[tab] {
            generation = UUID(); isLoading = false; errorMessage = nil
            songs = saved.songs; artists = saved.artists
            albums = saved.albums; playlists = saved.playlists
            songOffset = saved.songOffset; hasMoreSongs = saved.hasMoreSongs
            cardPages = saved.cardPages
            return
        }
        let request = UUID()
        generation = request
        isLoading = true
        errorMessage = nil
        defer { if generation == request { isLoading = false } }
        do {
            switch tab {
            case .all:
                async let songsTask = searchSupported(trimmed, .songs, 28, 0)
                async let artistsTask = searchSupported(trimmed, .artists, 10, 0)
                async let albumsTask = searchSupported(trimmed, .albums, 10, 0)
                async let playlistsTask = searchSupported(trimmed, .playlists, 10, 0)
                let result = try await (songsTask, artistsTask, albumsTask, playlistsTask)
                guard !Task.isCancelled, generation == request, query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                updateSongPage(result.0, limit: 28)
                updateCardPage(.artists, count: result.1.artists?.count ?? 0, total: result.1.artistCount, limit: 10)
                updateCardPage(.albums, count: result.2.albums?.count ?? 0, total: result.2.albumCount, limit: 10)
                updateCardPage(.playlists, count: result.3.playlists?.count ?? 0, total: result.3.playlistCount, limit: 10)
                songs = result.0.songs ?? []; artists = result.1.artists ?? []
                albums = result.2.albums ?? []; playlists = result.3.playlists ?? []
            default:
                let type: NeteaseAPI.SearchType
                switch tab {
                case .songs: type = .songs
                case .artists: type = .artists
                case .albums: type = .albums
                default: type = .playlists
                }
                let result = try await search(trimmed, type, tab == .songs ? 100 : 50, 0)
                guard !Task.isCancelled, generation == request else { return }
                switch tab {
                case .songs:
                    songs = result.songs ?? []
                    updateSongPage(result, limit: 100)
                case .artists:
                    artists = result.artists ?? []
                    updateCardPage(tab, count: artists.count, total: result.artistCount, limit: 50)
                case .albums:
                    albums = result.albums ?? []
                    updateCardPage(tab, count: albums.count, total: result.albumCount, limit: 50)
                default:
                    playlists = result.playlists ?? []
                    updateCardPage(tab, count: playlists.count, total: result.playlistCount, limit: 50)
                }
            }
            snapshots[tab] = Snapshot(songs: songs, artists: artists, albums: albums, playlists: playlists, songOffset: songOffset, hasMoreSongs: hasMoreSongs, cardPages: cardPages)
            loadedTabs.insert(tab)
        } catch {
            guard !Task.isCancelled, generation == request else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func updateSongPage(_ result: NeteaseAPI.SearchResult, limit: Int) {
        let count = result.songs?.count ?? 0
        songOffset = count
        hasMoreSongs = count == limit && (result.songCount.map { count < $0 } ?? true)
    }

    func loadMoreSongs() async {
        let activeTab = tab
        guard activeTab == .all || activeTab == .songs,
              loadedTabs.contains(activeTab), hasMoreSongs, !isLoading, !isLoadingMoreSongs else { return }
        let request = generation
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let offset = songOffset
        let limit = activeTab == .all ? 28 : 100
        isLoadingMoreSongs = true
        songPageError = nil
        // 无条件清掉：切作用域会换 generation，带条件的 defer 在那时会
        // 跳过清理，isLoadingMoreSongs 永远留在 true，加载更多就卡死了。
        defer { isLoadingMoreSongs = false }
        do {
            let result = try await search(keyword, .songs, limit, offset)
            guard !Task.isCancelled, generation == request, tab == activeTab else { return }
            let page = result.songs ?? []
            var seen = Set(songs.map(\.id))
            let additions = page.filter { seen.insert($0.id).inserted }
            songs.append(contentsOf: additions)
            songOffset += page.count
            hasMoreSongs = !additions.isEmpty && page.count == limit
                && (result.songCount.map { songOffset < $0 } ?? true)
            snapshots[activeTab] = Snapshot(songs: songs, artists: artists, albums: albums,
                playlists: playlists, songOffset: songOffset, hasMoreSongs: hasMoreSongs, cardPages: cardPages)
        } catch {
            guard !Task.isCancelled, generation == request, tab == activeTab else { return }
            songPageError = error.localizedDescription
        }
    }

    private func updateCardPage(_ kind: Tab, count: Int, total: Int?, limit: Int) {
        cardPages[kind] = CardPage(offset: count,
            hasMore: count == limit && (total.map { count < $0 } ?? true))
    }

    func horizontalLoading(for kind: Tab) -> HorizontalPageLoading {
        .init(hasMore: cardPages[kind]?.hasMore ?? false,
              isLoading: loadingCards.contains(kind), error: cardErrors[kind],
              loadMore: { [weak self] in await self?.loadMoreCards(kind) }, revision: cardPages[kind]?.offset ?? 0)
    }

    func loadMoreCards(_ kind: Tab) async {
        let activeTab = tab
        guard [.artists, .albums, .playlists].contains(kind),
              activeTab == .all || activeTab == kind,
              loadedTabs.contains(activeTab), !isLoading, !loadingCards.contains(kind),
              let page = cardPages[kind], page.hasMore else { return }
        let request = generation
        let limit = activeTab == .all ? 10 : 50
        let type: NeteaseAPI.SearchType = kind == .artists ? .artists : kind == .albums ? .albums : .playlists
        loadingCards.insert(kind)
        cardErrors[kind] = nil
        // 无条件清掉，理由同 loadMoreSongs：切作用域会换 generation。
        defer { loadingCards.remove(kind) }
        do {
            let result = try await search(query.trimmingCharacters(in: .whitespacesAndNewlines), type, limit, page.offset)
            guard !Task.isCancelled, generation == request, tab == activeTab else { return }
            let count: Int
            let total: Int?
            let added: Int
            switch kind {
            case .artists:
                count = result.artists?.count ?? 0; total = result.artistCount
                added = Self.appendUnique(result.artists ?? [], to: &artists)
            case .albums:
                count = result.albums?.count ?? 0; total = result.albumCount
                added = Self.appendUnique(result.albums ?? [], to: &albums)
            default:
                count = result.playlists?.count ?? 0; total = result.playlistCount
                added = Self.appendUnique(result.playlists ?? [], to: &playlists)
            }
            let offset = page.offset + count
            cardPages[kind] = CardPage(offset: offset,
                hasMore: added > 0 && count == limit && (total.map { offset < $0 } ?? true))
            snapshots[activeTab] = Snapshot(songs: songs, artists: artists, albums: albums,
                playlists: playlists, songOffset: songOffset, hasMoreSongs: hasMoreSongs, cardPages: cardPages)
        } catch {
            guard !Task.isCancelled, generation == request, tab == activeTab else { return }
            cardErrors[kind] = error.localizedDescription
        }
    }

    private static func appendUnique<Item: Identifiable>(_ page: [Item], to items: inout [Item]) -> Int {
        var seen = Set(items.map(\.id))
        let additions = page.filter { seen.insert($0.id).inserted }
        items += additions
        return additions.count
    }
}

struct SearchView: View {
    private var phoneLayout = PhonePageLayout()
    @StateObject private var model: SearchViewModel
    @StateObject private var exploreModel = ExploreViewModel()
    @State private var searchText: String = ""
    @State private var searchPresented = false
    @Binding private var focusRequested: Bool
    @Environment(\.openDestination) private var openDestination
    @State private var showSettings = false
    #if os(iOS)
    @State private var presentedListenTogetherInvitation: ListenTogetherClipboardInvitation?
    @Environment(\.iPadChrome) private var iPadChrome
    #endif

    init(query: String, focusRequested: Binding<Bool> = .constant(false)) {
        _focusRequested = focusRequested
        _model = StateObject(wrappedValue: SearchViewModel(query: query))
        _searchText = State(initialValue: query)
    }

    var body: some View {
        GeometryReader { proxy in
            searchRoot(size: proxy.size, safeAreaInsets: proxy.safeAreaInsets)
        }
    }

    /// The page root, sized so the iPhone-landscape gate can be read
    /// from the real layout size (same gate as the 3D pages).
    private func searchRoot(size: CGSize, safeAreaInsets: EdgeInsets) -> some View {
        let isLandscapePhone = phoneLayout.isEnabled && size.width >= 600 && size.height <= size.width
        return searchContent
            // iPhone landscape only: the shared bottom row sits in its
            // own reserved strip at the bottom (the safe-area inset
            // keeps the results from sliding under it), replacing the
            // portrait shell.
            .safeAreaInset(edge: .bottom) {
                if isLandscapePhone {
                    #if os(iOS)
                    LandscapeCoverFlowBottomRow(
                        selected: .search,
                        container: .safeArea(leading: safeAreaInsets.leading, bottom: safeAreaInsets.bottom)
                    )
                    #endif
                }
            }
            // 搜索框保持系统 .searchable 不变（样式跟现在一样）。
            // 带 isPresented 的那版要 iOS 17，低版本走不带它的（见 SearchFieldPresentation）。
            .modifier(SearchFieldPresentation(text: $searchText, isPresented: $searchPresented, prompt: "搜索歌曲、歌手、专辑、歌单"))
            .onChange(of: searchText) { newValue in
                model.setQuery(newValue)
            }
            .task(id: "\(model.tab.rawValue):\(searchText)") {
                #if os(iOS)
                // 搜索框里是一起听邀请链接时不走普通搜索（邀请卡片已代替了结果区）。
                if recognizedListenTogetherInvitation != nil { return }
                #endif
                do { try await Task.sleep(nanoseconds: 400_000_000) } catch { return }
                await model.load(tab: model.tab)
            }
            .task(id: focusRequested) {
                guard focusRequested else { return }
                // Only a sidebar click requests focus. Consume it once the field is
                // visible so returning from a pushed destination cannot replay it.
                await Task.yield()
                guard !Task.isCancelled, focusRequested else { return }
                focusRequested = false
                #if os(macOS)
                // On iPad, opening Explore must not raise the keyboard; the field
                // focuses only when tapped.
                searchPresented = true
                #endif
            }
            .appRootNavigationTitle(searchText.isEmpty
                                    ? String(localized: "搜索")
                                    : String(localized: "搜索：\(searchText)"))
            .toolbar {
                // Phone: no top icon group — 一起听 / 识曲 / 设置 live in
                // the bottom bar's account menu. iPad / Mac keep it.
                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom != .phone,
                   MusicProviderContext.shared.current == .netease {
                    ToolbarItem(placement: .primaryAction) {
                        NavigationLink(value: Destination.listenTogether) {
                            Image(systemName: "person.2")
                                .foregroundStyle(Theme.accent)
                        }
                        .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
                        .accessibilityLabel("一起听")
                        .accessibilityHint("和朋友一起听歌")
                    }
                }
                if UIDevice.current.userInterfaceIdiom != .phone,
                   MusicProviderContext.shared.current == .netease {
                    ToolbarItem(placement: .primaryAction) {
                        NavigationLink(value: Destination.songRecognition) {
                            Image(systemName: "waveform")
                                .foregroundStyle(Theme.accent)
                        }
                        .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
                        .accessibilityLabel("听歌识曲")
                        .accessibilityHint("识别正在播放的歌曲")
                    }
                }
                #endif
                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom != .phone {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            ButtonHaptics.tap()
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                                .foregroundStyle(Theme.accent)
                        }
                        .accessibilityLabel("设置")
                    }
                }
                #else
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        ButtonHaptics.tap()
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .foregroundStyle(Theme.accent)
                    }
                    .accessibilityLabel("设置")
                }
                #endif
            }
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    SettingsView()
                        .navigationTitle("设置")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") {
                                    ButtonHaptics.tap()
                                    showSettings = false
                                }
                            }
                        }
                }
                .environment(\.openDestination, { destination in
                    showSettings = false
                    openDestination(destination)
                })
            }
            #if os(iOS)
            .listenTogetherInvitationSheet(invitation: $presentedListenTogetherInvitation)
            #endif
            // QQ 的真实分类来自接口：切到 QQ 时拉一份，浏览类别就有了 QQ 的分类卡片。
            .task(id: MusicProviderContext.shared.current.rawValue) {
                guard MusicProviderContext.shared.current == .qq else { return }
                await exploreModel.refreshQQCategories()
            }
            .overlay(alignment: .top) {
                if let error = model.errorMessage {
                    ErrorStateView(message: error) { Task { await model.load(tab: model.tab) } }
                }
            }
            #if os(iOS)
            // iPhone landscape: this page only draws its own bottom row
            // (above) and hides the tab bar with a stateless modifier.
            // It does NOT hide the shell's mini-player any more — the
            // shell hides its accessory from its own orientation reading
            // (see `IOSMainWindow`), so a stale signal here can no
            // longer leak the shell's mini-player over the row or lose
            // it on the way back to portrait. The preference below
            // stays, for iPad / Mac (`MainWindow`).
            .preference(key: LandscapeCoverFlowActiveKey.self, value: isLandscapePhone)
            .toolbar(isLandscapePhone ? .hidden : .automatic, for: .tabBar)
            #endif
    }

    /// 当前平台能用的作用域：综合一直有，别的看平台支不支持。
    private var visibleTabs: [SearchViewModel.Tab] {
        SearchViewModel.Tab.allCases.filter {
            SearchViewModel.supports($0, provider: MusicProviderContext.shared.current)
        }
    }

    @ViewBuilder
    private var searchContent: some View {
        mixedResults
    }

    private var mixedResults: some View {
        ScenePreservingScrollView(scrollsToTopOnTabReselect: true) {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    // 没打字时只显示浏览类别（不抄热门推荐）。
                    browseCategoriesSection
                } else {
                    #if os(iOS)
                    if let invitation = recognizedListenTogetherInvitation {
                        listenTogetherInvitationCard(invitation)
                    } else {
                        searchResults
                    }
                    #else
                    searchResults
                    #endif
                }
                PlayerClearanceSpacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(iOS)
        // 滚动结果列表收键盘（跟手拖下去），不用非点搜索框的叉。
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    @ViewBuilder
    private var searchResults: some View {
        tabPicker
        Group {
            if model.isLoading && currentEmpty {
                if model.tab == .all || model.tab == .songs {
                    MusicLibraryLoadingView(rowsPerColumn: 7, scrollsHorizontally: model.tab == .all,
                                            showsHorizontalPanel: searchSongsShowPanel)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                }
            } else {
                tabContent
                if isEffectivelyEmpty, !model.isLoading {
                    EmptyStateView(icon: "magnifyingglass", title: "没有找到相关结果")
                        .frame(minHeight: 300)
                }
            }
        }
        .contentCrossfade(on: model.tab)
        .loadingCrossfade(model.isLoading && currentEmpty)
    }

    private var tabPicker: some View {
        Picker("", selection: $model.tab) {
            ForEach(visibleTabs) { tab in
                Text(LocalizedStringKey(tab.rawValue)).tag(tab)
            }
        }
        .onChange(of: model.tab) { _ in
            ButtonHaptics.tap()
            #if os(iOS)
            // 切搜索分类收键盘，看结果不用再点叉。
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
            #endif
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, Theme.Layout.contentInset)
        .padding(.top, Theme.Spacing.control)
    }

    private var currentEmpty: Bool {
        switch model.tab {
        case .all: return model.songs.isEmpty && model.artists.isEmpty
        case .songs: return model.songs.isEmpty
        case .artists: return model.artists.isEmpty
        case .albums: return model.albums.isEmpty
        case .playlists: return model.playlists.isEmpty
        }
    }

    /// 空状态用的“真没结果”：综合页要四个分区都空才算没结果（只看单曲/歌手
    /// 的话，专辑/歌单有结果时也会冒出“没有找到相关结果”）。
    private var isEffectivelyEmpty: Bool {
        switch model.tab {
        case .all:
            return model.songs.isEmpty && model.artists.isEmpty && model.albums.isEmpty && model.playlists.isEmpty
        case .songs: return model.songs.isEmpty
        case .artists: return model.artists.isEmpty
        case .albums: return model.albums.isEmpty
        case .playlists: return model.playlists.isEmpty
        }
    }

    private var searchSongsShowPanel: Bool { !phoneLayout.isEnabled }

    @ViewBuilder
    private var tabContent: some View {
        switch model.tab {
        case .all:
            if !model.songs.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                    SectionHeader(title: "单曲") {
                        model.tab = .songs
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                    MusicTrackPanel(tracks: model.songs, scrollsHorizontally: true,
                                    showsHorizontalPanel: searchSongsShowPanel,
                                    horizontalLoading: .init(hasMore: model.hasMoreSongs,
                                        isLoading: model.isLoadingMoreSongs, error: model.songPageError,
                                        loadMore: { await model.loadMoreSongs() }))
                }
            }
            if !model.artists.isEmpty {
                Shelf(title: "歌手", seeAll: { model.tab = .artists },
                      itemCount: model.artists.count, resetKey: model.artists.first?.id,
                      loading: model.horizontalLoading(for: .artists), circularCover: true, cardWidth: 140) { visibleCount in
                    artistCards(model.artists.prefix(visibleCount))
                }
            }
            if !model.albums.isEmpty {
                Shelf(title: "专辑", seeAll: { model.tab = .albums },
                      itemCount: model.albums.count, resetKey: model.albums.first?.id,
                      loading: model.horizontalLoading(for: .albums)) { visibleCount in
                    albumCards(model.albums.prefix(visibleCount))
                }
            }
            if !model.playlists.isEmpty {
                Shelf(title: "歌单", seeAll: { model.tab = .playlists },
                      itemCount: model.playlists.count, resetKey: model.playlists.first?.id,
                      loading: model.horizontalLoading(for: .playlists)) { visibleCount in
                    playlistCards(model.playlists.prefix(visibleCount))
                }
            }
        case .songs:
            songResults(model.songs)
            songPageFooter
        case .artists:
            CardGrid(minWidth: 140, fixedColumnWidth: false) {
                artistCards(model.artists)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .albums:
            CardGrid {
                albumCards(model.albums)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .playlists:
            CardGrid {
                playlistCards(model.playlists)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        }
    }

    @ViewBuilder
    private func songResults(_ tracks: [Track]) -> some View {
        MusicTrackPanel(tracks: tracks, onLastTrackAppear: requestMoreSongs)
    }

    private func requestMoreSongs() {
        guard model.songPageError == nil else { return }
        Task { await model.loadMoreSongs() }
    }

    @ViewBuilder
    private var songPageFooter: some View {
        if model.isLoadingMoreSongs, model.tab == .songs {
            MusicLibraryLoadingView(rowsPerColumn: 2)
        } else if model.songPageError != nil {
            Button("加载更多失败，点击重试") {
                ButtonHaptics.tap()
                Task { await model.loadMoreSongs() }
            }
            .frame(maxWidth: .infinity)
        }
    }

    #if os(iOS)
    /// 搜索框里粘贴了一起听邀请链接时认出来：只在网易云下认，
    /// 认出来就显示邀请卡片、不再走普通搜索。
    private var recognizedListenTogetherInvitation: ListenTogetherClipboardInvitation? {
        guard MusicProviderContext.shared.current == .netease,
              !searchText.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        return ListenTogetherLinkParser.parse(searchText)
    }

    /// 搜索页的邀请卡片：图标 + “已识别网易云音乐一起听分享链接。”+ 查看邀请。
    /// 不用 ContentUnavailableView（iOS 17+ 才有，目标是 iOS 16），与移植过来的一起听
    /// 房间页里的做法一致，用普通 VStack。
    private func listenTogetherInvitationCard(_ invitation: ListenTogetherClipboardInvitation) -> some View {
        VStack(spacing: 12) {
            ListenTogetherIcon(height: 44)

            Text(String(localized: "一起听邀请"))
                .font(.title3.weight(.semibold))

            Text(String(localized: "已识别网易云音乐一起听分享链接。"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button(String(localized: "查看邀请")) {
                ButtonHaptics.tap()
                presentedListenTogetherInvitation = invitation
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
    #endif

    /// Upstream-style browse categories: 排行榜 + 播客 (NetEase only) + the
    /// current platform's explore categories. The host recreates this view on
    /// every platform switch (.id(account.sessionRevision)), so a plain read
    /// of the current provider is enough — each platform gets its own cards.
    private var browseCategories: [SearchBrowseCategory] {
        let provider = MusicProviderContext.shared.current
        var names = ["排行榜"]
        if provider == .netease { names.append("播客") }
        let excluded = ["全部", "排行榜", "推荐歌单", "精品歌单", "官方"]
        names += provider.exploreCategories.filter { !excluded.contains($0) }
        if provider == .qq { names += exploreModel.qqCategoryTitles.filter { !excluded.contains($0) } }
        return names.map { SearchBrowseCategory(name: $0) }
    }

    private var browseCategoriesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("浏览类别")
                .font(.title2.bold())
                .padding(.horizontal, 16)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(browseCategories) { category in
                    NavigationLink(value: category.destination) {
                        SearchCategoryCard(category: category)
                    }
                    .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func artistCards(_ items: some Collection<ArtistSummary>) -> some View {
        ForEach(Array(items)) { artist in
            // Use the shared route so pushed pages receive iPad clearance,
            // the back row, and navigation-path lifecycle handling.
            NavigationLink(value: Destination.artist(artist.id, artist.name)) {
                VStack(spacing: Theme.Spacing.small) {
                    CachedAsyncImage(url: artist.picUrl?.resizedImageURL(256), animated: false)
                        .frame(width: 128, height: 128)
                        .clipShape(Circle())
                    Text(artist.name)
                        .font(Theme.Typography.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(width: 140)
            }
            .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
            .buttonStyle(.plain)
        }
    }

    private func albumCards(_ items: some Collection<AlbumSummary>) -> some View {
        ForEach(Array(items)) { album in
            NavigationLink(value: Destination.album(album.id)) {
                CoverCardBody(
                    coverURL: album.picUrl?.resizedImageURL(1024),
                    title: album.name,
                    subtitle: album.artistName
                )
            }
            .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
            .buttonStyle(.plain)
        }
    }

    private func playlistCards(_ items: some Collection<PlaylistSummary>) -> some View {
        ForEach(Array(items)) { playlist in
            NavigationLink(value: Destination.playlist(playlist.id)) {
                PlaylistCoverCard(playlist: playlist)
            }
            .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
            .buttonStyle(.plain)
        }
    }
}

/// One browse-category card on the search page. Icon and gradient follow
/// 20 fixed categories; a name outside that list gets a default style.
private struct SearchBrowseCategory: Identifiable {
    let name: String
    var id: String { name }

    var destination: Destination {
        switch name {
        case "排行榜": return .toplists
        case "播客": return .podcasts
        default: return .exploreCategory(name)
        }
    }

    var systemImage: String { Self.style(for: name).icon }
    var colors: [Color] { Self.style(for: name).colors }

    /// Gradient pairs for category names with no curated style (e.g. QQ's
    /// API categories). Picked by a stable hash of the name, so each card
    /// keeps its own colour and new categories don't all land on one.
    private static let fallbackGradients: [[Color]] = [
        [.orange, .red],
        [.pink, .red],
        [.purple, .pink],
        [.indigo, .purple],
        [.blue, .indigo],
        [.cyan, .blue],
        [.teal, .cyan],
        [.green, .teal],
        [.mint, .green],
        [.brown, .orange],
    ]

    private static func fallbackColors(for name: String) -> [Color] {
        // FNV-1a over the unicode scalars: stable across launches, unlike
        // String.hashValue, so a card never changes colour on its own.
        var hash: UInt64 = 14_695_981_039_346_656_037
        for scalar in name.unicodeScalars {
            hash ^= UInt64(scalar.value)
            hash &*= 1_099_511_628_211
        }
        return fallbackGradients[Int(hash % UInt64(fallbackGradients.count))]
    }

    private static func style(for name: String) -> (icon: String, colors: [Color]) {
        switch name {
        case "排行榜": return ("chart.bar.fill", [.orange, .red])
        case "播客": return ("mic.fill", [.purple, .indigo])
        case "华语": return ("character.book.closed.fill", [.pink, .red])
        case "欧美": return ("globe.americas.fill", [.blue, .indigo])
        case "日语": return ("sun.max.fill", [.orange, .pink])
        case "韩语": return ("sparkles", [.purple, .pink])
        case "粤语": return ("waveform", [.teal, .blue])
        case "流行": return ("music.mic", [.pink, .purple])
        case "摇滚": return ("guitars.fill", [.red, .black])
        case "民谣": return ("music.note", [.brown, .orange])
        case "电子": return ("waveform.path.ecg", [.cyan, .blue])
        case "说唱": return ("mic.fill", [.indigo, .black])
        case "R&B/Soul": return ("heart.fill", [.purple, .indigo])
        case "古典": return ("pianokeys", [.mint, .green])
        case "ACG": return ("gamecontroller.fill", [.pink, .blue])
        case "影视原声": return ("film.fill", [.orange, .red])
        case "学习": return ("book.closed.fill", [.green, .teal])
        case "工作": return ("laptopcomputer", [.teal, .cyan])
        case "放松": return ("leaf.fill", [.mint, .blue])
        case "夜晚": return ("moon.stars.fill", [.indigo, .purple])
        default: return ("music.note", fallbackColors(for: name))
        }
    }
}

/// SearchCategoryCard: diagonal gradient, large tilted icon
/// top-trailing, bold title bottom-leading, 1.55 aspect, 14pt radius.
private struct SearchCategoryCard: View {
    let category: SearchBrowseCategory

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: category.colors,
                           startPoint: .topLeading, endPoint: .bottomTrailing)

            Image(systemName: category.systemImage)
                .font(.system(size: 60, weight: .bold))
                .foregroundStyle(.white.opacity(0.22))
                .rotationEffect(.degrees(-8))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(14)

            Text(category.name)
                .font(.title3.bold())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(14)
        }
        .aspectRatio(1.55, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// 搜索框的系统 .searchable。带 isPresented 的那版要 iOS 17 / macOS 14，
/// 最低支持 iOS 16 / macOS 15 的机器走下面不带 isPresented 的那版，
/// 一样能搜、一样有提示字，只是不支持从代码里拉起搜索框。
private struct SearchFieldPresentation: ViewModifier {
    @Binding var text: String
    @Binding var isPresented: Bool
    let prompt: String

    func body(content: Content) -> some View {
        // 搜索框默认是“下滑才出现”，打开搜索页时藏在导航栏里，
        // 得下滑一下才露出来。displayMode 钉死 .always，让它一直显示。
        // navigationBarDrawer 只在 iOS 上有，macOS 用默认样式。
        #if os(iOS)
        if #available(iOS 17, *) {
            content.searchable(text: $text, isPresented: $isPresented, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        } else {
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        }
        #else
        if #available(macOS 14, *) {
            content.searchable(text: $text, isPresented: $isPresented, prompt: prompt)
        } else {
            content.searchable(text: $text, prompt: prompt)
        }
        #endif
    }
}
