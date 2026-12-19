import SwiftUI

extension Route {
    static func bookFolder(_ server: OwnServer, _ folder: BookFolder?) -> Route {
        Route(id: "books:\(server.id):\(folder?.id ?? "")") { BookFolderView(server: server, folder: folder) }
    }
    static func book(_ item: BookItem) -> Route { Route(id: "book:\(item.id)") { BookDetailView(item: item) } }
    static func novelSource(_ source: any NovelSource) -> Route { Route(id: "novels:\(source.id)") { NovelSourceView(source: source) } }
    static func novel(_ novel: NovelSummary) -> Route { Route(id: "novel:\(novel.id)") { NovelDetailView(novel: novel) } }
}

/// The Books room: one library made of every place books come from, with what is being read and listened to on top.
struct BooksRoomView: View {
    @State private var settings = AppSettings.shared
    @State private var novels = NovelSources.shared
    @State private var library = BookLibrary.shared
    @State private var listening: [AudioItem] = []
    @State private var query = ""
    @State private var state = BookOpening()
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    /// The free libraries need no setup, so the room is always there for grown-ups. Kids get it when it has something for them.
    @MainActor static var hasSources: Bool { !ParentalGate.isActive || !AppSettings.shared[.ownServers].isEmpty || !NovelSources.shared.all.isEmpty }

