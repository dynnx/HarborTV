import SwiftUI

/// A cover with a name under it, for books, folders, novels and audiobooks.
struct BookCard: View {
    let title: String
    var caption: String? = nil
    let cover: String?
    var symbol = "book.closed"
    var progress: Double? = nil
    var finished = false
    var size = Metrics.posterSize
    let action: () -> Void

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? 20 : 14) {
            Button(action: action) {
                ZStack(alignment: .bottom) {
                    BookCover(title: title, cover: cover, symbol: symbol, showsTitle: true)
                    CardMarks(progress: progress.flatMap { $0 > 0 && !finished ? $0 : nil }, watched: finished, badge: nil, rating: nil)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            .accessibilityLabel([title, caption].compactMap { $0 }.joined(separator: ", "))
            if Studio.on {
                StudioCardText(title: title, detail: caption, width: size.width)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                    Text(caption ?? " ").font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                }
                .frame(width: size.width, alignment: .leading)
            }
        }
    }
}

struct BookCover: View {
    let title: String
    let cover: String?
    var symbol = "book.closed"
    var showsTitle = false
    var maxPixel: CGFloat = 520
    @Environment(\.theme) private var theme

    var body: some View {
        RemoteImage(url: cover.flatMap { URL(string: $0) }, maxPixel: maxPixel) {
            ZStack {
                if Studio.on { theme.elevated } else {
                    LinearGradient(colors: [theme.raised, theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                VStack(spacing: 18) {
                    Image(systemName: symbol).font(.system(size: Studio.on ? 40 : 54, weight: Studio.on ? .regular : .light)).foregroundStyle(theme.inkSubtle)
                    if showsTitle { Text(title).font(.harborCaption).foregroundStyle(theme.inkMuted).multilineTextAlignment(.center).lineLimit(4) }
                }
                .padding(18)
            }
        }
    }
}

/// Cards in rows, loaded as they come into view. Goes inside a vertical ScrollView.
struct BookGrid<Item: Identifiable, Card: View>: View {
    let items: [Item]
    var width = Metrics.posterSize.width
    var onEnd: () -> Void = {}
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: Metrics.cardSpacing, alignment: .topLeading)], alignment: .leading, spacing: 46) {
            ForEach(items) { item in
                card(item).onAppear { if item.id == items.last?.id { onEnd() } }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.vertical, 10)
        .focusSection()
    }
}

