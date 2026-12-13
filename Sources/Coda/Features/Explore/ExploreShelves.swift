import SwiftUI

/// The full playlist list of one category, opened from a browse card.
/// PlaylistCategoryView: a grid of cover cards — title + creator —
/// and tapping one opens the playlist. Data still comes from
/// ExploreViewModel, which dispatches to the current platform.
struct ExploreCategoryView: View {
    let category: String
    private var phoneLayout = PhonePageLayout()
    @StateObject private var model = ExploreViewModel()
    /// One token per entry: the stagger cache keys cards by id and only
    /// animates each id once, so without this a category whose list never
    /// changes (e.g. Kugou's fixed 40) would pop in fully formed on every
    /// visit after the first. A fresh token per entry replays the entrance
    /// every time, like NetEase's shifting hot list does naturally.
    @State private var entryToken = UUID()

    init(category: String) { self.category = category }

    var body: some View {
        ScenePreservingScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.section) {
                if let error = model.errorMessage {
                    ErrorStateView(message: error) { Task { await model.refresh(force: true) } }
                }
                CardGrid {
                    ForEach(Array(model.playlists.enumerated()), id: \.element.id) { index, playlist in
                        NavigationLink(value: Destination.playlist(playlist.id)) {
                            CoverCardBody(coverURL: playlist.coverURL?.resizedImageURL(1024),
                                          title: playlist.name,
                                          subtitle: playlist.creator?.nickname)
                        }
                        .simultaneousGesture(TapGesture().onEnded { ButtonHaptics.tap() })
                        .buttonStyle(.plain)
                        .staggeredAppearance(index: index % 10, id: "explore-category-\(playlist.id)-\(entryToken.uuidString.prefix(8))")
                    }
                }
                .padding(.horizontal, phoneLayout.contentInset)
                .pageHeaderTopPadding(8)

                if model.isLoading {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Spacing.phonePage)
                } else if model.hasMore && model.errorMessage == nil {
                    Color.clear.frame(height: 1)
                        .onAppear { Task { await model.loadMore() } }
                } else if model.playlists.isEmpty, model.errorMessage == nil, model.selectedCategory == category {
                    EmptyStateView(icon: "music.note.list", title: "暂无歌单")
                        .padding(.vertical, Theme.Spacing.section)
                }

                PlayerClearanceSpacer()
            }
        }
        .navigationTitle(LocalizedStringKey(category))
        .task {
            if model.selectedCategory != category {
                model.select(category)
            } else {
                await model.refresh()
            }
        }
    }
}
