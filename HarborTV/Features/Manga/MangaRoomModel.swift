import SwiftUI
import Observation

/// Data behind the manga room: merged feeds from the viewer's servers, per-extension rails and the keyless catalogue.
@MainActor
@Observable
final class MangaRoomModel {
    private(set) var hasSource = MangaCatalog.hasSource
    private(set) var popular: Loadable<[MangaSummary]> = .idle
    private(set) var latest: [MangaSummary] = []
    private(set) var serverLibrary: [MangaSummary] = []
    /// MangaUpdates' best rated series; nil while loading.
    private(set) var topRated: [MangaSummary]?
    private(set) var tags: [MangaTag] = []
    private(set) var tagRails: [String: Loadable<[MangaSummary]>] = [:]
    /// The card under focus, shown in the hero.
    private(set) var focused: MangaSummary?

    @ObservationIgnored private var focusTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    static let sourceRailLimit = 8
    static let categoryRailLimit = 4

    var featured: MangaSummary? {
        focused ?? popular.value?.first { $0.cover != nil } ?? topRated?.first
    }

    /// Rails shown under the merged feeds: the server's categories first, then one per extension.
    var railTags: [MangaTag] {
        Array(tags.filter { $0.group == "Categories" }.prefix(Self.categoryRailLimit))
            + Array(tags.filter { $0.group == "Sources" }.prefix(Self.sourceRailLimit))
    }
    var hiddenSourceCount: Int { max(0, tags.filter { $0.group == "Sources" }.count - Self.sourceRailLimit) }

    func focus(_ manga: MangaSummary) {
        guard manga.id != focused?.id else { return }
        focusTask?.cancel()
        focusTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.3)) { self?.focused = manga } }
        }
    }

    func load(force: Bool = false) async {
        let sourceNow = MangaCatalog.hasSource
        if !force, sourceNow == hasSource, popular.value != nil || (!sourceNow && topRated != nil) { return }
        generation += 1
        let run = generation
        hasSource = sourceNow
        focused = nil
        if force { tagRails = [:] }
        if topRated == nil {
            Task { [weak self] in
                let top = await MangaUpdatesClient.top(limit: 40).map(\.summary)
                self?.topRated = top
            }
        }
        guard sourceNow else {
            popular = .loaded([]); latest = []; tags = []; serverLibrary = []
            return
        }
        if popular.value == nil { popular = .loading }
        async let tagList = MangaCatalog.tags()
        async let latestList = try? MangaCatalog.latest()
        async let libraryList = try? MangaCatalog.serverLibrary()
        do {
            let items = try await MangaCatalog.popular()
            guard run == generation else { return }
            popular = .loaded(items)
        } catch {
            guard run == generation else { return }
            popular = .failed(error.localizedDescription)
        }
        let (loadedTags, loadedLatest, loadedLibrary) = await (tagList, latestList, libraryList)
        guard run == generation else { return }
        tags = loadedTags
        latest = loadedLatest ?? []
        serverLibrary = loadedLibrary ?? []
    }

    /// Loads the first page of one extension's (or category's) rail when it scrolls into view.
    func loadRail(_ tag: MangaTag) async {
        if let state = tagRails[tag.id], state.value != nil || state.isLoading { return }
        tagRails[tag.id] = .loading
        do {
            let page = try await MangaCatalog.browse(tag: tag.id, kind: .popular, page: 1)
            tagRails[tag.id] = .loaded(page.items)
        } catch {
            tagRails[tag.id] = .failed(error.localizedDescription)
        }
    }
}
