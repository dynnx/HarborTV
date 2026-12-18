import SwiftUI

extension Route {
    /// The page of a listed title: the anime page, or the manga page that finds it in the sources.
    static func aniListTitle(_ entry: AniListEntry) -> Route { entry.kind == .anime ? .detail(entry.mediaItem) : .mangaListing(entry) }
    static func aniListPage(_ entry: AniListEntry) -> Route {
        .webLink(entry.title, "Scan this with your phone to open the AniList page.", url: entry.siteURL)
    }
}

/// The long-press menu shared by every AniList card. `navigate` is passed in: menus don't see the card's environment.
struct AniListMenu: View {
    let entry: AniListEntry
    let navigate: NavigateAction

    var body: some View {
        if AniListLibrary.shared.isActive {
            if entry.isReady, entry.status != nil {
                Button { Task { await AniListLibrary.shared.advance(entry) } } label: {
                    Label("Mark \(entry.unit) \(entry.nextNumber) \(entry.kind == .anime ? "watched" : "read")", systemImage: "checkmark.circle")
                }
            }
            Button { navigate(.aniListEditor(entry)) } label: {
                Label(entry.status == nil ? "Add to AniList" : "Edit on AniList", systemImage: "slider.horizontal.3")
            }
        }
        Button { navigate(.aniListPage(entry)) } label: { Label("Open AniList page", systemImage: "qrcode") }
    }
}

/// Poster with the title and one line under it, for anime and manga alike.
struct AniListCard: View {
    let entry: AniListEntry
    var caption: String? = nil
    @Environment(\.navigate) private var navigate

    var body: some View {
        MangaCoverCard(manga: entry.summary, progress: entry.status == nil || entry.status == .completed ? nil : entry.fraction, caption: caption,
                       menu: { AnyView(AniListMenu(entry: entry, navigate: navigate)) }) { navigate(.aniListTitle(entry)) }
    }
}

struct AniListRail: View {
    let title: String
    var subtitle: String? = nil
    let entries: [AniListEntry]
    var caption: (AniListEntry) -> String? = { _ in nil }

    var body: some View {
        CardRow(title: title, subtitle: subtitle, items: entries, id: \.id) { AniListCard(entry: $0, caption: caption($0)) }
    }
}

/// The Anime room's rails from the viewer's lists.
struct AniListAnimeShelves: View {
    var body: some View {
        let lists = AniListLibrary.shared
        if lists.isOnShelves {
            let soon = lists.upcoming
            if !soon.isEmpty {
                AniListRail(title: "Airing next", subtitle: "From your AniList", entries: Array(soon.prefix(20))) { entry in
                    [entry.nextEpisode.map { "Ep \($0)" }, entry.airsText].compactMap { $0 }.joined(separator: " ")
                }
            }
            let plan = lists.entries(.anime, .planning).filter { $0.mediaStatus != "NOT_YET_RELEASED" }
            if !plan.isEmpty { AniListRail(title: "Plan to watch", subtitle: "From your AniList", entries: Array(plan.prefix(30))) }
        }
    }
}

// MARK: - Continue watching

/// One card of Continue watching: something started in Harbor, or the next episode from AniList.
enum WatchingItem: Identifiable {
    case library(ContinueWatchingEntry)
    case listed(AniListEntry)

    var id: String {
        switch self {
        case .library(let entry): return "l:" + entry.id
        case .listed(let entry): return "a:\(entry.id)"
        }
    }

