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
        if Studio.on { studio } else { classic }
    }

    @ViewBuilder
    private var studio: some View {
        if let rank { studioCard.modifier(StudioRank(rank: rank, size: Metrics.posterSize)) } else { studioCard }
    }

    private var studioCard: some View {
        let size = Metrics.posterSize
        return VStack(alignment: .leading, spacing: 20) {
            Button(action: action) {
                StudioArt(title: item.title, image: item.poster, size: size)
                    .overlay { StudioCardMarks(badge: badge, watched: LibraryStore.shared.isWatched(item: AnimeLibraryBridge.item(item), episode: nil)) }
            }
            .buttonStyle(StudioCardStyle())
            .animeTitleMenu(item)
            .accessibilityLabel([item.title, caption, badge].compactMap { $0 }.joined(separator: ", "))
            if showsTitle {
                StudioCardText(title: item.title, detail: caption, width: size.width).accessibilityHidden(true)
            } else if let caption {
                Text(caption).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(1)
                    .frame(width: size.width, alignment: .leading).accessibilityHidden(true)
            }
        }
    }

    private var classic: some View {
        let size = Metrics.posterSize
        return HStack(alignment: .bottom, spacing: -28) {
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
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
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

    @ViewBuilder private var menu: some View {
        let item = entry.item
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

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let item = entry.item, minutes = Int((entry.remaining / 60).rounded())
        let tag = entry.episode.flatMap { $0 > 0 ? "E\($0)" : nil }
        return AnimeWideCard(title: item.title, tag: tag, detail: entry.isUpNext ? "Up next" : nil,
                             image: item.backdrop, fallback: item.poster, progress: entry.isUpNext ? nil : entry.progress,
                             timeLeft: !entry.isUpNext && entry.duration > 0 && minutes >= 1 ? "\(minutes) min left" : nil,
                             busy: isOpening, action: action) { menu }
    }

    private var classic: some View {
        let size = Metrics.landscapeSize
        let item = entry.item
        return VStack(alignment: .leading, spacing: 14) {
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
            .contextMenu { menu }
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

/// The Continue Watching card of the Studio look with a long-press menu; a spinner covers it while its episode is looked up.
struct AnimeWideCard<MenuItems: View>: View {
    let title: String
    var tag: String? = nil
    var detail: String? = nil
    let image: URL?
    var fallback: URL? = nil
    var progress: Double? = nil
    var timeLeft: String? = nil
    var badge: String? = nil
    var busy = false
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuItems

    var body: some View {
        let size = Studio.wideSize
        VStack(alignment: .leading, spacing: 20) {
            Button(action: action) {
                StudioArt(title: title, image: image, fallback: fallback, size: size)
                    .overlay { StudioCardMarks(progress: progress, timeLeft: timeLeft, badge: badge) }
                    .overlay { if busy { ZStack { Studio.scrim; ProgressView() } } }
            }
            .buttonStyle(StudioCardStyle())
            .contextMenu(menuItems: menu)
            .accessibilityLabel([title, tag, detail, timeLeft, badge].compactMap { $0 }.joined(separator: ", "))
            StudioCardText(title: title, tag: tag, detail: detail, width: size.width).accessibilityHidden(true)
        }
    }
}

/// An award as a pill: trophy and "Anime of the year · CR 2024".
struct AnimeAwardPill: View {
    let win: AnimeAwardWin
    var prominent = false
    @Environment(\.theme) private var theme

    static func text(_ win: AnimeAwardWin) -> String {
        let what = win.isTopPrize ? (win.categoryKey == "anime_of_the_year" ? "Anime of the year" : win.categoryName) : "Best \(win.shortCategory)"
        return "\(what)\(Studio.on ? ", " : " · ")\(win.source.shortName) \(win.year)"
    }

    var body: some View {
        if Studio.on { StudioBadge(text: Self.text(win), symbol: "trophy.fill") } else { classic }
    }

    private var classic: some View {
        HStack(spacing: 8) {
            Image(systemName: "trophy.fill").font(.system(size: 16, weight: .bold))
            Text(Self.text(win)).font(.harborTiny).lineLimit(1)
        }
        .foregroundStyle(prominent ? theme.canvas : theme.ink)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(prominent ? theme.ink : theme.raised.opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
