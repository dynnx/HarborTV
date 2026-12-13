import Foundation

/// Spaces requests to one server so a slow extension is not hammered (upstream leaves 150 ms between calls).
actor MangaRequestGate {
    private let gap: Duration
    private var nextSlot: ContinuousClock.Instant = .now

    init(milliseconds: Int) { gap = .milliseconds(milliseconds) }

    func wait() async {
        let now = ContinuousClock.now
        let slot = max(now, nextSlot)
        nextSlot = slot + gap
        if slot > now { try? await Task.sleep(until: slot, clock: .continuous) }
    }
}

/// Raw REST and GraphQL calls against one Suwayomi (Tachidesk) server.
/// Newer servers drop the REST API, older ones lack GraphQL; `MangaSuwayomiProvider` picks whichever answers.
struct MangaSuwayomiClient: Sendable {
    enum Transport: String, Sendable { case rest, graphql }
    enum BrowseKind: String, Sendable {
        case popular, latest, search
        var graphQL: String { rawValue.uppercased() }
    }

    struct BrowsePage: @unchecked Sendable {
        var items: [JSONValue]
        var hasNextPage: Bool
    }

    struct RawChapter: Sendable {
        var key: String
        var number: Double?
        var name: String?
        var scanlator: String?
        var uploaded: Date?
        var pageCount: Int
        var isRead: Bool
        var lastPageRead: Int?
    }

    let base: String
    let authHeader: String?
    private let gate: MangaRequestGate?

    init(server: MangaServerConfig, gated: Bool = true) {
        base = server.baseURL
        authHeader = server.authHeader
        gate = gated ? MangaRequestGate(milliseconds: 150) : nil
    }

    var headers: [String: String] { authHeader.map { ["Authorization": $0] } ?? [:] }
    func absolute(_ path: String) -> URL? { URL(string: path.hasPrefix("http") ? path : base + path) }

    // MARK: Transport primitives

    private func getJSON(_ path: String, timeout: TimeInterval = 20) async throws -> JSONValue {
        await gate?.wait()
        return try await HTTP.json(JSONValue.self, base + path, headers: headers, timeout: timeout)
    }

    private struct GraphQLBody: Encodable {
        let query: String
        let variables: JSONValue
    }

    /// Returns the `data` member; server-side errors surface as `MangaError.server`.
    private func graphQL(_ query: String, variables: [String: JSONValue] = [:], timeout: TimeInterval = 30) async throws -> JSONValue {
        await gate?.wait()
        let answer: JSONValue = try await HTTP.sendJSON(JSONValue.self, base + "/api/graphql", headers: headers,
                                                         json: GraphQLBody(query: query, variables: .object(variables)), timeout: timeout)
        if let data = answer["data"], data != .null { return data }
        let message = answer["errors"]?[0]?["message"]?.string ?? ""
        throw MangaError.server(Self.cleanMessage(message))
    }

    private static func cleanMessage(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: #"^[\w.$]+(Exception|Error):\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "The manga server reported an error." : String(text.prefix(240))
    }

    private static func digits(_ value: String) -> Bool { !value.isEmpty && value.allSatisfy { $0.isASCII && $0.isNumber } }

    // MARK: Probing

    /// nil when the REST API is missing or unreachable.
    func restSourceList() async -> [JSONValue]? {
        (try? await getJSON("/api/v1/source/list", timeout: 10))?.array
    }

    func graphQLAvailable() async -> Bool {
        (try? await graphQL("query { aboutServer { version } }", timeout: 10)) != nil
    }

    /// Server name and version, used to confirm a URL really is a Suwayomi server.
    func about() async -> (name: String?, version: String?)? {
        if let rest = try? await getJSON("/api/v1/settings/about", timeout: 10), rest.object != nil {
            return (rest["name"]?.string, rest["version"]?.string)
        }
        if let data = try? await graphQL("query { aboutServer { name version } }", timeout: 10), let about = data["aboutServer"] {
            return (about["name"]?.string, about["version"]?.string)
        }
        return nil
    }

    // MARK: Sources

