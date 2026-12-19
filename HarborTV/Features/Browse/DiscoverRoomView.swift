import SwiftUI

/// Discover: a featured banner of unwatched picks, the Discovery Queue, today's Critics Pick, taste-scored
/// daily rails, a genre tile grid, streaming services and the award bodies.
struct DiscoverRoomView: View {
    @State private var model = DiscoverRoomModel.shared
    @State private var focused = FocusedTitle()
    @State private var browsing = false
    @Environment(\.navigate) private var navigate

    init() {}

    var body: some View {
        VStack(spacing: 0) {
            BrowseRoomHeader(focused: focused, slides: model.featured, eyebrow: "Picked for you", isLoading: !model.rails.didLoadAnything, browsing: $browsing)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    spotlight
                    books
                    if !model.hasKey { BrowseKeyNotice() }
                    let rails = model.rails.displayRails(excluding: Set(model.featured.map(\.id)))
                    BrowseRailRows(model: model.rails, rails: Array(rails.prefix(3)), onFocus: focus)
                    genreTiles
                    BrowseRailRows(model: model.rails, rails: Array(rails.dropFirst(3).prefix(3)), onFocus: focus)
                    services
                    awards
                    BrowseRailRows(model: model.rails, rails: Array(rails.dropFirst(6)), onFocus: focus)
                    BrowseRailsFooter(model: model.rails, showsExtraSkeleton: rails.isEmpty)
                    if model.rails.isEmpty, model.rails.didLoadAnything {
                        StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load Discover",
                                   message: "Pier couldn't reach \(model.hasKey ? "TMDB" : "Cinemeta"). Check the connection and try again.",
                                   actionTitle: "Try again") { model.reload() }
                    }
                }
                .padding(.top, 20)
                .padding(.bottom, 80)
            }
        }
        .ignoresSafeArea(edges: .top)
        .animation(browseMotion(0.3), value: browsing)
        .onAppear { model.startIfNeeded() }
        .browseReload { model.reload() }
    }

    private func focus(_ item: MediaItem) {
        focused.set(item)
        if !browsing { browsing = true }
    }

    /// The Discovery Queue, Surprise Me and the daily Critics Pick, side by side.
    private var spotlight: some View {
        HStack(alignment: .top, spacing: Metrics.cardSpacing) {
            BrowseQueueBand(width: Studio.on ? 480 : 500) { navigate(BrowseRoutes.discoveryQueue()) }
            BrowseSurpriseBand(width: Studio.on ? 480 : 500) { navigate(BrowseRoutes.surpriseMe()) }
            if let pick = model.criticsPick {
                BrowseCriticsPickCard(item: pick, width: 688, onFocus: focus)
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    @ViewBuilder
    private var books: some View {
        if AppGates.visibleRooms.contains(.books) {
            Button { NotificationCenter.default.post(name: .harborOpenRoom, object: RoomID.books.rawValue) } label: { Label("Books", systemImage: RoomID.books.symbol) }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
        }
    }

    private var genreTiles: some View {
        CardRow(title: "Genres", subtitle: "\(DiscoverRoomModel.genres.count) shelves", items: DiscoverRoomModel.genres, id: \.self) { genre in
            TileCard(title: genre, image: model.genreArt[genre]) {
                if let id = BrowseGenres.movieID(genre) { navigate(.genre(mediaType: "movie", id: id, name: genre)) }
            }
        }
    }

    @ViewBuilder
    private var services: some View {
        let services = model.services
        if !services.isEmpty {
            CardRow(title: "Streaming services", items: services, id: \.id) { service in
                BrowseServiceTile(service: service) { navigate(.service(service.id)) }
            }
        }
    }

    @ViewBuilder
    private var awards: some View {
        if !model.awards.isEmpty {
            CardRow(title: "Awards", subtitle: "Every winner, by year and category", items: model.awards, id: \.type) { info in
                TileCard(title: info.shorthand, subtitle: info.title, symbol: "trophy.fill") { navigate(BrowseRoutes.award(info.type)) }
            }
        }
    }
}

/// The entry to the Discovery Queue.
struct BrowseQueueBand: View {
    var width: CGFloat = 720
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            BrowseStudioBand(symbol: "rectangle.stack", title: "Discovery Queue", message: "One pick at a time, full screen, until something lands.",
                             width: width, action: action)
        } else {
            classic
        }
    }

    private var classic: some View {
        Button(action: action) {
            HStack(spacing: width < 600 ? 24 : 28) {
                Image(systemName: "rectangle.stack.fill").font(.system(size: width < 600 ? 56 : 64, weight: .semibold)).foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 8) {
                    Text("DISCOVER").font(.harborTiny).tracking(2.5).foregroundStyle(theme.inkSubtle)
                    Text("Discovery Queue").font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.8)
                    Text("One pick at a time, full screen, until something lands.").font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(width < 600 ? 30 : 36)
            .frame(width: width, height: 280)
            .background(LinearGradient(colors: [theme.raised, theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .buttonStyle(CardButtonStyle())
    }
}

/// Today's Critics Pick: one acclaimed film the viewer has not seen, changing daily.
struct BrowseCriticsPickCard: View {
    let item: MediaItem
    var width: CGFloat = 1004
    var onFocus: ((MediaItem) -> Void)? = nil
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @FocusState private var isFocused: Bool

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    /// Fills what the two bands beside it leave.
    private var studio: some View {
        Button { navigate(.detail(item)) } label: {
            theme.elevated
                .overlay { RemoteImage(url: item.backdrop ?? item.poster, maxPixel: 1400) { Color.clear } }
                .overlay { Color.black.opacity(0.45) }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Critics pick").font(.studio(Studio.metaSize, .medium)).foregroundStyle(.white.opacity(0.88))
                        Text(item.title).font(.studio(34, .semibold)).foregroundStyle(.white).lineLimit(2)
                        Text(facts).font(.studio(Studio.metaSize)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(30)
                }
                .overlay(alignment: .topTrailing) {
                    if Studio.cardLabels, let rating = item.rating, rating > 0 { RatingPill(rating: rating).padding(16) }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 280)
                .clipped()
        }
        .buttonStyle(StudioCardStyle(scale: 1.03))
        .focused($isFocused)
        .contextMenu { BrowseTitleMenu(item: item) { navigate(.detail(item)) } }
        .accessibilityLabel("Critics pick, \(item.title), \(facts)")
        .onChange(of: isFocused) { _, now in if now { onFocus?(item) } }
    }

    private var facts: String {
        let known = [item.yearText, item.genres.isEmpty ? nil : item.genres.prefix(2).joined(separator: ", ")].compactMap { $0 }
        return known.isEmpty ? "Loved by reviewers today" : known.joined(separator: " · ")
    }

    private var classic: some View {
        Button { navigate(.detail(item)) } label: {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(url: item.backdrop ?? item.poster, maxPixel: 1400) { PosterFallback(item: item) }
                LinearGradient(colors: [.black.opacity(0.88), .black.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                VStack(alignment: .leading, spacing: 10) {
                    Label("Critics pick", systemImage: "rosette").font(.harborTiny).textCase(.uppercase).foregroundStyle(theme.accent)
                    Text(item.title).font(.harborRowTitle).foregroundStyle(.white).lineLimit(2)
                    Text("Loved by reviewers today").font(.harborCaption).foregroundStyle(.white.opacity(0.75))
                    HStack(spacing: 12) {
                        if let rating = item.rating, rating > 0 { RatingPill(rating: rating) }
                        if let year = item.yearText { Text(year).font(.harborCaption).foregroundStyle(.white.opacity(0.8)) }
                        if !item.genres.isEmpty {
                            Text(item.genres.prefix(2).joined(separator: ", ")).font(.harborCaption).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                        }
                    }
                }
                .padding(32)
                .frame(maxWidth: 620, alignment: .leading)
            }
            .frame(width: width, height: 280)
        }
        .buttonStyle(CardButtonStyle(focusScale: 1.04))
        .focused($isFocused)
        .contextMenu { BrowseTitleMenu(item: item) { navigate(.detail(item)) } }
        .onChange(of: isFocused) { _, now in if now { onFocus?(item) } }
    }
}

/// A streaming service's logo on its brand colour. The bundled marks are drawn white, as upstream does; when
/// the asset is missing TMDB's provider logo stands in.
struct BrowseServiceTile: View {
    let service: StreamingService
    var size = CGSize(width: 320, height: 180)
    let action: () -> Void
    @State private var remoteLogo: URL?
    @Environment(\.theme) private var theme

    private var bundled: UIImage? { UIImage(named: "service-\(service.id)") }

    private var tint: Color {
        let hex = service.tint.uppercased()
        return hex == "#FFFFFF" ? theme.raised : Color(hex: service.tint)
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if Studio.on { tint } else { LinearGradient(colors: [tint, tint.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing) }
                if let bundled {
                    Image(uiImage: bundled).renderingMode(.template).resizable().scaledToFit()
                        .foregroundStyle(.white)
                        .frame(maxWidth: size.width * 0.56, maxHeight: size.height * 0.42)
                } else if let remoteLogo {
                    RemoteImage(url: remoteLogo, maxPixel: 300, contentMode: .fit) { Color.clear }
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                } else {
                    Text(service.name).font(.harborLabel).fontWeight(.bold).foregroundStyle(.white).multilineTextAlignment(.center).padding(16)
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(service.name)
        .task {
            if bundled == nil, remoteLogo == nil { remoteLogo = await StreamingServiceCatalog.providerLogo(for: service) }
        }
    }
}
