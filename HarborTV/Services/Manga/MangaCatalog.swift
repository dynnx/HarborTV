import Foundation

/// The manga room's single entry point: routes ids to the Suwayomi server that owns them, merges feeds across servers
/// and resolves catalogue-only (MangaUpdates) titles to a readable copy.
enum MangaCatalog {
    typealias BrowseKind = MangaSuwayomiClient.BrowseKind

    struct Page: Sendable {
        var items: [MangaSummary]
        var hasNext: Bool
    }

    // MARK: Servers

    static var servers: [MangaServerConfig] { AppSettings.shared[.mangaServers] }
    static var hasSource: Bool { !servers.isEmpty }
    private static var languages: [String] { AppSettings.shared[.mangaLanguages] }
    private static var adult: Bool { AppSettings.shared[.showAdult] }

    private static let lock = NSLock()
    private static var providers: [MangaServerConfig: MangaSuwayomiProvider] = [:]

    static func provider(_ server: MangaServerConfig) -> MangaSuwayomiProvider {
        lock.withLock {
            if let hit = providers[server] { return hit }
            let made = MangaSuwayomiProvider(server: server)
            providers[server] = made
            return made
        }
    }

    private static func provider(id: String) -> MangaSuwayomiProvider? {
        servers.first { $0.id == id }.map(provider)
    }

