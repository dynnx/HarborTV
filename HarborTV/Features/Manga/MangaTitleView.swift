import SwiftUI

/// A manga's page: cover, synopsis, facts, a start/continue button and the chapter list with read ticks.
struct MangaTitleView: View {
    let seed: MangaSummary

    @State private var manga: MangaSummary
    @State private var info: MangaUpdatesClient.Info?
    /// The copy on one of the viewer's servers (the seed itself unless it is a catalogue-only title).
    @State private var readable: MangaSummary?
    @State private var chapters: Loadable<[MangaChapter]> = .idle
    @State private var newestFirst = true
    @State private var refreshing = false
    @State private var session: MangaReaderSession?
    @State private var library = MangaLibraryStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focus: Field?

    private enum Field: Hashable { case primary }

    init(manga: MangaSummary) {
        seed = manga
        _manga = State(initialValue: manga)
        _readable = State(initialValue: manga.isPortable ? nil : manga)
    }

    private var libraryID: String { readable?.id ?? manga.id }
    private var followTarget: MangaSummary { readable ?? manga }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 40) {
                header
                chapterSection
            }
            .padding(.top, 50)
            .padding(.bottom, 80)
        }
        .defaultFocus($focus, .primary)
        .task(id: seed.id) { await load() }
        .fullScreenCover(item: $session) { session in
            MangaReaderView(session: session).environment(\.theme, theme)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 56) {
            MangaCoverArt(manga: manga, maxWidth: 800)
                .frame(width: 360, height: 540)
                .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
            VStack(alignment: .leading, spacing: 20) {
                Text(manga.title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
                if let alt = manga.altTitle, alt != manga.title {
                    Text(alt).font(.harborLabel).foregroundStyle(theme.inkSubtle).lineLimit(1)
                }
                MangaFactsLine(manga: factsManga, extra: chapterFacts)
                if !genres.isEmpty {
                    Text(genres.prefix(8).joined(separator: "  ·  ")).font(.harborCaption).foregroundStyle(theme.accent).lineLimit(2)
                }
                if let overview = manga.overview ?? info?.overview, !overview.isEmpty {
                    Text(overview).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(7).lineSpacing(4)
                }
                facts
                buttons
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private var genres: [String] { manga.genres.isEmpty ? (info?.genres ?? []) : manga.genres }

    /// The facts line without the genres (they get their own line here).
    private var factsManga: MangaSummary {
        var copy = manga
        copy.genres = []
        copy.rating = manga.rating ?? info?.rating
        copy.year = manga.year ?? info?.year.flatMap { Int($0) }
        if copy.status == nil, let completed = info?.completed { copy.status = completed ? "completed" : "ongoing" }
        return copy
    }

    private var chapterFacts: [String] {
        guard let list = chapters.value, !list.isEmpty else { return [] }
        var parts = ["\(list.count) chapter\(list.count == 1 ? "" : "s")"]
        let languages = Set(list.map(\.language))
        if languages.count == 1, let code = languages.first { parts.append(MangaLanguage.name(code)) }
        return parts
    }

    @ViewBuilder
    private var facts: some View {
        let authors = info?.authors ?? []
        let publishers = info?.publishers ?? []
        if !authors.isEmpty || !publishers.isEmpty || info?.type != nil {
            HStack(alignment: .top, spacing: 48) {
                ForEach(Array(Dictionary(grouping: authors, by: \.role).sorted { $0.key < $1.key }.prefix(2)), id: \.key) { role, people in
                    LabeledFact(label: role, value: people.map(\.name).prefix(3).joined(separator: ", "))
                }
                if let type = info?.type { LabeledFact(label: "Type", value: type) }
                if let publisher = publishers.first { LabeledFact(label: "Publisher", value: publisher) }
                if let status = info?.status, !status.isEmpty { LabeledFact(label: "Publication", value: String(status.prefix(60))) }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 20) {
            Button(action: startOrContinue) { Label(primaryTitle, systemImage: "book.fill") }
                .buttonStyle(HarborButtonStyle(.primary))
                .focused($focus, equals: .primary)
                .disabled(chapters.value?.isEmpty != false)
            Button { library.toggleFollow(followTarget) } label: {
                Label(library.isFollowing(libraryID) ? "Following" : "Follow", systemImage: library.isFollowing(libraryID) ? "heart.fill" : "heart")
            }
            .buttonStyle(HarborButtonStyle(.secondary))
            if let list = chapters.value, list.count > 1, library.progress(for: libraryID) != nil {
                Button { open(list[0], page: 0) } label: { Label("Start over", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(HarborButtonStyle(.ghost))
            }
        }
        .padding(.top, 8)
        .focusSection()
    }

    private var primaryTitle: String {
        guard let list = chapters.value, let point = library.resumePoint(for: libraryID, in: list) else {
            return chapters.isLoading ? "Loading chapters…" : "Read"
        }
        let started = library.progress(for: libraryID) != nil || library.readCount(in: libraryID, of: list) > 0
        guard started else { return "Start \(point.chapter.shortLabel)" }
        return "Continue \(point.chapter.shortLabel)" + (point.page > 0 ? " · page \(point.page + 1)" : "")
    }

    // MARK: Chapters

    @ViewBuilder
    private var chapterSection: some View {
        switch chapters {
        case .idle, .loading:
            LoadingView(caption: manga.isPortable ? "Looking for this title on your sources" : "Loading chapters").frame(height: 260)
        case .failed(let message):
            StatusView(symbol: MangaCatalog.hasSource ? "exclamationmark.triangle" : "server.rack",
                       title: MangaCatalog.hasSource ? "No chapters to show" : "Add a manga source to read this",
                       message: message,
                       actionTitle: MangaCatalog.hasSource ? "Try again" : "Add a server") {
                if MangaCatalog.hasSource { Task { await load(refresh: true) } } else { navigate(Route(id: "manga-sources") { MangaSourcesView() }) }
            }
        case .loaded(let list):
            if list.isEmpty {
                StatusView(symbol: "tray", title: "No chapters yet", message: "The source lists no chapters for this title in your languages.",
                           actionTitle: "Check again") { Task { await load(refresh: true) } }
            } else {
                chapterList(list)
            }
        }
    }

    private func chapterList(_ list: [MangaChapter]) -> some View {
        let read = library.readCount(in: libraryID, of: list)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 20) {
                Text("Chapters").font(.harborRowTitle).foregroundStyle(theme.ink)
                Text("\(read) of \(list.count) read").font(.harborCaption).foregroundStyle(theme.inkSubtle)
                Spacer()
                Chip(title: newestFirst ? "Newest first" : "Oldest first", symbol: "arrow.up.arrow.down") { newestFirst.toggle() }
                Chip(title: refreshing ? "Checking…" : "Check for new chapters", symbol: "arrow.clockwise") { Task { await load(refresh: true) } }
            }
            .focusSection()
            LazyVStack(spacing: 10) {
                ForEach(newestFirst ? list.reversed() : list) { chapter in
                    chapterRow(chapter, in: list)
                }
            }
            .focusSection()
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private func chapterRow(_ chapter: MangaChapter, in list: [MangaChapter]) -> some View {
        let isRead = library.isRead(chapter, in: libraryID)
        let current = library.progress(for: libraryID).flatMap { $0.chapterID == chapter.id && !$0.completed ? $0 : nil }
        var details: [String] = []
        if let group = chapter.group { details.append(group) }
        if let date = chapter.published { details.append(date.formatted(date: .abbreviated, time: .omitted)) }
        if chapter.pages > 0 { details.append("\(chapter.pages) pages") }
        return Button { open(chapter, page: current?.page) } label: {
            ListRowLabel(symbol: isRead ? "checkmark.circle.fill" : (current != nil ? "bookmark.fill" : "circle"),
                         title: chapter.label, detail: details.isEmpty ? nil : details.joined(separator: " · "),
                         value: current.map { "Page \($0.page + 1) of \($0.totalPages)" } ?? (isRead ? "Read" : nil))
        }
        .buttonStyle(ListRowButtonStyle(selected: current != nil))
        .contextMenu {
            Button { library.setRead(chapter.id, in: libraryID, !isRead) } label: {
                Label(isRead ? "Mark as unread" : "Mark as read", systemImage: isRead ? "circle" : "checkmark.circle")
            }
            Button { library.markRead(through: chapter, of: list, in: libraryID) } label: {
                Label("Mark this and earlier as read", systemImage: "checkmark.circle.badge.plus")
            }
            Button { open(chapter, page: 0) } label: { Label("Read from the first page", systemImage: "arrow.counterclockwise") }
        }
    }

    // MARK: Actions

    private func startOrContinue() {
        guard let list = chapters.value, let point = library.resumePoint(for: libraryID, in: list) else { return }
        open(point.chapter, page: point.page)
    }

    private func open(_ chapter: MangaChapter, page: Int?) {
        guard let list = chapters.value, let readable else { return }
        session = MangaReaderSession(manga: readable, chapters: list, chapterID: chapter.id, page: page)
    }

    private func load(refresh: Bool = false) async {
        if refresh { refreshing = true } else if chapters.value == nil { chapters = .loading }
        defer { refreshing = false }
        do {
            var localID = seed.id
            if seed.isPortable {
                async let portable = try? MangaCatalog.detail(seed.id)
                if let seriesID = MangaID.seriesID(seed.id) { info = await MangaUpdatesClient.series(seriesID) }
                if let detail = await portable { manga = merge(detail, over: manga) }
                localID = try await MangaCatalog.resolve(portable: seed.id)
            } else if info == nil {
                let title = seed.title
                Task { info = await MangaCatalog.catalogueInfo(for: title) }
            }
            if let detail = try? await MangaCatalog.detail(localID) {
                readable = detail
                // A catalogue title keeps its richer catalogue text; a source title takes everything the source knows.
                manga = seed.isPortable ? merge(manga, over: detail, keepID: seed.id) : merge(detail, over: manga)
                if seed.isPortable, let source = detail.sourceName { manga.sourceName = source }
            } else if !seed.isPortable {
                readable = seed
            }
            let list = try await MangaCatalog.chapters(localID, refresh: refresh)
            if readable == nil { readable = MangaSummary(id: localID, title: manga.title, cover: manga.cover) }
            chapters = .loaded(list)
        } catch is CancellationError {
        } catch {
            if chapters.value == nil || !refresh { chapters = .failed(error.localizedDescription) }
        }
    }

    /// `primary`'s fields win; gaps are filled from `fallback`.
    private func merge(_ primary: MangaSummary, over fallback: MangaSummary, keepID: String? = nil) -> MangaSummary {
        var out = primary
        out.id = keepID ?? primary.id
        out.altTitle = primary.altTitle ?? fallback.altTitle
        out.cover = primary.cover ?? fallback.cover
        out.year = primary.year ?? fallback.year
        out.status = primary.status ?? fallback.status
        out.overview = primary.overview ?? fallback.overview
        out.author = primary.author ?? fallback.author
        out.lastChapter = primary.lastChapter ?? fallback.lastChapter
        if out.genres.isEmpty { out.genres = fallback.genres }
        out.rating = primary.rating ?? fallback.rating
        out.sourceName = primary.sourceName ?? fallback.sourceName
        return out
    }
}
