import SwiftUI

/// The Search room: the system search field (keyboard and dictation) over rails of results from TMDB or Cinemeta,
/// Kitsu, every installed addon catalog that supports search, and Live TV channels.
struct SearchRoomView: View {
    @State private var model = SearchRoomModel()
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                if model.isIdle {
                    SearchIdleView(model: model)
                } else {
                    SearchResultsView(model: model)
                }
            }
            .padding(.top, 30)
            .padding(.bottom, 80)
        }
        .searchable(text: $model.query, prompt: model.kidMode ? "Search kids movies and shows" : "Movies, shows, people, anime and more")
        .searchSuggestions {
            ForEach(model.suggestions, id: \.self) { suggestion in
                Text(suggestion).searchCompletion(suggestion)
            }
        }
        .onSubmit(of: .search) { model.commit() }
        .task { await model.loadIdle() }
        .onAppear { RemoteTyping.search = model }
        .onDisappear { if RemoteTyping.search === model { RemoteTyping.search = nil } }
        .onReceive(NotificationCenter.default.publisher(for: .harborSourcesChanged)) { _ in model.sourcesChanged() }
        .onReceive(NotificationCenter.default.publisher(for: .harborProfileChanged)) { _ in model.profileChanged() }
    }
}

// MARK: - Before typing

/// Recent searches, trending titles and genre shortcuts.
struct SearchIdleView: View {
    let model: SearchRoomModel
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        if !model.recent.isEmpty { recent }
        if !model.trendingLoaded {
            RowSkeleton(title: model.kidMode ? "Popular with kids" : "Trending now")
        } else if !model.trending.isEmpty {
            MediaRow(title: model.kidMode ? "Popular with kids" : "Trending now", items: model.trending)
        }
        if !model.genreShortcuts.isEmpty { genres }
        if model.trendingLoaded, model.trending.isEmpty, model.recent.isEmpty {
            StatusView(symbol: "magnifyingglass", title: "Search Harbor",
                       message: "Start typing to search movies, shows and everything your addons carry.")
        }
        if !model.hasTMDB, !model.kidMode { keyHint }
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
            RowHeader(title: "Recent searches")
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(model.recent, id: \.self) { text in
                        Chip(title: text, symbol: Studio.on ? "clock" : "clock.arrow.circlepath") { model.query = text }
                            .contextMenu {
                                Button("Remove from recent searches", role: .destructive) { model.removeRecent(text) }
                            }
                    }
                    Chip(title: "Clear", symbol: "xmark") { model.clearRecent() }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .padding(.vertical, -20)
        }
        .focusSection()
    }

    private var genres: some View {
        CardRow(title: "Browse by genre", items: model.genreShortcuts, id: \.id, spacing: Studio.on ? Metrics.cardSpacing : 28) { genre in
            TileCard(title: genre.name, symbol: genre.symbol, size: CGSize(width: 280, height: 158)) { open(genre) }
        }
    }

    /// With a TMDB key the shared genre page opens; without one, Cinemeta's own genre list is paged in a grid.
    private func open(_ genre: SearchGenreShortcut) {
        if model.hasTMDB {
            navigate(.genre(mediaType: "movie", id: genre.id, name: genre.name))
        } else {
            let name = genre.name
            navigate(.grid(GridSpec(id: "search-genre-\(genre.id)", title: name, subtitle: "Popular movies") { page in
                try await CinemetaClient.top(.movie, genre: name, skip: (page - 1) * CinemetaClient.pageSize)
            }))
        }
    }

    private var keyHint: some View {
        let studio = Studio.on
        return HStack(spacing: 24) {
            if studio {
                Image(systemName: "key").font(.system(size: 26)).foregroundStyle(theme.inkMuted)
                    .frame(width: 64, height: 64).background(theme.raised, in: Circle())
            } else {
                Image(systemName: "key.fill").font(.system(size: 30, weight: .semibold)).foregroundStyle(theme.accent)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Searching Cinemeta and your addons").font(.harborLabel).foregroundStyle(theme.ink)
                Text("Add a free TMDB key in Settings to also find people and many more titles.")
                    .font(studio ? .studio(Studio.metaSize) : .harborCaption).foregroundStyle(theme.inkMuted)
            }
            Spacer(minLength: 20)
            Button("Open Settings") { navigate(.settings()) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
        }
        .padding(28)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: studio ? Studio.groupRadius : 22, style: .continuous))
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}
