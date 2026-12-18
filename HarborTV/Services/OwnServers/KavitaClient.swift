import Foundation

/// Kavita (kavitareader.com), through its REST API.
actor KavitaClient: MangaSourceProvider, BookCatalog, OwnServerFiles {
    private static let pageSize = 40
    /// Kavita's stand-ins for "no volume" and "a special", and for "the whole volume".
    private static let loose = -100_000.0, special = 100_000.0
    nonisolated let serverId: String
    private let name: String
    private let http: OwnServerHTTP
    private let username: String?
    private let password: String?
    private(set) var apiKey: String?
    private var token: String?
    private var signingIn: Task<String, Error>?
    private var libraryList: [Library]?
    /// Where each listing is: pages are asked for by number, and text books are taken out of them.
    private var cursors: [String: (page: Int, more: Bool)] = [:]
    private var places: [String: JSONObject] = [:]

    private struct Library {
        var id: Int, name: String, type: Int
        /// Kavita's library types 2 and 4: books and light novels.
        var isBooks: Bool { type == 2 || type == 4 }
    }

    init(serverId: String, name: String, base: URL, username: String?, secret: OwnServerSecret) {
        self.serverId = serverId
        self.name = name
        self.username = username
        password = secret.password
        apiKey = secret.key?.nilIfEmpty
        http = OwnServerHTTP(base: base)
    }

    // MARK: Signing in

    private func bearer(fresh: Bool = false) async throws -> String {
        if fresh { token = nil }
        if let token { return token }
        if let signingIn { return try await signingIn.value }
        let task = Task { try await self.signIn() }
        signingIn = task
        defer { signingIn = nil }
        let t = try await task.value
        token = t
        return t
    }

    private func signIn() async throws -> String {
        let answer: (data: Data, http: HTTPURLResponse)
        if let apiKey {
            answer = try await http.send(http.url("/api/Plugin/authenticate", [("apiKey", apiKey), ("pluginName", "Harbor")]), method: "POST")
        } else {
            answer = try await http.send(http.url("/api/Account/login"), method: "POST",
                                         body: .json(["username": username ?? "", "password": password ?? "", "apiKey": ""]))
        }
        // Wrong names and passwords come back as 400 or 401 depending on the version.
        if [400, 401, 403].contains(answer.http.statusCode) { throw OwnServerError.signIn }
        guard (200..<300).contains(answer.http.statusCode) else { throw answer.http.statusCode == 404 ? OwnServerError.wrongServer(.kavita) : OwnServerError.status(answer.http.statusCode) }
        let user = J.object(try? JSONSerialization.jsonObject(with: answer.data))
        guard let token = J.text(user["token"]) else { throw OwnServerError.wrongServer(.kavita) }
        if apiKey == nil { apiKey = J.text(user["apiKey"]) }
        return token
    }

    private func send(_ path: String, _ query: [(String, String)] = [], method: String = "GET", body: OwnServerHTTP.Body = .none,
                      headers: [String: String] = [:]) async throws -> (data: Data, http: HTTPURLResponse) {
        let url = http.url(path, query)
        var h = headers
        h["Authorization"] = "Bearer " + (try await bearer())
        var r = try await http.send(url, method: method, headers: h, body: body, timeout: 60)
        if r.http.statusCode == 401 {
            h["Authorization"] = "Bearer " + (try await bearer(fresh: true))
            r = try await http.send(url, method: method, headers: h, body: body, timeout: 60)
        }
        return r
    }

    private func json(_ path: String, _ query: [(String, String)] = [], method: String = "GET", body: OwnServerHTTP.Body = .none) async throws -> Any {
        let r = try await send(path, query, method: method, body: body)
        guard (200..<300).contains(r.http.statusCode) else { throw OwnServerError.status(r.http.statusCode) }
        if r.data.isEmpty { return JSONObject() }
        guard let j = try? JSONSerialization.jsonObject(with: r.data, options: .fragmentsAllowed) else { throw OwnServerError.odd }
        return j
    }

    static func answers(at base: URL) async -> Bool {
        let http = OwnServerHTTP(base: base)
        guard let r = try? await http.send(http.url("/api/health"), timeout: 8), r.http.statusCode == 200 else { return false }
        return String(data: r.data.prefix(40), encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\"\n ")).lowercased() == "ok"
    }

    func test() async throws -> (name: String?, summary: String, key: String?) {
        _ = try await bearer(fresh: true)
        let count = try await libraries().count
        return (username, count == 1 ? "1 library" : "\(count) libraries", apiKey)
    }

    private func libraries() async throws -> [Library] {
        if let libraryList { return libraryList }
        var raw: Any
        do { raw = try await json("/api/Library/libraries") } catch let e as OwnServerError where e.kind == .missing { raw = try await json("/api/Library") }
        let list = J.list(raw).compactMap { l in J.int(l["id"]).map { Library(id: $0, name: J.text(l["name"]) ?? "Library", type: J.int(l["type"]) ?? 0) } }
        libraryList = list
        return list
    }

    // MARK: Listings

    /// `books` picks text books; otherwise everything that is made of pages.
    private func series(_ key: String, library: Int?, recent: Bool = false, books: Bool, restart: Bool) async throws -> (items: [JSONObject], more: Bool) {
        if restart { cursors[key] = nil }
        var at = cursors[key] ?? (1, true)
        var out: [JSONObject] = []
        let bookLibraries = Set(try await libraries().filter(\.isBooks).map(\.id))
        // A page can hold nothing of the kind asked for, so a few are read before giving up.
        for _ in 0..<6 where at.more && out.isEmpty {
            var statements: [[String: Any]] = []
            if let library { statements.append(["comparison": 0, "field": 19, "value": String(library)]) }
            let filter: [String: Any] = ["id": 0, "name": "", "statements": statements, "combination": 1, "limitTo": 0,
                                         "sortOptions": ["sortField": recent ? 4 : 1, "isAscending": !recent]]
            let query = [("PageNumber", String(at.page)), ("PageSize", String(Self.pageSize))]
            var rows: [JSONObject]
            do { rows = J.list(try await json("/api/Series/all-v2", query, method: "POST", body: .json(filter))) } catch let e as OwnServerError where e.kind == .missing {
                rows = J.list(try await json("/api/Series/v2", query, method: "POST", body: .json(filter)))
            }
            at = (at.page + 1, rows.count >= Self.pageSize)
            out = rows.filter { s in
                let isText = J.int(s["format"]) == 3 || (J.int(s["format"]) == nil && bookLibraries.contains(J.int(s["libraryId"]) ?? -1))
                return isText == books
            }
        }
        cursors[key] = at
        return (out, at.more)
    }

    private func cover(series id: Int) -> String { OwnServerImage.url(serverId, "/api/Image/series-cover?seriesId=\(id)") }

    private func summary(_ s: JSONObject) -> MangaSummary? {
        guard let id = J.int(s["id"]) ?? J.int(s["seriesId"]) else { return nil }
        let title = J.text(s["name"]) ?? "Untitled"
        var m = MangaSummary(id: MangaID.own(serverId, String(id)), title: title, cover: URL(string: cover(series: id)), sourceName: name)
        m.altTitles = [J.text(s["localizedName"]), J.text(s["originalName"])].compactMap { $0 }.filter { $0 != title }
        return m
    }

    func tags(languages: [String], adult: Bool) async throws -> [MangaTag] {
        [MangaTag(id: "recent", name: "Recently updated", group: "Sections")]
            + (try await libraries()).filter { !$0.isBooks }.map { MangaTag(id: "lib:\($0.id)", name: $0.name, group: "Libraries") }
    }

    func browse(tag: String, kind: MangaCatalog.BrowseKind, page: Int, query: String) async throws -> MangaCatalog.Page {
        let library = tag.hasPrefix("lib:") ? Int(tag.dropFirst(4)) : nil
        if !query.isEmpty {
            guard page <= 1 else { return .init(items: [], hasNext: false) }
            let found = try await find(query, books: false).filter { library == nil || J.int($0["libraryId"]) == library }
            return .init(items: found.compactMap(summary), hasNext: false)
        }
        let recent = tag == "recent" || kind == .latest
        let found = try await series("m:\(recent)" + tag, library: library, recent: recent, books: false, restart: page <= 1)
        return .init(items: found.items.compactMap(summary), hasNext: found.more)
    }

    private func find(_ query: String, books: Bool) async throws -> [JSONObject] {
        J.list(J.object(try await json("/api/Search/search", [("queryString", query), ("includeChapterAndFiles", "false")]))["series"])
            .filter { (J.int($0["format"]) == 3) == books }
    }

    func feed(_ kind: MangaCatalog.BrowseKind, languages: [String], adult: Bool) async throws -> [MangaSummary] {
        try await browse(tag: "", kind: kind, page: 1, query: "").items
    }
    func searchAll(_ query: String, languages: [String], adult: Bool, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await browse(tag: "", kind: .search, page: 1, query: query).items)
    }

    private static func names(_ v: Any?) -> String? { J.list(v).compactMap { J.text($0["name"]) }.prefix(3).joined(separator: ", ").nilIfEmpty }

    func detail(local id: String) async throws -> MangaSummary? {
        guard let p = MangaID.decodeManga(id) else { return nil }
        guard var m = summary(J.object(try await json("/api/Series/\(p.manga)"))) else { return nil }
        let meta = J.object(try? await json("/api/Series/metadata", [("seriesId", p.manga)]))
        m.overview = J.plain(J.text(meta["summary"]))
        m.genres = J.list(meta["genres"]).compactMap { J.text($0["title"]) }
        m.author = Self.names(meta["writers"]) ?? Self.names(meta["pencillers"])
        m.year = J.int(meta["releaseYear"]).flatMap { $0 > 0 ? $0 : nil }
        m.status = J.int(meta["publicationStatus"]).flatMap { [0: "ongoing", 1: "hiatus", 2: "completed", 3: "cancelled", 4: "ended"][$0] }
        return m
    }

    // MARK: Chapters

    private struct Part {
        var id: Int, number: Double?, title: String?, volume: Double?, isSpecial: Bool, pages: Int, read: Int, date: Date?, format: Int?, order: Double
        var row: JSONObject
    }

    private func parts(_ series: String) async throws -> [Part] {
        J.list(try await json("/api/Series/volumes", [("seriesId", series)])).flatMap { v -> [Part] in
            let n = J.double(v["minNumber"]) ?? J.double(v["number"])
            let volume = n.flatMap { $0 <= Self.loose || $0 >= Self.special || $0 == 0 ? nil : $0 }
            return J.list(v["chapters"]).compactMap { c in
                guard let id = J.int(c["id"]) else { return nil }
                let raw = J.double(c["minNumber"]) ?? J.double(c["number"])
                let isSpecial = J.bool(c["isSpecial"]) || n == Self.special
                let number = raw.flatMap { $0 <= Self.loose || $0 >= Self.special || isSpecial || (volume != nil && $0 == 0) ? nil : $0 }
                let title = J.text(c["titleName"]) ?? (isSpecial ? J.text(c["title"]) ?? J.text(c["range"]) : nil)
                return Part(id: id, number: number, title: title, volume: volume, isSpecial: isSpecial, pages: J.int(c["pages"]) ?? 0,
                            read: J.int(c["pagesRead"]) ?? 0, date: J.date(c["releaseDate"]) ?? J.date(c["createdUtc"]) ?? J.date(c["created"]),
                            format: J.list(c["files"]).first.flatMap { J.int($0["format"]) },
                            order: J.double(c["sortOrder"]) ?? raw ?? 0, row: c)
            }
        }
        .sorted { a, b in
            if a.isSpecial != b.isSpecial { return b.isSpecial }
            if let x = a.number, let y = b.number, x != y { return x < y }
            return (a.volume ?? .infinity, a.order) < (b.volume ?? .infinity, b.order)
        }
    }

    func chapters(local id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let p = MangaID.decodeManga(id) else { return [] }
        return try await parts(p.manga).filter { $0.format != 3 }.map { part in
            let volume = part.volume.flatMap { J.number($0) }
            let whole = part.number == nil && !part.isSpecial ? volume.map { "Volume \($0)" } : nil
            var c = MangaChapter(id: MangaID.own(serverId, p.manga, "\(part.id)" + (part.format == 4 ? "p" : "")), number: part.number.flatMap { J.number($0) },
                                 title: [whole, part.title].compactMap { $0 }.joined(separator: ": ").nilIfEmpty, pages: part.pages, language: "")
            c.published = part.date
            c.serverRead = part.pages > 0 && part.read >= part.pages
            if !c.serverRead, part.read > 0 { c.serverPage = part.read }
            return c
        }
    }

    private func info(_ chapter: String) async throws -> JSONObject {
        if let hit = places[chapter] { return hit }
        let i = J.object(try await json("/api/Reader/chapter-info", [("chapterId", chapter)]))
        places[chapter] = i
        return i
    }

    /// Chapter keys end in "p" for PDFs, which the server has to be told to draw.
    private static func key(_ raw: String) -> (id: String, pdf: Bool) { raw.hasSuffix("p") ? (String(raw.dropLast()), true) : (raw, false) }

    func pages(localChapter id: String) async throws -> [MangaPageRef] {
        guard let p = MangaID.decodeChapter(id) else { return [] }
        let key = Self.key(p.key)
        let count = J.int(try await info(key.id)["pages"]) ?? 0
        guard count > 0, count < 20_000 else { throw OwnServerError.missing }
        return (0..<count).compactMap { URL(string: OwnServerImage.url(serverId, "/api/Reader/image?chapterId=\(key.id)&page=\($0)" + (key.pdf ? "&extractPdf=true" : ""))).map { MangaPageRef(url: $0) } }
    }

    func pushProgress(localChapter id: String, page: Int, totalPages: Int, completed: Bool) async {
        guard let p = MangaID.decodeChapter(id) else { return }
        let done = completed || (totalPages > 0 && page >= totalPages - 1)
        _ = await save(chapter: Self.key(p.key).id, series: p.manga, page: done ? nil : page)
    }

    /// Kavita counts a chapter as read once the page equals the number of pages.
    private func save(chapter: String, series: String, page: Int?) async -> Bool {
        guard let i = try? await info(chapter), let volume = J.int(i["volumeId"]), let library = J.int(i["libraryId"]),
              let chapterId = Int(chapter), let seriesId = Int(series) else { return false }
        let body: [String: Any] = ["volumeId": volume, "chapterId": chapterId, "pageNum": page ?? J.int(i["pages"]) ?? 0, "seriesId": seriesId, "libraryId": library]
        guard let r = try? await send("/api/Reader/progress", method: "POST", body: .json(body)) else { return false }
        return (200..<300).contains(r.http.statusCode)
    }

    func file(_ path: String) async throws -> Data {
        _ = try await bearer()
        // Pictures take the key in the address; Kavita offers no other way.
        let r = try await send(path, apiKey.map { [("apiKey", $0)] } ?? [], headers: ["Accept": "image/*,*/*"])
        guard (200..<300).contains(r.http.statusCode) else { throw OwnServerError.status(r.http.statusCode) }
        return r.data
    }

    // MARK: Books

    func open(_ folder: BookFolder?, next: String?) async throws -> BookPage {
        guard let folder else { return BookPage(folders: try await libraries().filter(\.isBooks).map { BookFolder(id: "lib:\($0.id)", title: $0.name) }) }
        if folder.id.hasPrefix("lib:") {
            let found = try await series("b:" + folder.id, library: Int(folder.id.dropFirst(4)), books: true, restart: next == nil)
            return BookPage(folders: found.items.compactMap(folder(_:)), next: found.more ? "more" : nil)
        }
        return BookPage(books: try await books(String(folder.id.dropFirst("series:".count)), named: folder.title))
    }

    private func folder(_ s: JSONObject) -> BookFolder? {
        (J.int(s["id"]) ?? J.int(s["seriesId"])).map { BookFolder(id: "series:\($0)", title: J.text(s["name"]) ?? "Untitled", cover: cover(series: $0)) }
    }

    private func books(_ series: String, named name: String) async throws -> [BookItem] {
        let parts = try await parts(series).filter { $0.format == 3 }
        let meta = J.object(try? await json("/api/Series/metadata", [("seriesId", series)]))
        return parts.map { part in
            let label = part.title ?? part.volume.flatMap { J.number($0) }.map { "Volume \($0)" } ?? part.number.flatMap { J.number($0) }.map { "Book \($0)" }
            return BookItem(id: "\(serverId)~\(part.id)", serverId: serverId, title: parts.count == 1 ? name : label ?? name,
                            author: Self.names(part.row["writers"]) ?? Self.names(meta["writers"]), series: parts.count == 1 ? nil : name,
                            about: J.plain(J.text(part.row["summary"]) ?? J.text(meta["summary"])),
                            cover: OwnServerImage.url(serverId, "/api/Image/chapter-cover?chapterId=\(part.id)"), file: "\(series)/\(part.id)",
                            fraction: part.pages > 0 && part.read > 0 ? min(1, Double(part.read) / Double(part.pages)) : nil,
                            finished: part.pages > 0 && part.read >= part.pages)
        }
    }

    func searchBooks(_ query: String) async throws -> [BookItem] {
        var out: [BookItem] = []
        for s in try await find(query, books: true).prefix(12) {
            guard let id = J.int(s["seriesId"]) ?? J.int(s["id"]) else { continue }
            out += (try? await books(String(id), named: J.text(s["name"]) ?? "Untitled")) ?? []
        }
        return out
    }

    private static func ids(_ book: BookItem) -> (series: String, chapter: String)? {
        let p = book.file.split(separator: "/").map(String.init)
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    func download(_ book: BookItem, to file: URL) async throws {
        guard let ids = Self.ids(book) else { throw OwnServerError.missing }
        do {
            try await http.download(http.url("/api/Download/chapter", [("chapterId", ids.chapter)]), headers: ["Authorization": "Bearer " + (try await bearer())], to: file)
        } catch let e as OwnServerError where e.kind == .signIn {
            try await http.download(http.url("/api/Download/chapter", [("chapterId", ids.chapter)]), headers: ["Authorization": "Bearer " + (try await bearer(fresh: true))], to: file)
        } catch let e as OwnServerError where e.kind == .forbidden {
            throw OwnServerError(kind: .forbidden, message: "Your Kavita account isn't allowed to download. Turn on the Download role for it in Kavita.")
        }
    }

    func place(of book: BookItem) async -> BookPlace? {
        guard let ids = Self.ids(book), let p = try? await json("/api/Reader/get-progress", [("chapterId", ids.chapter)]) as? JSONObject,
              let page = J.int(p["pageNum"]), page > 0 else { return nil }
        return BookPlace(part: page, href: nil, fraction: 0, updatedAt: J.date(p["lastModifiedUtc"]) ?? .distantPast)
    }

    func report(_ book: BookItem, at place: BookPlace, parts: Int, finished: Bool) async {
        guard let ids = Self.ids(book) else { return }
        _ = await save(chapter: ids.chapter, series: ids.series, page: finished ? nil : place.part)
    }
}
