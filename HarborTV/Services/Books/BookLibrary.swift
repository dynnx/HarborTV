import Foundation
import Observation
import SwiftUI

/// A book or novel before it is opened: what the shelf keeps too.
typealias BookToRead = BookShelfEntry.Origin

extension BookShelfEntry.Origin {
    var id: String { switch self { case .book(let b): b.id; case .novel(let n): n.id } }
    var sourceId: String { switch self { case .book(let b): b.serverId; case .novel(let n): n.sourceId } }
    var title: String { switch self { case .book(let b): b.title; case .novel(let n): n.title } }
    var author: String? { switch self { case .book(let b): b.author; case .novel(let n): n.author } }
    var cover: String? { switch self { case .book(let b): b.cover; case .novel(let n): n.cover } }
}

/// One place books come from: a server, a free library, or an extension.
struct BookSource: Identifiable {
    let id: String
    let name: String
    var novels: (any NovelSource)?

    /// Every place this person has, their own servers first.
    @MainActor static var all: [BookSource] {
        OwnServers.withBooks.map { BookSource(id: $0.id, name: $0.name) }
            + FreeLibraries.added.map { BookSource(id: $0.serverId, name: $0.name) }
            + NovelSources.shared.all.map { BookSource(id: $0.id, name: $0.name, novels: $0) }
    }

    /// HARBOR_BOOKS_FAIL=archive makes sources with that in their id fail, and HARBOR_BOOKS_NO_FILE=archive only their downloads.
    static func debugFail(_ id: String, file: Bool = false) throws {
        #if DEBUG
        if let bad = ProcessInfo.processInfo.environment[file ? "HARBOR_BOOKS_NO_FILE" : "HARBOR_BOOKS_FAIL"], !bad.isEmpty, id.localizedCaseInsensitiveContains(bad) { throw URLError(.cannotConnectToHost) }
        #endif
    }
}

// MARK: - One library

/// What a title says once accents, punctuation and the wording around it are put aside, so copies from different places can be told to be the same book.
struct BookName {
    let full: String
    let base: String
    let authors: Set<String>
    /// Volume numbers; two volumes are never one book.
    let numbers: [Int]

