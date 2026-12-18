import SwiftUI

/// A 2:3 poster. Shows a progress bar, a watched tick or a corner badge when given.
struct PosterCard: View {
    let item: MediaItem
    var size: CGSize = Metrics.posterSize
    /// 0…1 watch progress; nil hides the bar.
    var progress: Double? = nil
    var watched = false
    var badge: String? = nil
    /// Show the title under the artwork.
    var showsTitle = false
    var onFocus: ((MediaItem) -> Void)? = nil
    let action: () -> Void

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        if Studio.on {
            StudioPosterCard(title: item.title, image: item.poster, progress: progress, badge: badge, watched: watched,
                             size: size, showsTitle: showsTitle, onFocus: { onFocus?(item) }, action: action)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: item.poster, maxPixel: size.height * 2) { PosterFallback(item: item) }
                    CardMarks(progress: progress, watched: watched, badge: badge, rating: nil)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            if showsTitle {
                Text(item.title)
                    .font(.harborCaption)
                    .foregroundStyle(focused ? theme.ink : theme.inkMuted)
                    .lineLimit(1)
                    .frame(width: size.width, alignment: .leading)
            }
        }
        .onChange(of: focused) { _, now in if now { onFocus?(item) } }
    }
}

/// A 16:9 card: backdrop with the title (or logo) over it. Used for Continue Watching, episodes and channels.
struct LandscapeCard: View {
    let item: MediaItem
    var size: CGSize = Metrics.landscapeSize
    /// Line under the card title, e.g. "S2 · E4 — 23 min left".
    var subtitle: String? = nil
    var progress: Double? = nil
    var watched = false
    var badge: String? = nil
    /// Artwork override (episode still); defaults to the item's backdrop, then its poster.
    var image: URL? = nil
    /// Studio only: "S2 E4" before the subtitle, and "23 min left" on the artwork.
    var tag: String? = nil
    var timeLeft: String? = nil
    var onFocus: ((MediaItem) -> Void)? = nil
    let action: () -> Void

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        if Studio.on {
            StudioWideCard(title: item.title, tag: tag, detail: subtitle, image: image ?? item.backdrop, fallback: image == nil ? item.poster : item.backdrop ?? item.poster,
                           progress: progress, timeLeft: timeLeft, badge: badge, watched: watched, size: size, onFocus: { onFocus?(item) }, action: action)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: image ?? item.backdrop ?? item.poster, maxPixel: size.width * 2) { PosterFallback(item: item) }
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                    HStack(alignment: .bottom) {
                        if let logo = item.logo {
                            RemoteImage(url: logo, maxPixel: 500, contentMode: .fit) { Color.clear }
                                .frame(maxWidth: size.width * 0.5, maxHeight: size.height * 0.3, alignment: .bottomLeading)
                        }
                        Spacer()
                    }
                    .padding(16)
                    .padding(.bottom, progress == nil ? 0 : 8)
                    CardMarks(progress: progress, watched: watched, badge: badge, rating: nil)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                }
            }
            .frame(width: size.width, alignment: .leading)
        }
        .onChange(of: focused) { _, now in if now { onFocus?(item) } }
    }
}

/// A poster with a large rank numeral beside it (Top 10 rows).
struct RankedPosterCard: View {
    let item: MediaItem
    let rank: Int
    var size: CGSize = Metrics.posterSize
    var onFocus: ((MediaItem) -> Void)? = nil
    let action: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            PosterCard(item: item, size: size, onFocus: onFocus, action: action).modifier(StudioRank(rank: rank, size: size))
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        HStack(alignment: .bottom, spacing: -28) {
            Text("\(rank)")
                .font(.system(size: size.height * 0.72, weight: .black, design: .rounded))
                .foregroundStyle(
                    LinearGradient(colors: [theme.inkSubtle.opacity(0.9), theme.raised.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                )
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .frame(width: size.width * (rank >= 10 ? 0.95 : 0.6), alignment: .trailing)
                .offset(y: size.height * 0.1)
            PosterCard(item: item, size: size, onFocus: onFocus, action: action)
        }
    }
}

/// A round portrait with a name and role (cast, people).
struct PersonCard: View {
    let credit: Credit
    var diameter: CGFloat = 190
    let action: () -> Void

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: Studio.on ? 20 : 14) {
            Button(action: action) {
                RemoteImage(url: credit.photo, maxPixel: diameter * 2) { ArtPlaceholder(symbol: "person.fill") }
                    .frame(width: diameter, height: diameter)
            }
            .buttonStyle(CardButtonStyle(radius: diameter / 2))
            .focused($focused)
            VStack(spacing: 2) {
                Text(credit.name).font(.harborCaption).foregroundStyle(focused || Studio.on ? theme.ink : theme.inkMuted).lineLimit(1)
                if let role = credit.role, !role.isEmpty {
                    Text(role).font(.harborTiny).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle).lineLimit(1)
                }
            }
            .frame(width: diameter + 20)
        }
    }
}