/// A cover beside the facts, at the top of a book's, novel's or audiobook's page.
struct BookHeader<Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    var facts: [String] = []
    var about: String? = nil
    let cover: String?
    var symbol = "book.closed"
    var coverSize = CGSize(width: 340, height: 510)
    @ViewBuilder let actions: () -> Actions
    @Environment(\.theme) private var theme
    @State private var showsAll = false

    var body: some View {
        HStack(alignment: .top, spacing: 56) {
            BookCover(title: title, cover: cover, symbol: symbol, maxPixel: 800)
                .frame(width: coverSize.width, height: coverSize.height)
                .clipShape(RoundedRectangle(cornerRadius: Studio.on ? Studio.cardRadius : 18, style: .continuous))
            VStack(alignment: .leading, spacing: 20) {
                Text(title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(3)
                if let subtitle { Text(subtitle).font(Studio.on ? .studio(Studio.bodySize, .medium) : .harborRowTitle).foregroundStyle(theme.inkMuted).lineLimit(2) }
                if !facts.isEmpty { Text(facts.joined(separator: Studio.on ? " · " : "  ·  ")).font(.harborCaption).foregroundStyle(theme.readingQuiet).lineLimit(2) }
                actions()
                if let about {
                    Button { showsAll.toggle() } label: {
                        BookAbout(text: about).lineLimit(showsAll ? 24 : 6)
                    }
                    .buttonStyle(ListRowButtonStyle())
                    // In Studio it reads as plain text until it has focus.
                    .environment(\.studioGrouped, true)
                    .padding(.leading, Studio.on ? -24 : 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

private struct BookAbout: View {
    let text: String
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text).font(.harborBody).foregroundStyle(Studio.on && focused ? theme.canvas : theme.inkMuted).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Things on these screens that open over the room: they take a moment, and can fail.
@MainActor @Observable
final class BookOpening {
    private(set) var isBusy = false
    var problem: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// The page was left, so nothing should open over the next one.
    func cancel() { task?.cancel() }

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        task = Task {
            do { try await work() } catch is CancellationError {} catch { if !Task.isCancelled { problem = error.localizedDescription } }
            isBusy = false
        }
    }
}

extension View {
    /// Says that something is being opened, or why it couldn't be.
    func opening(_ state: BookOpening) -> some View {
        overlay { if state.isBusy { LoadingView(caption: "Opening…").background(Studio.on ? Studio.scrim : .black.opacity(0.6)) } }
            .readingDialog("Couldn't open this", isPresented: Binding(get: { state.problem != nil }, set: { if !$0 { state.problem = nil } }),
                           message: state.problem ?? "", isAlert: true, choices: [ReadingChoice(title: "OK", role: .cancel)])
    }
}

// MARK: - Opening

@MainActor
enum BookActions {
    /// Opens a book from a server: its file is fetched first, then the newer of the two places is used.
    static func read(_ item: BookItem, fromStart: Bool = false) async throws {
        if item.isComic { return try await readComic(item) }
        guard let catalog = OwnServers.books(item.serverId) else { throw OwnServerError.plain("The server this book came from is no longer added.") }
        async let remote = fromStart ? nil : catalog.place(of: item)
        let file = try await BookFiles.shared.file(for: item, from: catalog)
        let book: EPUBBook
        do { book = try await Task.detached { try EPUBBook(file: file) }.value } catch {
            await BookFiles.shared.discard(item)
            throw error
        }
        let local = fromStart ? nil : BookShelf.entry(item.id)?.place
        let place = [local, await remote].compactMap { $0 }.max { $0.updatedAt < $1.updatedAt }
        try Task.checkCancellation()
        BookReaderWindow.shared.open(BookReaderSession(origin: .book(item), title: item.title, author: item.author ?? book.author, cover: item.cover,
                                                       reading: EPUBReading(item: item, book: book, catalog: catalog), place: place))
    }

    /// Opens a comic in the manga reader, with the others of its folder as the chapters after it.
    static func readComic(_ item: BookItem) async throws {
        guard let client = OwnServers.manga(item.serverId), let id = MangaID.mangaID(ofChapter: item.file) else { throw OwnServerError.missing }
        guard let manga = try await client.detail(local: id) else { throw OwnServerError.missing }
        let chapters = try await client.chapters(local: id, refresh: false)
        guard chapters.contains(where: { $0.id == item.file }) else { throw OwnServerError.missing }
        MangaReaderWindow.shared.open(MangaReaderSession(manga: manga, chapters: chapters, chapterID: item.file))
    }

    static func read(_ novel: NovelSummary, source: any NovelSource, chapters: [NovelChapter], at key: String? = nil) {
        guard !chapters.isEmpty else { return }
        let place = key.map { BookPlace(part: 0, href: $0, fraction: 0) } ?? BookShelf.entry(novel.id)?.place
        BookReaderWindow.shared.open(BookReaderSession(origin: .novel(novel), title: novel.title, author: novel.author, cover: novel.cover,
                                                       reading: NovelReading(source: source, novel: novel, chapters: chapters), place: place))
    }

    /// Goes on with something from the shelf.
    static func resume(_ entry: BookShelfEntry) async throws {
        switch entry.origin {
        case .book(let item): try await read(item)
        case .novel(let novel):
            guard let source = NovelSources.shared.source(novel.sourceId) else { throw OwnServerError.plain("The source this novel came from is no longer added.") }
            read(novel, source: source, chapters: try await source.chapters(novel))
        }
    }
}
