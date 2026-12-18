import SwiftUI

/// A playlist movie: poster, what the provider knows about it, and Play.
struct LiveVODMovieView: View {
    let movie: IPTVVodMovie

    @State private var detail: IPTVVodMovieDetail?
    @State private var loading = true
    @State private var notice: String?
    @Environment(\.theme) private var theme
    @FocusState private var playFocused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let backdrop = detail?.backdrop.flatMap({ URL(string: $0) }) {
                HeroBackdrop(url: backdrop, height: 700).ignoresSafeArea()
            }
            ScrollView {
                HStack(alignment: .top, spacing: 60) {
                    RemoteImage(url: movie.posterURL, maxPixel: 900) { PosterFallback(item: movie.mediaItem) }
                        .frame(width: 400, height: 600)
                        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                    VStack(alignment: .leading, spacing: 22) {
                        Text(movie.title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(3).minimumScaleFactor(0.5)
                        Text(facts.joined(separator: "  ·  ")).font(.harborLabel).foregroundStyle(theme.inkMuted)
                        if let plot = detail?.plot, !plot.isEmpty {
                            Text(plot).font(.harborBody).foregroundStyle(theme.inkMuted).lineSpacing(5).lineLimit(8)
                        } else if loading, Studio.on {
                            VStack(alignment: .leading, spacing: 14) {
                                StudioSkeleton(radius: 8).frame(width: 860, height: 24)
                                StudioSkeleton(radius: 8).frame(width: 780, height: 24)
                                StudioSkeleton(radius: 8).frame(width: 480, height: 24)
                            }
                        } else if loading {
                            ProgressView()
                        }
                        HStack(alignment: .top, spacing: 50) {
                            if let director = detail?.director, !director.isEmpty { LabeledFact(label: "Director", value: director) }
                            if let cast = detail?.cast, !cast.isEmpty { LabeledFact(label: "Cast", value: cast).frame(maxWidth: 620, alignment: .leading) }
                        }
                        if let notice {
                            Text(notice).font(.harborCaption).foregroundStyle(theme.danger)
                        }
                        Button {
                            if let request = IPTVPlayback.request(for: movie, detail: detail) {
                                PlayerPresenter.shared.play(request)
                            } else {
                                notice = "This title has no playable address."
                            }
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused($playFocused)
                        .padding(.top, 10)
                    }
                    .frame(maxWidth: 1100, alignment: .leading)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 80)
                .padding(.bottom, 100)
            }
        }
        .defaultFocus($playFocused, true)
        .task {
            detail = try? await IPTVVodStore.shared.detail(for: movie)
            loading = false
        }
    }

    private var facts: [String] {
        var parts: [String] = []
        if let year = movie.year { parts.append(String(year)) }
        if let seconds = detail?.durationSeconds, seconds > 0 { parts.append(FactsLine.runtime(max(1, seconds / 60))) }
        if let rating = detail?.rating ?? movie.rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        if let genre = detail?.genre, !genre.isEmpty { parts.append(genre) }
        if let category = movie.category, !category.isEmpty { parts.append(category) }
        if let playlist = IPTVStore.shared.playlist(id: movie.playlistID) { parts.append(playlist.name) }
        return parts
    }
}

/// A playlist series: seasons as chips, episodes as rows.
struct LiveVODSeriesView: View {
    let series: IPTVVodSeries

    @State private var episodes: Loadable<[IPTVVodEpisode]> = .idle
    @State private var season: Int?
    @State private var notice: String?
    @Environment(\.theme) private var theme

    private var seasons: [Int] {
        Array(Set((episodes.value ?? []).map(\.season))).sorted()
    }

