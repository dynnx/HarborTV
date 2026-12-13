import SwiftUI
import Observation

/// Loads one anime entry for the detail page and keeps the page's episode window.
@MainActor
@Observable
final class AnimeDetailModel {
    /// Episodes drawn at a time; longer lists are split into numbered ranges so 1000-episode shows stay light.
    static let pageSize = 50

    private(set) var detail: AnimeDetail?
    private(set) var failure: String?
    private(set) var isLoading = false
    /// The franchise entry being switched to from the season chips.
    private(set) var switchingTo: String?
    var episodePage = 0

    @ObservationIgnored private var requested: String?
    /// The page keeps whatever entry it shows (the season chips may have moved it) when it reappears.
    @ObservationIgnored private var started = false

    /// The title as the library and the stream picker know it: id "kitsu:<entry>", a film typed `.movie`.
    var playItem: MediaItem? {
        guard let detail else { return nil }
        var item = detail.item
        item.id = "kitsu:\(detail.kitsuID)"
        item.kitsuID = detail.kitsuID
        item.type = detail.isMovie ? .movie : .anime
        return item
    }

    var pageCount: Int {
        guard let count = detail?.episodes.count, count > 0 else { return 0 }
        return (count + Self.pageSize - 1) / Self.pageSize
    }

    func range(ofPage page: Int) -> Range<Int> {
        let count = detail?.episodes.count ?? 0
        let start = min(max(page, 0) * Self.pageSize, count)
        return start..<min(start + Self.pageSize, count)
    }

    var visibleEpisodes: ArraySlice<Episode> {
        guard let detail else { return [] }
        return detail.episodes[range(ofPage: min(episodePage, max(pageCount - 1, 0)))]
    }

    func load(_ item: MediaItem, force: Bool = false) async {
        guard force || !started || (detail == nil && failure == nil && !isLoading) else { return }
        started = true
        requested = item.id
        isLoading = true
        failure = nil
        defer { isLoading = false }
        do {
            let loaded = try await AnimeService.detail(for: item)
            guard requested == item.id else { return }
            apply(loaded)
        } catch is CancellationError {
            started = false
        } catch {
            guard requested == item.id else { return }
            failure = error.localizedDescription
        }
    }

    /// Season chips swap the page in place; the current entry stays on screen until the next one has loaded.
    func open(_ entry: MediaItem) async {
        guard switchingTo == nil, entry.id != detail?.item.id else { return }
        switchingTo = entry.id
        defer { switchingTo = nil }
        guard let loaded = try? await AnimeService.detail(for: entry) else { return }
        requested = entry.id
        apply(loaded)
    }

    private func apply(_ loaded: AnimeDetail) {
        detail = loaded
        episodePage = 0
        guard let item = playItem, !loaded.episodes.isEmpty else { return }
        LibraryStore.shared.registerEpisodes(for: item, episodes: loaded.episodes)
        if let pick = AnimeLibraryBridge.pick(item: item, episodes: loaded.episodes),
           let index = loaded.episodes.firstIndex(where: { $0.id == pick.episode.id }) {
            episodePage = index / Self.pageSize
        }
    }
}