    func sources(_ transport: Transport) async throws -> [MangaSuwayomiSource] {
        switch transport {
        case .rest:
            guard let list = await restSourceList() else { throw MangaError.unreachable(URL(string: base)?.host ?? base) }
            return list.compactMap { s in
                guard let id = s["id"]?.string else { return nil }
                return MangaSuwayomiSource(id: id, name: s["name"]?.string ?? s["displayName"]?.string ?? id,
                                           lang: s["lang"]?.string ?? "en", iconURL: s["iconUrl"]?.string.flatMap(absolute),
                                           supportsLatest: s["supportsLatest"]?.bool ?? false, isNsfw: s["isNsfw"]?.bool ?? false,
                                           isLocal: s["isLocal"]?.bool ?? false)
            }
        case .graphql:
            let data = try await graphQL("query { sources { nodes { id name lang iconUrl supportsLatest isNsfw } } }")
            guard let nodes = data["sources"]?["nodes"]?.array else { throw MangaError.server("The server did not list its sources.") }
            return nodes.compactMap { s in
                guard let id = s["id"]?.string else { return nil }
                let lang = s["lang"]?.string ?? "en"
                return MangaSuwayomiSource(id: id, name: s["name"]?.string ?? id, lang: lang,
                                           iconURL: s["iconUrl"]?.string.flatMap(absolute),
                                           supportsLatest: s["supportsLatest"]?.bool ?? false, isNsfw: s["isNsfw"]?.bool ?? false,
                                           isLocal: id == "0" || lang.lowercased() == "localsourcelang")
            }
        }
    }

    // MARK: Browse

    func browse(_ transport: Transport, source: String, kind: BrowseKind, page: Int, query: String = "") async throws -> BrowsePage {
        switch transport {
        case .rest:
            let path: String
            if kind == .search {
                var allowed = CharacterSet.alphanumerics
                allowed.insert(charactersIn: "-._~")
                let q = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
                path = "/api/v1/source/\(source)/search?searchTerm=\(q)&pageNum=\(page)"
            } else {
                path = "/api/v1/source/\(source)/\(kind == .latest ? "latest" : "popular")/\(page)"
            }
            let res = try await getJSON(path, timeout: 30)
            return BrowsePage(items: res["mangaList"]?.array ?? res.array ?? [], hasNextPage: res["hasNextPage"]?.bool ?? false)
        case .graphql:
            guard Self.digits(source) else { return BrowsePage(items: [], hasNextPage: false) }
            let q = """
            mutation($page: Int!, $query: String) {
              fetchSourceManga(input: { source: "\(source)", type: \(kind.graphQL), page: $page, query: $query }) {
                hasNextPage
                mangas { id title thumbnailUrl author artist status description }
              }
            }
            """
            let data = try await graphQL(q, variables: ["page": .number(Double(page)), "query": kind == .search ? .string(query) : .null])
            guard let payload = data["fetchSourceManga"], payload != .null else { throw MangaError.server("Unexpected answer from the manga server.") }
            return BrowsePage(items: payload["mangas"]?.array ?? [], hasNextPage: payload["hasNextPage"]?.bool ?? false)
        }
    }

    // MARK: Title

    func manga(_ transport: Transport, id: String) async throws -> JSONValue? {
        switch transport {
        case .rest:
            if let full = try? await getJSON("/api/v1/manga/\(id)/full"), full.object != nil { return full }
            return try await getJSON("/api/v1/manga/\(id)")
        case .graphql:
            guard Self.digits(id) else { return nil }
            let fields = "id title thumbnailUrl author artist status description sourceId"
            let cached = try? await graphQL("query { manga(id: \(id)) { \(fields) initialized } }")
            let known = cached?["manga"]
            if let known, known != .null, known["initialized"]?.bool != false { return known }
            let fetched = try? await graphQL("mutation { fetchMangaAndChapters(input: { id: \(id), fetchManga: true, fetchChapters: false }) { manga { \(fields) } } }")
            if cached == nil, fetched == nil { throw MangaError.server("The manga server did not answer.") }
            if let manga = fetched?["fetchMangaAndChapters"]?["manga"], manga != .null { return manga }
            return known == .null ? nil : known
        }
    }

    // MARK: Chapters

