import Foundation

/// Search-page history: keywords the user has searched, most recent first.
/// Persisted in UserDefaults; shown on the search page while the field is
/// empty. Tapping an entry re-runs that search.
@MainActor
final class SearchHistoryStore: ObservableObject {
    static let shared = SearchHistoryStore()

    private static let storageKey = "search.history.keywords"
    private static let maxCount = 10

    @Published private(set) var keywords: [String] = []

    init() {
        keywords = Self.load()
    }

    /// Record a searched keyword: trimmed, de-duplicated, moved to the top.
    func record(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        keywords.removeAll { $0 == trimmed }
        keywords.insert(trimmed, at: 0)
        if keywords.count > Self.maxCount {
            keywords = Array(keywords.prefix(Self.maxCount))
        }
        save()
    }

    /// Clear all recorded keywords.
    func clear() {
        keywords = []
        save()
    }

    private static func load() -> [String] {
        (UserDefaults.standard.array(forKey: storageKey) as? [String]) ?? []
    }

    private func save() {
        UserDefaults.standard.set(keywords, forKey: Self.storageKey)
    }
}
