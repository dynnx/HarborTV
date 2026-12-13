import SwiftUI

/// Search every connected source at once: songs, artists, albums and playlists.
struct MusicSearchScreen: View {
    @State private var query = ""
    @State private var results: Loadable<MusicSearchResults> = .idle
    @FocusState private var fieldFocused: Bool
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    private var player: MusicPlayer { .shared }
    private var library: MusicLibraryStore { .shared }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Search music").font(.harborTitle).foregroundStyle(theme.ink)
                    TextField("Songs, artists, albums", text: $query)
                        .focused($fieldFocused)
                        .autocorrectionDisabled()
                    if results.value == nil, !library.recentSearches.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 16) {
                                ForEach(library.recentSearches, id: \.self) { recent in
                                    Chip(title: recent, symbol: "clock.arrow.circlepath") { query = recent }
                                }
                            }
                            .padding(.vertical, 12)
                        }
                        .scrollClipDisabled()
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
                body(for: results)
            }
            .padding(.top, 50)
            .padding(.bottom, 80)
        }
        .musicChrome()
        .defaultFocus($fieldFocused, true)
        .task(id: query) { await search() }
    }

    @ViewBuilder
    private func body(for state: Loadable<MusicSearchResults>) -> some View {
        switch state {
        case .idle:
            StatusView(symbol: "magnifyingglass", title: "Find something to play",
                       message: "Results come from the open catalog, SoundCloud and any music server you connected.")
        case .loading:
            RowSkeleton(title: "Songs", style: .landscape)
        case .failed(let message):
            StatusView(symbol: "exclamationmark.triangle", title: "Search failed", message: message, actionTitle: "Try again") {
                Task { await search(immediately: true) }
            }
        case .loaded(let found):
            if found.isEmpty {
                StatusView(symbol: "magnifyingglass", title: "No results", message: "Nothing matched \u{201C}\(query)\u{201D}.")
            } else {
                loaded(found)
            }
        }
    }

    @ViewBuilder
    private func loaded(_ found: MusicSearchResults) -> some View {
        if !found.tracks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Songs").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.bottom, 8)
                ForEach(Array(found.tracks.prefix(8).enumerated()), id: \.offset) { position, track in
                    MusicTrackRow(track: track, isCurrent: player.current?.sourceKey == track.sourceKey) {
                        library.recordSearch(query)
                        player.play(found.tracks, startAt: position, context: "Search: \(query)")
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .focusSection()
        }
        if !found.artists.isEmpty {
            MusicShelfRow(shelf: MusicShelf(id: "search:artists", title: "Artists", subtitle: nil, layout: .circles, source: "search",
                                            items: found.artists.map(MusicShelfItem.artist)))
        }
        if !found.albums.isEmpty {
            MusicShelfRow(shelf: MusicShelf(id: "search:albums", title: "Albums", subtitle: nil, layout: .covers, source: "search",
                                            items: found.albums.map(MusicShelfItem.album)))
        }
        if !found.playlists.isEmpty {
            MusicShelfRow(shelf: MusicShelf(id: "search:playlists", title: "Playlists", subtitle: nil, layout: .covers, source: "search",
                                            items: found.playlists.map(MusicShelfItem.playlist)))
        }
        if found.tracks.count > 8 {
            MusicShelfRow(shelf: MusicShelf(id: "search:more", title: "More songs", subtitle: nil, layout: .tracks, source: "search",
                                            items: found.tracks.dropFirst(8).map(MusicShelfItem.track)))
        }
    }

    private func search(immediately: Bool = false) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { results = .idle; return }
        if !immediately {
            // Wait for the keyboard to settle before fanning out to every source.
            try? await Task.sleep(for: .milliseconds(450))
            if Task.isCancelled { return }
        }
        if results.value == nil { results = .loading }
        do {
            let found = try await MusicSources.search(text, limit: 24)
            if !Task.isCancelled { results = .loaded(found) }
        } catch {
            if !Task.isCancelled, !(error is CancellationError) { results = .failed(error.localizedDescription) }
        }
    }
}