    /// Strips API suffixes and inline credentials from what the viewer typed. A bare host gets "http://" (LAN servers).
    static func normalize(_ raw: String) -> (base: String, user: String, password: String)? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        if text.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) == nil { text = "http://" + text }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty,
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let user = parts.user ?? "", password = parts.password ?? ""
        parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
        var path = parts.path
        var changed = true
        while changed {
            changed = false
            while path.hasSuffix("/") { path.removeLast() }
            for suffix in ["/api/v1", "/api/graphql", "/graphql", "/api"] where path.lowercased().hasSuffix(suffix) {
                path.removeLast(suffix.count)
                changed = true
                break
            }
        }
        parts.path = path
        guard let base = parts.string else { return nil }
        return (base, user.removingPercentEncoding ?? user, password.removingPercentEncoding ?? password)
    }

    /// Checks that `url` is a reachable Suwayomi server, then saves it for the active profile.
    @discardableResult
    static func addServer(url: String, name: String = "", username: String = "", password: String = "") async throws -> MangaServerConfig {
        guard let parsed = normalize(url) else { throw MangaError.server("That does not look like a server address.") }
        let slug = parsed.base.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
        var config = MangaServerConfig(id: String("custom-suwayomi-\(slug)".prefix(72)), name: name.trimmingCharacters(in: .whitespaces),
                                       baseURL: parsed.base, username: username.isEmpty ? parsed.user : username,
                                       password: password.isEmpty ? parsed.password : password)
        if config.name.isEmpty { config.name = config.host }
        let about = try await MangaSuwayomiProvider(server: config).probe()
        if name.trimmingCharacters(in: .whitespaces).isEmpty, servers.contains(where: { $0.name == config.name && $0.id != config.id }) {
            config.name = "\(config.host) (\(about))"
        }
        AppSettings.shared[.mangaServers] = servers.filter { $0.id != config.id } + [config]
        NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
        return config
    }

    static func removeServer(id: String) {
        AppSettings.shared[.mangaServers] = servers.filter { $0.id != id }
        lock.withLock { providers = providers.filter { $0.key.id != id } }
        NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
    }

    /// Servers suggested by Harbor's community catalogue (may be empty).
    static func communityServers() async -> [MangaCommunitySource] {
        let list = (try? await HTTP.json([MangaCommunitySource].self, "https://harborcommunity.site/api/manga-sources/list", ttl: 6 * 3600, timeout: 8)) ?? []
        return list.filter { $0.kind == "suwayomi" && !($0.baseUrl ?? "").isEmpty }.sorted { ($0.order ?? 99) < ($1.order ?? 99) }
    }

    // MARK: Feeds

    /// Round-robin merge so every server shows up early in a rail.
    private static func interleave(_ lists: [[MangaSummary]]) -> [MangaSummary] {
        var out: [MangaSummary] = []
        for index in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where index < list.count { out.append(list[index]) }
        }
        return out
    }

    private static func acrossServers(_ work: @escaping @Sendable (MangaSuwayomiProvider) async throws -> [MangaSummary]) async throws -> [MangaSummary] {
        let servers = servers
        guard !servers.isEmpty else { throw MangaError.noSource }
        let results = await withTaskGroup(of: (Int, Result<[MangaSummary], Error>).self) { group in
            for (index, server) in servers.enumerated() {
                let provider = provider(server)
                group.addTask {
                    do { return (index, .success(try await work(provider))) } catch { return (index, .failure(error)) }
                }
            }
            var all: [(Int, Result<[MangaSummary], Error>)] = []
            for await result in group { all.append(result) }
            return all.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let lists = results.compactMap { try? $0.get() }
        if lists.isEmpty, case .failure(let error)? = results.first { throw error }
        return interleave(lists)
    }

    static func popular() async throws -> [MangaSummary] {
        let languages = languages, adult = adult
        return try await acrossServers { try await $0.feed(.popular, languages: languages, adult: adult) }
    }

    static func latest() async throws -> [MangaSummary] {
        let languages = languages, adult = adult
        return try await acrossServers { try await $0.feed(.latest, languages: languages, adult: adult) }
    }

    /// Titles saved in the servers' own libraries.
    static func serverLibrary() async throws -> [MangaSummary] {
        try await acrossServers { try await $0.library() }
    }

    /// Browse filters of every server; ids are qualified with the server so `browse(tag:)` can route them.
    static func tags() async -> [MangaTag] {
        let languages = languages, adult = adult
        var out: [MangaTag] = []
        let many = servers.count > 1
        for server in servers {
            guard let tags = try? await provider(server).tags(languages: languages, adult: adult) else { continue }
            out += tags.map { tag in
                MangaTag(id: MangaID.qualify(server.id, tag.id), name: many ? "\(tag.name) · \(server.name)" : tag.name,
                         group: tag.group, supportsLatest: tag.supportsLatest)
            }
        }
        return out
    }

    /// One page (1-based) of a source's popular/latest listing or of a category.
    static func browse(tag: String, kind: BrowseKind = .popular, page: Int, query: String = "") async throws -> Page {
        guard let routed = MangaID.route(tag), let provider = provider(id: routed.server) else { throw MangaError.noSource }
        let result = try await provider.browse(tag: routed.local, kind: kind, page: page, query: query)
        return Page(items: result.items, hasNext: result.hasNext)
    }

    /// Searches every extension of every server; `onChunk` receives each extension's hits as they arrive.
    static func search(_ query: String, onChunk: @escaping @Sendable ([MangaSummary]) async -> Void) async throws {
        let servers = servers, languages = languages, adult = adult
        guard !servers.isEmpty else { throw MangaError.noSource }
        let failures = await withTaskGroup(of: Error?.self) { group in
            for server in servers {
                let provider = provider(server)
                group.addTask {
                    do { try await provider.searchAll(query, languages: languages, adult: adult, onChunk: onChunk); return nil } catch { return error }
                }
            }
            var errors: [Error] = []
            for await error in group { if let error { errors.append(error) } }
            return errors
        }
        if failures.count == servers.count, let first = failures.first { throw first }
    }

    // MARK: Title

    private static let memo = MangaMemo()
    private static let memoTTL: TimeInterval = 20 * 60

    static func detail(_ id: String) async throws -> MangaSummary {
        if let seriesID = MangaID.seriesID(id) {
            guard let info = await MangaUpdatesClient.series(seriesID) else { throw MangaError.notFound }
            return info.summary
        }
        if let hit: MangaSummary = await memo.get("detail|\(id)", ttl: memoTTL) { return hit }
        guard let routed = MangaID.route(id), let provider = provider(id: routed.server) else { throw MangaError.noSource }
        guard let detail = try await provider.detail(local: routed.local) else { throw MangaError.notFound }
        await memo.set("detail|\(id)", detail)
        return detail
    }

    /// Chapters oldest first, limited to the viewer's languages. A title that was only ever seen in a listing has no
    /// chapters on the server yet, so an empty answer triggers one online fetch.
    static func chapters(_ id: String, refresh: Bool = false) async throws -> [MangaChapter] {
        if !refresh, let hit: [MangaChapter] = await memo.get("chapters|\(id)", ttl: memoTTL) { return hit }
        guard let routed = MangaID.route(id), let provider = provider(id: routed.server) else { throw MangaError.noSource }
        var list = try await provider.chapters(local: routed.local, refresh: refresh)
        if list.isEmpty, !refresh { list = try await provider.chapters(local: routed.local, refresh: true) }
        let languages = languages
        let filtered = list.filter { MangaLanguage.matches(languages, $0.language) }
        // The filter is meant to hide other translations, never to leave a title the viewer opened without chapters.
        let result = filtered.isEmpty ? list : filtered
        if !result.isEmpty { await memo.set("chapters|\(id)", result) }
        return result
    }

    static func pages(chapter id: String) async throws -> [MangaPageRef] {
        if let hit: [MangaPageRef] = await memo.get("pages|\(id)", ttl: 10 * 60) { return hit }
        guard let routed = MangaID.route(id), let provider = provider(id: routed.server) else { throw MangaError.noSource }
        let pages = try await provider.pages(localChapter: routed.local)
        if !pages.isEmpty { await memo.set("pages|\(id)", pages) }
        return pages
    }

    static func setInServerLibrary(_ id: String, _ inLibrary: Bool) async {
        guard let routed = MangaID.route(id), let provider = provider(id: routed.server) else { return }
        try? await provider.setInLibrary(local: routed.local, inLibrary)
    }

    static func pushProgress(chapter id: String, page: Int, totalPages: Int, completed: Bool) async {
        guard AppSettings.shared[.mangaSyncProgress], let routed = MangaID.route(id), let provider = provider(id: routed.server) else { return }
        await provider.pushProgress(localChapter: routed.local, page: page, totalPages: totalPages, completed: completed)
    }

    // MARK: Catalogue titles

    /// Finds the copy of a MangaUpdates title on the viewer's servers: same name (or a known alternative), and the same
    /// author when both sides name one. Returns the routed manga id.
    static func resolve(portable id: String) async throws -> String {
        if let hit: String = await memo.get("resolve|\(id)", ttl: memoTTL) { return hit }
        guard let seriesID = MangaID.seriesID(id), let info = await MangaUpdatesClient.series(seriesID) else { throw MangaError.notFound }
        guard hasSource else { throw MangaError.noSource }
        let names = Set(([info.title] + info.altTitles).map(MangaText.name))
        let collector = MangaChunkCollector()
        try await search(info.title) { await collector.add($0) }
        let authors = info.authors.map { MangaText.name($0.name) }.filter { !$0.isEmpty }
        let match = await collector.items.first { candidate in
            guard [candidate.title, candidate.altTitle].compactMap({ $0 }).contains(where: { names.contains(MangaText.name($0)) }) else { return false }
            guard let author = candidate.author.map(MangaText.name), !author.isEmpty, !authors.isEmpty else { return true }
            return authors.contains { author.contains($0) }
        }
        guard let match else { throw MangaError.noMatch(info.title) }
        await memo.set("resolve|\(id)", match.id)
        return match.id
    }

    /// Catalogue metadata (genres, rating, year, authors) for a source title.
    static func catalogueInfo(for title: String) async -> MangaUpdatesClient.Info? {
        let key = "mu|\(MangaText.name(title))"
        if let hit: MangaUpdatesClient.Info = await memo.get(key, ttl: memoTTL) { return hit }
        guard let info = await MangaUpdatesClient.info(forTitle: title), !info.isNovel else { return nil }
        await memo.set(key, info)
        return info
    }
}

/// A small in-memory cache with a time-to-live.
actor MangaMemo {
    private var entries: [String: (at: Date, value: Any)] = [:]

    func get<T>(_ key: String, ttl: TimeInterval) -> T? {
        guard let hit = entries[key], Date().timeIntervalSince(hit.at) < ttl else { return nil }
        return hit.value as? T
    }

    func set(_ key: String, _ value: Any) {
        if entries.count > 400 { entries = entries.filter { Date().timeIntervalSince($0.value.at) < 600 } }
        entries[key] = (Date(), value)
    }
}

/// Gathers streamed search chunks, de-duplicated, in arrival order.
actor MangaChunkCollector {
    private(set) var items: [MangaSummary] = []
    private var seen = Set<String>()

    func add(_ chunk: [MangaSummary]) {
        items += chunk.filter { seen.insert($0.id).inserted }
    }
}
