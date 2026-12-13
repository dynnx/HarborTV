import SwiftUI

/// A poster for an anime title with its award badge, watched tick and long-press menu; optionally numbered (Top 10).
struct AnimePosterCard: View {
    let item: MediaItem
    var rank: Int? = nil
    var badge: String? = nil
    /// Line under the artwork ("Sequel", "S2").
    var caption: String? = nil
    var showsTitle = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        let size = Metrics.posterSize
        HStack(alignment: .bottom, spacing: -28) {
            if let rank {
                Text("\(rank)")
                    .font(.system(size: size.height * 0.72, weight: .black, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [theme.inkSubtle.opacity(0.9), theme.raised.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .frame(width: size.width * (rank >= 10 ? 0.95 : 0.6), alignment: .trailing)
                    .offset(y: size.height * 0.1)
            }
            VStack(alignment: .leading, spacing: 14) {
                Button(action: action) {
                    ZStack(alignment: .bottom) {
                        RemoteImage(url: item.poster, maxPixel: size.height * 2) { PosterFallback(item: item) }
                        CardMarks(progress: nil, watched: LibraryStore.shared.isWatched(item: AnimeLibraryBridge.item(item), episode: nil),
                                  badge: badge, rating: nil)
                    }
                    .frame(width: size.width, height: size.height)
                }
                .buttonStyle(CardButtonStyle())
                .focused($focused)
                .animeTitleMenu(item)
                if showsTitle || caption != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        if showsTitle {
                            Text(item.title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                        }
                        if let caption {
                            Text(caption).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                        }
                    }
                    .frame(width: size.width, alignment: .leading)
                }
            }
        }
    }
}

/// A titled rail of anime posters with award badges, an optional "See all" card and paging.
struct AnimeTitleRail: View {
    var title: String?
    var subtitle: String? = nil
    let items: [MediaItem]
    var ranked = false
    var showsTitles = false
    var badge: ((MediaItem) -> String?)? = nil
    var caption: ((MediaItem) -> String?)? = nil
    var seeAll: GridSpec? = nil
    var isLoadingMore = false
    var onReachEnd: (() -> Void)? = nil

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let title { RowHeader(title: title, subtitle: subtitle) }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: ranked ? 28 : Metrics.cardSpacing) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        AnimePosterCard(item: item, rank: ranked ? (item.rank ?? index + 1) : nil, badge: badge?(item),
                                        caption: caption?(item), showsTitle: showsTitles) {
                            navigate(.detail(item))
                        }
                        .onAppear { if index >= items.count - 4 { onReachEnd?() } }
                    }
                    if isLoadingMore {
                        ProgressView().frame(width: 120, height: Metrics.posterSize.height)
                    }
                    if let seeAll {
                        SeeAllCard { navigate(.grid(seeAll)) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 34)
            }
            .scrollClipDisabled()
            .padding(.vertical, -34)
        }
        .focusSection()
    }
}

/// A Continue Watching card: backdrop, episode and time left, progress, and a menu to dismiss it.
struct AnimeContinueCard: View {
    let entry: ContinueWatchingEntry
    var isOpening = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @FocusState private var focused: Bool

    private var subtitle: String {
        var parts: [String] = []
        if let episode = entry.episode, episode > 0 { parts.append(entry.isUpNext ? "Up next · E\(episode)" : "E\(episode)") }
        let minutes = Int((entry.remaining / 60).rounded())
        if !entry.isUpNext, entry.duration > 0, minutes >= 1 { parts.append("\(minutes) min left") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let size = Metrics.landscapeSize
        let item = entry.item
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: item.backdrop ?? item.poster, maxPixel: size.width * 2) { PosterFallback(item: item) }
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                    CardMarks(progress: entry.isUpNext ? nil : entry.progress, watched: false, badge: isOpening ? "Opening…" : nil, rating: nil)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            .contextMenu {
                let library = LibraryStore.shared
                let record = AnimeLibraryBridge.item(item)
                let saved = library.isInLibrary(record)
                Button { navigate(.detail(item)) } label: { Label("Details", systemImage: "info.circle") }
                Button { library.toggle(record) } label: {
                    Label(saved ? "Remove from library" : "Add to library", systemImage: saved ? "bookmark.slash" : "bookmark")
                }
                Button { library.markWatched(item: record, episode: nil, watched: true) } label: {
                    Label("Mark watched", systemImage: "checkmark.circle")
                }
                Button(role: .destructive) { library.dismissFromContinueWatching(entry) } label: {
                    Label("Remove from Continue Watching", systemImage: "xmark")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                }
            }
            .frame(width: size.width, alignment: .leading)
        }
    }
}

/// An award as a pill: trophy and "Anime of the year · CR 2024".
struct AnimeAwardPill: View {
    let win: AnimeAwardWin
    var prominent = false
    @Environment(\.theme) private var theme

    private var text: String {
        let what = win.isTopPrize ? (win.categoryKey == "anime_of_the_year" ? "Anime of the year" : win.categoryName) : "Best \(win.shortCategory)"
        return "\(what) · \(win.source.shortName) \(win.year)"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "trophy.fill").font(.system(size: 16, weight: .bold))
            Text(text).font(.harborTiny).lineLimit(1)
        }
        .foregroundStyle(prominent ? theme.canvas : theme.ink)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(prominent ? theme.ink : theme.raised.opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
