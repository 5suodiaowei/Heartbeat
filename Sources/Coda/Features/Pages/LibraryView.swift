import SwiftUI
#if os(iOS)
import PhotosUI
import UIKit
#endif

// The same library page is used by phone tabs and compact windows.

struct LibraryView: View {
    @Binding var showLogin: Bool
    @Environment(\.openDestination) private var openDestination
    @Environment(\.switchTab) private var switchTab
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    /// False while a pushed 3D page owns the chrome positions: this
    /// page's "音乐库" title must not draw under the pushed page's.
    @Environment(\.landscapeCoverFlowChromeVisible) private var landscapeChromeVisible
    #endif
    @EnvironmentObject private var account: AccountStore
    // The landscape 3D page only sends playback commands (its play button).
    private let player = PlayerService.shared
    @State private var showSettings = false
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var nicknameDraft = ""
    @State private var showNicknameAlert = false
    @State private var isSavingNickname = false
    #if os(iOS)
    @State private var showAvatarLibrary = false
    @State private var avatarPickerItem: PhotosPickerItem?
    @State private var pickedAvatarImage: UIImage?
    @State private var showAvatarCrop = false
    @State private var pickedAvatarJPEG: Data?
    @State private var pickedAvatarSize = 0
    @State private var isUploadingAvatar = false
    @State private var avatarLoadTask: Task<Void, Never>?
    #endif
    /// Follow/fan counts for the own profile on QQ / Qishui (from each
    /// platform's own profile API). NetEase reads them from `profileDetail`
    /// instead; Kugou / Bodian have no verified follow/fan API, so this
    /// stays nil and the header shows the playlist count only.
    @State private var socialStats: ProfileSocialStats?
    /// The playlist the landscape 3D flow is centred on (browsed, not
    /// necessarily playing). Shown under the flow; nil falls back to
    /// the first playlist.
    @State private var landscapeBrowsedPlaylist: PlaylistSummary?
    @StateObject private var profileDetail = PanelResource<NeteaseAPI.UserDetailResponse?>(nil)

    var phoneLayout = PhonePageLayout()
    private var isPhone: Bool { phoneLayout.isEnabled }

    private var phoneCreatedPlaylists: [PlaylistSummary] {
        guard let liked = account.likedSongsPlaylist else { return account.createdPlaylists }
        return [liked] + account.createdPlaylists.filter { $0.id != liked.id }
    }

    /// All library playlists in page order: created first (liked songs
    /// first), then subscribed. The landscape 3D flow browses these.
    private var allLibraryPlaylists: [PlaylistSummary] {
        phoneCreatedPlaylists + account.subscribedPlaylists
    }