    var body: some View {
        let sources = BookSource.all
        let shelf = Dictionary(settings[.bookShelf].map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        ScrollView {
            // Not lazy: around a long grid a lazy stack loses track of its height, and fast scrolling ends on an empty page.
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                RoomTitle(title: "Books")
                if !sources.isEmpty { searchField(sources) }
                if library.searched.isEmpty { front(sources, shelf) } else { results(sources, shelf) }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .opening(state)
        .task(id: query) {
            // Search as you type, but only once typing pauses: every search asks each source.
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(600)) }
            if !Task.isCancelled { library.search(query, in: BookSource.all) }
        }
        .task(id: sources.map(\.id)) { library.load(sources) }
        .task(id: settings[.ownServers]) { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .harborAudioProgress)) { _ in
            // A moment for the server to take in where the listener stopped.
            Task { try? await Task.sleep(for: .seconds(1)); await refresh() }
        }
    }

    private func searchField(_ sources: [BookSource]) -> some View {
        HStack(spacing: 20) {
            TextField("Search all books", text: $query).autocorrectionDisabled().onSubmit { library.search(query, in: sources) }
            if !query.isEmpty { Button("Clear") { clear() }.buttonStyle(HarborButtonStyle(.secondary, compact: true)) }
        }
        .padding(.horizontal, Metrics.gutter)
        .frame(maxWidth: 1300, alignment: .leading)
        .focusSection()
    }
    private func clear() { query = ""; library.search("", in: []) }

    @ViewBuilder private func front(_ sources: [BookSource], _ shelf: [String: BookShelfEntry]) -> some View {
        let entries = settings[.bookShelf]
        let reading = entries.filter { !$0.finished }, done = entries.filter(\.finished)
        if !entries.isEmpty {
            CardRow(title: reading.isEmpty ? "Read before" : "Continue reading", items: reading + done, id: \.id) { entry in
                BookCard(title: entry.title, caption: entry.chapter ?? entry.author, cover: entry.cover, progress: entry.progress, finished: entry.finished) {
                    state.run { try await BookActions.resume(entry) }
                }
                .contextMenu { Button("Remove from this list", role: .destructive) { BookShelf.remove(entry.id) } }
            }
        }
        if !listening.isEmpty {
            CardRow(title: "Keep listening", items: listening, id: \.key) { item in
                AudioCard(item: item) { state.run { try await AudiobookPlayer.start(item, episode: item.episode) } }
            }
        }
        if library.popular.isEmpty, library.browse.isEmpty, library.isLoading {
            RowSkeleton(title: "Popular eBooks")
        } else if !library.popular.isEmpty {
            CardRow(title: "Popular eBooks", items: library.popular, id: \.id) { work in
                card(work, shelf).onAppear { library.saw(popular: work) }
            }
        }
        let audio = settings[.ownServers].filter { $0.kind == .audiobookshelf }
        if !audio.isEmpty {
            VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 14) {
                RowHeader(title: "Audiobooks")
                HStack(spacing: 20) {
                    ForEach(audio) { server in Button(server.name) { navigate(.ownServer(server)) }.buttonStyle(HarborButtonStyle(.secondary, compact: true)) }
                }
                .padding(.horizontal, Metrics.gutter)
            }
            .focusSection()
        }
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center) {
                RowHeader(title: "Browse eBooks")
                Spacer(minLength: 20)
                Button("Sources") { navigate(.bookSources) }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    .accessibilityHint("Add or remove places books come from")
                    .padding(.trailing, Metrics.gutter)
            }
            .focusSection()
            if !library.silent.isEmpty, library.error == nil {
                Text("\(library.silent.formatted(.list(type: .and))) \(library.silent.count == 1 ? "isn't" : "aren't") answering right now.")
                    .font(.harborCaption).foregroundStyle(theme.readingQuiet).padding(.horizontal, Metrics.gutter)
            }
            if !library.browse.isEmpty {
                BookGrid(items: library.browse, onEnd: library.more) { work in card(work, shelf).onAppear { library.saw(work) } }
            }
        }
        if sources.isEmpty {
            StatusView(symbol: "book.closed", title: "No sources", message: FreeLibraries.isBlocked
                       ? "Free libraries are off while adult content is hidden, because Pier can't check what they hold. Your own server works too."
                       : "Switch on a free library or add your own server, and its books show here.",
                       actionTitle: "Sources") { navigate(.bookSources) }
        } else if let error = library.error {
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load books", message: error, actionTitle: "Try again") { library.load(sources, again: true) }
        } else if library.browse.isEmpty, library.isLoading {
            RowSkeleton()
        } else if library.hasMore {
            // Lazy, so that it only asks while it is on screen.
            LazyVStack { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24).task(id: library.answers) { library.more() } }
        }
    }

    @ViewBuilder private func results(_ sources: [BookSource], _ shelf: [String: BookShelfEntry]) -> some View {
        if !library.found.isEmpty {
            BookGrid(items: library.found) { card($0, shelf) }
            if library.isSearching { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24) }
        } else if library.isSearching {
            RowSkeleton()
        } else if let error = library.searchError {
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't search", message: error, actionTitle: "Try again") { library.search(query, in: sources, again: true) }
        } else {
            StatusView(symbol: "magnifyingglass", title: "No matches", message: "Try fewer words, or the author's name.")
        }
    }

    private func card(_ work: BookWork, _ shelf: [String: BookShelfEntry]) -> some View {
        let saved = work.editions.lazy.compactMap { shelf[$0.id] }.first
        let kept = work.editions.lazy.compactMap { e -> BookItem? in if case .book(let b) = e, b.finished || (b.fraction ?? 0) > 0 { return b } else { return nil } }.first
        return BookCard(title: work.title, caption: work.author, cover: work.cover, progress: saved?.progress ?? kept?.fraction,
                        finished: saved?.finished ?? kept?.finished ?? false) { navigate(.bookWork(work)) }
    }

    private func refresh() async {
        var found: [AudioItem] = []
        for server in OwnServers.withAudio { found += (try? await OwnServers.audio(server.id)?.inProgress()) ?? [] }
        if !Task.isCancelled { listening = found.sorted { ($0.progress?.updatedAt ?? .distantPast) > ($1.progress?.updatedAt ?? .distantPast) } }
    }
}

