import Foundation

/// Libraries of free books that need no account, there from the start: the same ones the iPhone app has.
enum FreeLibrary: String, CaseIterable, Codable, Identifiable, Sendable {
    case gutenberg, archive, openLibrary, unglueit
    var id: String { rawValue }

    var name: String {
        switch self {
        case .gutenberg: "Project Gutenberg"
        case .archive: "Internet Archive"
        case .openLibrary: "Open Library"
        case .unglueit: "Unglue.it"
        }
    }
    /// One word for the end of its line in Books.
    var kind: String {
        switch self {
        case .gutenberg: "Classics"
        case .archive: "Scans"
        case .openLibrary: "Old editions"
        case .unglueit: "Newer books"
        }
    }
    var about: String {
        switch self {
        case .gutenberg: "Over 75,000 classics"
        case .archive: "Scanned books, mostly old"
        case .openLibrary: "Old editions, scanned by Internet Archive"
        case .unglueit: "Newer books, searched by subject"
        }
    }

    /// What its books carry as their server. Kept apart from real servers' ids, which start with their kind.
    var serverId: String { "free-" + rawValue }
    init?(serverId: String) {
        guard serverId.hasPrefix("free-") else { return nil }
        self.init(rawValue: String(serverId.dropFirst(5)))
    }
    var catalog: any BookCatalog {
        switch self {
        case .gutenberg: GutenbergCatalog()
        case .archive: ArchiveCatalog()
        case .openLibrary: OpenLibraryCatalog()
        case .unglueit: UnglueitCatalog()
        }
    }
}

extension SettingKey where Value == [String] {
    /// The free libraries this person took out of Books.
    static var removedFreeLibraries: SettingKey { SettingKey("books.removedLibraries", default: []) }
}

/// Which of them Books shows: all, until this person takes one out. Books already opened keep working after that.
enum FreeLibraries {
    private static var removed: Set<String> { Set(AppSettings.shared[.removedFreeLibraries]) }

    /// Nobody checks what these hold for children, so kid profiles never get them, and neither does a grown-up
    /// profile while a PIN keeps adult content hidden.
    static var isBlocked: Bool { ParentalGate.isActive || (ParentalGate.hasParentPIN && !AppSettings.shared[.showAdult]) }
    static var added: [FreeLibrary] { isBlocked ? [] : FreeLibrary.allCases.filter { !removed.contains($0.rawValue) } }

    static func add(_ library: FreeLibrary) { AppSettings.shared[.removedFreeLibraries].removeAll { $0 == library.rawValue } }
    static func remove(_ library: FreeLibrary) {
        if !removed.contains(library.rawValue) { AppSettings.shared[.removedFreeLibraries].append(library.rawValue) }
    }
}

// MARK: - Loading