    func chapters(_ transport: Transport, manga id: String, refresh: Bool) async throws -> [RawChapter] {
        switch transport {
        case .rest:
            let path = "/api/v1/manga/\(id)/chapters"
            var list: JSONValue?
            if refresh { list = try? await getJSON(path + "?onlineFetch=true", timeout: 45) }
            if list == nil { list = try await getJSON(path, timeout: 30) }
            return (list?.array ?? []).compactMap { ch in
                guard let key = ch["index"]?.string else { return nil }
                return Self.rawChapter(ch, key: key, downloadedKey: "downloaded", readKey: "read")
            }
        case .graphql:
            guard Self.digits(id) else { return [] }
            let fields = "id sourceOrder name chapterNumber scanlator uploadDate pageCount isDownloaded isRead lastPageRead"
            let cached = try? await graphQL("query { chapters(condition: { mangaId: \(id) }) { nodes { \(fields) } } }")
            let nodes = cached?["chapters"]?["nodes"]?.array
            if !refresh, let nodes, !nodes.isEmpty { return Self.mapGraphQLChapters(nodes) }
            let fetched = try? await graphQL("mutation { fetchChapters(input: { mangaId: \(id) }) { chapters { \(fields) } } }", timeout: 45)
            if let list = fetched?["fetchChapters"]?["chapters"]?.array { return Self.mapGraphQLChapters(list) }
            if let nodes { return Self.mapGraphQLChapters(nodes) }
            throw MangaError.server("The manga server did not return any chapters.")
        }
    }

    private static func mapGraphQLChapters(_ nodes: [JSONValue]) -> [RawChapter] {
        nodes.compactMap { ch in
            // REST indexes and GraphQL sourceOrder describe the same chapter position.
            guard let key = ch["sourceOrder"]?.string, digits(key) else { return nil }
            return rawChapter(ch, key: key, downloadedKey: "isDownloaded", readKey: "isRead")
        }
    }

