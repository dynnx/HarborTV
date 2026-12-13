import Foundation

/// A Seanime manga provider as a Harbor source. Providers can search, list chapters and list pages; they have no
/// catalogue to browse and no title details; the title page takes those from AniList.
/// Local ids: "sx:<extension>~<base64 of the provider's id>" (provider ids can hold any character).
actor MangaExtensionProvider: MangaSourceProvider {
    nonisolated let sourceID: String
    nonisolated let name: String
    private let installed: MangaExtension
    private var script: MangaScript?
    private var found: [String: MangaSummary] = [:]

    init(_ e: MangaExtension) {
        installed = e
        sourceID = e.sourceID
        name = e.manifest.name
    }

    private func call<T: Decodable>(_ method: String, _ args: [Any], as: T.Type) async throws -> T {
        if script == nil { script = try await MangaExtensions.script(installed, source: try await MangaExtensions.code(of: installed)) }
        if script?.isStuck == true { throw MangaScriptError(message: "\(name) stopped responding. Close Harbor and open it again, or remove the extension.") }
        guard let running = script else { throw MangaScriptError(message: "\(name) couldn't start.") }
        do {
            let data = try await running.call(method, args)
            do { return try JSONDecoder().decode(T.self, from: data) } catch {
                throw MangaScriptError(message: "\(name) answered with something Harbor can't read.")
            }
        } catch let e as MangaScriptError {
            if e.timedOut, !running.isStuck { script = nil }      // a clean start next time
            throw e.message.hasPrefix(name) ? e : MangaScriptError(message: "\(name): \(e.message)")
        }
    }

    static func encode(_ id: String) -> String {
        Data(id.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func decode(_ id: String) -> String? {
        let s = id.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: s + String(repeating: "=", count: (4 - s.count % 4) % 4)).map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: What providers answer

    /// Providers are loosely typed, so numbers may arrive as text and the reverse.
    private struct Loose: Decodable {
        var text: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { text = s }
            else if let n = try? c.decode(Double.self) { text = MangaExtensionProvider.plain(String(n)) }
        }
    }
    private struct Hit: Decodable {
        var id: Loose?; var title: Loose?; var synonyms: [Loose]?; var year: Loose?; var image: String?; var imageHeaders: [String: String]?
    }
    private struct Chapter: Decodable {
        var id: Loose?; var url: String?; var title: Loose?; var chapter: Loose?; var index: Loose?
        var scanlator: Loose?; var language: Loose?; var updatedAt: Loose?
    }
    private struct Page: Decodable { var url: String?; var index: Loose?; var headers: [String: String]? }

    // MARK: Source

    func tags(languages: [String], adult: Bool) async throws -> [MangaTag] { [] }
    func feed(_ kind: MangaCatalog.BrowseKind, languages: [String], adult: Bool) async throws -> [MangaSummary] { [] }
    func browse(tag: String, kind: MangaCatalog.BrowseKind, page: Int, query: String) async throws -> MangaCatalog.Page {
        MangaCatalog.Page(items: query.isEmpty || page > 1 ? [] : try await search(query), hasNext: false)
    }
    func searchAll(_ query: String, languages: [String], adult: Bool, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await search(query))
    }

    func search(_ query: String) async throws -> [MangaSummary] {
        let hits = try await call("search", [["query": query, "year": 0] as [String: Any]], as: [Hit]?.self) ?? []
        let filtered = !ParentalGate.includeAdult
        return hits.compactMap { h in
            guard let id = h.id?.text?.nilIfEmpty, let title = h.title?.text?.nilIfEmpty else { return nil }
            if filtered, Self.soundsAdult(title) { return nil }
            let cover = Self.image(h.image)
            if let cover, let headers = h.imageHeaders, !headers.isEmpty { MangaPageLoader.shared.keepCoverHeaders(headers, for: cover) }
            var m = MangaSummary(id: MangaID.qualify(sourceID, MangaID.manga(source: sourceID, manga: Self.encode(id))), title: title)
            m.cover = cover
            m.sourceName = installed.manifest.name
            m.year = h.year?.text.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
            m.altTitles = h.synonyms?.compactMap(\.text).filter { $0 != title }
            found[m.id] = m
            return m
        }
    }

    /// Extensions don't say what is adult, so with adult content off the names that give it away are left out.
    private static func soundsAdult(_ title: String) -> Bool {
        title.range(of: #"\b(dj|doujin(shi)?|r-?18|hentai|ecchi|smut|nsfw|uncensored|adult)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    func detail(local id: String) async throws -> MangaSummary? { found[MangaID.qualify(sourceID, id)] }

    func chapters(local id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let key = MangaID.decodeManga(id)?.manga, let raw = Self.decode(key) else { return [] }
        let answer = try await call("findChapters", [raw], as: [Chapter]?.self) ?? []
        var rows = answer.compactMap { c -> MangaListedChapter? in
            guard let cid = c.id?.text?.nilIfEmpty else { return nil }
            let title = c.title?.text?.nilIfEmpty
            let number = Self.number(c.chapter?.text) ?? Self.number(title)
            return .init(id: cid, number: number, title: Self.name(title), volume: nil, language: c.language?.text?.nilIfEmpty ?? "", pages: 0,
                         group: c.scanlator?.text?.nilIfEmpty, groupId: c.scanlator?.text?.nilIfEmpty,
                         published: c.updatedAt?.text.flatMap(Self.date), external: nil)
        }
        // Providers with several languages list them all together.
        let wanted = MangaCatalog.language(for: MangaID.qualify(sourceID, id))
        // Where the reader's language is missing, English beats a mix of all of them.
        func written(in code: String) -> [MangaListedChapter] {
            let codes = code == "es-la" ? ["es-la", "es-419"] : [code]
            return rows.filter { r in codes.contains { r.language.lowercased() == $0 || r.language.lowercased().hasPrefix($0 + "-") } }
        }
        if let mine = [wanted, "en"].lazy.map(written).first(where: { !$0.isEmpty }) { rows = mine }
        // `index` runs from the first chapter up; it orders what has no number.
        let index = Dictionary(answer.compactMap { c in c.id?.text.map { ($0, c.index?.text.flatMap(Double.init) ?? 0) } }, uniquingKeysWith: { a, _ in a })
        rows.sort { (index[$0.id] ?? 0) < (index[$1.id] ?? 0) }
        return MangaListedChapter.onePerChapter(rows).map { c in
            MangaChapter(id: MangaID.qualify(sourceID, MangaID.chapter(source: sourceID, manga: key, key: Self.encode(c.id))), number: c.number,
                         title: c.title, pages: 0, language: c.language, group: c.group, published: c.published)
        }
    }

    func pages(localChapter id: String) async throws -> [MangaPageRef] {
        guard let c = MangaID.decodeChapter(id), let raw = Self.decode(c.key) else { return [] }
        let pages = (try await call("findChapterPages", [raw], as: [Page]?.self) ?? []).enumerated()
            .sorted { ($0.element.index?.text.flatMap(Double.init) ?? Double($0.offset)) < ($1.element.index?.text.flatMap(Double.init) ?? Double($1.offset)) }
            .compactMap { page in Self.image(page.element.url).map { MangaPageRef(url: $0, headers: MangaPageLoader.browserHeaders.merging(page.element.headers ?? [:]) { $1 }) } }
        guard !pages.isEmpty else { throw MangaScriptError(message: "\(name) found no pages for this chapter.") }
        return pages
    }

    /// Extensions name pictures by address; only public web addresses are loaded for them.
    private static func image(_ text: String?) -> URL? {
        guard let url = text.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host,
              MangaScript.isPublic(host) else { return nil }
        return url
    }

    // MARK: Reading loose text

    /// "12.0" → "12", "12.5" stays.
    fileprivate static func plain(_ s: String) -> String {
        guard let d = Double(s) else { return s }
        return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
    }

    /// "12", "012", "Chapter 12.5 - Title" → "12", "12", "12.5".
    static func number(_ text: String?) -> String? {
        guard let text else { return nil }
        if let n = Double(text.trimmingCharacters(in: .whitespaces)) { return Self.plain(String(n)) }
        guard let r = text.range(of: #"(?i)(?:ch(?:apter|ap)?\.?|ep(?:isode)?\.?|#)\s*(\d+(?:\.\d+)?)"#, options: .regularExpression),
              let d = text[r].range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression) else { return nil }
        return Double(text[r][d]).map { Self.plain(String($0)) }
    }

    /// The part after the number: "Chapter 12 - The Deal" → "The Deal". nil when the title is only the number.
    static func name(_ title: String?) -> String? {
        guard let title else { return nil }
        let rest = title.replacingOccurrences(of: #"(?i)^\s*(?:vol(?:ume)?\.?\s*\d+\s*)?(?:ch(?:apter|ap)?\.?|ep(?:isode)?\.?|#)?\s*\d+(?:\.\d+)?\s*(?:[-–—:|.]\s*|$)"#,
                                              with: "", options: .regularExpression)
        return rest.trimmingCharacters(in: .whitespaces).nilIfEmpty
    }

    private static func date(_ text: String) -> Date? {
        if let d = text.contains("T") ? IntegrationDates.parse(text) : nil { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(text.prefix(10)))
    }
}