private enum FreeWeb {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 25
        c.httpAdditionalHeaders = ["User-Agent": "Harbor"]
        return URLSession(configuration: c)
    }()

    static func error(_ name: String, _ code: Int) -> OwnServerError {
        switch code {
        case 404, 410: OwnServerError(kind: .missing, message: "\(name) doesn't have that book any more.")
        case 429: OwnServerError(kind: .server(code), message: "\(name) is busy. Try again in a minute.")
        default: OwnServerError(kind: .server(code), message: "\(name) had a problem (\(code)). Try again in a moment.")
        }
    }
    private static func plain(_ error: Error, _ name: String) -> Error {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return CancellationError() }
        if error is OwnServerError { return error }
        return OwnServerError(kind: .unreachable, message: "Can't reach \(name). Check your connection and try again.")
    }

    static func address(_ base: String, _ items: [(String, String)] = []) -> URL? {
        guard var c = URLComponents(string: base) else { return nil }
        if !items.isEmpty {
            c.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
            // A plus sign would be read as a space.
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return c.url
    }

    static func data(_ url: URL?, from name: String, timeout: TimeInterval = 25) async throws -> Data {
        guard let url else { throw OwnServerError.address }
        do {
            let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: timeout))
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw error(name, code) }
            return data
        } catch { throw plain(error, name) }
    }
    static func json(_ url: URL?, from name: String, timeout: TimeInterval = 25) async throws -> JSONObject {
        let data = try await data(url, from: name, timeout: timeout)
        guard let o = try? JSONSerialization.jsonObject(with: data) as? JSONObject else {
            throw OwnServerError(kind: .odd, message: "\(name) sent an answer Pier doesn't understand.")
        }
        return o
    }

    /// Saves an EPUB, and nothing that only claims to be one: every EPUB is a zip, which starts with "PK".
    static func epub(_ url: URL?, from name: String, to file: URL) async throws {
        guard let url else { throw OwnServerError.missing }
        do {
            let (temp, response) = try await session.download(for: URLRequest(url: url, timeoutInterval: 120))
            defer { try? FileManager.default.removeItem(at: temp) }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw error(name, code) }
            let handle = try FileHandle(forReadingFrom: temp)
            let start = try handle.read(upToCount: 2)
            try? handle.close()
            guard start == Data("PK".utf8) else { throw OwnServerError(kind: .odd, message: "\(name) didn't send a book for this one. Try another edition.") }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: temp, to: file)
        } catch { throw plain(error, name) }
    }

    /// Text that is sometimes a list of texts.
    static func words(_ v: Any?) -> String? {
        if let list = v as? [Any] { return list.compactMap { J.text($0) }.joined(separator: ", ").nilIfEmpty }
        return J.text(v)
    }
    /// "Stoker, Bram, 1847-1912" as "Bram Stoker".
    static func author(_ name: String?) -> String? {
        guard let name else { return nil }
        let parts = name.components(separatedBy: ", ").filter { !$0.contains(where: \.isNumber) }
        return parts.count == 2 ? "\(parts[1]) \(parts[0])" : parts.joined(separator: ", ").nilIfEmpty ?? name
    }
    /// A description worth showing; library records are often just a page count.
    static func about(_ v: Any?) -> String? {
        guard let text = J.plain(words(v)), text.count >= 60 else { return nil }
        return text
    }
}

// MARK: - Project Gutenberg

private struct GutenbergCatalog: BookCatalog {
    private var me: FreeLibrary { .gutenberg }

    private func book(_ number: String, _ title: String, _ author: String?, _ about: String? = nil) -> BookItem {
        BookItem(id: "\(me.serverId)~\(number)", serverId: me.serverId, title: title, author: author, about: about,
                 cover: "https://www.gutenberg.org/cache/epub/\(number)/pg\(number).cover.medium.jpg", file: number)
    }

    /// The quick index first; when it is slow or down, Gutenberg's own feed. `next` says which one a page came from.
    private func page(_ query: String?, next: String?) async throws -> BookPage {
        if next == nil || next?.hasPrefix("g") == true {
            do { return try await index(query, page: next.flatMap { Int($0.dropFirst()) } ?? 1, timeout: next == nil ? 3 : 15) } catch {
                if next != nil || error is CancellationError { throw error }
            }
        }
        return try await feed(query, start: next.flatMap { Int($0.dropFirst()) } ?? 1)
    }

    private func index(_ query: String?, page: Int, timeout: TimeInterval) async throws -> BookPage {
        let items = [query.map { ("search", $0) } ?? ("languages", "en"), ("page", String(page))]
        let o = try await FreeWeb.json(FreeWeb.address("https://gutendex.com/books/", items), from: me.name, timeout: timeout)
        let books = J.list(o["results"]).compactMap { b -> BookItem? in
            guard let id = J.int(b["id"]), let title = J.text(b["title"]),
                  J.object(b["formats"]).contains(where: { $0.key.hasPrefix("application/epub+zip") }) else { return nil }
            return book(String(id), title, FreeWeb.author(J.list(b["authors"]).first.flatMap { J.text($0["name"]) }), FreeWeb.about((b["summaries"] as? [Any])?.first))
        }
        return BookPage(books: books, next: J.text(o["next"]) == nil ? nil : "g\(page + 1)")
    }

