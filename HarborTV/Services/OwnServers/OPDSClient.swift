import Foundation

/// An OPDS catalogue: folders of books and comics behind one address. Only that server is contacted.
actor OPDSClient: MangaSourceProvider, BookCatalog, OwnServerFiles {
    private static let keep: TimeInterval = 10 * 60
    nonisolated let serverId: String
    private let name: String
    private let http: OwnServerHTTP
    private let headers: [String: String]
    private let start: URL
    /// Parts of the address that may be a reader's key. They are taken out of every link before it is saved.
    private let secrets: [String]
    private var feeds: [String: (at: Date, feed: OPDSFeed)] = [:]

    init(serverId: String, name: String, feed: URL, username: String?, password: String?) {
        self.serverId = serverId
        self.name = name
        start = feed
        let origin = URL(string: OwnServerHTTP.origin(feed)) ?? feed
        var headers = ["Accept": "application/opds+json, application/atom+xml;q=0.9, application/xml;q=0.8, */*;q=0.5"]
        if let username, !username.isEmpty {
            headers["Authorization"] = OwnServerHTTP.basic(username, password ?? "")
            http = OwnServerHTTP(base: origin, login: URLCredential(user: username, password: password ?? "", persistence: .none))
        } else { http = OwnServerHTTP(base: origin) }
        self.headers = headers
        secrets = Self.secrets(in: feed)
    }

    // MARK: Links

    static func secrets(in feed: URL) -> [String] {
        let query = URLComponents(url: feed, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems?.compactMap(\.value).filter { $0.count >= 8 } ?? []
        let path = feed.absoluteString.split(separator: "?").first?.split(separator: "/").dropFirst(2).map(String.init)
            .filter { $0.count >= 16 && $0.contains(where: \.isNumber) } ?? []
        return path + query
    }

    /// A link without the server's address and the reader's key, fit to be kept with a title.
    private func seal(_ url: URL) -> String {
        var text = String(url.absoluteString.dropFirst(OwnServerHTTP.origin(url).count))
        // ":443" written out, or an upper case host: cut where the path starts.
        if !text.hasPrefix("/"), !text.hasPrefix("?") { text = url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?\($0)" } ?? "") }
        for (i, secret) in secrets.enumerated() { text = text.replacingOccurrences(of: secret, with: "{key\(i)}") }
        return text
    }

    private func unseal(_ link: String) -> URL? {
        var text = link
        for (i, secret) in secrets.enumerated() { text = text.replacingOccurrences(of: "{key\(i)}", with: secret) }
        return URL(string: OwnServerHTTP.origin(http.base) + text)
    }

    /// A link from a feed as an address on this server; nil when it leads somewhere else.
    private func follow(_ href: String, from page: URL) -> URL? {
        let text = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text, relativeTo: page)?.absoluteURL else { return nil }
        return http.own(url)
    }
    private func keep(_ href: String?, from page: URL) -> String? { href.flatMap { follow($0, from: page) }.map(seal) }

    // MARK: Feeds

    private func load(_ url: URL) async throws -> (data: Data, http: HTTPURLResponse) {
        let r = try await http.send(url, headers: headers, timeout: 40)
        guard (200..<300).contains(r.http.statusCode) else { throw OwnServerError.status(r.http.statusCode) }
        return r
    }

    /// A feed, and where it really came from after redirects: its links are relative to that.
    private func feed(_ sealed: String?) async throws -> (feed: OPDSFeed, page: URL) {
        let key = sealed ?? ""
        guard let url = sealed.flatMap({ $0.isEmpty ? start : unseal($0) }) ?? (key.isEmpty ? start : nil) else { throw OwnServerError.missing }
        if let hit = feeds[key], Date().timeIntervalSince(hit.at) < Self.keep { return (hit.feed, pages[key] ?? url) }
        let r = try await load(url)
        guard let feed = OPDSFeed.parse(r.data) else { throw OwnServerError.wrongServer(.opds) }
        if feeds.count > 60 { feeds = [:]; pages = [:] }
        feeds[key] = (Date(), feed)
        pages[key] = r.http.url ?? url
        return (feed, r.http.url ?? url)
    }
    private var pages: [String: URL] = [:]

    func test() async throws -> (name: String?, summary: String) {
        feeds = [:]
        let feed = try await feed(nil).feed
        let count = feed.folders.count + feed.publications.count
        return (feed.title.nilIfEmpty, count == 1 ? "1 entry" : "\(count) entries")
    }

    // MARK: Browsing

    func open(_ folder: BookFolder?, next: String?) async throws -> BookPage {
        let key = next ?? folder?.id
        let (feed, page) = try await feed(key)
        return list(feed, page: page, folder: folder?.id ?? "")
    }

    private func list(_ feed: OPDSFeed, page: URL, folder: String, isSearch: Bool = false) -> BookPage {
        var out = BookPage()
        var elsewhere = 0
        out.folders = feed.folders.compactMap { f in
            guard let id = keep(f.href, from: page) else { elsewhere += 1; return nil }
            return BookFolder(id: id, title: f.title, detail: f.detail.map { String($0.prefix(140)) }, cover: cover(f.cover, page))
        }
        for p in feed.publications {
            guard let item = item(p, page: page, folder: folder, isSearch: isSearch) else { out.unreadable += 1; continue }
            out.books.append(item)
        }
        out.next = keep(feed.next, from: page)
        if out.next != nil, out.next == keep(page.absoluteString, from: page) { out.next = nil }
        return out
    }

    private func cover(_ href: String?, _ page: URL) -> String? {
        if href?.hasPrefix("data:") == true { return nil }
        return keep(href, from: page).map { OwnServerImage.url(serverId, $0) }
    }

    private func item(_ p: OPDSFeed.Publication, page: URL, folder: String, isSearch: Bool) -> BookItem? {
        var made = BookItem(id: "\(serverId)~\(OwnServerImage.encode(p.id))", serverId: serverId, title: p.title, author: p.author, series: p.series,
                            about: p.about, cover: cover(p.cover, page), file: "")
        if p.isComic {
            let manga = isSearch ? Self.single(feed: seal(page), p.id) : "f" + OwnServerImage.encode(folder)
            made.isComic = true
            made.file = MangaID.own(serverId, manga, OwnServerImage.encode(p.id))
            if let stream = p.stream, let last = stream.lastRead, last > 0 { made.fraction = min(1, Double(last) / Double(stream.count)); made.finished = last >= stream.count }
        } else {
            guard let epub = p.epub else { return nil }
            // A book kept on another site can't be fetched, but it is said when it is opened.
            made.file = keep(epub.href, from: page) ?? "elsewhere"
        }
        return made
    }

    private static func single(feed: String, _ id: String) -> String { "p" + OwnServerImage.encode(feed + "\n" + id) }

    func searchBooks(_ query: String) async throws -> [BookItem] { try await search(query).books }

    var canSearch: Bool { get async { ((try? await feed(nil))?.feed.search) != nil } }

    private func search(_ query: String) async throws -> BookPage {
        let (root, page) = try await feed(nil)
        guard let search = root.search else { throw OwnServerError.plain("This catalogue can't be searched. Look through its folders instead.") }
        var template = search.href, from = page
        if search.isDescription {
            guard let url = follow(search.href, from: page) else { throw OwnServerError.elsewhere }
            let r = try await load(url)
            guard let found = OPDSFeed.searchTemplate(r.data) else { throw OwnServerError.odd }
            template = found
            from = r.http.url ?? url
        }
        guard let url = follow(OPDSFeed.fill(template, query: query), from: from) else { throw OwnServerError.elsewhere }
        let (feed, at) = try await feed(seal(url))
        return list(feed, page: at, folder: "", isSearch: true)
    }

    func download(_ book: BookItem, to file: URL) async throws {
        guard book.file != "elsewhere" else { throw OwnServerError.plain("This book is kept on another site. Harbor only opens what is on the server you added.") }
        guard let url = unseal(book.file) else { throw OwnServerError.missing }
        try await http.download(url, headers: headers.merging(["Accept": "*/*"]) { $1 }, to: file)
    }

    func file(_ path: String) async throws -> Data {
        guard let url = unseal(path) else { throw OwnServerError.missing }
        let r = try await http.send(url, headers: headers.merging(["Accept": "image/*,*/*"]) { $1 }, timeout: 60)
        guard (200..<300).contains(r.http.statusCode) else { throw OwnServerError.status(r.http.statusCode) }
        return r.data
    }

    // MARK: Comics as manga

    /// A folder is a series and its comics are the chapters; a comic found by searching stands alone.
    private enum Place { case folder(String), single(feed: String, id: String) }
    private static func place(_ manga: String) -> Place? {
        guard let text = OwnServerImage.decode(String(manga.dropFirst())) else { return nil }
        if manga.hasPrefix("f") { return .folder(text) }
        guard manga.hasPrefix("p"), let at = text.firstIndex(of: "\n") else { return nil }
        return .single(feed: String(text[..<at]), id: String(text[text.index(after: at)...]))
    }

    /// The comics of a place, over as many pages as the folder has.
    private func comics(_ place: Place) async throws -> (title: String, list: [(OPDSFeed.Publication, URL)]) {
        var key: String? = nil, wanted: String?
        switch place {
        case .folder(let f): key = f
        case .single(let f, let id): key = f; wanted = id
        }
        var title = "", out: [(OPDSFeed.Publication, URL)] = [], seen = Set<String>()
        for _ in 0..<40 {
            guard let at = key, seen.insert(at).inserted else { break }
            let (feed, page) = try await feed(at)
            if title.isEmpty { title = feed.title }
            out += feed.publications.filter { $0.isComic && (wanted == nil || $0.id == wanted) }.map { ($0, page) }
            if wanted != nil, !out.isEmpty { break }
            key = keep(feed.next, from: page)
        }
        return (title, out)
    }

    func tags(languages: [String], adult: Bool) async throws -> [MangaTag] { [] }

    private func summaries(_ page: BookPage) -> [MangaSummary] {
        page.books.filter(\.isComic).compactMap { b in
            guard let id = MangaID.mangaID(ofChapter: b.file) else { return nil }
            return MangaSummary(id: id, title: b.title, cover: b.cover.flatMap { URL(string: $0) }, overview: b.about, author: b.author, sourceName: name)
        }
    }

    func browse(tag: String, kind: MangaCatalog.BrowseKind, page: Int, query: String) async throws -> MangaCatalog.Page {
        guard !query.isEmpty, page <= 1 else { return .init(items: [], hasNext: false) }
        return .init(items: summaries(try await search(query)), hasNext: false)
    }
    /// The comics lie somewhere in the folders, so there is no list of everything.
    func feed(_ kind: MangaCatalog.BrowseKind, languages: [String], adult: Bool) async throws -> [MangaSummary] { [] }

    func searchAll(_ query: String, languages: [String], adult: Bool, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        guard await canSearch else { return }
        await onChunk(summaries(try await search(query)))
    }

    func detail(local id: String) async throws -> MangaSummary? {
        guard let p = MangaID.decodeManga(id), let place = Self.place(p.manga) else { return nil }
        let found = try await comics(place)
        guard let (first, page) = found.list.first else { return nil }
        let isFolder = if case .folder = place { true } else { false }
        return MangaSummary(id: MangaID.own(serverId, p.manga), title: isFolder ? found.title.nilIfEmpty ?? name : first.title, cover: cover(first.cover, page).flatMap { URL(string: $0) },
                            overview: first.about, author: first.author, sourceName: name)
    }

    func chapters(local id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let p = MangaID.decodeManga(id), let place = Self.place(p.manga) else { return [] }
        if refresh { feeds = [:] }
        let list = try await comics(place).list
        var out = list.map { c, _ in
            var chapter = MangaChapter(id: MangaID.own(serverId, p.manga, OwnServerImage.encode(c.id)), number: Self.number(c.title), title: c.title,
                                       pages: c.stream?.count ?? 0, language: "")
            chapter.published = c.published
            if let stream = c.stream, let last = stream.lastRead, last > 0 {
                chapter.serverRead = last >= stream.count
                if !chapter.serverRead { chapter.serverPage = last }
            }
            return chapter
        }
        // Numbers are only used when every comic has its own; otherwise "chapter 2" would stand for many.
        let numbers = out.compactMap(\.sortNumber)
        if numbers.count == out.count, Set(numbers).count == out.count { out.sort { ($0.sortNumber ?? 0) < ($1.sortNumber ?? 0) } }
        else { for i in out.indices { out[i].number = nil } }
        return out
    }

    /// "Saga #12", "Volume 3", "Bone 004 - The title".
    static func number(_ title: String) -> String? {
        let bare = title.replacing(#/\(\d{4}\)/#, with: "")
        guard let hit = (bare.firstMatch(of: #/(?i)(?:\#|ch(?:apter|\.)?\s*|issue\s*|vol(?:ume|\.)?\s*|no\.?\s*)(\d+(?:\.\d+)?)/#)?.output.1
            ?? bare.firstMatch(of: #/(?:^|\s)(\d{1,4}(?:\.\d+)?)(?=\s*(?:$|[-–:(]))/#)?.output.1), let n = Double(hit) else { return nil }
        return J.number(NSNumber(value: n))
    }

    func pages(localChapter id: String) async throws -> [MangaPageRef] {
        guard let p = MangaID.decodeChapter(id), let place = Self.place(p.manga), let wanted = OwnServerImage.decode(p.key) else { return [] }
        guard let (comic, page) = try await comics(place).list.first(where: { $0.0.id == wanted }) else { throw OwnServerError.missing }
        if let stream = comic.stream {
            return try (0..<min(stream.count, 5000)).map { n in
                let filled = stream.template.replacingOccurrences(of: "{pageNumber}", with: String(n)).replacingOccurrences(of: "{maxWidth}", with: "2200")
                    .replacing(#/\{[^}]*\}/#, with: "")
                guard let link = keep(filled, from: page), let url = URL(string: OwnServerImage.url(serverId, link)) else { throw OwnServerError.elsewhere }
                return MangaPageRef(url: url)
            }
        }
        if let manifest = comic.manifest {
            guard let url = follow(manifest, from: page) else { throw OwnServerError.elsewhere }
            let r = try await load(url)
            let links = OPDSFeed.pages(manifest: r.data).compactMap { keep($0, from: r.http.url ?? url) }
            guard !links.isEmpty else { throw OwnServerError.odd }
            return links.compactMap { URL(string: OwnServerImage.url(serverId, $0)).map { MangaPageRef(url: $0) } }
        }
        guard let cbz = comic.cbz else { throw OwnServerError.plain("This comic is in a format Harbor can't open. CBZ files work; CBR and PDF don't.") }
        guard let url = follow(cbz.href, from: page) else { throw OwnServerError.plain("This comic is kept on another site. Harbor only opens what is on the server you added.") }
        return try await ComicFiles.shared.pages(id: serverId + wanted) { [http, headers] file in
            try await http.download(url, headers: headers.merging(["Accept": "*/*"]) { $1 }, to: file)
        }
    }
}

/// Whole comics that were downloaded and unpacked, the last few of them.
actor ComicFiles {
    static let shared = ComicFiles()
    private static let keep = 3
    private let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Comics", isDirectory: true)
    private var running: [String: Task<[MangaPageRef], Error>] = [:]

    func pages(id: String, download: @escaping @Sendable (URL) async throws -> Void) async throws -> [MangaPageRef] {
        let folder = root.appendingPathComponent(BookFiles.name(for: id), isDirectory: true)
        if let task = running[id] { return try await task.value }
        let held = Self.list(folder)
        if !held.isEmpty {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
            return held
        }
        let task = Task { [root] in
            let file = root.appendingPathComponent(UUID().uuidString + ".cbz")
            defer { try? FileManager.default.removeItem(at: file) }
            try await download(file)
            let pages = try Self.unpack(file, to: folder)
            BookFiles.trim(root, keep: Self.keep)
            return pages
        }
        running[id] = task
        defer { running[id] = nil }
        return try await task.value
    }

    private static func list(_ folder: URL) -> [MangaPageRef] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }.map { MangaPageRef(url: $0) }
    }

    static func unpack(_ file: URL, to folder: URL) throws -> [MangaPageRef] {
        guard let zip = ZipArchive(url: file) else { throw OwnServerError.plain("This comic isn't a CBZ file Harbor can open.") }
        let images = zip.entries.filter { e in
            let name = e.name.lowercased()
            return ["jpg", "jpeg", "png", "webp", "gif", "avif", "bmp", "heic"].contains((name as NSString).pathExtension) && !name.hasPrefix("__macosx") && !name.contains("/._") && !name.hasPrefix("._")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !images.isEmpty else { throw OwnServerError.plain("There are no pages in this comic.") }
        // Unpacked beside the real place first, so a half-written comic never counts as a whole one.
        let part = folder.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: part)
        try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        for (i, entry) in images.enumerated() {
            guard let data = zip.read(entry) else { continue }
            try data.write(to: part.appendingPathComponent(String(format: "%05d.%@", i, (entry.name as NSString).pathExtension.lowercased())))
        }
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: part, to: folder)
        return list(folder)
    }
}