    private static func rawChapter(_ ch: JSONValue, key: String, downloadedKey: String, readKey: String) -> RawChapter {
        let number = ch["chapterNumber"]?.double
        let pages = ch["pageCount"]?.int ?? 0
        return RawChapter(key: key, number: number.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }, name: ch["name"]?.string?.nilIfEmpty,
                          scanlator: ch["scanlator"]?.string?.nilIfEmpty, uploaded: date(ch["uploadDate"]),
                          pageCount: max(0, pages), isRead: ch[readKey]?.bool == true, lastPageRead: ch["lastPageRead"]?.int)
    }

    /// Upload dates arrive as epoch milliseconds (number or digit string) or as an ISO string.
    private static func date(_ value: JSONValue?) -> Date? {
        guard let value else { return nil }
        if let ms = value.double, ms > 0 { return Date(timeIntervalSince1970: ms / 1000) }
        if let text = value.string { return ISO8601DateFormatter().date(from: text) }
        return nil
    }

    // MARK: Pages

    func pageURLs(_ transport: Transport, manga id: String, index: String) async throws -> [URL] {
        switch transport {
        case .rest:
            let chapter = try await getJSON("/api/v1/manga/\(id)/chapter/\(index)", timeout: 45)
            let count = chapter["pageCount"]?.int ?? 0
            guard count > 0 else { return [] }
            return (0..<count).compactMap { absolute("/api/v1/manga/\(id)/chapter/\(index)/page/\($0)") }
        case .graphql:
            let chapterID = try await graphQLChapterID(manga: id, index: index)
            let data = try await graphQL("mutation { fetchChapterPages(input: { chapterId: \(chapterID) }) { pages } }", timeout: 45)
            guard let pages = data["fetchChapterPages"]?["pages"]?.array else { throw MangaError.server("The manga server did not return any pages.") }
            return pages.compactMap { $0.string?.nilIfEmpty }.compactMap(absolute)
        }
    }

    /// The stored key is a manga-scoped source index, not a GraphQL database id; resolve it inside the requested manga only.
    func graphQLChapterID(manga id: String, index: String) async throws -> String {
        guard Self.digits(id), Self.digits(index) else { throw MangaError.notFound }
        let data = try await graphQL("query { chapters(condition: { mangaId: \(id), sourceOrder: \(index) }) { nodes { id mangaId sourceOrder } } }")
        guard let nodes = data["chapters"]?["nodes"]?.array, nodes.count == 1,
              nodes[0]["mangaId"]?.string == id, nodes[0]["sourceOrder"]?.string == index,
              let chapterID = nodes[0]["id"]?.string, Self.digits(chapterID) else { throw MangaError.notFound }
        return chapterID
    }

    // MARK: Library and categories

    func library(_ transport: Transport) async throws -> [JSONValue] {
        switch transport {
        case .rest:
            let direct = try? await getJSON("/api/v1/library")
            if let list = direct?.array ?? direct?["mangaList"]?.array { return list }
            let categories = try await categories(.rest)
            var merged: [JSONValue] = [], seen = Set<String>()
            for category in categories {
                guard let id = category["id"]?.string else { continue }
                for manga in (try? await categoryManga(.rest, id: id)) ?? [] {
                    guard let mangaID = manga["id"]?.string, seen.insert(mangaID).inserted else { continue }
                    merged.append(manga)
                }
            }
            return merged
        case .graphql:
            let data = try await graphQL("query { mangas(condition: { inLibrary: true }) { nodes { id title thumbnailUrl author artist status description sourceId } } }")
            return data["mangas"]?["nodes"]?.array ?? []
        }
    }

    func categories(_ transport: Transport) async throws -> [JSONValue] {
        switch transport {
        case .rest:
            guard let list = try await getJSON("/api/v1/category").array else { throw MangaError.server("Categories are unavailable.") }
            return list
        case .graphql:
            let data = try await graphQL("query { categories { nodes { id name order } } }")
            guard let nodes = data["categories"]?["nodes"]?.array else { throw MangaError.server("Categories are unavailable.") }
            return nodes
        }
    }

    func categoryManga(_ transport: Transport, id: String) async throws -> [JSONValue] {
        guard Self.digits(id) else { return [] }
        switch transport {
        case .rest:
            let list = try await getJSON("/api/v1/category/\(id)")
            return list.array ?? list["manga"]?.array ?? []
        case .graphql:
            let q = "query($id: Int!) { category(id: $id) { mangas { nodes { id title thumbnailUrl author artist status description sourceId } } } }"
            let data = try await graphQL(q, variables: ["id": .number(Double(Int(id) ?? 0))])
            return data["category"]?["mangas"]?["nodes"]?.array ?? []
        }
    }

    func setInLibrary(_ transport: Transport, manga id: String, _ inLibrary: Bool) async throws {
        guard Self.digits(id) else { return }
        switch transport {
        case .rest:
            await gate?.wait()
            _ = try await HTTP.send(base + "/api/v1/manga/\(id)/library", method: inLibrary ? "GET" : "DELETE", headers: headers)
        case .graphql:
            let q = "mutation($id: Int!, $inLibrary: Boolean!) { updateManga(input: { id: $id, patch: { inLibrary: $inLibrary } }) { manga { id } } }"
            _ = try await graphQL(q, variables: ["id": .number(Double(Int(id) ?? 0)), "inLibrary": .bool(inLibrary)])
        }
    }

    // MARK: Progress

    /// Writes the last page (and, once finished, the read flag) to the server. GraphQL first, then the REST form.
    func pushProgress(manga id: String, index: String, page: Int, finished: Bool) async -> Bool {
        let last = max(0, page)
        // Only ever set isRead true: sending false would un-finish a chapter that was completed on another device.
        if let chapterID = try? await graphQLChapterID(manga: id, index: index) {
            let patch = finished ? "isRead: true, lastPageRead: $last" : "lastPageRead: $last"
            let q = "mutation($id: Int!, $last: Int!) { updateChapter(input: { id: $id, patch: { \(patch) } }) { chapter { id isRead lastPageRead } } }"
            let variables: [String: JSONValue] = ["id": .number(Double(Int(chapterID) ?? 0)), "last": .number(Double(last))]
            if let data = try? await graphQL(q, variables: variables), data["updateChapter"]?["chapter"]?["id"] != nil { return true }
        }
        guard Self.digits(id), Self.digits(index) else { return false }
        var form = ["lastPageRead": String(last)]
        if finished { form["read"] = "true" }
        return (try? await HTTP.send(base + "/api/v1/manga/\(id)/chapter/\(index)", method: "PATCH", headers: headers, form: form)) != nil
    }
}
