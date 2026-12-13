import SwiftUI

/// A poster card for Home's rails with the long-press menu (library, watched, details).
/// The kit's `PosterCard` wraps its button in a stack, and a tvOS context menu only opens from the focusable view
/// itself, so Home draws the same artwork with the menu attached straight to the button.
struct HomeTitleCard: View {
    let item: MediaItem
    /// Draws the large Top 10 numeral beside the poster.
    var rank: Int? = nil
    var showsTitle = false
    var size: CGSize = Metrics.posterSize

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        let library = LibraryStore.shared
        let watched = library.isWatched(item: item, episode: nil)
        let saved = library.isInLibrary(item)
        let card = VStack(alignment: .leading, spacing: 14) {
            Button { navigate(.detail(item)) } label: {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: ArtworkService.poster(for: item), maxPixel: size.height * 2) { PosterFallback(item: item) }
                    CardMarks(progress: nil, watched: watched, badge: nil, rating: nil)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            .contextMenu {
                Button { navigate(.detail(item)) } label: { Label("Details", systemImage: "info.circle") }
                Button { library.toggle(item) } label: {
                    Label(saved ? "Remove from library" : "Add to library", systemImage: saved ? "bookmark.slash" : "bookmark")
                }
                Button { library.markWatched(item: item, episode: nil, watched: !watched) } label: {
                    Label(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "eye.slash" : "checkmark.circle")
                }
            }
            if showsTitle {
                Text(item.title)
                    .font(.harborCaption)
                    .foregroundStyle(focused ? theme.ink : theme.inkMuted)
                    .lineLimit(1)
                    .frame(width: size.width, alignment: .leading)
            }
        }
        if let rank {
            HStack(alignment: .bottom, spacing: -28) {
                Text("\(rank)")
                    .font(.system(size: size.height * 0.72, weight: .black, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [theme.inkSubtle.opacity(0.9), theme.raised.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .frame(width: size.width * (rank >= 10 ? 0.95 : 0.6), alignment: .trailing)
                    .offset(y: size.height * 0.1)
                card
            }
        } else {
            card
        }
    }
}

/// A 16:9 card (the kit's `LandscapeCard` look) with a caller-supplied long-press menu and a busy state.
/// Used by Continue Watching and New episodes.
struct HomeWideCard<MenuItems: View>: View {
    let item: MediaItem
    var image: URL? = nil
    var title: String? = nil
    var subtitle: String? = nil
    var progress: Double? = nil
    var badge: String? = nil
    /// Shows a spinner over the artwork while the card's target is being resolved.
    var busy = false
    var size: CGSize = Metrics.landscapeSize
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuItems

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: image ?? item.backdrop ?? item.poster, maxPixel: size.width * 2) { PosterFallback(item: item) }
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                    if let logo = item.logo {
                        HStack(alignment: .bottom) {
                            RemoteImage(url: logo, maxPixel: 500, contentMode: .fit) { Color.clear }
                                .frame(maxWidth: size.width * 0.5, maxHeight: size.height * 0.3, alignment: .bottomLeading)
                            Spacer()
                        }
                        .padding(16)
                        .padding(.bottom, progress == nil ? 0 : 8)
                    }
                    CardMarks(progress: progress, watched: false, badge: badge, rating: nil)
                    if busy {
                        ZStack {
                            Color.black.opacity(0.45)
                            ProgressView()
                        }
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            .contextMenu(menuItems: menu)
            VStack(alignment: .leading, spacing: 4) {
                Text(title ?? item.title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                }
            }
            .frame(width: size.width, alignment: .leading)
        }
    }
}

/// One catalog rail: the kit's `MediaRow` layout built from `HomeTitleCard`s so every card has the long-press menu.
struct HomeRail: View {
    let section: HomeRailSection
    let items: [MediaItem]

    @Environment(\.navigate) private var navigate

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: section.title, subtitle: section.subtitle)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: section.ranked ? 28 : Metrics.cardSpacing) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        HomeTitleCard(item: item, rank: section.ranked ? (item.rank ?? index + 1) : nil)
                    }
                    if let seeAll = section.seeAll {
                        SeeAllCard { navigate(seeAll) }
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