/// One shelf of a server: the folders in it, then its books and comics.
struct BookFolderView: View {
    let server: OwnServer
    let folder: BookFolder?
    @State private var page = BookPage()
    @State private var results: [BookItem]?
    @State private var query = ""
    @State private var phase = Phase.loading
    @State private var isPaging = false
    @State private var attempt = 0
    @State private var loaded: Int?
    @State private var state = BookOpening()
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private enum Phase: Equatable { case loading, ready, failed(String) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 40) {
                RoomTitle(title: folder?.title ?? server.name, subtitle: folder == nil ? server.kind.name : folder?.detail ?? server.name)
                if folder == nil {
                    HStack(spacing: 20) {
                        TextField("Search \(server.name)", text: $query).autocorrectionDisabled().onSubmit(search)
                        if results != nil { Button("Clear") { results = nil; query = "" }.buttonStyle(HarborButtonStyle(.secondary)) }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .frame(maxWidth: 1300, alignment: .leading)
                    .focusSection()
                }
                if let results {
                    if results.isEmpty { StatusView(symbol: "magnifyingglass", title: "Nothing found") } else { books(results) }
                } else { listing }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .opening(state)
        .task(id: attempt) { await load() }
    }

    @ViewBuilder private var listing: some View {
        switch phase {
        case .loading: RowSkeleton()
        case .failed(let message): StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: message, actionTitle: "Try again") { attempt += 1 }
        case .ready:
            if page.folders.isEmpty, page.books.isEmpty {
                StatusView(symbol: "books.vertical", title: page.unreadable > 0 ? "Nothing Pier can open" : "This folder is empty",
                           message: page.unreadable > 0 ? "It only holds files in other formats, like PDF." : nil)
            }
            if !page.folders.isEmpty {
                VStack(spacing: 14) {
                    ForEach(page.folders) { child in
                        Button { navigate(.bookFolder(server, child)) } label: {
                            ListRowLabel(symbol: "folder", title: child.title, detail: child.detail, showsChevron: true)
                        }
                        .buttonStyle(ListRowButtonStyle())
                        .onAppear { if child.id == page.folders.last?.id, page.books.isEmpty { more() } }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
            }
            if !page.books.isEmpty { books(page.books) }
            if isPaging { ProgressView().frame(maxWidth: .infinity).padding(30) }
            if page.unreadable > 0, !page.books.isEmpty {
                Text("\(page.unreadable) more in formats Pier can't open, like PDF.").font(.harborCaption).foregroundStyle(theme.readingQuiet).padding(.horizontal, Metrics.gutter)
            }
        }
    }

    private func books(_ items: [BookItem]) -> some View {
        BookGrid(items: items, onEnd: more) { item in
            let saved = item.isComic ? nil : BookShelf.entry(item.id)
            BookCard(title: item.title, caption: item.series ?? item.author, cover: item.cover, symbol: item.isComic ? "book.pages" : "book.closed",
                     progress: saved?.progress ?? item.fraction, finished: saved?.finished ?? item.finished) {
                if item.isComic { state.run { try await BookActions.readComic(item) } } else { navigate(.book(item)) }
            }
        }
    }

    private func load() async {
        guard loaded != attempt else { return }
        phase = .loading
        guard let catalog = OwnServers.books(server.id) else { phase = .failed("This server is no longer added."); return }
        do {
            let first = try await catalog.open(folder, next: nil)
            page = first
            loaded = attempt
            phase = .ready
        } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
    }

    private func more() {
        guard results == nil, !isPaging, let next = page.next, let catalog = OwnServers.books(server.id) else { return }
        isPaging = true
        Task {
            if let more = try? await catalog.open(folder, next: next) {
                let heldBooks = Set(page.books.map(\.id)), heldFolders = Set(page.folders.map(\.id))
                page.books += more.books.filter { !heldBooks.contains($0.id) }
                page.folders += more.folders.filter { !heldFolders.contains($0.id) }
                page.unreadable += more.unreadable
                page.next = more.next == next ? nil : more.next
            } else { page.next = nil }
            isPaging = false
        }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let catalog = OwnServers.books(server.id) else { results = nil; return }
        state.run { results = try await catalog.searchBooks(text) }
    }
}

struct BookDetailView: View {
    let item: BookItem
    /// Where it comes from, when there is something to choose.
    var from: BookFrom?
    /// Opens the book in place of the usual way; true means from the start.
    var read: ((Bool) -> Void)?
    @State private var settings = AppSettings.shared
    @State private var state = BookOpening()

    var body: some View {
        let saved = settings[.bookShelf].first { $0.id == item.id }
        let progress = saved?.progress ?? item.fraction ?? 0
        ScrollView {
            BookHeader(title: item.title, subtitle: item.author, facts: [item.series, from == nil ? OwnServers.server(item.serverId)?.name ?? FreeLibrary(serverId: item.serverId)?.name : nil,
                       saved?.finished ?? item.finished ? "Finished" : progress > 0 ? "\(Int(progress * 100))% read" : nil].compactMap { $0 },
                       about: item.about, cover: item.cover) {
                HStack(spacing: 20) {
                    Button { open(false) } label: {
                        Label(progress > 0 && saved?.finished != true ? "Keep reading" : "Read", systemImage: "book")
                    }
                    .buttonStyle(HarborButtonStyle(.primary))
                    if progress > 0 {
                        Button("From the start") { open(true) }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                }
                .focusSection()
                if let from { from }
            }
            .padding(.top, 60)
            .padding(.bottom, 80)
        }
        .opening(state)
    }

    private func open(_ fromStart: Bool) {
        if let read { read(fromStart) } else { state.run { try await BookActions.read(item, fromStart: fromStart) } }
    }
}