    private func feed(_ query: String?, start: Int) async throws -> BookPage {
        let url = FreeWeb.address("https://www.gutenberg.org/ebooks/search.opds/", [query.map { ("query", $0) } ?? ("sort_order", "downloads"), ("start_index", String(start))])
        let data = try await FreeWeb.data(url, from: me.name)
        guard let feed = OPDSFeed.parse(data) else { throw OwnServerError(kind: .odd, message: "\(me.name) sent an answer Pier doesn't understand.") }
        let books = feed.folders.compactMap { e -> BookItem? in
            // Every book is a page of its own here, with its author as the detail, or only a count of downloads. Authors and subjects that match are in the list as well; only books end in a number.
            guard let r = e.href.range(of: "/ebooks/[0-9]+\\.opds", options: .regularExpression) else { return nil }
            return book(String(e.href[r].dropFirst(8).dropLast(5)), e.title, e.detail.flatMap { $0.hasSuffix(" downloads") || $0.hasSuffix(" download") ? nil : $0 })
        }
        return BookPage(books: books, next: feed.next == nil || books.isEmpty ? nil : "o\(start + 25)")
    }

    func open(_ folder: BookFolder?, next: String?) async throws -> BookPage { try await page(nil, next: next) }
    func searchBooks(_ query: String) async throws -> [BookItem] { try await page(query, next: nil).books }
    func download(_ book: BookItem, to file: URL) async throws {
        try await FreeWeb.epub(FreeWeb.address("https://www.gutenberg.org/ebooks/\(book.file).epub3.images"), from: me.name, to: file)
    }
}

// MARK: - Internet Archive

private struct ArchiveCatalog: BookCatalog {
    private var me: FreeLibrary { .archive }
    /// Books that can be lent but not kept, which are left alone.
    private static let lent: Set<String> = ["inlibrary", "printdisabled", "internetarchivebooks", "lendinglibrary"]
    /// Only books that are free to keep: old enough, or from Gutenberg.
    static let open = "mediatype:texts AND format:EPUB AND -access-restricted-item:true AND -collection:(inlibrary OR printdisabled OR internetarchivebooks OR lendinglibrary) AND (date:[1000-01-01 TO 1930-12-31] OR collection:gutenberg)"

    /// What is shown before anybody searches: stories, since the most downloaded files are otherwise dictionaries and papers.
    private static let front = "language:(eng OR English) AND subject:(fiction OR novel OR novels OR adventure OR \"fairy tales\" OR \"short stories\") AND -subject:(erotic OR erotica OR sex OR sexual) AND -title:(dictionary OR grammar OR encyclopedia OR index) AND "

