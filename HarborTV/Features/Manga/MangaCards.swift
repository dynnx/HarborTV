import SwiftUI

extension Route {
    /// The page of a title already in a source.
    static func mangaTitle(_ manga: MangaSummary) -> Route { Route(id: "manga:\(manga.id)") { MangaTitleView(manga: manga) } }
    /// The page of a catalogue title, which finds the sources that have it.
    static func mangaListing(_ entry: AniListEntry) -> Route { Route(id: "manga-listing:\(entry.id)") { MangaTitleView(entry: entry) } }
    static func manga(_ item: MangaItem) -> Route {
        switch item {
        case .listed(let entry): return .mangaListing(entry)
        case .title(let manga): return .mangaTitle(manga)
        }
    }
    static var mangaSources: Route { Route(id: "manga-sources") { MangaSourcesView() } }
}

/// A manga cover (2:3). Covers go through `MangaPageLoader` because a password-protected server guards its thumbnails.
struct MangaCoverArt: View {
    let manga: MangaSummary
    var maxWidth: CGFloat = MangaPageLoader.coverWidth

    var body: some View {
        MangaRemoteImage(ref: MangaPageLoader.shared.cover(for: manga.cover), maxWidth: maxWidth, contentMode: .fill) { _ in
            PosterFallback(item: manga.mediaItem)
        }
    }
}

struct MangaCoverCard: View {
    let manga: MangaSummary
    var size: CGSize = Metrics.posterSize
    var progress: Double? = nil
    var badge: String? = nil
    var caption: String? = nil
    var showsTitle = true
    var onFocus: ((MangaSummary) -> Void)? = nil
    /// The long-press menu.
    var menu: (() -> AnyView)? = nil
    let action: () -> Void

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    @ViewBuilder private var cover: some View {
        let button = Button(action: action) {
            ZStack(alignment: .bottom) {
                MangaCoverArt(manga: manga)
                CardMarks(progress: progress, watched: false, badge: badge, rating: manga.rating)
            }
            .frame(width: size.width, height: size.height)
        }
        .buttonStyle(CardButtonStyle())
        if let menu { button.contextMenu { menu() } } else { button }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            cover.focused($focused)
            if showsTitle {
                VStack(alignment: .leading, spacing: 4) {
                    Text(manga.title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                    if let caption { Text(caption).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1) }
                }
                .frame(width: size.width, alignment: .leading)
            }
        }
        .onChange(of: focused) { _, now in if now { onFocus?(manga) } }
    }
}

/// One catalogue title as a card that opens its page. Where it stands on the viewer's AniList goes under the name.
struct MangaItemCard: View {
    let item: MangaItem
    var onFocus: ((MangaSummary) -> Void)? = nil
    @Environment(\.navigate) private var navigate

    var body: some View {
        switch item {
        case .listed(let entry):
            let mine = AniListLibrary.shared.entry(entry.id, .manga)
            MangaCoverCard(manga: item.summary, progress: mine?.status == .completed ? nil : mine?.fraction, caption: caption(mine),
                           onFocus: onFocus, menu: { AnyView(AniListMenu(entry: mine ?? entry, navigate: navigate)) }) { navigate(.manga(item)) }
        case .title(let manga):
            MangaCoverCard(manga: manga, caption: manga.sourceName, onFocus: onFocus) { navigate(.manga(item)) }
        }
    }

    private func caption(_ mine: AniListEntry?) -> String? {
        guard let mine, let status = mine.status else { return nil }
        return status == .current ? "Reading · ch. \(mine.progress)" : status.title(.manga)
    }
}

/// A titled rail of covers. Selecting one opens its page.
struct MangaRail: View {
    let title: String
    var subtitle: String? = nil
    let items: [MangaItem]
    var onFocus: ((MangaSummary) -> Void)? = nil

    var body: some View {
        CardRow(title: title, subtitle: subtitle, items: items, id: \.id) { MangaItemCard(item: $0, onFocus: onFocus) }
    }
}

/// A lazy grid of catalogue titles. Embed inside a vertical ScrollView.
struct MangaGrid: View {
    let items: [MangaItem]
    var onFocus: ((MangaSummary) -> Void)? = nil
    /// Called as each card appears, to load what comes after it.
    var onAppear: ((MangaItem) -> Void)? = nil

    var body: some View {
        let width = Metrics.posterSize.width
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: Metrics.cardSpacing, alignment: .top)],
                  alignment: .leading, spacing: 48) {
            ForEach(items) { item in
                MangaItemCard(item: item, onFocus: onFocus).onAppear { onAppear?(item) }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// A web page the Apple TV can't show: scan the code and it opens on the phone.
struct WebLinkScreen: View {
    let title: String
    let message: String
    let url: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 30) {
            Text(title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2).multilineTextAlignment(.center)
            Text(message).font(.harborBody).foregroundStyle(theme.inkMuted).multilineTextAlignment(.center).frame(maxWidth: 1000)
            QRCodeView(string: url, size: 340)
            Text(url).font(.harborCaption).foregroundStyle(theme.inkSubtle).lineLimit(1).truncationMode(.middle).frame(maxWidth: 1000)
            Button("Done") { dismiss() }.buttonStyle(HarborButtonStyle(.primary))
        }
        .padding(Metrics.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Route {
    static func webLink(_ title: String, _ message: String, url: String) -> Route {
        Route(id: "web:\(url)") { WebLinkScreen(title: title, message: message, url: url) }
    }
}
