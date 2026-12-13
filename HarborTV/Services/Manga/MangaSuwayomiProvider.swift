import Foundation

/// Everything Harbor asks of one Suwayomi server: merged popular/latest feeds across its extensions, per-extension
/// browsing, search across extensions, title detail, chapters, page URLs and progress write-back.
actor MangaSuwayomiProvider: MangaSourceProvider {
    typealias Transport = MangaSuwayomiClient.Transport
    typealias BrowseKind = MangaSuwayomiClient.BrowseKind

    typealias Page = MangaCatalog.Page

    nonisolated let server: MangaServerConfig
    private let client: MangaSuwayomiClient
    /// Search fans out to every extension at once, so it skips the request gate (as upstream does).
    private let burstClient: MangaSuwayomiClient

    private var transport: Transport?
    private var sourceList: [MangaSuwayomiSource]?
    private var sourcesLoadedAt = Date.distantPast
    private var feeds: [String: (at: Date, items: [MangaSummary])] = [:]

    private static let feedTTL: TimeInterval = 5 * 60
    private static let feedPages = 3
    private static let feedSourceCap = 20
    private static let feedMaxTotal = 150
    private static let concurrency = 4
    private static let categoryPrefix = "category:"

    init(server: MangaServerConfig) {
        self.server = server
        client = MangaSuwayomiClient(server: server)
        burstClient = MangaSuwayomiClient(server: server, gated: false)
    }

    // MARK: Transport

    private func pickTransport() async throws -> Transport {
        if let transport { return transport }
        let rest = await client.restSourceList()
        let picked: Transport
        if let rest, !rest.isEmpty { picked = .rest }
        else if await client.graphQLAvailable() { picked = .graphql }
        else if rest != nil { picked = .rest }
        else { throw MangaError.unreachable(server.host) }
        transport = picked
        return picked
    }

    /// Runs `work` on the preferred transport and retries once on the other one when it is reachable.
    private func withFallback<T: Sendable>(_ work: @Sendable (Transport) async throws -> T) async throws -> T {
        let first = try await pickTransport()
        do {
            return try await work(first)
        } catch let error as MangaError {
            // The server understood and refused: switching transport would only hide its explanation.
            if case .server = error { throw error }
            return try await retry(after: error, first: first, work)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return try await retry(after: error, first: first, work)
        }
    }

    private func retry<T: Sendable>(after error: Error, first: Transport, _ work: @Sendable (Transport) async throws -> T) async throws -> T {
        let alt: Transport = first == .rest ? .graphql : .rest
        let reachable: Bool
        if alt == .rest { reachable = await client.restSourceList() != nil } else { reachable = await client.graphQLAvailable() }
        guard reachable else { throw error }
        transport = alt
        return try await work(alt)
    }

    /// Confirms the server answers; returns its reported name and version.
    func probe() async throws -> String {
        transport = nil
        _ = try await pickTransport()
        let about = await client.about()
        return [about?.name, about?.version].compactMap { $0 }.joined(separator: " ").nilIfEmpty ?? "Suwayomi"
    }

    // MARK: Sources

    func sources(refresh: Bool = false) async throws -> [MangaSuwayomiSource] {
        if !refresh, let sourceList, Date().timeIntervalSince(sourcesLoadedAt) < Self.feedTTL { return sourceList }
        let client = client
        let list = try await withFallback { try await client.sources($0) }
        if !list.isEmpty || sourceList == nil {
            if sourceList.map(Set.init) != Set(list) { feeds.removeAll() }
            sourceList = list
            sourcesLoadedAt = Date()
        }
        return list
    }

    private func filteredSources(_ languages: [String], adult: Bool) async throws -> [MangaSuwayomiSource] {
        try await sources().filter { MangaLanguage.matches(languages, $0.lang) && (adult || !$0.isNsfw) }
    }

    private func sourceName(_ id: String) -> (name: String?, lang: String) {
        let source = sourceList?.first { $0.id == id }
        return (source?.name, source?.lang ?? "en")
    }

    /// Extensions and server categories, as browse filters.
    func tags(languages: [String], adult: Bool) async throws -> [MangaTag] {
        let sources = try await filteredSources(languages, adult: adult)
        let client = client
        let categories = (try? await withFallback { try await client.categories($0) }) ?? []
        let categoryTags = categories
            .compactMap { c -> (order: Int, tag: MangaTag)? in
                guard let id = c["id"]?.string, id.allSatisfy(\.isNumber), let name = c["name"]?.string else { return nil }
                return (c["order"]?.int ?? 0, MangaTag(id: Self.categoryPrefix + id, name: name, group: "Categories"))
            }
            .sorted { $0.order < $1.order }.map(\.tag)
        let sourceTags = sources.map { MangaTag(id: $0.id, name: $0.displayName, group: "Sources", supportsLatest: $0.supportsLatest) }
        return categoryTags + sourceTags
    }

    // MARK: Mapping

    private func map(_ raw: JSONValue, source: String) -> MangaSummary? {
        guard let mangaID = raw["id"]?.string else { return nil }
        let genres = raw["genre"]?.array?.compactMap { $0.string?.nilIfEmpty } ?? []
        return MangaSummary(
            id: MangaID.qualify(server.id, MangaID.manga(source: source, manga: mangaID)),
            title: raw["title"]?.string ?? "Untitled",
            cover: URL(string: server.baseURL + "/api/v1/manga/\(mangaID)/thumbnail"),
            status: raw["status"]?.string?.lowercased(),
            overview: raw["description"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            author: raw["author"]?.string?.nilIfEmpty ?? raw["artist"]?.string?.nilIfEmpty,
            genres: genres,
            sourceName: sourceName(source).name)
    }

    // MARK: Browse

    /// One page (1-based) of an extension's popular, latest or search listing, or the whole of a category.
    func browse(tag: String, kind: BrowseKind, page: Int, query: String) async throws -> Page {
        try await browse(tag: tag, kind: kind, page: page, query: query, burst: false)
    }

    private func browse(tag: String, kind: BrowseKind, page: Int, query: String, burst: Bool) async throws -> Page {
        if tag.hasPrefix(Self.categoryPrefix) {
            guard page <= 1 else { return Page(items: [], hasNext: false) }
            return Page(items: try await category(String(tag.dropFirst(Self.categoryPrefix.count)), query: query), hasNext: false)
        }
        let client = burst ? burstClient : client
        let res = try await withFallback { try await client.browse($0, source: tag, kind: kind, page: page, query: query) }
        return Page(items: res.items.compactMap { map($0, source: tag) }, hasNext: res.hasNextPage)
    }

    private func category(_ id: String, query: String) async throws -> [MangaSummary] {
        let client = client
        let list = try await withFallback { try await client.categoryManga($0, id: id) }
        let needle = query.lowercased()
        var seen = Set<String>()
        return list.compactMap { map($0, source: $0["sourceId"]?.string ?? $0["source"]?["id"]?.string ?? "") }
            .filter { (needle.isEmpty || $0.title.lowercased().contains(needle)) && seen.insert($0.id).inserted }
    }

    /// Popular (or latest) across every extension that passes the language filter. Each extension gets an equal slice
    /// of the budget so one long list cannot crowd out the rest; the result is shuffled to interleave them.
    func feed(_ kind: BrowseKind, languages: [String], adult: Bool) async throws -> [MangaSummary] {
        let key = "\(kind.rawValue)|\(languages.sorted().joined(separator: "+"))|\(adult)"
        if let hit = feeds[key], Date().timeIntervalSince(hit.at) < Self.feedTTL { return hit.items }
        var sources = try await filteredSources(languages, adult: adult)
        if kind == .latest { sources = sources.filter(\.supportsLatest) }
        sources = Array(sources.prefix(Self.feedSourceCap))
        guard !sources.isEmpty else { return [] }
        let perSource = Int((Double(Self.feedMaxTotal) / Double(sources.count)).rounded(.up))
        let lanes = (0..<min(Self.concurrency, sources.count)).map { lane in
            stride(from: lane, to: sources.count, by: Self.concurrency).map { sources[$0] }
        }
        let lists = await withTaskGroup(of: [MangaSummary].self) { group in
            for lane in lanes {
                group.addTask { [self] in
                    var out: [MangaSummary] = []
                    for source in lane {
                        var count = 0
                        for page in 1...Self.feedPages {
                            guard let result = try? await self.browse(tag: source.id, kind: kind, page: page, query: ""), !result.items.isEmpty else { break }
                            out += result.items
                            count += result.items.count
                            if count >= perSource || !result.hasNext { break }
                        }
                    }
                    return out
                }
            }
            var all: [[MangaSummary]] = []
            for await list in group { all.append(list) }
            return all
        }
        var seen = Set<String>()
        var merged = lists.flatMap { $0 }.filter { seen.insert($0.id).inserted }
        merged.shuffle()
        merged = Array(merged.prefix(Self.feedMaxTotal))
        if !merged.isEmpty { feeds[key] = (Date(), merged) }
        return merged
    }

    /// Searches every extension (four at a time) and reports each one's first page as it arrives.
    func searchAll(_ query: String, languages: [String], adult: Bool, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        let sources = try await filteredSources(languages, adult: adult)
        guard !sources.isEmpty else { return }
        let lanes = (0..<min(Self.concurrency, sources.count)).map { lane in
            stride(from: lane, to: sources.count, by: Self.concurrency).map { sources[$0] }
        }
        let successes = await withTaskGroup(of: Int.self) { group in
            for lane in lanes {
                group.addTask { [self] in
                    var ok = 0
                    for source in lane where !Task.isCancelled {
                        // One failed extension must not block the others.
                        guard let result = try? await self.browse(tag: source.id, kind: .search, page: 1, query: q, burst: true) else { continue }
                        ok += 1
                        if !result.items.isEmpty { await onChunk(result.items) }
                    }
                    return ok
                }
            }
            var total = 0
            for await ok in group { total += ok }
            return total
        }
        if successes == 0, !Task.isCancelled { throw MangaError.server("Every extension on \(server.name) failed to search.") }
    }

    /// Titles saved in the server's own library.
    func library() async throws -> [MangaSummary] {
        _ = try? await sources()
        let client = client
        let list = try await withFallback { try await client.library($0) }
        return list.compactMap { map($0, source: $0["sourceId"]?.string ?? "") }
    }

    func setInLibrary(local id: String, _ inLibrary: Bool) async throws {
        guard let parts = MangaID.decodeManga(id) else { return }
        let client = client
        try await withFallback { try await client.setInLibrary($0, manga: parts.manga, inLibrary) }
    }

    // MARK: Title

    func detail(local id: String) async throws -> MangaSummary? {
        guard let parts = MangaID.decodeManga(id) else { return nil }
        _ = try? await sources()
        let client = client
        let raw = try await withFallback { try await client.manga($0, id: parts.manga) }
        return raw.flatMap { map($0, source: parts.source) }
    }

    func chapters(local id: String, refresh: Bool) async throws -> [MangaChapter] {
        guard let parts = MangaID.decodeManga(id) else { return [] }
        _ = try? await sources()
        let client = client
        let raw = try await withFallback { try await client.chapters($0, manga: parts.manga, refresh: refresh) }
        let lang = sourceName(parts.source).lang
        var mapped = raw.map { c in
            MangaChapter(id: MangaID.qualify(server.id, MangaID.chapter(source: parts.source, manga: parts.manga, key: c.key)),
                         number: c.number.map(Self.numberText), title: c.name, pages: c.pageCount, language: lang,
                         group: c.scanlator, published: c.uploaded, serverRead: c.isRead, serverPage: c.lastPageRead)
        }
        if mapped.count > 1 {
            if mapped.allSatisfy({ $0.sortNumber != nil }) {
                mapped.sort { ($0.sortNumber ?? 0) < ($1.sortNumber ?? 0) }
            } else {
                // The reader walks this list for "next chapter", so fall back to the source position (1 = oldest).
                let order = Dictionary(raw.map { ($0.key, Int($0.key) ?? 0) }, uniquingKeysWith: { a, _ in a })
                mapped.sort { (order[MangaID.decodeChapter(MangaID.route($0.id)?.local ?? "")?.key ?? ""] ?? 0) < (order[MangaID.decodeChapter(MangaID.route($1.id)?.local ?? "")?.key ?? ""] ?? 0) }
            }
        }
        return mapped
    }

    private static func numberText(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    func pages(localChapter id: String) async throws -> [MangaPageRef] {
        guard let parts = MangaID.decodeChapter(id) else { return [] }
        let client = client
        let urls = try await withFallback { try await client.pageURLs($0, manga: parts.manga, index: parts.key) }
        let host = URL(string: server.baseURL)?.host
        // The Basic header only ever goes to the server itself, never to a CDN an extension points at.
        return urls.map { MangaPageRef(url: $0, headers: $0.host == host ? client.headers : [:]) }
    }

    func pushProgress(localChapter id: String, page: Int, totalPages: Int, completed: Bool) async {
        guard let parts = MangaID.decodeChapter(id) else { return }
        let finished = completed || (totalPages > 0 && page >= totalPages - 1)
        _ = await client.pushProgress(manga: parts.manga, index: parts.key, page: page, finished: finished)
    }
}
