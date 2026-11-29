import SwiftUI

/// The 关注 / 粉丝 list behind the profile stats on the 我的 page.
/// Data is fetched live from NetEase on every open (`/user/follows`,
/// `/user/followeds`); nothing is cached. NetEase-only: other platforms do
/// not expose follow counts, so the stats row never appears for them.
struct ProfileFollowListView: View {
    enum Kind: Identifiable, Hashable {
        case follows
        case followeds

        var id: Self { self }

        var title: String {
            switch self {
            case .follows: return String(localized: "关注")
            case .followeds: return String(localized: "粉丝")
            }
        }
    }

    let kind: Kind
    let uid: Int
    @Environment(\.dismiss) private var dismiss

    @State private var users: [NeteaseAPI.FollowUser] = []
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading, users.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载…").foregroundStyle(.secondary)
                    }
                } else if let errorMessage, users.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(errorMessage)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重试") { Task { await load(reset: true) } }
                            .buttonStyle(.bordered)
                    }
                    .padding()
                } else if users.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "person.2")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(kind == .follows ? "还没有关注任何人" : "还没有粉丝")
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                } else {
                    List(users) { user in
                        Group {
                            if user.userId > 0 {
                                NavigationLink(value: Destination.user(user.userId)) {
                                    followRow(user)
                                }
                            } else {
                                // Cancelled account: no profile page exists.
                                Button {
                                    ToastCenter.shared.show(String(localized: "该账号已注销"))
                                } label: {
                                    followRow(user)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .onAppear {
                            if user == users.last { Task { await loadMore() } }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { await load(reset: true) }
                }
            }
            .navigationTitle(kind.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .overlay(alignment: .bottom) {
                if isLoadingMore { ProgressView().padding(.bottom, 12) }
            }
            // navigationDestination must be registered on a view INSIDE the
            // NavigationStack, not on the stack itself: attached to the stack,
            // pushes silently do nothing (the follows/followers rows tapped
            // with no effect in beta.4). Same placement as the main window
            // stacks (IOSMainWindow.tabStack, MainWindow detailStack).
            .appDestinations()
        }
        .task { await load(reset: true) }
    }

    private func followRow(_ user: NeteaseAPI.FollowUser) -> some View {
        HStack(spacing: 12) {
            CachedAsyncImage(url: user.avatarUrl?.resizedImageURL(96), animated: false) {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary)
            }
            .frame(width: 44, height: 44)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(user.nickname)
                        .font(.headline)
                        .lineLimit(1)
                    if user.mutual == true {
                        Text("互相关注")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                if let signature = user.signature, !signature.isEmpty {
                    Text(signature)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func load(reset: Bool) async {
        guard reset else { return }
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let page = try await fetch(offset: 0)
            users = page.users
            hasMore = page.more
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoadingMore, !isLoading else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await fetch(offset: users.count)
            users += page.users.filter { !users.contains($0) }
            hasMore = page.more
        } catch {
            // Keep the loaded rows; a toast is enough for a failed next page.
            ToastCenter.shared.show(error.localizedDescription)
        }
    }

    private func fetch(offset: Int) async throws -> (users: [NeteaseAPI.FollowUser], more: Bool) {
        switch kind {
        case .follows: return try await NeteaseAPI.userFollows(uid: uid, offset: offset)
        case .followeds: return try await NeteaseAPI.userFolloweds(uid: uid, offset: offset)
        }
    }
}