    static func find(_ query: String, fields: [String], rows: Int, page: Int = 1, from name: String) async throws -> (docs: [JSONObject], total: Int) {
        let items = [("q", query), ("rows", String(rows)), ("page", String(page)), ("output", "json"), ("sort[]", "downloads desc")] + fields.map { ("fl[]", $0) }
        let r = J.object(try await FreeWeb.json(FreeWeb.address("https://archive.org/advancedsearch.php", items), from: name)["response"])
        return (J.list(r["docs"]), J.int(r["numFound"]) ?? 0)
    }
    /// What somebody typed, without the signs the search would read as commands.
    static func term(_ query: String) -> String {
        query.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty && !["AND", "OR", "NOT", "TO"].contains($0) }.joined(separator: " ")
    }

    private func page(_ query: String?, _ page: Int, rows: Int = 24) async throws -> BookPage {
        let words = query.map(Self.term)
        if words?.isEmpty == true { return BookPage() }
        let found = try await Self.find((words.map { "(\($0)) AND " } ?? Self.front) + Self.open, fields: ["identifier", "title", "creator", "description"],
                                        rows: rows, page: page, from: me.name)
        let books = found.docs.compactMap { d -> BookItem? in
            guard let id = J.text(d["identifier"]), let title = FreeWeb.words(d["title"]) else { return nil }
            return BookItem(id: "\(me.serverId)~\(id)", serverId: me.serverId, title: title, author: FreeWeb.author(((d["creator"] as? [Any])?.first ?? d["creator"]).flatMap { J.text($0) }),
                            about: FreeWeb.about(d["description"]), cover: "https://archive.org/services/img/\(id)", file: id)
        }
        return BookPage(books: books, next: page * rows < found.total ? String(page + 1) : nil)
    }

    func open(_ folder: BookFolder?, next: String?) async throws -> BookPage { try await page(nil, next.flatMap { Int($0) } ?? 1) }
    func searchBooks(_ query: String) async throws -> [BookItem] { try await page(query, 1, rows: 48).books }
    func download(_ book: BookItem, to file: URL) async throws { try await Self.download(book.file, from: me.name, to: file) }

    static func download(_ id: String, from name: String, to file: URL) async throws {
        let item = try await FreeWeb.json(FreeWeb.address("https://archive.org/metadata/\(id)"), from: name)
        let about = J.object(item["metadata"])
        let shelves = (about["collection"] as? [String]) ?? [J.text(about["collection"])].compactMap { $0 }
        guard J.text(about["access-restricted-item"]) != "true", lent.isDisjoint(with: shelves) else {
            throw OwnServerError(kind: .unsupported, message: "\(name) only lends this book on its website, so Pier can't open it.")
        }
        let files = J.list(item["files"]).filter { J.text($0["name"])?.lowercased().hasSuffix(".epub") == true && J.text($0["private"]) != "true" }
        guard let best = files.min(by: { (J.int($0["size"]) ?? .max) < (J.int($1["size"]) ?? .max) }).flatMap({ J.text($0["name"]) }) else {
            throw OwnServerError(kind: .missing, message: "\(name) has no EPUB of this book any more.")
        }
        try await FreeWeb.epub(URL(string: "https://archive.org/download/\(id)/")?.appending(path: best), from: name, to: file)
    }
}

// MARK: - Open Library

private struct OpenLibraryCatalog: BookCatalog {
    private var me: FreeLibrary { .openLibrary }
    private static let size = 40

    private func page(_ query: String?, offset: Int) async throws -> BookPage {
        var items = [("q", query ?? "language:eng"), ("has_fulltext", "true"), ("public_scan_b", "true"), ("limit", String(Self.size)), ("offset", String(offset)),
                     ("fields", "key,title,author_name,cover_i,ia,ebook_access")]
        if query == nil { items.append(("sort", "readinglog")) }
        let o = try await FreeWeb.json(FreeWeb.address("https://openlibrary.org/search.json", items), from: me.name)
        let docs = J.list(o["docs"]).filter { J.text($0["ebook_access"]) == "public" }
        let scans = docs.map { Array((($0["ia"] as? [String]) ?? []).filter { $0.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil }.prefix(12)) }
        let open = try await confirmed(Array(Set(scans.joined())))
        let books = zip(docs, scans).compactMap { d, ids -> BookItem? in
            let usable = ids.filter(open.contains).prefix(4)
            guard !usable.isEmpty, let title = J.text(d["title"]), let key = J.text(d["key"]) else { return nil }
            return BookItem(id: "\(me.serverId)~\(key.split(separator: "/").last ?? "")", serverId: me.serverId, title: title, author: (d["author_name"] as? [String])?.first,
                            cover: J.int(d["cover_i"]).map { "https://covers.openlibrary.org/b/id/\($0)-L.jpg" } ?? "https://archive.org/services/img/\(usable[0])", file: usable.joined(separator: "|"))
        }
        let end = offset + Self.size
        return BookPage(books: books, next: end < (J.int(o["numFound"]) ?? 0) ? String(end) : nil)
    }