/// A wide tile with a symbol or image and a label (genres, services, categories).
struct TileCard: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    var image: URL? = nil
    var tint: Color? = nil
    var size: CGSize = CGSize(width: 320, height: 180)
    let action: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            Button(action: action) {
                theme.elevated
                    .overlay {
                        if let image {
                            RemoteImage(url: image, maxPixel: size.width * 2) { Color.clear }
                            Color.black.opacity(0.5)
                        }
                    }
                    .overlay {
                        VStack(spacing: 10) {
                            if let symbol { Image(systemName: symbol).font(.system(size: 36, weight: .regular)) }
                            Text(title).font(.studio(Studio.labelSize, .semibold)).multilineTextAlignment(.center).lineLimit(2)
                            if let subtitle { Text(subtitle).font(.studio(Studio.microSize)).opacity(0.75).lineLimit(1) }
                        }
                        .foregroundStyle(image == nil ? theme.ink : .white)
                        .padding(18)
                    }
                    .frame(width: size.width, height: size.height)
            }
            .buttonStyle(StudioCardStyle())
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        Button(action: action) {
            ZStack {
                LinearGradient(colors: [(tint ?? theme.raised), (tint ?? theme.raised).opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let image {
                    RemoteImage(url: image, maxPixel: size.width * 2) { Color.clear }.opacity(0.55)
                    LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                }
                VStack(spacing: 10) {
                    if let symbol { Image(systemName: symbol).font(.system(size: 44, weight: .semibold)) }
                    Text(title).font(.harborLabel).fontWeight(.bold).multilineTextAlignment(.center).lineLimit(2)
                    if let subtitle { Text(subtitle).font(.harborTiny).opacity(0.75).lineLimit(1) }
                }
                .foregroundStyle(.white)
                .padding(18)
            }
            .frame(width: size.width, height: size.height)
        }
        .buttonStyle(CardButtonStyle())
    }
}

/// Overlays shared by artwork cards: progress bar, watched tick, corner badge, rating pill.
struct CardMarks: View {
    var progress: Double?
    var watched: Bool
    var badge: String?
    var rating: Double?
    var timeLeft: String? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            StudioCardMarks(progress: progress, timeLeft: timeLeft, badge: badge, watched: watched, rating: rating)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        ZStack {
            VStack {
                HStack(alignment: .top) {
                    if let badge {
                        Text(badge)
                            .font(.harborTiny)
                            .foregroundStyle(theme.onAccent)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(theme.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    Spacer()
                    if watched {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 28))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, theme.accent)
                            .shadow(radius: 4)
                    } else if let rating, rating > 0 {
                        RatingPill(rating: rating)
                    }
                }
                Spacer()
            }
            .padding(10)
            if let progress, progress > 0 {
                VStack {
                    Spacer()
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.black.opacity(0.55))
                            Rectangle().fill(theme.accent).frame(width: geo.size.width * min(1, max(0, progress)))
                        }
                    }
                    .frame(height: 7)
                }
            }
        }
    }
}

struct RatingPill: View {
    let rating: Double
    var body: some View {
        if Studio.on {
            StudioBadge(text: String(format: "%.1f", rating), symbol: "star.fill")
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        HStack(spacing: 5) {
            Image(systemName: "star.fill").font(.system(size: 14))
            Text(String(format: "%.1f", rating)).font(.harborTiny)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(.black.opacity(0.6), in: Capsule())
    }
}

/// Shown when a title has no artwork: its name on a themed tile.
struct PosterFallback: View {
    let item: MediaItem
    @Environment(\.theme) private var theme
    var body: some View {
        if Studio.on {
            theme.elevated.overlay {
                Text(item.title).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted)
                    .multilineTextAlignment(.center).lineLimit(4).padding(16)
            }
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        ZStack {
            LinearGradient(colors: [theme.raised, theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(item.title)
                .font(.harborCaption)
                .fontWeight(.semibold)
                .foregroundStyle(theme.inkMuted)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(16)
        }
    }
}
