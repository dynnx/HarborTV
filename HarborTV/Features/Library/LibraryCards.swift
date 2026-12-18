import SwiftUI

extension HarborTheme {
    /// Small text people must read: a step brighter in Studio.
    var quietInk: Color { Studio.on ? inkMuted : inkSubtle }
}

extension View {
    /// Studio's extra room above every row but the first.
    func libraryRowGap(_ on: Bool = true) -> some View { padding(.top, Studio.on && on ? 28 : 0) }
}

enum LibraryCardSize {
    static var wide: CGSize { Metrics.landscapeSize }
}

/// A library card: poster or 16:9, with progress, a watched tick and the long-press menu.
struct LibraryEntryCard: View {
    let entry: LibraryRoomEntry
    var landscape = false
    let model: LibraryRoomModel

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    private var size: CGSize { landscape ? LibraryCardSize.wide : Metrics.posterSize }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let words = entry.studioWords
        let spare = landscape ? entry.item.poster : (entry.item.poster ?? entry.item.backdrop)
        return VStack(alignment: .leading, spacing: 20) {
            Button { navigate(.detail(entry.item)) } label: {
                StudioArt(title: entry.item.title, image: artwork, fallback: spare, size: size)
                    .overlay { StudioCardMarks(progress: entry.progress, timeLeft: words.timeLeft, watched: entry.isWatched) }
            }
            .buttonStyle(StudioCardStyle())
            .focused($focused)
            .contextMenu { menu }
            .accessibilityLabel([entry.item.title, words.tag, words.detail, words.timeLeft].compactMap { $0 }.joined(separator: ", "))
            StudioCardText(title: entry.item.title, tag: words.tag, detail: words.detail, width: size.width).accessibilityHidden(true)
        }
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { navigate(.detail(entry.item)) } label: {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: artwork, maxPixel: (landscape ? size.width : size.height) * 2) { PosterFallback(item: entry.item) }
                    if landscape { LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom) }
                    CardMarks(progress: entry.progress, watched: entry.isWatched, badge: nil, rating: nil)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            .contextMenu { menu }
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.item.title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                if let subtitle = entry.subtitle {
                    Text(subtitle).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                }
            }
            .frame(width: size.width, alignment: .leading)
        }
    }

    private var artwork: URL? {
        landscape ? (entry.item.backdrop ?? entry.item.poster) : (ArtworkService.poster(for: entry.item) ?? entry.item.poster)
    }

    @ViewBuilder
    private var menu: some View {
        let library = LibraryStore.shared
        Button { navigate(.detail(entry.item)) } label: { Label("Details", systemImage: "info.circle") }
        if library.isWatched(item: entry.item, episode: nil) {
            Button { model.setWatched(entry, false) } label: { Label("Mark unwatched", systemImage: "circle") }
        } else {
            Button { model.setWatched(entry, true) } label: { Label("Mark watched", systemImage: "checkmark.circle") }
        }
        if entry.origin == .continueWatching {
            Button(role: .destructive) { model.dismissFromContinueWatching(entry) } label: {
                Label("Remove from Continue Watching", systemImage: "xmark.circle")
            }
        }
        if library.isInLibrary(entry.item) {
            Button(role: .destructive) { model.removeFromLibrary(entry) } label: { Label("Remove from library", systemImage: "bookmark.slash") }
        } else {
            Button { model.addToLibrary(entry) } label: { Label("Add to library", systemImage: "bookmark") }
        }
        switch entry.origin {
        case .history, .watched:
            Button(role: .destructive) { model.clearHistory(entry) } label: { Label("Clear from history", systemImage: "clock.badge.xmark") }
        case .traktWatchlist:
            Button(role: .destructive) { model.removeFromTraktWatchlist(entry) } label: { Label("Remove from Trakt watchlist", systemImage: "minus.circle") }
        case .traktHistory:
            Button(role: .destructive) { model.removeFromTraktHistory(entry) } label: { Label("Remove from Trakt history", systemImage: "minus.circle") }
        case .simklWatchlist:
            Button(role: .destructive) { model.removeFromSimklWatchlist(entry) } label: { Label("Remove from Simkl list", systemImage: "minus.circle") }
        case .customList(let listID):
            Button(role: .destructive) { CustomListsStore.shared.remove(entry.item, from: listID) } label: {
                Label("Remove from this list", systemImage: "minus.circle")
            }
        default:
            EmptyView()
        }
    }
}