    /// The same show under both: the card that is further along wins, so a title never appears twice.
    /// `finished` says whether the next episode was already watched in Harbor (AniList may not have heard yet).
    static func merge(_ library: [ContinueWatchingEntry], _ listed: [AniListEntry], finished: (AniListEntry) -> Bool = { _ in false }) -> [WatchingItem] {
        var local = library
        var out: [(Date, WatchingItem)] = []
        for entry in listed where !finished(entry) {
            let ids = entry.catalogIDs
            if let i = local.firstIndex(where: { ids.contains($0.item.id) }) {
                guard entry.nextNumber > (local[i].episode ?? 0), local[i].item.type != .movie else { continue }
                local.remove(at: i)
            } else if local.contains(where: { !$0.item.isAnimeID && AnimeText.franchiseKey($0.item.title) == AnimeText.franchiseKey(entry.title) }) {
                // Started from a TV catalog, whose season numbers AniList doesn't use: keep the one with a real position.
                continue
            }
            out.append((entry.updatedAt ?? .distantPast, .listed(entry)))
        }
        out += local.map { ($0.lastWatched ?? .distantPast, .library($0)) }
        return out.sorted { $0.0 > $1.0 }.map(\.1)
    }

    @MainActor
    static func current(_ library: [ContinueWatchingEntry]) -> [WatchingItem] {
        let lists = AniListLibrary.shared, store = LibraryStore.shared
        return merge(library, lists.isOnShelves ? lists.continueWatching : []) { entry in
            let item = AnimeLibraryBridge.item(entry.mediaItem)
            guard let id = entry.nextVideoID, item.type != .movie else { return store.isWatched(item: item, episode: nil) }
            return store.isWatched(item: item, episode: Episode(id: id, title: "", season: 1, number: entry.nextNumber))
        }
    }
}

extension AniListEntry {
    /// The stream id of the next episode, when the title's Kitsu entry is known.
    var nextVideoID: String? { kitsuID.map { "kitsu:\($0):\(nextNumber)" } }

    /// What to play next: the episode after the last one on the list, whatever this Apple TV remembers.
    @MainActor
    func nextEpisodeToPlay() async -> AnimePlayTarget? {
        guard var target = await AnimeLibraryBridge.resolve(mediaItem) else { return nil }
        if target.episode == nil { return target }
        guard let next = target.episodes.first(where: { $0.season >= 1 && $0.number == nextNumber && $0.isReleased }) else { return nil }
        target.episode = next
        return target
    }
}

/// The next episode of a title being watched on AniList; selecting it goes straight to its streams.
struct AniListContinueCard: View {
    let entry: AniListEntry
    /// Looks like the other cards of Home's Continue Watching.
    var onHome = false
    @State private var opening = false
    @Environment(\.navigate) private var navigate

    var body: some View {
        let item = entry.mediaItem, isFilm = entry.format == "MOVIE"
        if Studio.on, onHome {
            HomeArtCard(item: item, line: isFilm ? "Film" : "Episode \(entry.nextNumber)", label: "Up next", spoken: "Up next, AniList", busy: opening, action: open) { menu }
        } else if Studio.on {
            AnimeWideCard(title: item.title, tag: isFilm ? nil : "E\(entry.nextNumber)", detail: studioDetail(isFilm),
                          image: item.backdrop, fallback: item.poster, badge: "Up next", busy: opening, action: open) { menu }
        } else {
            HomeWideCard(item: entry.mediaItem, subtitle: entry.nextLabel + " · AniList", badge: "Up next", busy: opening, action: open) { menu }
        }
    }

    private func studioDetail(_ isFilm: Bool) -> String {
        if isFilm { return "Film, AniList" }
        if let behind = entry.behind, behind > 1 { return "\(behind) to watch, AniList" }
        return "AniList"
    }

    @ViewBuilder private var menu: some View {
        Button { navigate(.detail(entry.mediaItem)) } label: { Label("Details", systemImage: "info.circle") }
        AniListMenu(entry: entry, navigate: navigate)
        Button(role: .destructive) { AniListLibrary.shared.hide(entry) } label: { Label("Remove from Continue Watching", systemImage: "xmark.circle") }
    }

    private func open() {
        guard !opening else { return }
        opening = true
        Task {
            let target = await entry.nextEpisodeToPlay()
            opening = false
            if let target {
                navigate(.streams(target.item, episode: target.episode, episodes: target.episodes))
            } else {
                navigate(.detail(entry.mediaItem))
            }
        }
    }
}