    /// Open Library counts scans without an EPUB, or only for lending, as public too, so the Archive is asked which are really open.
    private func confirmed(_ ids: [String]) async throws -> Set<String> {
        let batches = stride(from: 0, to: ids.count, by: 40).map { Array(ids[$0..<min($0 + 40, ids.count)]) }
        return try await withThrowingTaskGroup(of: [String].self) { group in
            for batch in batches {
                group.addTask {
                    let query = "identifier:(" + batch.map { "\"\($0)\"" }.joined(separator: " OR ") + ") AND " + ArchiveCatalog.open
                    return try await ArchiveCatalog.find(query, fields: ["identifier"], rows: batch.count, from: FreeLibrary.archive.name).docs.compactMap { J.text($0["identifier"]) }
                }
            }
            return try await group.reduce(into: Set<String>()) { $0.formUnion($1) }
        }
    }

    /// Pages whose scans are all closed come out empty, so the next ones are tried until something is found.
    func open(_ folder: BookFolder?, next: String?) async throws -> BookPage {
        var at = next.flatMap { Int($0) } ?? 0
        for _ in 0..<4 {
            let found = try await page(nil, offset: at)
            guard found.books.isEmpty, let more = found.next.flatMap({ Int($0) }) else { return found }
            at = more
        }
        return BookPage(next: String(at))
    }
    func searchBooks(_ query: String) async throws -> [BookItem] { try await page(query, offset: 0).books }

    func download(_ book: BookItem, to file: URL) async throws {
        var failure: Error = OwnServerError(kind: .missing, message: "\(me.name) doesn't have that book any more.")
        for id in book.file.split(separator: "|") {
            do { return try await ArchiveCatalog.download(String(id), from: FreeLibrary.archive.name, to: file) } catch is CancellationError { throw CancellationError() } catch { failure = error }
        }
        throw failure
    }
}

// MARK: - Unglue.it

private struct UnglueitCatalog: BookCatalog {
    private var me: FreeLibrary { .unglueit }

    private func page(_ shelf: String, _ number: Int) async throws -> BookPage {
        let url = FreeWeb.address("https://unglue.it/api/opds/\(shelf)/", [("order_by", "popular"), ("page", String(number))])
        let data = try await FreeWeb.data(url, from: me.name)
        guard let feed = OPDSFeed.parse(data) else { throw OwnServerError(kind: .odd, message: "\(me.name) sent an answer Pier doesn't understand.") }
        let books = feed.publications.compactMap { e -> BookItem? in
            // Some entries only have a PDF, or lead to a shop.
            guard let link = e.epub, let r = link.href.range(of: "/download_ebook/[0-9]+", options: .regularExpression) else { return nil }
            let number = String(link.href[r].dropFirst(16))
            return BookItem(id: "\(me.serverId)~\(number)", serverId: me.serverId, title: e.title, author: e.author, about: FreeWeb.about(e.about), cover: e.cover.flatMap { URL(string: $0, relativeTo: url)?.absoluteString }, file: number)
        }
        return BookPage(books: books, next: feed.next == nil ? nil : String(number + 1))
    }

    /// A page can be nothing but PDFs; a few are read at once so the list keeps going.
    private func pages(_ shelf: String, from start: Int, count: Int) async throws -> BookPage {
        var out = BookPage(next: String(start))
        for _ in 0..<count {
            guard let at = out.next.flatMap({ Int($0) }) else { break }
            let more = try await page(shelf, at)
            let known = Set(out.books.map(\.id))
            out.books += more.books.filter { !known.contains($0.id) }
            out.next = more.next
            if out.books.count >= 9 { break }
        }
        return out
    }

    func open(_ folder: BookFolder?, next: String?) async throws -> BookPage { try await pages("all", from: next.flatMap { Int($0) } ?? 0, count: 4) }
    func searchBooks(_ query: String) async throws -> [BookItem] {
        let word = query.lowercased().addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return try await pages("kw." + word, from: 0, count: 4).books
    }
    func download(_ book: BookItem, to file: URL) async throws {
        try await FreeWeb.epub(FreeWeb.address("https://unglue.it/download_ebook/\(book.file)/", [("feed", "opds")]), from: me.name, to: file)
    }
}