    private var shown: [IPTVVodEpisode] {
        let all = episodes.value ?? []
        guard let season else { return all }
        return all.filter { $0.season == season }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let backdrop = series.backdrop.flatMap({ URL(string: $0) }) {
                HeroBackdrop(url: backdrop, height: 620).ignoresSafeArea()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 34) {
                    header
                    if seasons.count > 1 {
                        ScrollView(.horizontal) {
                            HStack(spacing: 14) {
                                ForEach(seasons, id: \.self) { number in
                                    Chip(title: "Season \(number)", selected: season == number) { season = number }
                                }
                            }
                            .padding(.horizontal, Metrics.gutter)
                            .padding(.vertical, 14)
                        }
                        .scrollClipDisabled()
                        .focusSection()
                    }
                    list
                }
                .padding(.top, 70)
                .padding(.bottom, 100)
            }
        }
        .task { await load() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 50) {
            RemoteImage(url: series.posterURL, maxPixel: 700) { PosterFallback(item: series.mediaItem) }
                .frame(width: 280, height: 420)
                .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
            VStack(alignment: .leading, spacing: 18) {
                Text(series.title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                Text(facts.joined(separator: "  ·  ")).font(.harborLabel).foregroundStyle(theme.inkMuted)
                if let plot = series.plot, !plot.isEmpty {
                    Text(plot).font(.harborBody).foregroundStyle(theme.inkMuted).lineSpacing(5).lineLimit(6)
                }
                if let cast = series.cast, !cast.isEmpty {
                    LabeledFact(label: "Cast", value: cast).frame(maxWidth: 900, alignment: .leading)
                }
                if let notice {
                    Text(notice).font(.harborCaption).foregroundStyle(theme.danger)
                }
            }
            .frame(maxWidth: 1150, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private var facts: [String] {
        var parts: [String] = []
        if let year = series.year { parts.append(String(year)) }
        if let rating = series.rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        if let genre = series.genre, !genre.isEmpty { parts.append(genre) }
        if let all = episodes.value, !all.isEmpty {
            parts.append(LiveFormat.count(seasons.count, "season"))
            parts.append(LiveFormat.count(all.count, "episode"))
        }
        return parts
    }

    @ViewBuilder
    private var list: some View {
        switch episodes {
        case .idle, .loading:
            if Studio.on {
                LiveRowsSkeleton(caption: "Loading episodes", rows: 4, height: 130).padding(.horizontal, Metrics.gutter)
            } else {
                LoadingView(caption: "Loading episodes").frame(height: 300)
            }
        case .failed(let message):
            StatusView(symbol: "exclamationmark.triangle", title: "Episodes could not be loaded", message: message, actionTitle: "Try again") {
                Task { await load() }
            }
        case .loaded(let all):
            if all.isEmpty {
                StatusView(symbol: "tv", title: "No episodes", message: "The provider lists this series without episodes.")
            } else {
                Group {
                    if Studio.on {
                        StudioGroup { rows(of: all) }
                    } else {
                        VStack(alignment: .leading, spacing: 10) { rows(of: all) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
            }
        }
    }

    private func rows(of all: [IPTVVodEpisode]) -> some View {
        ForEach(shown) { episode in
            Button {
                if !LiveVODPlayback.play(episode, in: series, episodes: all) { notice = "That episode has no playable address." }
            } label: {
                LiveVODEpisodeLabel(episode: episode)
            }
            .buttonStyle(ListRowButtonStyle())
        }
    }

    private func load() async {
        episodes = .loading
        do {
            let all = try await IPTVVodStore.shared.episodes(for: series)
            episodes = .loaded(all)
            if season == nil || !all.contains(where: { $0.season == season }) { season = all.map(\.season).min() }
        } catch is CancellationError {
        } catch {
            episodes = .failed(error.localizedDescription)
        }
    }
}

private struct LiveVODEpisodeLabel: View {
    let episode: IPTVVodEpisode
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        let quiet = focused ? theme.canvas.opacity(0.7) : theme.inkMuted
        HStack(alignment: .center, spacing: 24) {
            if episode.imageURL != nil {
                RemoteImage(url: episode.imageURL, maxPixel: 420) { ArtPlaceholder(symbol: "play.rectangle") }
                    .frame(width: 200, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: Studio.on ? Studio.cardRadius : 10, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(episode.episode > 0 ? "\(episode.episode). \(episode.title)" : episode.title).font(.harborLabel).lineLimit(1)
                if let plot = episode.plot, !plot.isEmpty {
                    Text(plot).font(.harborCaption).foregroundStyle(quiet).lineLimit(2)
                }
            }
            Spacer(minLength: 20)
            if let seconds = episode.durationSeconds, seconds > 0 {
                Text(FactsLine.runtime(max(1, seconds / 60))).font(.harborCaption).foregroundStyle(quiet)
            }
            Image(systemName: "play.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(quiet)
        }
    }
}
