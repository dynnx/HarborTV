import SwiftUI

extension Route {
    static func bookFolder(_ server: OwnServer, _ folder: BookFolder?) -> Route {
        Route(id: "books:\(server.id):\(folder?.id ?? "")") { BookFolderView(server: server, folder: folder) }
    }
    static func book(_ item: BookItem) -> Route { Route(id: "book:\(item.id)") { BookDetailView(item: item) } }
    static func novelSource(_ source: any NovelSource) -> Route { Route(id: "novels:\(source.id)") { NovelSourceView(source: source) } }
    static func novel(_ novel: NovelSummary) -> Route { Route(id: "novel:\(novel.id)") { NovelDetailView(novel: novel) } }
}

/// The Books room: what is being read and listened to, then every place books come from.
struct BooksRoomView: View {
    @State private var settings = AppSettings.shared
    @State private var novels = NovelSources.shared
    @State private var listening: [AudioItem] = []
    @State private var state = BookOpening()
    @Environment(\.navigate) private var navigate

    /// The room is only there when it has something in it.
    @MainActor static var hasSources: Bool { !AppSettings.shared[.ownServers].isEmpty || !NovelSources.shared.all.isEmpty }

    var body: some View {
        let reading = settings[.bookShelf].filter { !$0.finished }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                RoomTitle(title: "Books")
                if !reading.isEmpty {
                    CardRow(title: "Keep reading", items: reading, id: \.id) { entry in
                        BookCard(title: entry.title, caption: entry.chapter ?? entry.author, cover: entry.cover, progress: entry.progress) {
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
                section("Your servers") {
                    ForEach(settings[.ownServers]) { server in
                        Button { navigate(.ownServer(server)) } label: {
                            ListRowLabel(symbol: server.kind.symbol, title: server.name, detail: "\(server.kind.name) · \(server.host)", showsChevron: true)
                        }
                        .buttonStyle(ListRowButtonStyle())
                    }
                    Button { navigate(.ownServers) } label: {
                        ListRowLabel(symbol: "gearshape", title: "Add or change servers", detail: "Komga, Kavita, OPDS and Audiobookshelf", showsChevron: true)
                    }
                    .buttonStyle(ListRowButtonStyle())
                }
                if !novels.all.isEmpty {
                    section("Novels") {
                        ForEach(novels.all, id: \.id) { source in
                            Button { navigate(.novelSource(source)) } label: { ListRowLabel(symbol: source.symbol, title: source.name, showsChevron: true) }
                                .buttonStyle(ListRowButtonStyle())
                        }
                    }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .opening(state)
        .task(id: settings[.ownServers]) { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .harborAudioProgress)) { _ in
            // A moment for the server to take in where the listener stopped.
            Task { try? await Task.sleep(for: .seconds(1)); await refresh() }
        }
    }

    private func refresh() async {
        var found: [AudioItem] = []
        for server in OwnServers.withAudio { found += (try? await OwnServers.audio(server.id)?.inProgress()) ?? [] }
        if !Task.isCancelled { listening = found.sorted { ($0.progress?.updatedAt ?? .distantPast) > ($1.progress?.updatedAt ?? .distantPast) } }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ rows: @escaping () -> C) -> some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 14) {
            RowHeader(title: title)
            Group {
                if Studio.on { StudioGroup(rows: rows) } else { VStack(spacing: 14, content: rows) }
            }
            .padding(.horizontal, Metrics.gutter).frame(maxWidth: 1300, alignment: .leading)
        }
        .focusSection()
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
                StatusView(symbol: "books.vertical", title: page.unreadable > 0 ? "Nothing Harbor can open" : "This folder is empty",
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
                Text("\(page.unreadable) more in formats Harbor can't open, like PDF.").font(.harborCaption).foregroundStyle(theme.readingQuiet).padding(.horizontal, Metrics.gutter)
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
    @State private var settings = AppSettings.shared
    @State private var state = BookOpening()

    var body: some View {
        let saved = settings[.bookShelf].first { $0.id == item.id }
        let progress = saved?.progress ?? item.fraction ?? 0
        ScrollView {
            BookHeader(title: item.title, subtitle: item.author, facts: [item.series, OwnServers.server(item.serverId)?.name,
                       saved?.finished ?? item.finished ? "Finished" : progress > 0 ? "\(Int(progress * 100))% read" : nil].compactMap { $0 },
                       about: item.about, cover: item.cover) {
                HStack(spacing: 20) {
                    Button { state.run { try await BookActions.read(item) } } label: {
                        Label(progress > 0 && saved?.finished != true ? "Keep reading" : "Read", systemImage: "book")
                    }
                    .buttonStyle(HarborButtonStyle(.primary))
                    if progress > 0 {
                        Button("From the start") { state.run { try await BookActions.read(item, fromStart: true) } }.buttonStyle(HarborButtonStyle(.secondary))
                    }
                }
                .focusSection()
            }
            .padding(.top, 60)
            .padding(.bottom, 80)
        }
        .opening(state)
    }
}
