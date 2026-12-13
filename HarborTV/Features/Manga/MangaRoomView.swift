import SwiftUI

/// The Manga room: hero for the focused title, continue reading, followed titles, popular/latest across the viewer's
/// Suwayomi servers, one rail per extension or category, and MangaUpdates' top rated list (which needs no setup).
struct MangaRoomView: View {
    @State private var model = MangaRoomModel()
    @State private var library = MangaLibraryStore.shared
    @State private var session: MangaReaderSession?
    @State private var resuming: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focusedAction: Action?

    private enum Action: Hashable { case search, sources }

    init() {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                MangaHero(manga: model.featured, eyebrow: model.focused == nil ? "Manga" : nil)
                actions
                if !library.continueReading.isEmpty { continueRail }
                if !library.follows.isEmpty {
                    MangaRail(title: "Following", subtitle: "\(library.follows.count)", items: library.follows, onFocus: model.focus)
                }
                if model.hasSource { sourceRails } else { setup }
                catalogueRail
            }
            .padding(.bottom, 80)
        }
        .defaultFocus($focusedAction, .search)
        .task { await model.load() }
        .onReceive(NotificationCenter.default.publisher(for: .harborSourcesChanged)) { _ in Task { await model.load(force: true) } }
        .fullScreenCover(item: $session) { session in
            MangaReaderView(session: session).environment(\.theme, theme)
        }
    }

    // MARK: Sections

    private var actions: some View {
        HStack(spacing: 20) {
            Button { navigate(Route(id: "manga-search") { MangaSearchView() }) } label: { Label("Search", systemImage: "magnifyingglass") }
                .buttonStyle(HarborButtonStyle(.primary))
                .focused($focusedAction, equals: .search)
            Button { navigate(Route(id: "manga-sources") { MangaSourcesView() }) } label: {
                Label(model.hasSource ? "Sources" : "Add a source", systemImage: "server.rack")
            }
            .buttonStyle(HarborButtonStyle(.secondary))
            .focused($focusedAction, equals: .sources)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var continueRail: some View {
        CardRow(title: "Continue reading", items: library.continueReading, id: \.id) { entry in
            let manga = MangaSummary(id: entry.id, title: entry.title, cover: entry.cover)
            MangaCoverCard(manga: manga, progress: entry.completed ? nil : entry.fraction,
                           badge: resuming == entry.id ? "Opening…" : (entry.completed ? "Next up" : nil),
                           caption: entry.completed ? "Finished \(entry.chapterNumber.map { "Ch. \($0)" } ?? entry.chapterLabel)"
                               : "\(entry.chapterNumber.map { "Ch. \($0)" } ?? entry.chapterLabel) · page \(entry.page + 1) of \(entry.totalPages)",
                           onFocus: model.focus) {
                Task { await resume(entry) }
            }
            .contextMenu {
                Button { navigate(.mangaTitle(manga)) } label: { Label("Open title page", systemImage: "book") }
                Button(role: .destructive) { library.removeFromHistory(entry.id) } label: { Label("Remove from Continue reading", systemImage: "xmark") }
            }
        }
    }

    @ViewBuilder
    private var sourceRails: some View {
        switch model.popular {
        case .idle, .loading:
            RowSkeleton(title: "Popular manga")
        case .failed(let message):
            StatusView(symbol: "wifi.exclamationmark", title: "Your manga server did not answer", message: message, actionTitle: "Try again") {
                Task { await model.load(force: true) }
            }
        case .loaded(let items):
            if items.isEmpty {
                StatusView(symbol: "puzzlepiece.extension", title: "No extensions to browse",
                           message: "Your Suwayomi server has no installed extension in the selected languages. Install extensions in the server's web interface, or widen the languages under Sources.",
                           actionTitle: "Open Sources") { navigate(Route(id: "manga-sources") { MangaSourcesView() }) }
            } else {
                MangaRail(title: "Popular manga", subtitle: "Most read right now", items: items, onFocus: model.focus)
            }
        }
        if !model.latest.isEmpty {
            MangaRail(title: "Latest updates", subtitle: "New chapters", items: model.latest, onFocus: model.focus)
        }
        if !model.serverLibrary.isEmpty {
            MangaRail(title: "Server library", subtitle: "Saved on your Suwayomi server", items: model.serverLibrary, onFocus: model.focus)
        }
        ForEach(model.railTags) { tag in
            tagRail(tag)
        }
        if model.hiddenSourceCount > 0 {
            Text("\(model.hiddenSourceCount) more extensions are searched from Search.")
                .font(.harborCaption).foregroundStyle(theme.inkSubtle).padding(.horizontal, Metrics.gutter)
        }
    }

    @ViewBuilder
    private func tagRail(_ tag: MangaTag) -> some View {
        let state = model.tagRails[tag.id]
        Group {
            if let items = state?.value {
                if !items.isEmpty {
                    MangaRail(title: tag.name, subtitle: tag.group == "Categories" ? "Category" : "Extension", items: items, onFocus: model.focus,
                              seeAll: tag.group == "Sources" ? MangaGridSpec(id: tag.id, title: tag.name, subtitle: "Popular") { page in
                                  try await MangaCatalog.browse(tag: tag.id, kind: .popular, page: page)
                              } : nil)
                }
            } else if state?.error != nil {
                EmptyView()
            } else {
                RowSkeleton(title: tag.name)
            }
        }
        .task(id: tag.id) { await model.loadRail(tag) }
    }

    private var setup: some View {
        StatusView(symbol: "books.vertical",
                   title: "Add a manga source to start reading",
                   message: "Harbor reads manga from a Suwayomi server: a free app you run on a computer or NAS, with the extensions you choose. Enter its address once and its catalogue appears here. You can browse the top rated list below in the meantime.",
                   actionTitle: "Add a server") { navigate(Route(id: "manga-sources") { MangaSourcesView() }) }
    }

    @ViewBuilder
    private var catalogueRail: some View {
        if let top = model.topRated {
            if !top.isEmpty {
                MangaRail(title: "Top rated", subtitle: "From MangaUpdates", items: top, badge: { manga in
                    top.firstIndex(of: manga).map { "#\($0 + 1)" }
                }, onFocus: model.focus)
            }
        } else {
            RowSkeleton(title: "Top rated")
        }
    }

    // MARK: Resume

    private func resume(_ entry: MangaProgressEntry) async {
        guard resuming == nil else { return }
        resuming = entry.id
        defer { resuming = nil }
        let manga = MangaSummary(id: entry.id, title: entry.title, cover: entry.cover)
        guard let chapters = try? await MangaCatalog.chapters(entry.id), let point = library.resumePoint(for: entry.id, in: chapters) else {
            navigate(.mangaTitle(manga))
            return
        }
        session = MangaReaderSession(manga: manga, chapters: chapters, chapterID: point.chapter.id, page: point.page)
    }
}

/// The room's hero: the focused title's cover, facts and synopsis over a soft wash of its artwork.
struct MangaHero: View {
    let manga: MangaSummary?
    var eyebrow: String? = nil
    var height: CGFloat = 500
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let manga {
                MangaCoverArt(manga: manga)
                    .blur(radius: 60)
                    .opacity(0.45)
                    .frame(maxWidth: .infinity, maxHeight: height)
                    .clipped()
                    .id(manga.id)
                    .transition(.opacity)
            }
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: theme.canvas, location: 1)], startPoint: .top, endPoint: .bottom)
            if let manga {
                HStack(alignment: .bottom, spacing: 48) {
                    VStack(alignment: .leading, spacing: 16) {
                        if let eyebrow { Text(eyebrow.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent) }
                        Text(manga.title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                        MangaFactsLine(manga: manga)
                        if let overview = manga.overview, !overview.isEmpty {
                            Text(overview).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(3).lineSpacing(4)
                        }
                    }
                    .frame(maxWidth: 1000, alignment: .leading)
                    Spacer(minLength: 0)
                    MangaCoverArt(manga: manga)
                        .frame(width: 240, height: 360)
                        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 24)
                .id(manga.id)
                .transition(.opacity)
            } else {
                RoomTitle(title: "Manga", subtitle: "Read on the big screen").padding(.bottom, 30)
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
    }
}

/// "★ 8.9 · Ongoing · 2019 · Author · Source"
struct MangaFactsLine: View {
    let manga: MangaSummary
    var extra: [String] = []
    @Environment(\.theme) private var theme

    private var facts: [String] {
        var parts: [String] = []
        if let status = manga.statusText { parts.append(status) }
        if let year = manga.year { parts.append(String(year)) }
        if let author = manga.author { parts.append(author) }
        if !manga.genres.isEmpty { parts.append(manga.genres.prefix(3).joined(separator: ", ")) }
        if let source = manga.sourceName { parts.append(source) }
        return parts + extra
    }

    var body: some View {
        HStack(spacing: 14) {
            if let rating = manga.rating, rating > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "star.fill").foregroundStyle(Color(red: 0.96, green: 0.77, blue: 0.19))
                    Text(String(format: "%.1f", rating)).foregroundStyle(theme.ink)
                }
            }
            ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                if index > 0 || (manga.rating ?? 0) > 0 { Circle().fill(theme.inkSubtle).frame(width: 5, height: 5) }
                Text(fact).foregroundStyle(theme.inkMuted)
            }
        }
        .font(.harborLabel)
        .lineLimit(1)
    }
}
