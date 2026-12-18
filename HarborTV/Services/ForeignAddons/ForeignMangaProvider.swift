import Foundation

extension ForeignAddon {
    var mangaSource: MangaSource {
        MangaSource(id: ForeignAddons.mangaPrefix + id, name: entry.name == MangaSource.mangaDex.name ? entry.name + " (extension)" : entry.name,
                    kind: .foreign, detail: "Extension · v\(entry.version)")
    }
}

/// A Mangayomi or Aidoku source as a Harbor source: it has a popular list, search, details, chapters and pages.
actor ForeignMangaProvider: MangaSourceProvider {
    /// The tag behind which the source's popular list is.
    static let popular = "popular"

    nonisolated let sourceID: String
    nonisolated let name: String
    nonisolated let plugin: ForeignPlugin
    private let language: String
    /// How many titles a page counts for, whatever it held. Nil when the source goes by how many it gave.
    private let pageSize: Int?
    private var found: [String: MangaSummary] = [:]
    /// Where each page of a listing starts: the source counts titles, the screens count pages.
    private var starts: [String: [Int]] = [:]
    private var last: [String: (page: Int, ids: [String])] = [:]

    init(_ a: ForeignAddon, _ plugin: ForeignPlugin) {
        sourceID = a.mangaSource.id
        name = a.entry.name
        self.plugin = plugin
        pageSize = a.entry.format == "mangayomi" ? 48 : nil
        language = a.entry.lang.count == 1 ? a.entry.lang[0] : ""
    }

    private func told<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let e as ForeignError {
            throw e.message.hasPrefix(name) ? e : ForeignError(message: "\(name): \(e.message)", timedOut: e.timedOut, isOffline: e.isOffline)
        }
    }

    private func summary(_ t: ForeignTitle, local: String? = nil) -> MangaSummary? {
        guard !t.title.isEmpty, ParentalGate.includeAdult || !MangaExtensionProvider.soundsAdult(t.title) else { return nil }
        var m = MangaSummary(id: MangaID.qualify(sourceID, local ?? MangaID.manga(source: sourceID, manga: MangaExtensionProvider.encode(t.id))), title: t.title)
        m.cover = t.cover.flatMap(URL.init(string:))
        m.sourceName = name
        m.year = t.year
        m.altTitles = t.altTitle.map { [$0] }
        found[m.id] = m
        return m
    }

    // MARK: Lists

    func tags(languages: [String], adult: Bool) async throws -> [MangaTag] {
        await plugin.tags().map { MangaTag(id: MangaID.qualify(sourceID, "tag:" + $0.id), name: $0.name, group: $0.group ?? "Genres") }
    }
    func feed(_ kind: MangaCatalog.BrowseKind, languages: [String], adult: Bool) async throws -> [MangaSummary] {
        kind == .popular ? try await browse(tag: Self.popular, kind: kind, page: 1, query: "").items : []
    }
    func browse(tag: String, kind: MangaCatalog.BrowseKind, page: Int, query: String) async throws -> MangaCatalog.Page {
        let id = tag.hasPrefix("tag:") ? String(tag.dropFirst(4)) : nil, listing = tag + "?" + query
        if page <= 1 { starts[listing] = [0] }
        guard let from = starts[listing], page >= 1, page <= from.count else { return .init(items: [], hasNext: false) }
        let titles = try await told {
            query.isEmpty ? try await plugin.popular(offset: from[page - 1], tag: id, web: ForeignAddons.web)
                : try await plugin.search(query, offset: from[page - 1], tag: id, web: ForeignAddons.web)
        }
        // A source without pages gives the same list for each of them.
        let ids = titles.map(\.id), before = last[listing]
        if page > 1, before?.page == page - 1, before?.ids == ids { return .init(items: [], hasNext: false) }
        last[listing] = (page, ids)
        starts[listing] = from.prefix(page) + (titles.isEmpty ? [] : [from[page - 1] + (pageSize ?? titles.count)])
        return .init(items: titles.compactMap { summary($0) }, hasNext: !titles.isEmpty)
    }
    func searchAll(_ query: String, languages: [String], adult: Bool, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        await onChunk(try await browse(tag: "", kind: .popular, page: 1, query: query).items)
    }

    // MARK: One title

    func detail(local id: String) async throws -> MangaSummary? {
        let held = found[MangaID.qualify(sourceID, id)]
        guard let key = MangaID.decodeManga(id)?.manga, let raw = MangaExtensionProvider.decode(key) else { return held }
        guard let t = try await told({ try await plugin.detail(raw, web: ForeignAddons.web) }), var m = summary(t, local: id) else { return held }
        m.cover = m.cover ?? held?.cover
        m.overview = t.description
        m.author = t.author
        m.status = t.status
        m.genres = t.genres
        return m
    }

    func chapters(local id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let key = MangaID.decodeManga(id)?.manga, let raw = MangaExtensionProvider.decode(key) else { return [] }
        let listed = try await told { try await plugin.chapters(raw) }
        var rows = listed.map { c in
            let title = c.title?.nilIfEmpty
            return MangaListedChapter(id: c.id, number: MangaExtensionProvider.number(c.chapter) ?? MangaExtensionProvider.number(title),
                                      title: MangaExtensionProvider.name(title), volume: c.volume?.nilIfEmpty, language: c.language?.nilIfEmpty ?? language, pages: 0,
                                      group: c.group?.nilIfEmpty, groupId: c.group?.nilIfEmpty, published: c.publishedAt, external: nil)
        }
        // A source with several languages lists them together. Where the reader's is missing, English beats a mix.
        let wanted = MangaCatalog.language(for: MangaID.qualify(sourceID, id))
        func written(in code: String) -> [MangaListedChapter] {
            let codes = code == "es-la" ? ["es-la", "es-419"] : [code]
            return rows.filter { r in codes.contains { r.language.lowercased() == $0 || r.language.lowercased().hasPrefix($0 + "-") } }
        }
        if let mine = [wanted, "en"].lazy.map(written).first(where: { !$0.isEmpty }) { rows = mine }
        return MangaListedChapter.onePerChapter(rows).map { c in
            MangaChapter(id: MangaID.qualify(sourceID, MangaID.chapter(source: sourceID, manga: key, key: MangaExtensionProvider.encode(c.id))), number: c.number,
                         title: c.title, pages: 0, language: c.language, group: c.group, published: c.published)
        }
    }

    func pages(localChapter id: String) async throws -> [MangaPageRef] {
        guard let c = MangaID.decodeChapter(id), let raw = MangaExtensionProvider.decode(c.key) else { return [] }
        let pages = try await told { try await plugin.pages(raw, web: ForeignAddons.web) }.compactMap { p in
            URL(string: p.url).map {
                MangaPageRef(url: $0, headers: MangaPageLoader.browserHeaders.merging(p.headers) { $1 }, paint: p.process == nil ? nil : MangaPagePaint(addon: String(sourceID.dropFirst(ForeignAddons.mangaPrefix.count)), page: p))
            }
        }
        guard !pages.isEmpty else { throw ForeignError(message: "\(name) found no pages for this chapter.") }
        return pages
    }
}