    init(title: String, author: String?) {
        let words = Set(Self.key(author ?? "").split(separator: " ").map(String.init).filter { w in
            w.count > 2 && !w.contains(where: \.isNumber) && !["the", "and", "von", "van", "various", "unknown", "anonymous"].contains(w)
        })
        authors = words
        // "Bram Stoker - Dracula" is Dracula.
        var title = title
        if let dash = title.range(of: #"\s+[-–—]\s+"#, options: .regularExpression), case let who = Self.key(String(title[..<dash.lowerBound])).split(separator: " "),
           !who.isEmpty, !words.isEmpty, who.allSatisfy({ words.contains(String($0)) || $0.count < 3 }) { title = String(title[dash.upperBound...]) }
        full = Self.plain(title)
        let cut = title.range(of: #"\s*[:;(\[{|=]\s*|\s+[-–—]\s+|\s*/\s*|,\s+or,?\s+"#, options: [.regularExpression, .caseInsensitive])
        let short = cut.map { Self.plain(String(title[..<$0.lowerBound])) } ?? full
        base = short.isEmpty ? full : short
        var found: [Int] = [], before = ""
        for w in full.split(separator: " ").map(String.init) {
            if w.count < 4, let n = Int(w) { found.append(n) } else if ["vol", "volume", "part", "book", "tome"].contains(before), let n = Self.roman(w) { found.append(n) }
            before = w
        }
        numbers = found
    }

    func isSame(as o: BookName) -> Bool {
        guard base == o.base, numbers == o.numbers, !base.isEmpty else { return false }
        // Two different subtitles are two books of one series.
        guard full == o.full || full == base || o.full == o.base || full.hasPrefix(o.full) || o.full.hasPrefix(full) else { return false }
        if authors.isEmpty || o.authors.isEmpty { return full == o.full && full.contains(" ") }
        return authors.intersection(o.authors).count >= min(2, authors.count, o.authors.count)
    }

    /// How well this answers a search, 0 to 100. 50 or more means every word was found.
    func score(_ query: String) -> Int {
        guard !query.isEmpty else { return 50 }
        if full == query || base == query { return 100 }
        if full.hasPrefix(query + " ") { return 92 }
        if (" " + full + " ").contains(" " + query + " ") { return 86 }
        let small: Set<String> = ["the", "a", "an", "of", "and", "or", "to", "in", "on", "by", "for", "with"]
        let all = query.split(separator: " ").map(String.init), strong = all.filter { !small.contains($0) }
        let asked = strong.isEmpty ? all : strong, words = full.split(separator: " ").map(String.init)
        func has(_ w: String, _ list: some Sequence<String>) -> Bool { list.contains { $0 == w || (w.count >= 4 && $0.hasPrefix(w) && $0.count - w.count <= 3) } }
        let inTitle = asked.filter { has($0, words) }.count, inEither = asked.filter { has($0, words) || has($0, authors) }.count
        let extra = min(12, max(0, base.split(separator: " ").count - inTitle) * 3)
        if inTitle == asked.count { return 80 - extra }
        if inEither == asked.count { return inTitle > 0 ? 78 - extra : 62 }
        return 45 * inEither / asked.count
    }

    static func key(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "['’`]", with: "", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
    static func plain(_ s: String) -> String {
        let k = key(s)
        for article in ["the ", "a ", "an "] where k.hasPrefix(article) { return String(k.dropFirst(article.count)) }
        return k
    }
    private static func roman(_ s: String) -> Int? {
        let worth: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50]
        let n = s.compactMap { worth[$0] }
        guard !n.isEmpty, n.count == s.count else { return nil }
        return n.indices.reduce(0) { $0 + ($1 + 1 < n.count && n[$1] < n[$1 + 1] ? -n[$1] : n[$1]) }
    }
}

/// One book, with every place that has it.
struct BookWork: Identifiable {
    let id: String
    var editions: [BookToRead]
    let name: BookName
    /// Its place among its source's books, then that source's place in the list. Sorting by these mixes the sources.
    let rank: Int
    let order: Int

    var title: String { editions[0].title }
    var author: String? { editions.lazy.compactMap(\.author).first }
    var cover: String? { editions.lazy.compactMap(\.cover).first }

    init(_ book: BookToRead, name: BookName, rank: Int = 0, order: Int = 0) {
        id = book.id; editions = [book]; self.name = name; self.rank = rank; self.order = order
    }
    init(_ book: BookToRead) { self.init(book, name: BookName(title: book.title, author: book.author)) }
}

/// Books put together from several places, each one once.
private struct BookPool {
    private(set) var works: [String: BookWork] = [:]
    private var named: [String: [String]] = [:]
    private var known: Set<String> = []

    /// The new work, or nil when the book was here already.
    mutating func add(_ book: BookToRead, rank: Int, order: Int) -> BookWork? {
        guard known.insert(book.id).inserted else { return nil }
        let name = BookName(title: book.title, author: book.author)
        if let same = named[name.base]?.first(where: { works[$0]?.name.isSame(as: name) == true }) { works[same]?.editions.append(book); return nil }
        let work = BookWork(book, name: name, rank: rank, order: order)
        works[work.id] = work
        named[name.base, default: []].append(work.id)
        return work
    }
    /// Leaves out everything from sources that are gone.
    mutating func keep(_ sources: Set<String>) {
        for (id, w) in works {
            let left = w.editions.filter { sources.contains($0.sourceId) }
            guard left.count != w.editions.count else { continue }
            known.subtract(w.editions.map(\.id)); known.formUnion(left.map(\.id))
            if left.isEmpty { works[id] = nil; named[w.name.base]?.removeAll { $0 == id } } else { works[id]?.editions = left }
        }
    }
}

/// How far one source has been read.
@MainActor
private final class BookFeed {
    struct Stop { var folder: BookFolder?; var next: String? }
    let source: BookSource
    var stops = [Stop()]
    var opened: Set<String> = []
    var page = 0
    var given = 0
    var isBusy = false
    /// It has been busy for long enough that nobody should wait for it. Its books still come in when it answers.
    var isLate = false
    var failures = 0
    init(_ source: BookSource) { self.source = source }

    var isWaitedFor: Bool { isBusy && !isLate }
    var isOver: Bool { failures > 1 || (source.novels == nil ? stops.isEmpty : page < 0) }

    /// The next books, as many as one answer holds. Shelves on a server are walked through one after another.
    func more() async throws -> [BookToRead] {
        try BookSource.debugFail(source.id)
        if let novels = source.novels {
            let got = try await novels.popular(page: page + 1), fresh = got.filter { opened.insert($0.id).inserted }
            page = fresh.isEmpty ? -1 : page + 1
            return fresh.map(BookToRead.novel)
        }
        guard let catalog = OwnServers.books(source.id) else { stops = []; return [] }
        for _ in 0..<8 {
            guard let stop = stops.first else { break }
            let got: BookPage
            do { got = try await catalog.open(stop.folder, next: stop.next) } catch {
                // One shelf that doesn't open is passed over; the front of the source failing is the source failing.
                if stop.folder == nil || error is CancellationError { throw error }
                stops.removeFirst(); continue
            }
            stops.removeFirst()
            let inside = got.folders.filter { opened.insert("shelf " + $0.id).inserted }.map { Stop(folder: $0) }
            let after = got.next.flatMap { $0 == stop.next ? nil : [Stop(folder: stop.folder, next: $0)] } ?? []
            let fresh = got.books.filter { !$0.isComic && opened.insert($0.id).inserted }
            stops = fresh.isEmpty ? inside + after + stops : after + inside + stops
            if !fresh.isEmpty { return fresh.map(BookToRead.book) }
        }
        return []
    }
}

/// Every book from every source, as one library. Each source is asked on its own, so a slow or broken one only leaves out its own books.
@Observable @MainActor
final class BookLibrary {
    /// Kept while the app is open, so coming back to Books shows it at once.
    static let shared = BookLibrary()
    private(set) var popular: [BookWork] = []
    private(set) var browse: [BookWork] = []
    private(set) var isLoading = false
    private(set) var hasMore = true
    /// Sources that gave nothing because they failed or are taking long.
    private(set) var silent: [String] = []
    private(set) var error: String?
    /// Goes up with every answer, so the end of the page can ask for more while it is still in view.
    private(set) var answers = 0

    private(set) var searched = ""
    private(set) var found: [BookWork] = []
    private(set) var isSearching = false
    private(set) var searchError: String?

    @ObservationIgnored private var feeds: [BookFeed] = []
    @ObservationIgnored private var pool = BookPool()
    @ObservationIgnored private var popularOrder: [String] = []
    @ObservationIgnored private var browseOrder: [String] = []
    /// How many books from the start have been on screen. Those stay where they are when more come in.
    @ObservationIgnored private var popularSeen = 0
    @ObservationIgnored private var browseSeen = 0
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var lastError: String?
    @ObservationIgnored private var searches: [Task<Void, Never>] = []
    @ObservationIgnored private var turn = 0

    // MARK: The library

    /// Follows the list of sources: new ones are asked, and books of removed ones go. `again` starts over.
    func load(_ sources: [BookSource], again: Bool = false) {
        if again || startedAt.timeIntervalSinceNow < -3600 {
            feeds = []; pool = BookPool(); popularOrder = []; browseOrder = []; popularSeen = 0; browseSeen = 0
        }
        if feeds.isEmpty || !feeds.contains(where: { $0.given > 0 }) { startedAt = .now }
        let ids = Set(sources.map(\.id))
        if feeds.contains(where: { !ids.contains($0.source.id) }) {
            feeds.removeAll { !ids.contains($0.source.id) }; pool.keep(ids); publish()
            // Nothing of a removed source, or of another profile's, stays in the results.
            if !searched.isEmpty { search(searched, in: sources, again: true) }
        }
        feeds = sources.map { s in feeds.first { $0.source.id == s.id } ?? BookFeed(s) }
        // A source that failed earlier gets another go when Books is opened again.
        for f in feeds where f.given == 0 { f.failures = 0; if !f.isBusy { ask(f) } }
        if feeds.isEmpty { popular = []; browse = [] }
        status()
        let wait = startedAt
        Task { try? await Task.sleep(for: .milliseconds(1250)); if wait == startedAt { publish() } }
    }

    /// Starts over and comes back when there is something to show.
    func refresh(_ sources: [BookSource]) async {
        load(sources, again: true)
        for _ in 0..<60 where isLoading && pool.works.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
    }

    func more() { for f in feeds where !f.isBusy && !f.isOver { ask(f) } }

    func saw(popular work: BookWork) { if let i = popular.firstIndex(where: { $0.id == work.id }) { popularSeen = max(popularSeen, i + 1) } }
    func saw(_ work: BookWork) { if let i = browse.firstIndex(where: { $0.id == work.id }) { browseSeen = max(browseSeen, i + 1) } }

    private func ask(_ feed: BookFeed) {
        feed.isBusy = true; feed.isLate = false
        status()
        let late = Task { try? await Task.sleep(for: .seconds(12)); if !Task.isCancelled, feed.isBusy { feed.isLate = true; publish() } }
        Task {
            var got: [BookToRead] = []
            do { got = try await feed.more(); feed.failures = 0 } catch { feed.failures += 1; lastError = error.localizedDescription }
            late.cancel()
            feed.isBusy = false; feed.isLate = false
            guard let order = feeds.firstIndex(where: { $0 === feed }) else { return }
            take(got, from: feed, order: order)
            publish()
        }
    }

    private func take(_ got: [BookToRead], from feed: BookFeed, order: Int) {
        let isFirst = feed.given == 0, share = max(5, 20 / max(1, feeds.count))
        var forPopular = 0
        for b in got {
            guard let work = pool.add(b, rank: feed.given, order: order) else { continue }
            feed.given += 1
            if isFirst, forPopular < share, b.cover != nil { forPopular += 1; popularOrder.append(work.id) } else { browseOrder.append(work.id) }
        }
        if feed.given == 0, !got.isEmpty { feed.given = 1 }
    }

    private func publish() {
        status()
        // The first moment is spent waiting, so the page opens mixed instead of with one source's books on top.
        if startedAt.timeIntervalSinceNow > -1.2, isLoading { return }
        if pool.works.isEmpty, isLoading { return }
        popularOrder = mixed(popularOrder, after: popularSeen); browseOrder = mixed(browseOrder, after: browseSeen)
        withAnimation(popular.isEmpty ? .easeOut(duration: 0.25) : nil) {
            popular = popularOrder.compactMap { pool.works[$0] }
            browse = browseOrder.compactMap { pool.works[$0] }
        }
        answers += 1
    }
    private func mixed(_ ids: [String], after seen: Int) -> [String] {
        let here = ids.filter { pool.works[$0] != nil }
        return here.prefix(seen) + here.dropFirst(seen).sorted { a, b in
            guard let a = pool.works[a], let b = pool.works[b] else { return false }
            return (a.rank, a.order) < (b.rank, b.order)
        }
    }
    private func status() {
        isLoading = feeds.contains(where: \.isWaitedFor)
        hasMore = feeds.contains { !$0.isOver && !$0.isLate }
        silent = feeds.filter { $0.given == 0 && ($0.isLate || (!$0.isBusy && $0.failures > 0)) }.map(\.source.name)
        error = feeds.isEmpty || isLoading || !pool.works.isEmpty ? nil : lastError
    }

    // MARK: Search

    /// Asks every source at once and shows the matches as they come in, the best first.
    func search(_ query: String, in sources: [BookSource], again: Bool = false) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != searched || again else { return }
        searches.forEach { $0.cancel() }
        turn += 1
        searches = []; found = []; searchError = nil; searched = query; isSearching = !query.isEmpty && !sources.isEmpty
        guard !query.isEmpty else { return }
        let mine = turn, plain = BookName.plain(query)
        var pool = BookPool(), left = sources.count, failure: String?
        for (order, s) in sources.enumerated() {
            searches.append(Task {
                var got: [BookToRead] = []
                do { got = try await Self.find(query, in: s) } catch { failure = error.localizedDescription }
                guard mine == turn, !Task.isCancelled else { return }
                left -= 1
                for (rank, b) in got.enumerated() { _ = pool.add(b, rank: rank, order: order) }
                let scored = pool.works.values.map { w in (work: w, score: w.name.score(plain)) }
                // Libraries answer loosely. Near misses show only when nothing has every word.
                let best = scored.map(\.score).max() ?? 0, floor = best >= 50 ? 50 : best >= 30 ? 30 : 0
                found = scored.filter { $0.score >= floor }.sorted { ($1.score, $0.work.rank, $0.work.order) < ($0.score, $1.work.rank, $1.work.order) }.map(\.work)
                if left == 0 { isSearching = false; searchError = found.isEmpty ? failure : nil }
            })
        }
        // A source that takes very long no longer keeps the page waiting.
        searches.append(Task { try? await Task.sleep(for: .seconds(15)); if !Task.isCancelled, mine == turn { isSearching = false } })
    }

    private static func find(_ query: String, in source: BookSource) async throws -> [BookToRead] {
        try BookSource.debugFail(source.id)
        if let novels = source.novels { return try await novels.search(query, page: 1).map(BookToRead.novel) }
        return try await OwnServers.books(source.id)?.searchBooks(query).filter { !$0.isComic }.map(BookToRead.book) ?? []
    }
}
