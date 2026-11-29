import SwiftUI

/// Another NetEase user's profile page, opened from the 关注 / 粉丝 lists.
/// Mirrors the official NetEase app's user page: avatar, nickname, signature,
/// follow / follower / playlist counts, and their playlists (created first,
/// then collected). Data comes live from `/v1/user/detail/{uid}` and
/// `/user/playlist`; nothing is faked — a field the endpoints have no value
/// for is simply left out.
///
/// Animation: the page always renders its skeleton first (same heights as the
/// loaded content), and the whole page flips from skeleton to content in one
/// `.loadingCrossfade` — no layout jump, no staggered pop-in. The push itself
/// is the system NavigationLink slide; the destination never appears empty.
struct UserProfilePageView: View {
    let userID: Int

    init(userID: Int) {
        self.userID = userID
    }

    @State private var detail: NeteaseAPI.UserDetailResponse?
    @State private var playlists: [PlaylistSummary] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    private var layout = ProfileDetailLayout()

    private var profile: NeteaseAPI.UserDetailResponse.Profile? { detail?.profile }

    private var createdPlaylists: [PlaylistSummary] {
        playlists.filter { $0.creator?.userId == userID }
    }
    private var collectedPlaylists: [PlaylistSummary] {
        playlists.filter { $0.creator?.userId != userID }
    }

    var body: some View {
        ProfileDetailPage(artworkBackdropURL: profile?.backgroundUrl,
                          usesArtworkBackdrop: true) {
            if let detail, let profile {
                profileHeader(detail: detail, profile: profile)
                playlistSections
            } else if isLoading {
                loadingHeader
                playlistSkeleton
            } else if let errorMessage {
                ErrorStateView(message: errorMessage) { Task { await load() } }
                    .frame(minHeight: 400)
            }
            PlayerClearanceSpacer()
        }
        .loadingCrossfade(detail == nil && isLoading)
        .musicLibraryNavigationTitle(profile?.nickname ?? String(localized: "用户主页"), enabled: true)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
    }

    private func profileHeader(detail: NeteaseAPI.UserDetailResponse,
                               profile: NeteaseAPI.UserDetailResponse.Profile) -> some View {
        PlaylistDetailHero(
            artworkURL: profile.avatarUrl,
            title: profile.nickname ?? String(localized: "用户主页"),
            subtitle: subtitleText(detail: detail, profile: profile),
            avatarURL: nil,
            metadataText: metadataText(profile: profile),
            circularArtwork: true, showsAvatar: false,
            artworkSize: 120
        ) {
            EmptyView()
        }
    }

    private func subtitleText(detail: NeteaseAPI.UserDetailResponse,
                              profile: NeteaseAPI.UserDetailResponse.Profile) -> String {
        if let signature = profile.signature, !signature.isEmpty { return signature }
        if let level = detail.level { return "Lv.\(level)" }
        return ""
    }

    private func metadataText(profile: NeteaseAPI.UserDetailResponse.Profile) -> String {
        var parts: [String] = []
        if let follows = profile.follows { parts.append("\(follows) 关注") }
        if let followeds = profile.followeds { parts.append("\(followeds) 粉丝") }
        if let count = profile.playlistCount { parts.append("\(count) 歌单") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var playlistSections: some View {
        if !createdPlaylists.isEmpty {
            SectionHeader(title: "创建的歌单", subtitle: "\(createdPlaylists.count)")
                .padding(.horizontal, layout.contentInset)
            ForEach(createdPlaylists) { playlistRow($0) }
        }
        if !collectedPlaylists.isEmpty {
            SectionHeader(title: "收藏的歌单", subtitle: "\(collectedPlaylists.count)")
                .padding(.horizontal, layout.contentInset)
            ForEach(collectedPlaylists) { playlistRow($0) }
        }
        if playlists.isEmpty {
            Text("还没有公开歌单")
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .padding(.horizontal, layout.contentInset)
        }
    }

    private func playlistRow(_ playlist: PlaylistSummary) -> some View {
        NavigationLink(value: Destination.playlist(playlist.id)) {
            HStack(spacing: 12) {
                CachedAsyncImage(url: playlist.coverURL?.resizedImageURL(96), animated: false) {
                    Image(systemName: "music.note")
                        .resizable()
                        .foregroundStyle(.secondary)
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(playlist.trackCount) 首")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, layout.contentInset)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var loadingHeader: some View {
        MusicLibraryHeaderSkeleton(circularCover: true)
    }

    /// Skeleton rows at the same 60pt height as the loaded playlist rows, so
    /// the page never changes height when the data arrives.
    private var playlistSkeleton: some View {
        VStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { _ in
                HStack(spacing: 12) {
                    SkeletonView(cornerRadius: 8)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 6) {
                        SkeletonView(cornerRadius: 4)
                            .frame(width: 140, height: 16)
                        SkeletonView(cornerRadius: 4)
                            .frame(width: 60, height: 13)
                    }
                    Spacer()
                }
                .padding(.horizontal, layout.contentInset)
                .padding(.vertical, 6)
            }
        }
        .accessibilityHidden(true)
    }

    private func load() async {
        guard detail == nil else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let fetchedDetail = NeteaseAPI.userDetail(uid: userID)
            async let fetchedPlaylists = NeteaseAPI.userPlaylists(uid: userID)
            let (fetched, lists) = try await (fetchedDetail, fetchedPlaylists)
            guard fetched.profile != nil else {
                throw NeteaseAPIError.business(code: -1, message: String(localized: "该账号已注销或无法查看"))
            }
            detail = fetched
            playlists = lists
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
