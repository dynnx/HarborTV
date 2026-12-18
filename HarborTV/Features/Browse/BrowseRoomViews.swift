import SwiftUI

/// The Movies room: featured banner, Top 10, Continue Watching and the paginating rails.
struct MoviesRoomView: View {
    init() {}
    var body: some View { BrowseRoomScreen(model: .movies) }
}

/// The Shows room: featured banner, Top 10, Continue Watching for in-progress series and the rails.
struct ShowsRoomView: View {
    init() {}
    var body: some View { BrowseRoomScreen(model: .shows) }
}

/// The shared layout of both rooms: a pinned header (banner, or the focused card's backdrop and facts) over
/// the scrolling rails.
struct BrowseRoomScreen: View {
    let model: BrowseRoomModel
    @State private var focused = FocusedTitle()
    @State private var browsing = false
    @Environment(\.navigate) private var navigate

    var body: some View {
        VStack(spacing: 0) {
            BrowseRoomHeader(focused: focused, slides: model.hero, eyebrow: model.heroEyebrow, isLoading: !model.rails.didLoadAnything, browsing: $browsing)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    BrowseGenreChips(mediaType: model.kind == .movies ? "movie" : "tv",
                                     genres: model.kind == .movies ? BrowseMovieSpecs.chips : BrowseShowSpecs.chips)
                    if !model.hasKey { BrowseKeyNotice() }
                    let topTen = model.topTen
                    if !topTen.isEmpty {
                        BrowseMediaRail(title: model.topTenTitle, items: topTen, style: .ranked, onFocus: focus)
                    }
                    continueWatching
                    BrowseRailsList(model: model.rails, excluding: model.takenIDs, hiding: model.hiddenRails, onFocus: focus)
                    if model.rails.isEmpty, model.rails.didLoadAnything {
                        StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load the catalog",
                                   message: "Harbor couldn't reach \(model.hasKey ? "TMDB" : "Cinemeta"). Check the connection and try again.",
                                   actionTitle: "Try again") { model.reload() }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 80)
            }
        }
        .ignoresSafeArea(edges: .top)
        .animation(browseMotion(0.3), value: browsing)
        .onAppear { model.startIfNeeded() }
    }

    private func focus(_ item: MediaItem) {
        focused.set(item)
        if !browsing { browsing = true }
    }

    @ViewBuilder
    private var continueWatching: some View {
        let entries = model.continueWatching
        if !entries.isEmpty {
            CardRow(title: "Continue watching", items: entries, id: \.id) { entry in
                let studio = Studio.on
                BrowseTitleCard(item: entry.item, shape: .landscape,
                                progress: entry.isUpNext ? nil : entry.progress, subtitle: studio ? nil : entry.browseSubtitle,
                                tag: entry.browseTag, timeLeft: entry.browseTimeLeft, badge: entry.isUpNext ? "Up next" : nil, watched: false,
                                onFocus: focus) {
                    BrowsePlayAction.resume(entry, navigate: navigate)
                }
            }
        }
    }
}
