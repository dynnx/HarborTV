import SwiftUI

/// Turns a Continue Watching card into the exact thing to play.
enum HomeResume {
    struct Target {
        var item: MediaItem
        var episode: Episode
        var episodes: [Episode]
    }

    /// The episode a series card points at, with the show's full episode list for next/previous.
    /// Nil when the card names no episode or the list does not contain it; the caller opens the detail page instead.
    static func target(for entry: ContinueWatchingEntry) async -> Target? {
        guard entry.episodeID != nil || (entry.episode ?? 0) > 0 else { return nil }
        func match(_ list: [Episode]) -> Episode? {
            if let id = entry.episodeID, let hit = list.first(where: { $0.id == id }) { return hit }
            guard let number = entry.episode, number > 0 else { return nil }
            let season = entry.season ?? 1
            return list.first { $0.season == season && $0.number == number }
        }
        // Cinemeta is the canonical list for IMDb ids and a single cached request, so try it before the full detail.
        if entry.item.id.hasPrefix("tt"), let list = try? await CinemetaClient.episodes(imdbID: entry.item.id), let episode = match(list) {
            return Target(item: entry.item, episode: episode, episodes: list)
        }
        guard let detail = try? await MetadataService.detail(for: entry.item) else { return nil }
        var list = detail.episodes
        if match(list) == nil { list = await MetadataService.allEpisodes(for: detail) }
        guard let episode = match(list) else { return nil }
        return Target(item: entry.item, episode: episode, episodes: list)
    }

    /// "S2 · E4 · 23m left", "Episode 7 · Up next", "1h 12m left".
    static func caption(for entry: ContinueWatchingEntry) -> String {
        var parts: [String] = []
        if entry.item.type != .movie, let number = entry.episode, number > 0 {
            if entry.item.isAnimeID || entry.item.type == .anime {
                parts.append("Episode \(number)")
            } else {
                parts.append("S\(entry.season ?? 1) · E\(number)")
            }
        }
        if entry.isUpNext {
            parts.append("Up next")
        } else if entry.duration > 0 {
            let minutes = max(0, Int((entry.remaining / 60).rounded()))
            if minutes < 1 { parts.append("Almost done") }
            else if minutes < 60 { parts.append("\(minutes)m left") }
            else { parts.append("\(minutes / 60)h \(minutes % 60)m left") }
        }
        return parts.joined(separator: " · ")
    }
}

/// The Continue Watching rail: 16:9 cards with progress; selecting one resumes the right video.
struct HomeContinueWatchingRow: View {
    let items: [WatchingItem]

    @State private var opening: String?
    @Environment(\.navigate) private var navigate

    var body: some View {
        CardRow(title: "Continue watching", items: items, id: \.id) { item in
            switch item {
            case .library(let entry): card(entry)
            case .listed(let entry): AniListContinueCard(entry: entry)
            }
        }
    }

    private func card(_ entry: ContinueWatchingEntry) -> some View {
        HomeWideCard(item: entry.item, subtitle: HomeResume.caption(for: entry),
                     progress: entry.isUpNext ? nil : entry.progress,
                     badge: entry.isUpNext ? "Up next" : nil,
                     busy: opening == entry.id) {
            open(entry)
        } menu: {
            Button { navigate(.detail(entry.item)) } label: { Label("Details", systemImage: "info.circle") }
            Button { markWatched(entry) } label: { Label("Mark watched", systemImage: "checkmark.circle") }
            Button(role: .destructive) { LibraryStore.shared.dismissFromContinueWatching(entry) } label: {
                Label("Remove from Continue Watching", systemImage: "xmark.circle")
            }
        }
    }

    private func open(_ entry: ContinueWatchingEntry) {
        guard entry.item.type.isEpisodic else {
            navigate(.streams(entry.item))
            return
        }
        guard opening == nil else { return }
        opening = entry.id
        Task {
            let target = await HomeResume.target(for: entry)
            opening = nil
            if let target {
                LibraryStore.shared.registerEpisodes(for: target.item, episodes: target.episodes)
                navigate(.streams(target.item, episode: target.episode, episodes: target.episodes))
            } else {
                navigate(.detail(entry.item))
            }
        }
    }

    /// Marks the card's own episode for a show (so the row moves on to the next one), the whole title for a movie.
    private func markWatched(_ entry: ContinueWatchingEntry) {
        var episode: Episode?
        if entry.item.type.isEpisodic, let id = entry.episodeID, let number = entry.episode, number > 0 {
            episode = Episode(id: id, title: "Episode \(number)", season: entry.season ?? 1, number: number)
        }
        LibraryStore.shared.markWatched(item: entry.item, episode: episode, watched: true)
    }
}

/// Recently aired episodes of shows in Continue Watching.
struct HomeNewEpisodesRow: View {
    let episodes: [HomeNewEpisode]

    @Environment(\.navigate) private var navigate

    var body: some View {
        let model = HomeModel.shared
        CardRow(title: "New episodes", subtitle: "From shows you're watching", items: episodes, id: \.id) { card in
            HomeWideCard(item: card.show, image: card.episode.thumbnail,
                         subtitle: "\(card.episode.code) · \(card.episode.title)", badge: "New") {
                navigate(.streams(card.show, episode: card.episode, episodes: model.episodes(forShow: card.show.id)))
            } menu: {
                Button { navigate(.detail(card.show)) } label: { Label("Details", systemImage: "info.circle") }
                Button {
                    LibraryStore.shared.markWatched(item: card.show, episode: card.episode, watched: true)
                    model.dismissNewEpisodes([card.key])
                } label: { Label("Mark watched", systemImage: "checkmark.circle") }
                Button { model.dismissNewEpisodes([card.key]) } label: { Label("Dismiss", systemImage: "xmark.circle") }
                Button(role: .destructive) { model.dismissNewEpisodes(episodes.map(\.key)) } label: {
                    Label("Dismiss all", systemImage: "xmark.circle.fill")
                }
            }
        }
    }
}

/// The first-run hint: Home works without any setup, and says what would make it richer.
struct HomeSetupBanner: View {
    let needsKey: Bool
    let needsAccount: Bool

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var message: String {
        if needsKey { return "Add a free TMDB key for richer rows" }
        return "Sign in to Stremio to sync your library and addons"
    }

    var body: some View {
        HStack(spacing: 20) {
            Image(systemName: "sparkles").font(.system(size: 28, weight: .semibold)).foregroundStyle(theme.accent)
            Text(message).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
            Spacer(minLength: 20)
            if needsKey {
                Button("Add TMDB key") { navigate(.settings("keys")) }.buttonStyle(HarborButtonStyle(.primary, compact: true))
            }
            if needsAccount {
                Button("Sign in to Stremio") { navigate(.settings("account")) }
                    .buttonStyle(HarborButtonStyle(needsKey ? .secondary : .primary, compact: true))
            }
            Button("Dismiss") { AppSettings.shared[.homeSetupBannerDismissed] = true }
                .buttonStyle(HarborButtonStyle(.ghost, compact: true))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 16)
        .background(theme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(theme.edgeSoft, lineWidth: 1))
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}
