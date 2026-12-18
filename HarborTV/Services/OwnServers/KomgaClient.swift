import Foundation

/// Komga (komga.org), through its REST API. Comics open in the manga reader, EPUBs in the book reader.
actor KomgaClient: MangaSourceProvider, BookCatalog, OwnServerFiles {
    private static let pageSize = 40
    nonisolated let serverId: String
    private let name: String
    private let http: OwnServerHTTP
    private let headers: [String: String]
    private var libraryNames: [(id: String, name: String)]?

    init(serverId: String, name: String, base: URL, username: String?, secret: OwnServerSecret) {
        self.serverId = serverId
        self.name = name
        http = OwnServerHTTP(base: base)
        if let key = secret.key?.nilIfEmpty { headers = ["X-API-Key": key] }
        else if let username { headers = ["Authorization": OwnServerHTTP.basic(username, secret.password ?? "")] }
        else { headers = [:] }
    }

    private func get(_ path: String, _ query: [(String, String)] = []) async throws -> Any {
        try await http.json(http.url(path, query), headers: headers)
    }

    // MARK: Connecting

    static func answers(at base: URL) async -> Bool {
        let http = OwnServerHTTP(base: base)
        guard let r = try? await http.send(http.url("/api/v1/claim"), timeout: 8), r.http.statusCode == 200 else { return false }
        return J.object(try? JSONSerialization.jsonObject(with: r.data))["isClaimed"] != nil
    }

    /// Signs in and says who it is, and how many libraries there are.
    func test() async throws -> (name: String?, summary: String) {
        var me: JSONObject
        do { me = J.object(try await get("/api/v2/users/me")) } catch let e as OwnServerError where e.kind == .missing {
            me = J.object(try await get("/api/v1/users/me"))
        }
        guard let email = J.text(me["email"]) else { throw OwnServerError.wrongServer(.komga) }
        let count = try await libraries().count
        return (email, count == 1 ? "1 library" : "\(count) libraries")
    }

    private func libraries() async throws -> [(id: String, name: String)] {
        if let libraryNames { return libraryNames }
        let list = J.list(try await get("/api/v1/libraries")).compactMap { l in J.text(l["id"]).map { ($0, J.text(l["name"]) ?? "Library") } }
        libraryNames = list
        return list
    }

    // MARK: Manga

    func tags(languages: [String], adult: Bool) async throws -> [MangaTag] {
        [MangaTag(id: "new", name: "New series", group: "Sections"), MangaTag(id: "updated", name: "Recently updated", group: "Sections")]
            + (try await libraries()).map { MangaTag(id: "lib:\($0.id)", name: $0.name, group: "Libraries") }
    }

    func browse(tag: String, kind: MangaCatalog.BrowseKind, page: Int, query: String) async throws -> MangaCatalog.Page {
        var q = [("page", String(max(0, page - 1))), ("size", String(Self.pageSize))]
        var path = "/api/v1/series"
        if !query.isEmpty { q.append(("search", query)) }
        else if tag == "new" { path += "/new" } else if tag == "updated" || kind == .latest { path += "/updated" }
        else { q.append(("sort", "metadata.titleSort,asc")) }
        if tag.hasPrefix("lib:") { q.append(("library_id", String(tag.dropFirst(4)))) }
        let answer = J.object(try await get(path, q))
        return .init(items: J.list(answer["content"]).compactMap(summary), hasNext: answer["last"] as? Bool == false)
    }

    func feed(_ kind: MangaCatalog.BrowseKind, languages: [String], adult: Bool) async throws -> [MangaSummary] {
        try await browse(tag: "", kind: kind, page: 1, query: "").items
    }
    func searchAll(_ query: String, languages: [String], adult: Bool, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await browse(tag: "", kind: .search, page: 1, query: query).items)
    }

    private func summary(_ s: JSONObject) -> MangaSummary? {
        guard let id = J.text(s["id"]) else { return nil }
        let meta = J.object(s["metadata"]), books = J.object(s["booksMetadata"])
        var m = MangaSummary(id: MangaID.own(serverId, id), title: J.text(meta["title"]) ?? J.text(s["name"]) ?? "Untitled",
                             cover: URL(string: OwnServerImage.url(serverId, "/api/v1/series/\(id)/thumbnail")), sourceName: name)
        m.overview = J.text(meta["summary"]) ?? J.text(books["summary"])
        m.status = J.text(meta["status"])?.lowercased()
        m.genres = (meta["genres"] as? [String])?.map(\.capitalized) ?? []
        m.author = Self.authors(books)
        m.year = J.text(books["releaseDate"]).flatMap { Int($0.prefix(4)) }
        m.altTitles = J.list(meta["alternateTitles"]).compactMap { J.text($0["title"]) }
        for link in J.list(meta["links"]) {
            guard let url = J.text(link["url"]), let n = url.range(of: "/manga/\\d+", options: .regularExpression).flatMap({ Int(url[$0].dropFirst(7)) }) else { continue }
            if url.contains("anilist.co") { m.anilistID = n }
            if url.contains("myanimelist.net") { m.malID = n }
        }
        return m
    }

    private static func authors(_ meta: JSONObject) -> String? {
        let all = J.list(meta["authors"])
        let writers = all.filter { J.text($0["role"]) == "writer" }
        var seen = Set<String>()
        return (writers.isEmpty ? all : writers).compactMap { J.text($0["name"]) }.filter { seen.insert($0).inserted }.prefix(3).joined(separator: ", ").nilIfEmpty
    }

    func detail(local id: String) async throws -> MangaSummary? {
        guard let p = MangaID.decodeManga(id) else { return nil }
        return summary(J.object(try await get("/api/v1/series/\(p.manga)")))
    }

    func chapters(local id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let p = MangaID.decodeManga(id) else { return [] }
        let books = J.list(J.object(try await get("/api/v1/series/\(p.manga)/books", [("unpaged", "true"), ("sort", "metadata.numberSort,asc")]))["content"])
        return books.compactMap { b in
            let media = J.object(b["media"]), meta = J.object(b["metadata"]), read = J.object(b["readProgress"])
            // A book made of text opens in the book reader instead.
            if Self.isEpub(media), !J.bool(media["epubDivinaCompatible"]) { return nil }
            guard let key = J.text(b["id"]), J.text(media["status"]) != "ERROR" else { return nil }
            let number = J.text(meta["number"]) ?? J.number(b["number"])
            let title = J.text(meta["title"])
            var c = MangaChapter(id: MangaID.own(serverId, p.manga, key), number: number.flatMap { Double($0) == nil ? nil : $0 },
                                 title: title == number ? nil : title, pages: J.int(media["pagesCount"]) ?? 0, language: "")
            c.published = J.date(meta["releaseDate"]) ?? J.date(b["created"])
            c.serverRead = J.bool(read["completed"])
            if !c.serverRead, let page = J.int(read["page"]), page > 1 { c.serverPage = page - 1 }
            return c
        }
    }

    private static func isEpub(_ media: JSONObject) -> Bool {
        J.text(media["mediaProfile"]) == "EPUB" || J.text(media["mediaType"]) == "application/epub+zip"
    }

    func pages(localChapter id: String) async throws -> [MangaPageRef] {
        guard let p = MangaID.decodeChapter(id) else { return [] }
        return J.list(try await get("/api/v1/books/\(p.key)/pages")).compactMap { page in
            guard let n = J.int(page["number"]) else { return nil }
            // The Apple TV can't draw every format a scanner may have used.
            let type = J.text(page["mediaType"]) ?? "image/jpeg"
            let fine = ["image/jpeg", "image/png", "image/webp", "image/gif", "image/avif", "image/heic", "image/jxl"].contains(type)
            return URL(string: OwnServerImage.url(serverId, "/api/v1/books/\(p.key)/pages/\(n)" + (fine ? "" : "?convert=jpeg"))).map { MangaPageRef(url: $0) }
        }
    }

    func pushProgress(localChapter id: String, page: Int, totalPages: Int, completed: Bool) async {
        guard let p = MangaID.decodeChapter(id) else { return }
        let done = completed || (totalPages > 0 && page >= totalPages - 1)
        _ = await setRead(p.key, page: done ? nil : page + 1, completed: done)
    }

    private func setRead(_ book: String, page: Int?, completed: Bool) async -> Bool {
        var body: [String: Any] = ["completed": completed]
        if let page { body["page"] = page }
        guard let r = try? await http.send(http.url("/api/v1/books/\(book)/read-progress"), method: "PATCH", headers: headers, body: .json(body)) else { return false }
        return (200..<300).contains(r.http.statusCode)
    }

    func file(_ path: String) async throws -> Data {
        let r = try await http.send(http.url(path), headers: headers.merging(["Accept": "image/*,*/*"]) { _, b in b }, timeout: 60)
        guard (200..<300).contains(r.http.statusCode) else { throw OwnServerError.status(r.http.statusCode) }
        return r.data
    }

    // MARK: Books

    private func item(_ b: JSONObject) -> BookItem? {
        guard let id = J.text(b["id"]), Self.isEpub(J.object(b["media"])) else { return nil }
        let meta = J.object(b["metadata"]), read = J.object(b["readProgress"])
        let series = J.text(b["seriesTitle"]), title = J.text(meta["title"]) ?? J.text(b["name"]) ?? "Untitled"
        return BookItem(id: "\(serverId)~\(id)", serverId: serverId, title: title, author: Self.authors(meta),
                        series: J.bool(b["oneshot"]) || series == title ? nil : series, about: J.text(meta["summary"]),
                        cover: OwnServerImage.url(serverId, "/api/v1/books/\(id)/thumbnail"), file: id, finished: J.bool(read["completed"]))
    }

    /// EPUBs only. Servers before 1.19 don't know this search, so there the series are the folders.
    private func epubs(library: String?, search: String?, page: Int) async throws -> BookPage {
        var all: [[String: Any]] = [["mediaProfile": ["operator": "is", "value": "EPUB"]]]
        if let library { all.append(["libraryId": ["operator": "is", "value": library]]) }
        var body: [String: Any] = ["condition": ["allOf": all]]
        if let search { body["fullTextSearch"] = search }
        let sort = search == nil ? [("sort", "metadata.title,asc")] : []
        let answer = J.object(try await http.json(http.url("/api/v1/books/list", [("page", String(page)), ("size", String(Self.pageSize))] + sort),
                                                  method: "POST", headers: headers, body: .json(body)))
        return BookPage(books: J.list(answer["content"]).compactMap(item), next: answer["last"] as? Bool == false ? String(page + 1) : nil)
    }

    func open(_ folder: BookFolder?, next: String?) async throws -> BookPage {
        let page = next.flatMap { Int($0) } ?? 0
        guard let folder else {
            var out: BookPage
            do { out = try await epubs(library: nil, search: nil, page: page) } catch let e as OwnServerError where e.kind != .signIn && e.kind != .unreachable { out = BookPage() }
            if next == nil { out.folders = try await libraries().map { BookFolder(id: "lib:\($0.id)", title: $0.name) } }
            return out
        }
        if folder.id.hasPrefix("lib:") {
            let library = String(folder.id.dropFirst(4))
            do { return try await epubs(library: library, search: nil, page: page) } catch let e as OwnServerError where [.missing, .server(405), .server(400)].contains(e.kind) {
                let answer = J.object(try await get("/api/v1/series", [("library_id", library), ("page", String(page)), ("size", String(Self.pageSize)), ("sort", "metadata.titleSort,asc")]))
                let series = J.list(answer["content"]).compactMap { s in
                    J.text(s["id"]).map { BookFolder(id: "series:\($0)", title: J.text(J.object(s["metadata"])["title"]) ?? J.text(s["name"]) ?? "Series",
                                                     cover: OwnServerImage.url(serverId, "/api/v1/series/\($0)/thumbnail")) }
                }
                return BookPage(folders: series, next: answer["last"] as? Bool == false ? String(page + 1) : nil)
            }
        }
        let series = String(folder.id.dropFirst("series:".count))
        let answer = J.object(try await get("/api/v1/series/\(series)/books", [("unpaged", "true"), ("sort", "metadata.numberSort,asc")]))
        return BookPage(books: J.list(answer["content"]).compactMap(item))
    }

    func searchBooks(_ query: String) async throws -> [BookItem] {
        do { return try await epubs(library: nil, search: query, page: 0).books } catch let e as OwnServerError where e.kind != .signIn && e.kind != .unreachable {
            return J.list(J.object(try await get("/api/v1/books", [("search", query), ("size", "100")]))["content"]).compactMap(item)
        }
    }

    func download(_ book: BookItem, to file: URL) async throws {
        try await http.download(http.url("/api/v1/books/\(book.file)/file"), headers: headers, to: file)
    }

    func place(of book: BookItem) async -> BookPlace? {
        guard let p = try? await get("/api/v1/books/\(book.file)/progression") as? JSONObject else { return nil }
        let locator = J.object(p["locator"])
        guard let href = J.text(locator["href"]) else { return nil }
        return BookPlace(part: -1, href: href.removingPercentEncoding ?? href, fraction: J.double(J.object(locator["locations"])["progression"]) ?? 0,
                         updatedAt: J.date(p["modified"]) ?? .distantPast)
    }

    func report(_ book: BookItem, at place: BookPlace, parts: Int, finished: Bool) async {
        if finished { _ = await setRead(book.file, page: nil, completed: true); return }
        guard let href = place.href else { return }
        let body: [String: Any] = [
            "device": ["id": "harbor-tv", "name": "Harbor"],
            "modified": ISO8601DateFormatter().string(from: place.updatedAt),
            "locator": ["href": href, "type": "application/xhtml+xml", "locations": ["progression": place.fraction]],
        ]
        _ = try? await http.send(http.url("/api/v1/books/\(book.file)/progression"), method: "PUT", headers: headers, body: .json(body))
    }
}