    var body: some View {
        Group {
            if isPhone {
                GeometryReader { geometry in
                    phoneBody(size: geometry.size, safeAreaInsets: geometry.safeAreaInsets)
                        .appRootNavigationTitle(rootNavigationTitle(size: geometry.size))
                }
                    .alert("编辑用户名", isPresented: $showNicknameAlert) {
                        TextField("昵称", text: $nicknameDraft)
                            .onChange(of: nicknameDraft) { value in
                                if value.count > 30 { nicknameDraft = String(value.prefix(30)) }
                            }
                        Button("保存") { ButtonHaptics.tap(); Task { await saveNickname() } }
                        Button("取消", role: .cancel) {ButtonHaptics.tap() }
                    } message: {
                        Text("最多 30 个字符，保存后网易云上的名字也会同步更新。")
                    }
                #if os(iOS)
                    .photosPicker(isPresented: $showAvatarLibrary, selection: $avatarPickerItem, matching: .images)
                    .onChange(of: avatarPickerItem) { _ in
                        guard avatarPickerItem != nil else { return }
                        // Show the crop sheet at once (one runloop past the
                        // picker dismissal, same as the Menu→picker fix);
                        // the photo swaps in when its read finishes instead
                        // of holding the sheet back until the full-resolution
                        // load completes.
                        DispatchQueue.main.async { showAvatarCrop = true }
                        avatarLoadTask?.cancel()
                        avatarLoadTask = Task { await loadPickedAvatar() }
                    }
                    .fullScreenCover(isPresented: $showAvatarCrop) {
                        if let image = pickedAvatarImage {
                            ImageCropView(image: image) { cropped in
                                confirmCroppedAvatar(cropped)
                            } onCancel: {
                                avatarLoadTask?.cancel()
                                avatarLoadTask = nil
                                showAvatarCrop = false
                                pickedAvatarImage = nil
                            }
                        } else {
                            avatarLoadingView
                        }
                    }
                #endif
            } else {
                tabletPage
                    .appRootNavigationTitle(String(localized: "我的"))
            }
        }
        .textCase(nil)
        .panelRefresh(key: "ios-library:\(account.sessionRevision):\(account.libraryRevision):\(SidebarResources.playbackRevision)") { force in
            guard account.provider.supports(.profileStatistics), let uid = account.authenticatedAccountID else {
                profileDetail.reset()
                socialStats = nil
                await account.refreshLibrary(force: force)
                if account.provider.supports(.collectionArtists) { await account.refreshSublists(force: force) }
                // Follow/fan counts for the platforms that expose them.
                // A failure (or no counts) leaves nil, and the header
                // falls back to the playlist count only.
                switch account.provider {
                case .qq: socialStats = try? await QQMusicAPI.shared.profileHomepageStats()
                case .qishui: socialStats = try? await QishuiMusicAPI.shared.socialStats()
                default: break
                }
                return
            }
            socialStats = nil
            await account.refreshLibrary(force: force)
            await profileDetail.load(lifetime: 60,
                                     key: "\(account.libraryRevision):\(SidebarResources.playbackRevision)",
                                     force: force) {
                try await NeteaseAPI.userDetail(uid: uid)
            }
            if isPhone {
                await account.refreshSublists(force: force)
            }
        }
        // The 一起听 / 听歌识曲 / 设置 toolbar pill belongs to the
        // PORTRAIT My page (and iPad / Mac, as before). Phone
        // landscape must not carry it: hanging the items on this root
        // leaked them over the landscape 3D flow and flashed them
        // during push/pop whenever the system bar reappeared. So the
        // phone attaches the pill inside `phonePageLandscape`, only
        // while portrait; the landscape 3D branch never gets it, and
        // there is nothing to flash over the flow or its sub-pages.
        .toolbar {
            if !isPhone {
                libraryToolbar
            }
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
        .alert("新建歌单", isPresented: $showNewPlaylist) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") {
                ButtonHaptics.tap()
                let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                newPlaylistName = ""
                guard !name.isEmpty else { return }
                Task {
                    do {
                        try await NeteaseAPI.createPlaylist(name: name, isPrivate: false)
                        await account.refreshLibrary()
                        ToastCenter.shared.show(String(localized: "歌单已创建"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
            Button("取消", role: .cancel) { ButtonHaptics.tap(); newPlaylistName = "" }
        }
    }

    /// 一起听 / 听歌识曲 / 设置, in the original order and placement.
    /// Attached only where the My page is portrait (phone) or not a
    /// phone at all (iPad / Mac) — never in phone landscape.
    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        #if os(iOS)
        if account.provider == .netease {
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
        if account.provider == .netease {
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

    private var phonePage: some View {
        ProfileDetailPage(scrollsToTopOnTabReselect: true) {
            if account.provider.supports(.accountSync) { SyncedLoginButtons() }
            if let profile = account.profile {
                PlaylistDetailHero(
                    artworkURL: profile.avatarUrl,
                    title: profile.nickname,
                    subtitle: profileSubtitle,
                    avatarURL: nil,
                    metadataText: profileMetadata,
                    circularArtwork: true, showsAvatar: false,
                    artworkSize: 120,
                    onArtworkTap: avatarTapAction,
                    onTitleTap: { openNicknameEdit() },
                    artworkMenuAccessibilityLabel: String(localized: "编辑头像"),
                    metadataSegments: profileMetadataSegments
                ) {
                    profileActions
                }
            } else {
                PlaylistDetailHero(artworkURL: nil, title: String(localized: "资料库"),
                                        subtitle: String(localized: "登录\(account.provider.name)"), avatarURL: nil,
                                        metadataText: String(localized: "同步我喜欢的音乐、歌单与收藏"),
                                        circularArtwork: true, showsAvatar: false) {
                    VStack(spacing: 16) {
                        Button("登录\(account.provider.name)") { ButtonHaptics.tap(); showLogin = true }
                        profileActions
                    }
                }
            }
            if account.hasAuthCookie {
                HStack {
                    SectionHeader(title: LocalizedStringKey(account.provider.playlistSectionTitle), action: {
                        openDestination(.librarySection(.createdPlaylists))
                    })
                    Spacer()
                    Button { ButtonHaptics.tap(); showNewPlaylist = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("新建歌单")
                    .disabled(!account.provider.supports(.playlistCreation))
                }
                .padding(.horizontal, 16)
                playlistShelf(phoneCreatedPlaylists)
                if account.provider.supports(.playlistSubscriptions) || !account.subscribedPlaylists.isEmpty {
                    SectionHeader(title: "收藏的歌单", action: {
                        openDestination(.librarySection(.subscribedPlaylists))
                    }).padding(.horizontal, 16)
                    if account.subscribedPlaylists.isEmpty {
                        emptyNote("暂无收藏歌单").padding(.horizontal, 16)
                    } else {
                        playlistShelf(account.subscribedPlaylists)
                    }
                }
                if account.provider.supports(.collectionAlbums) || !account.likedAlbums.isEmpty {
                    SectionHeader(title: "收藏的专辑", action: {
                        openDestination(.librarySection(.albums))
                    }).padding(.horizontal, 16)
                    if account.likedAlbums.isEmpty {
                        emptyNote(collectionEmptyMessage("还没有收藏专辑")).padding(.horizontal, 16)
                    } else {
                    ProfileDetailCoverShelf(itemCount: account.likedAlbums.count, resetKey: account.likedAlbums.first?.id) { visibleCount in
                        ForEach(account.likedAlbums.prefix(visibleCount)) { album in
                            NavigationLink(value: Destination.album(album.id)) {
                                CoverCardBody(coverURL: album.picUrl?.resizedImageURL(1024),
                                              title: album.name, subtitle: album.artistName)
                            }
                            .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
                            .buttonStyle(.interactiveCard)
                        }
                    }
                    }
                }
                if account.provider.supports(.collectionArtists) || !account.likedArtists.isEmpty {
                    SectionHeader(title: "收藏的歌手", action: {
                        openDestination(.librarySection(.artists))
                    }).padding(.horizontal, 16)
                    if account.likedArtists.isEmpty {
                        emptyNote(collectionEmptyMessage("还没有收藏歌手")).padding(.horizontal, 16)
                    } else {
                    ProfileDetailCoverShelf(itemCount: account.likedArtists.count, resetKey: account.likedArtists.first?.id) { visibleCount in
                        ForEach(account.likedArtists.prefix(visibleCount)) { artist in
                            NavigationLink(value: Destination.artist(artist.id, artist.name)) {
                                ProfileDetailArtistCardBody(artist: artist)
                            }
                            .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
                            .buttonStyle(.interactiveCard)
                        }
                    }
                    }
                }
            }
            PlayerClearanceSpacer()
        }
    }

    /// Phone landscape draws its own "音乐库" / playlist titles over the
    /// 3D flow, so the root system title must be empty there — not merely
    /// hidden with the navigation bar. UIKit can briefly un-hide that
    /// bar during a push/pop transition, which flashed "我的" over the
    /// current title before the bar hider reasserted itself. Portrait
    /// keeps the original "我的" title.
    private func rootNavigationTitle(size: CGSize) -> String {
        #if os(iOS)
        if phoneLayout.isEnabled && size.width >= 600 && size.height <= size.width {
            return ""
        }
        #endif
        return String(localized: "资料库")
    }

    @ViewBuilder
    private func phoneBody(size: CGSize, safeAreaInsets: EdgeInsets) -> some View {
        #if os(iOS)
        if isLandscapePlaylistFlow(size: size) {
            landscapePlaylistFlowPage(size: size, safeAreaLeading: safeAreaInsets.leading)
        } else {
            phonePageLandscape(size: size, safeAreaInsets: safeAreaInsets)
        }
        #else
        phonePage
        #endif
    }

    #if os(iOS)
    /// The portrait library in iPhone landscape when the 3D gate is not
    /// met (not logged in, or no playlists): same fix as the Home/Search
    /// tab roots — the portrait shell is replaced by the single shared
    /// bottom row, so the tab bar + shell mini-player don't collide with
    /// it. The "我的" tab is the selected one here (red icon). The nav
    /// bar stays; portrait, iPad, and Mac are unchanged. This page does
    /// NOT hide the shell's mini-player any more — the shell hides its
    /// accessory from its own orientation reading (see `IOSMainWindow`).
    /// The preference below stays, for iPad / Mac.
    private func phonePageLandscape(size: CGSize, safeAreaInsets: EdgeInsets) -> some View {
        let isLandscapePhone = phoneLayout.isEnabled && size.width >= 600 && size.height <= size.width
        return phonePage
            .safeAreaInset(edge: .bottom) {
                if isLandscapePhone {
                    LandscapeCoverFlowBottomRow(
                        selected: .account,
                        container: .safeArea(leading: safeAreaInsets.leading, bottom: safeAreaInsets.bottom)
                    )
                }
            }
            .preference(key: LandscapeCoverFlowActiveKey.self, value: isLandscapePhone)
            .toolbar(isLandscapePhone ? .hidden : .automatic, for: .tabBar)
            // No toolbar pill on the phone any more: 一起听 / 识曲 / 设置
            // live in the bottom bar's account menu. iPad / Mac keep
            // `libraryToolbar` above.
    }
    #endif

    #if os(iOS)
    /// iPhone landscape only: the library page turns into a 3D
    /// cover-flow page for SELECTING playlists (Coda's PhoneCoverFlow
    /// on the My page). Needs a login and at least one playlist;
    /// otherwise the portrait page stays.
    private func isLandscapePlaylistFlow(size: CGSize) -> Bool {
        phoneLayout.isEnabled && size.width >= 600 && size.height <= size.width
            && account.hasAuthCookie && !allLibraryPlaylists.isEmpty
    }

    /// Landscape 3D page for the library: the playlists in a horizontal
    /// 3D flow (Coda's geometry), centre cover = the browsed playlist,
    /// "音乐库" up top, browsed playlist name + platform · song count
    /// below the flow. Tap the centre cover to open that playlist; there
    /// is no play button on the cards. Driven by the library's own
    /// playlists, not the player queue.
    ///
    /// Layout: the flow is sized from the FULL screen (the inner
    /// GeometryReader ignores the safe area), never from the
    /// NavigationStack's inset size — that is what kept the covers small
    /// and the title on top of them. The navigation bar (whose title and
    /// toolbar pill leaked onto this page) and the shell's bottom chrome
    /// are hidden by the page chrome, so the page owns the whole screen.
    /// This is a root tab page, so there is no back button at all — no
    /// circular back button, no `.navigationBarBackButtonHidden`.
    private func landscapePlaylistFlowPage(size: CGSize, safeAreaLeading: CGFloat) -> some View {
        let playlists = allLibraryPlaylists
        let browsed = landscapeBrowsedPlaylist ?? playlists.first
        return GeometryReader { proxy in
            landscapePlaylistFlowContent(size: proxy.size, safeAreaLeading: safeAreaLeading, playlists: playlists, browsed: browsed)
        }
        .ignoresSafeArea()
        .landscapeCoverFlowPageChrome()
    }

    private func landscapePlaylistFlowContent(size: CGSize, safeAreaLeading: CGFloat, playlists: [PlaylistSummary], browsed: PlaylistSummary?) -> some View {
        // Coda's geometry on the flow area (top 85% of the screen):
        // side ~56% of screen height, centre cover large like Coda's.
        // `size` is the FULL screen here (the outer GeometryReader
        // ignores the safe area), not the NavigationStack's inset size.
        let flowSize = CGSize(width: size.width, height: size.height * 0.85)
        let geometry = LandscapeCoverFlowGeometry(size: flowSize)
        let coverBottom = geometry.center.y + geometry.side / 2
        // 3D page background follows the scheme: black in dark
        // mode, white in light; text below follows suit.
        let pageForeground: Color = colorScheme == .dark ? .white : .black
        return ZStack {
            (colorScheme == .dark ? Color.black : Color.white).ignoresSafeArea()
            // The 3D flow, top 85% of the screen.
            LandscapePlaylistCoverFlowHost(
                playlists: playlists,
                initialPlaylistID: browsed?.id,
                onCenterTap: { playlist in openDestination(.playlist(playlist.id)) },
                onSelectedPlaylistChange: { playlist in landscapeBrowsedPlaylist = playlist }
            )
            .frame(width: flowSize.width, height: flowSize.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Top bar: centred title only — root tab page, no back button.
            HStack {
                Color.clear.frame(width: 44, height: 44)
                Spacer()
                Text("音乐库")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(pageForeground)
                    .lineLimit(1)
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .opacity(landscapeChromeVisible ? 1 : 0)
            .allowsHitTesting(landscapeChromeVisible)
            // Back button, same circle/position as the song-flow
            // pages: this root has no navigation back, so it returns
            // to the home tab (the bottom row's house icon does the
            // same, but the top-left affordance is what users reach
            // for, and it stays reachable even if the row is ever
            // hidden again).
            .overlay(alignment: .topLeading) {
                Button { ButtonHaptics.tap(); switchTab(.home) } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(pageForeground)
                        .frame(width: 46, height: 46)
                        .modifier(FloatingGlassSurface(shape: Circle()))
                        .contentShape(Circle())
                }
                .padding(.leading, 41)
                .padding(.top, 23)
                .opacity(landscapeChromeVisible ? 1 : 0)
                .allowsHitTesting(landscapeChromeVisible)
            }
            // Caption: the browsed playlist, just below the centre cover.
            VStack(spacing: 4) {
                Text(browsed?.name ?? "")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(pageForeground)
                    .lineLimit(1)
                Text("\(account.provider.name) · \(browsed?.trackCount ?? 0)首歌")
                    .font(.system(size: 15))
                    .foregroundStyle(pageForeground.opacity(0.7))
                    .lineLimit(1)
            }
            .position(x: size.width / 2, y: coverBottom + 12 + 24)
            // Single bottom row (shared). The "我的" tab is the selected
            // one here: red icon, and tapping it stays on this page.
            // Laid out full-screen here; the row turns that into the
            // same outer margin every other page gets (see
            // `Container`). The page only pins it to the bottom.
            LandscapeCoverFlowBottomRow(
                selected: .account,
                container: .fullScreen(leading: safeAreaLeading)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
    #endif

    private var profileSubtitle: String {
        if account.provider.supports(.profileStatistics) {
            return "Lv.\(profileDetail.value?.level.map(String.init) ?? "—") · 累计听歌 \(profileDetail.value?.listenSongs?.formatted() ?? "—") 首"
        }
        return account.provider.name
    }

    private var profileMetadata: String {
        if account.provider.supports(.profileStatistics) {
            return "\(profileDetail.value?.profile?.follows?.formatted() ?? "—") 关注 · \(profileDetail.value?.profile?.followeds?.formatted() ?? "—") 粉丝 · \(profileDetail.value?.profile?.playlistCount?.formatted() ?? "—") 歌单"
        }
        if let stats = socialStats {
            var parts: [String] = []
            if let follows = stats.follows { parts.append("\(follows.formatted()) 关注") }
            if let followeds = stats.followeds { parts.append("\(followeds.formatted()) 粉丝") }
            parts.append("\(account.userPlaylists.count) 个歌单")
            return parts.joined(separator: " · ")
        }
        return String(localized: "\(account.userPlaylists.count) 个歌单")
    }

    /// 关注 / 粉丝 lists push onto the tab stack like every other
    /// page, so the bottom chrome (tab bar + mini player) stays on
    /// screen; as a sheet they covered it.
    private func openFollowList(_ kind: ProfileFollowListView.Kind) {
        switch account.provider {
        case .netease:
            if let uid = account.authenticatedAccountID {
                openDestination(.followList(kind, .netease(uid: uid)))
            }
        case .qq:
            // QQ follow/fan list, keyed by the account id the QQ API
            // calls use (QQ uin, or wxuin for a WeChat login).
            openDestination(.followList(kind, .qq(uin: QQMusicAuth.shared.playlistUin)))
        default:
            break
        }
    }

    /// Tappable 关注 / 粉丝 segments; 歌单 stays plain text.
    /// NetEase: from the user detail. QQ: from the profile homepage, and
    /// the counts open the QQ follow/fan list. Qishui: counts only (no
    /// verified list endpoint, so not tappable). Kugou / Bodian: no
    /// follow/fan API, so nil — the header keeps the plain playlist-count
    /// text from `profileMetadata`.
    private var profileMetadataSegments: [HeroMetadataSegment]? {
        if account.provider.supports(.profileStatistics),
           let detail = profileDetail.value?.profile {
            return [
                HeroMetadataSegment(text: "\(detail.follows?.formatted() ?? "—") 关注",
                                    action: { openFollowList(.follows) },
                                    accessibilityLabel: "查看关注列表"),
                HeroMetadataSegment(text: "\(detail.followeds?.formatted() ?? "—") 粉丝",
                                    action: { openFollowList(.followeds) },
                                    accessibilityLabel: "查看粉丝列表"),
                HeroMetadataSegment(text: "\(detail.playlistCount?.formatted() ?? "—") 歌单"),
            ]
        }
        guard let stats = socialStats else { return nil }
        var segments: [HeroMetadataSegment] = []
        if let follows = stats.follows {
            segments.append(HeroMetadataSegment(text: "\(follows.formatted()) 关注",
                                                action: account.provider == .qq ? { openFollowList(.follows) } : nil,
                                                accessibilityLabel: "查看关注列表"))
        }
        if let followeds = stats.followeds {
            segments.append(HeroMetadataSegment(text: "\(followeds.formatted()) 粉丝",
                                                action: account.provider == .qq ? { openFollowList(.followeds) } : nil,
                                                accessibilityLabel: "查看粉丝列表"))
        }
        segments.append(HeroMetadataSegment(text: "\(account.userPlaylists.count) 个歌单"))
        return segments
    }

    /// Opens the nickname editor as a native alert. Only NetEase exposes
    /// profile writes; other platforms keep their name in the parent account.
    private func openNicknameEdit() {
        guard account.provider.supports(.profileUpdate) else {
            ToastCenter.shared.show(String(localized: "当前平台不支持在 Heartbeat 内修改头像和昵称，请在官方 App 内修改"))
            return
        }
        guard let profile = account.profile else { return }
        nicknameDraft = profile.nickname
        showNicknameAlert = true
    }

    private func saveNickname() async {
        guard !isSavingNickname, let profile = account.profile else { return }
        let name = nicknameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != profile.nickname else { return }
        isSavingNickname = true
        defer { isSavingNickname = false }
        do {
            try await NeteaseAPI.updateNickname(name)
            ToastCenter.shared.show(String(localized: "昵称已更新"))
            await account.refreshProfile()
        } catch {
            ToastCenter.shared.show(error.localizedDescription)
        }
    }

    /// Tap the avatar to open the photo library directly, no menu in
    /// between. Platforms without a profile-write API get the same
    /// toast the old editor showed; on macOS there is no picker, so
    /// supported platforms have no tap action.
    private var avatarTapAction: (() -> Void)? {
        #if os(iOS)
        if account.provider.supports(.profileUpdate) { return { showAvatarLibrary = true } }
        #else
        if account.provider.supports(.profileUpdate) { return nil }
        #endif
        return { ToastCenter.shared.show(String(localized: "当前平台不支持在 Heartbeat 内修改头像和昵称，请在官方 App 内修改")) }
    }

    #if os(iOS)
    private func handlePickedAvatarImage(_ image: UIImage) {
        pickedAvatarImage = image
        showAvatarCrop = true
    }

    /// The crop view is the confirmation: using the cropped image uploads it.
    private func confirmCroppedAvatar(_ cropped: UIImage) {
        let (jpeg, size) = SquarePhotoJPEG.jpeg(cropped, maxEdge: 1024)
        guard let jpeg else {
            ToastCenter.shared.show(String(localized: "读取照片失败"))
            showAvatarCrop = false
            pickedAvatarImage = nil
            return
        }
        pickedAvatarJPEG = jpeg
        pickedAvatarSize = size
        showAvatarCrop = false
        pickedAvatarImage = nil
        Task { await saveAvatar() }
    }

    /// Placeholder while the picked photo is still being read: the crop
    /// sheet is already up, so the user sees something immediately
    /// instead of staring at the library page. Cancel sits below the
    /// spinner so it never lands under the Dynamic Island, and it
    /// cancels the read so a stalled download can't trap the sheet.
    private var avatarLoadingView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                Text("正在读取照片…")
                    .foregroundStyle(.white.opacity(0.8))
                Button("取消") {
                    ButtonHaptics.tap()
                    avatarLoadTask?.cancel()
                    avatarLoadTask = nil
                    showAvatarCrop = false
                    pickedAvatarImage = nil
                }
                .foregroundStyle(.white)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
        }
    }

    private func loadPickedAvatar() async {
        guard let item = avatarPickerItem else { return }
        // Clear the selection so picking the same photo again re-fires onChange.
        avatarPickerItem = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                showAvatarCrop = false
                ToastCenter.shared.show(String(localized: "读取照片失败"))
                return
            }
            guard !Task.isCancelled else { return }
            handlePickedAvatarImage(image)
        } catch {
            guard !Task.isCancelled else { return }
            showAvatarCrop = false
            ToastCenter.shared.show(error.localizedDescription)
        }
    }

    private func saveAvatar() async {
        guard let jpeg = pickedAvatarJPEG, pickedAvatarSize > 0, !isUploadingAvatar else { return }
        isUploadingAvatar = true
        defer { isUploadingAvatar = false }
        do {
            try await NeteaseAPI.uploadAvatar(imageData: jpeg, imgSize: pickedAvatarSize)
            ToastCenter.shared.show(String(localized: "头像已更新"))
            await account.refreshProfile()
        } catch {
            ToastCenter.shared.show(error.localizedDescription)
        }
    }
    #endif

    private var profileActions: some View {
        let hasHistory = account.provider.supports(.recentPlays)
        return PlaylistPrimaryActions(
            isSaved: false, canSave: account.provider.supports(.cloud),
            canPlay: hasHistory || account.likedSongsPlaylist != nil || !account.hasAuthCookie, isSaving: false,
            onToggleSaved: { openPhoneShortcut(.cloud) },
            onPlayAll: {
                if hasHistory { openPhoneShortcut(.recents) }
                else if let liked = account.likedSongsPlaylist { openPhoneShortcut(.playlist(liked.id)) }
                else { showLogin = true }
            },
            leadingIcon: "icloud.fill", primaryTitle: hasHistory ? "最近" : "我喜欢的音乐",
            primaryIcon: hasHistory ? "clock.fill" : "heart.fill",
            showsSaveButton: account.provider.supports(.cloud),
            saveAccessibilityLabel: String(localized: "云盘"),
            saveAccessibilityIdentifier: "profileCloud"
        ) {
            Menu {
                #if os(iOS)
                MenuOpenHapticView()
                #endif
                profileMoreActions
            } label: { PlaylistMoreLabel() }
            .menuOpenHaptic()
                .accessibilityLabel("更多操作")
        }
    }

    private func openPhoneShortcut(_ destination: Destination, requiresLogin: Bool = true) {
        if requiresLogin && !account.hasAuthCookie {
            showLogin = true
        } else {
            openDestination(destination)
        }
    }

    private var tabletPage: some View {
        List {
            // Profile / Login header
            Section {
                if account.provider.supports(.accountSync) { SyncedLoginButtons() }
                if let profile = account.profile {
                    profileHeader(profile)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 16, trailing: 0))
                        .listRowBackground(Color.clear)
                } else {
                    Button {
                        ButtonHaptics.tap()
                        showLogin = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.badge.plus")
                                .font(.system(size: 32))
                                .foregroundStyle(Theme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("登录\(account.provider.name)")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("同步我喜欢的音乐、歌单与收藏")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    guestProfileShortcuts
                        .font(.system(size: 16, weight: .semibold))
                        .buttonStyle(.pressable)
                        .listRowSeparator(.hidden)
                }
            }

            if account.hasAuthCookie {
                Section("我的音乐") {
                    if let liked = account.likedSongsPlaylist {
                        NavigationLink(value: Destination.playlist(liked.id)) {
                            Label("我喜欢的音乐", systemImage: "heart.fill")
                                .foregroundStyle(Theme.accent)
                        }
                    }
                }
            }

            if account.hasAuthCookie {
                if !account.createdPlaylists.isEmpty || account.provider.supports(.playlistCreation) {
                    Section {
                        if account.createdPlaylists.isEmpty {
                            Text("还没有创建歌单").foregroundStyle(.secondary)
                        } else {
                            playlistShelf(account.createdPlaylists)
                        }
                    } header: {
                        HStack {
                            SectionHeader(title: LocalizedStringKey(account.provider.playlistSectionTitle), action: {
                        openDestination(.librarySection(.createdPlaylists))
                    })
                            Spacer()
                            Button {
                                ButtonHaptics.tap()
                                showNewPlaylist = true
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .accessibilityLabel("新建歌单")
                            .disabled(!account.provider.supports(.playlistCreation))
                        }
                    }
                }

                if account.provider.supports(.playlistSubscriptions) || !account.subscribedPlaylists.isEmpty {
                    Section {
                        if account.subscribedPlaylists.isEmpty {
                            emptyNote("暂无收藏歌单")
                        } else {
                            playlistShelf(account.subscribedPlaylists)
                        }
                    } header: {
                        SectionHeader(title: "收藏的歌单", action: {
                        openDestination(.librarySection(.subscribedPlaylists))
                    })
                    }
                }

                if isPhone {
                    if account.provider.supports(.collectionAlbums) || !account.likedAlbums.isEmpty {
                        Section {
                            if account.likedAlbums.isEmpty {
                                emptyNote(collectionEmptyMessage("还没有收藏专辑"))
                            } else {
                            collectionShelf(count: account.likedAlbums.count) { visibleCount in
                                ForEach(account.likedAlbums.prefix(visibleCount)) { album in
                                    NavigationLink(value: Destination.album(album.id)) {
                                        CoverCardBody(coverURL: album.picUrl?.resizedImageURL(1024),
                                                      title: album.name, subtitle: album.artistName)
                                    }
                                    .buttonStyle(.interactiveCard)
                                }
                            }
                            }
                        } header: {
                            SectionHeader(title: "收藏的专辑", action: {
                        openDestination(.librarySection(.albums))
                    })
                        }
                    }

                    if account.provider.supports(.collectionArtists) || !account.likedArtists.isEmpty {
                        Section {
                            if account.likedArtists.isEmpty {
                                emptyNote(collectionEmptyMessage("还没有收藏歌手"))
                            } else {
                            collectionShelf(count: account.likedArtists.count) { visibleCount in
                                ForEach(account.likedArtists.prefix(visibleCount)) { artist in
                                    NavigationLink(value: Destination.artist(artist.id, artist.name)) {
                                        ProfileDetailArtistCardBody(artist: artist)
                                    }
                                    .buttonStyle(.interactiveCard)
                                }
                            }
                            }
                        } header: {
                            SectionHeader(title: "收藏的歌手", action: {
                        openDestination(.librarySection(.artists))
                    })
                        }
                    }
                }
            }

            Section {
                PlayerClearanceSpacer()
                    .listRowBackground(Color.clear)
            }
        }
    }

    /// A load failure (such as an expired login) replaces the plain empty message.
    private func collectionEmptyMessage(_ empty: String.LocalizationValue) -> String {
        account.sublistsError ?? String(localized: empty)
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typography.secondary)
            .foregroundStyle(.secondary)
            .padding(.vertical, Theme.Spacing.control)
    }

    private func emptyNote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(Theme.Typography.secondary)
            .foregroundStyle(.secondary)
            .padding(.vertical, Theme.Spacing.control)
    }

    private func collectionShelf<Content: View>(count: Int, @ViewBuilder content: @escaping (Int) -> Content) -> some View {
        ProfileDetailCoverShelf(itemCount: count, content: content)
            .padding(.vertical, 8)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private func playlistShelf(_ playlists: [PlaylistSummary]) -> some View {
        ProfileDetailCoverShelf(itemCount: playlists.count, resetKey: playlists.first?.id) { visibleCount in
            ForEach(playlists.prefix(visibleCount)) { playlist in
                NavigationLink(value: Destination.playlist(playlist.id)) {
                    PlaylistCoverCard(playlist: playlist, subtitle: "\(playlist.trackCount) 首")
                }
                .buttonStyle(.interactiveCard)
            }
        }
        .padding(.vertical, 8)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func profileHeader(_ profile: UserProfile) -> some View {
        MusicLibraryHeaderLayout(title: profile.nickname, icon: nil, coverURL: profile.avatarUrl,
                                 circularCover: true, usesPlaylistActions: true) {
            EmptyView()
        } metadata: {
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { listeningStatistics }
                    VStack(alignment: .leading, spacing: 4) { listeningStatistics }
                }
                Text("用户 ID \(account.displayUserID)")
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                Text(profileMetadata)
                    .fixedSize(horizontal: false, vertical: true)
                if profileDetail.error != nil {
                    Button("账户统计加载失败，点此重试") {
                        ButtonHaptics.tap()
                        Task {
                            await profileDetail.load(lifetime: 1800, force: true) {
                                try await NeteaseAPI.userDetail(uid: profile.userId)
                            }
                        }
                    }
                    .font(.caption)
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        } actions: {
            profileActions
        }
    }

    private var guestProfileShortcuts: some View {
        profileActions
    }

    @ViewBuilder
    private var profileMoreActions: some View {
        if (account.provider.supports(.collectionAlbums) || account.provider.supports(.collectionArtists)), !isPhone {
            Button { ButtonHaptics.tap(); openPhoneShortcut(.collections) } label: {
                Label("我的收藏", systemImage: "star")
            }
        }
        if account.provider.supports(.playRanking), isPhone {
            Button { ButtonHaptics.tap(); openPhoneShortcut(.playRanking) } label: {
                Label("播放排行", image: "ProfilePlayRanking")
            }
        }
        if account.provider.supports(.downloads) {
        Button { ButtonHaptics.tap(); openPhoneShortcut(.downloaded, requiresLogin: false) } label: {
            if isPhone {
                Label("我的下载", image: "ProfileDownloads")
            } else {
                Label("下载", systemImage: "arrow.down.circle.fill")
            }
        }
        }
        if account.isLoggedIn {
            Button(role: .destructive) {
                ButtonHaptics.tap()
                Task {
                    do { try await account.logout() }
                    catch { ToastCenter.shared.show(error.localizedDescription) }
                }
            } label: {
                Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
            }
        }
    }

    @ViewBuilder
    private var listeningStatistics: some View {
        if account.provider.supports(.profileStatistics) {
            Text("Lv.\(profileDetail.value?.level.map(String.init) ?? "—")")
            Text("累计听歌 \(profileDetail.value?.listenSongs?.formatted() ?? "—") 首")
        } else { Text(account.provider.name) }
    }

}
