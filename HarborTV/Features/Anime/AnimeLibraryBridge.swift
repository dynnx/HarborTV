import SwiftUI

/// What the stream picker is opened with: the Kitsu-keyed title, the episode to play and the whole list.
struct AnimePlayTarget {
    var item: MediaItem
    var episode: Episode?
    var episodes: [Episode]
}

/// The episode the primary action plays, and how the button reads.
struct AnimeEpisodePick {
    enum Kind { case play, resume, next }
    var episode: Episode
    var kind: Kind

    var label: String {
        switch kind {
        case .play: return "Play E\(episode.number)"
        case .resume: return "Resume E\(episode.number)"
        case .next: return "Next episode · E\(episode.number)"
        }
    }
    var symbol: String { kind == .resume ? "arrow.counterclockwise" : "play.fill" }
}

/// Glue between anime titles and `LibraryStore`: one record per Kitsu entry, films stored as movies.
@MainActor
enum AnimeLibraryBridge {
    /// The item library calls and the stream picker use: films are type `.movie` (stream type "movie"), everything else `.anime`.
    static func item(_ item: MediaItem) -> MediaItem {
        var copy = item
        copy.type = item.isAnimeMovie ? .movie : .anime
        return copy
    }

    static var animeHistory: [LibraryHistoryEntry] { LibraryStore.shared.history.filter { $0.item.isAnimeID } }

    /// Finished anime ids, for the "hide watched" filter and the hero.
    static var watchedIDs: Set<String> { Set(animeHistory.filter(\.isWatched).map(\.item.id)) }

    /// Continue Watching scoped to anime ids, one card per franchise.
    static var continueWatching: [ContinueWatchingEntry] {
        let entries = LibraryStore.shared.continueWatching
        let kept = Set(AnimeCatalog.continueWatching(entries.map(\.item)).map(\.id))
        return entries.filter { kept.contains($0.id) }
    }

    /// Which episode Play should start: the one in Continue Watching, else the one in progress, else the first
    /// released episode after the last watched one, else the first episode.
    static func pick(item: MediaItem, episodes: [Episode], preferredEpisodeID: String? = nil) -> AnimeEpisodePick? {
        guard !episodes.isEmpty else { return nil }
        let library = LibraryStore.shared
        let resuming = library.continueWatching.first { $0.item.id == item.id }
        // Watched further on AniList than here: go on from there, unless one episode was asked for.
        if preferredEpisodeID == nil, let list = AniListLibrary.shared.anime(for: item), list.status != .repeating, list.progress > 0 {
            let seen = episodes.last { $0.season >= 1 && library.isWatched(item: item, episode: $0) }?.number ?? 0
            if list.progress >= max(resuming?.episode ?? 0, seen),
               let next = episodes.first(where: { $0.season >= 1 && $0.number == list.nextNumber }), next.isReleased {
                return AnimeEpisodePick(episode: next, kind: library.resumePosition(for: item, episodeID: next.id) == nil ? .next : .resume)
            }
        }
        if let entry = resuming,
           let id = entry.episodeID ?? preferredEpisodeID, let episode = episodes.first(where: { $0.id == id }) {
            return AnimeEpisodePick(episode: episode, kind: entry.isUpNext || entry.progress <= 0 ? .next : .resume)
        }
        if let id = preferredEpisodeID, let episode = episodes.first(where: { $0.id == id }) {
            return AnimeEpisodePick(episode: episode, kind: library.resumePosition(for: item, episodeID: id) == nil ? .play : .resume)
        }
        let regular = episodes.filter { $0.season >= 1 }
        let ordered = regular.isEmpty ? episodes : regular
        if let lastWatched = ordered.lastIndex(where: { library.isWatched(item: item, episode: $0) }) {
            if let next = ordered[(lastWatched + 1)...].first(where: { $0.isReleased && !library.isWatched(item: item, episode: $0) }) {
                let resumes = library.resumePosition(for: item, episodeID: next.id) != nil
                return AnimeEpisodePick(episode: next, kind: resumes ? .resume : .next)
            }
            return AnimeEpisodePick(episode: ordered[0], kind: .play)
        }
        if let started = ordered.last(where: { library.resumePosition(for: item, episodeID: $0.id) != nil }) {
            return AnimeEpisodePick(episode: started, kind: .resume)
        }
        return AnimeEpisodePick(episode: ordered[0], kind: .play)
    }

    /// Resolves a card (any anime id scheme) to something the stream picker can open without the detail page.
    /// Nil when the title has no Kitsu entry or no episode list yet: open the detail page instead.
    static func resolve(_ item: MediaItem, preferredEpisodeID: String? = nil) async -> AnimePlayTarget? {
        var entry = await AnimeService.kitsuID(for: item)
        if entry == nil { entry = await AnimeService.kitsuID(title: item.title) }
        guard let entry else { return nil }
        var play = item
        play.id = "kitsu:\(entry)"
        play.kitsuID = entry
        if item.isAnimeMovie || play.isAnimeMovie {
            play.type = .movie
            return AnimePlayTarget(item: play, episode: nil, episodes: [])
        }
        play.type = .anime
        let episodes = await AnimeService.quickEpisodes(for: play)
        guard let pick = pick(item: play, episodes: episodes, preferredEpisodeID: preferredEpisodeID), pick.episode.isReleased else { return nil }
        return AnimePlayTarget(item: play, episode: pick.episode, episodes: episodes)
    }
}

/// Long-press menu shared by every anime card: library and watched state.
struct AnimeTitleMenu: ViewModifier {
    let item: MediaItem
    @Environment(\.navigate) private var navigate

    func body(content: Content) -> some View {
        content.contextMenu {
            let library = LibraryStore.shared
            let record = AnimeLibraryBridge.item(item)
            let saved = library.isInLibrary(record)
            let watched = library.isWatched(item: record, episode: nil)
            Button { navigate(.detail(item)) } label: { Label("Details", systemImage: "info.circle") }
            Button { library.toggle(record) } label: {
                Label(saved ? "Remove from library" : "Add to library", systemImage: saved ? "bookmark.slash" : "bookmark")
            }
            Button { library.markWatched(item: record, episode: nil, watched: !watched) } label: {
                Label(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "eye.slash" : "checkmark.circle")
            }
        }
    }
}

extension View {
    func animeTitleMenu(_ item: MediaItem) -> some View { modifier(AnimeTitleMenu(item: item)) }
}