extension LibraryRoomEntry {
    /// The card's words in Studio: "S2 E4", a quiet line, and what lies on the artwork.
    var studioWords: (tag: String?, detail: String?, timeLeft: String?) {
        let code = Self.episodeCode(season: season, episode: episode)
        var rest = subtitle
        if let code, let text = subtitle, text.hasPrefix(code) {
            rest = String(text.dropFirst(code.count)).trimmingCharacters(in: CharacterSet(charactersIn: " —·")).nilIfEmpty
        }
        let tag = code?.replacingOccurrences(of: " · ", with: " ")
        let kind: String? = switch item.type {
        case .movie: "Movie"
        case .series: "Show"
        case .anime: "Anime"
        default: nil
        }
        let year = item.year.map(String.init)
        let facts = [year, kind].compactMap { $0 }.joined(separator: ", ").nilIfEmpty
        if origin == .continueWatching { return (tag, tag == nil ? facts : nil, rest) }
        if let rest, rest != year { return (tag, rest, nil) }
        return (tag, tag == nil ? facts : nil, nil)
    }
}

/// A lazy grid of library cards. Embed inside a vertical ScrollView.
struct LibraryEntryGrid: View {
    let entries: [LibraryRoomEntry]
    var landscape = false
    let model: LibraryRoomModel

    var body: some View {
        let width = landscape ? LibraryCardSize.wide.width : Metrics.posterSize.width
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: Metrics.cardSpacing, alignment: .top)],
                  alignment: .leading, spacing: 48) {
            ForEach(entries) { entry in
                LibraryEntryCard(entry: entry, landscape: landscape, model: model)
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// History: one rail per day, newest first.
struct LibraryDayRails: View {
    let entries: [LibraryRoomEntry]
    let model: LibraryRoomModel

    var body: some View {
        let groups = LibraryRoomDates.groupByDay(entries)
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            CardRow(title: group.label, subtitle: group.entries.count == 1 ? "1 title" : "\(group.entries.count) titles",
                    items: group.entries, id: \.id) { entry in
                LibraryEntryCard(entry: entry, model: model)
            }
            .libraryRowGap(index > 0)
        }
    }
}

/// Quiet pointers to what else can feed the library, shown under the Stremio sections.
struct LibraryConnectFooter: View {
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let needsTracker = !TraktService.shared.isConnected && !SimklService.shared.isConnected
        let needsServer = !MediaServerStore.shared.hasServers
        if needsTracker || needsServer {
            VStack(alignment: .leading, spacing: 18) {
                Text(message(needsTracker: needsTracker, needsServer: needsServer))
                    .font(.harborCaption).foregroundStyle(theme.quietInk).frame(maxWidth: 1100, alignment: .leading)
                HStack(spacing: 20) {
                    if needsTracker {
                        Button { navigate(.settings("integrations")) } label: { Label("Connect Trakt or Simkl", systemImage: "link") }
                            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                    }
                    if needsServer {
                        Button { navigate(.settings("integrations")) } label: { Label("Add a media server", systemImage: "server.rack") }
                            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 20)
            .focusSection()
        }
    }

    private func message(needsTracker: Bool, needsServer: Bool) -> String {
        switch (needsTracker, needsServer) {
        case (true, true): return "Connect Trakt or Simkl to browse your watchlists and history here, or add a Plex, Jellyfin or Emby server to play your own files."
        case (true, false): return "Connect Trakt or Simkl to browse your watchlists and history here."
        default: return "Add a Plex, Jellyfin or Emby server to browse and play your own files here."
        }
    }
}
