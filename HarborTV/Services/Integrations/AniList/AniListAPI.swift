import Foundation

/// An AniList session. AniList tokens last a year and cannot be refreshed; an empty token means "not connected".
struct AniListSession: Codable, Hashable {
    var accessToken: String
    var userID: Int
    var username: String
    var expiresAt: Date

    static let none = AniListSession(accessToken: "", userID: 0, username: "", expiresAt: .distantPast)
    var isConnected: Bool { !accessToken.isEmpty && expiresAt > Date() }
}

/// Where the viewer stands in one anime, as the episode sync needs it. `AniListEntry` is the full list entry.
struct AniListProgress: Hashable {
    var progress: Int
    /// "CURRENT", "COMPLETED", "REPEATING", "PLANNING", "PAUSED", "DROPPED"
    var status: String?
    /// Episode count of the entry; nil while unknown (still airing).
    var total: Int?
}

/// AniList GraphQL access for the signed-in viewer (the public catalog reads live in `AnimeAniList`).
enum AniListAPI {
    static let endpoint: String = {
        #if DEBUG
        // `HARBOR_ANILIST_URL=http://127.0.0.1:8787` points every signed-in call at a stand-in server.
        if let raw = ProcessInfo.processInfo.environment["HARBOR_ANILIST_URL"] { return raw }
        #endif
        return "https://graphql.anilist.co"
    }()
    // Harbor's public AniList client, the one the desktop and iOS apps use. Its redirect is AniList's own PIN page,
    // so the token is shown to the viewer and no secret or redirect server is involved.
    static let harborClientID = "54032"
    /// Harbor's service that turns an authorization code of Harbor's client into a token.
    static let harborExchangeURL = "https://bugs.harborcommunity.site/v1/anilist/token"

    // MARK: Session storage

    static var session: AniListSession? {
        #if DEBUG
        // `HARBOR_ANILIST_USER=<id>`: that user's public lists, read without an account (nothing is stored).
        if let id = ProcessInfo.processInfo.environment["HARBOR_ANILIST_USER"].flatMap(Int.init) {
            return AniListSession(accessToken: debugToken, userID: id, username: "Debug user", expiresAt: .distantFuture)
        }
        #endif
        let stored = AppSettings.shared[.aniListSession]
        return stored.isConnected ? stored : nil
    }

    private static let debugToken = "debug"

    static func store(_ session: AniListSession?) {
        AppSettings.shared[.aniListSession] = session ?? .none
        NotificationCenter.default.post(name: .harborTrackersChanged, object: nil)
    }

    // MARK: Sign in

    static var ownClientID: String { AppSettings.shared[.aniListClientID].trimmingCharacters(in: .whitespacesAndNewlines) }
    static var clientID: String { ownClientID.isEmpty ? harborClientID : ownClientID }

    /// The implicit grant: after approving, AniList shows the access token on its PIN page.
    static var authorizeURL: String {
        "https://anilist.co/api/v2/oauth/authorize?" + IntegrationHTTP.query([("client_id", clientID), ("response_type", "token")])
    }

    /// Turns what the viewer typed or pasted (a token, the page address carrying one, or an authorization code)
    /// into an access token.
    static func token(fromPasted pasted: String) async throws -> String {
        let text = AnimeListText.cleaned(pasted)
        if let token = AnimeListText.parameter("access_token", in: text) { return token }
        if text.split(separator: ".").count == 3, text.count > 100 { return text }   // a bare JWT
        guard ownClientID.isEmpty else {
            throw AnimeListFailure(status: 0, message: "That doesn't look like an AniList token. Authorize again and enter the whole text.")
        }
        let code = AnimeListText.parameter("code", in: text) ?? text
        let answer = try await IntegrationHTTP.request(harborExchangeURL, method: "POST", body: ["code": code], timeout: 20)
        guard answer.isOK, let token = answer.json["access_token"]?.string?.nilIfEmpty else {
            throw AnimeListFailure(status: answer.status, message: "AniList rejected that text. Authorize again and enter the newest one.")
        }
        return token
    }

    // MARK: GraphQL

    /// Runs one query or mutation. `token` overrides the stored session (used while signing in).
    /// A 429 is retried once after the wait AniList asks for; a 401 on the stored session ends it.
    static func graphql(_ query: String, _ variables: [String: Any] = [:], token: String? = nil) async throws -> JSONValue {
        let owner = token == nil ? session : nil
        guard let bearer = token ?? owner?.accessToken else { throw AnimeListFailure(status: 0, message: "AniList is not connected.") }
        var headers = ["Authorization": "Bearer \(bearer)", "Accept": "application/json"]
        if bearer == debugToken { headers["Authorization"] = nil }
        let body: [String: Any] = ["query": query, "variables": variables]
        var answer = try await IntegrationHTTP.request(endpoint, method: "POST", headers: headers, body: body, timeout: 20)
        if answer.status == 429 {
            try await Task.sleep(nanoseconds: UInt64(IntegrationHTTP.retryDelay(answer.headers["retry-after"]) * 1_000_000_000))
            answer = try await IntegrationHTTP.request(endpoint, method: "POST", headers: headers, body: body, timeout: 20)
        }
        if answer.status == 401, let owner, session == owner {
            // The token was revoked or has expired; the viewer has to authorize again.
            store(nil)
        }
        let json = answer.json
        guard answer.isOK, let data = json["data"], data != .null else {
            let message = json["errors"]?[0]?["message"]?.string ?? ""
            throw AnimeListFailure(status: answer.status == 200 ? 400 : answer.status,
                                   message: message.isEmpty ? "AniList answered \(answer.status)" : message)
        }
        return data
    }

    /// The account behind a token.
    static func viewer(token: String? = nil) async throws -> (id: Int, name: String) {
        let data = try await graphql("query { Viewer { id name } }", token: token)
        guard let id = data["Viewer"]?["id"]?.int else { throw AnimeListFailure(status: 0, message: "AniList didn't accept that token.") }
        return (id, data["Viewer"]?["name"]?.string?.nilIfEmpty ?? "AniList")
    }

    /// The viewer's entry for one title and the title's episode count.
    static func entry(mediaID: Int) async throws -> AniListProgress? {
        let data = try await graphql("""
            query ($id: Int) { Media(id: $id, type: ANIME) { id episodes mediaListEntry { id progress status } } }
            """, ["id": mediaID])
        guard let media = data["Media"], media["id"]?.int != nil else { return nil }
        let mine = media["mediaListEntry"]
        return AniListProgress(progress: mine?["progress"]?.int ?? 0, status: mine?["status"]?.string, total: media["episodes"]?.int)
    }

    static func save(mediaID: Int, progress: Int, status: String) async throws {
        _ = try await graphql("""
            mutation ($mediaId: Int, $progress: Int, $status: MediaListStatus) {
              SaveMediaListEntry(mediaId: $mediaId, progress: $progress, status: $status) { id progress status }
            }
            """, ["mediaId": mediaID, "progress": progress, "status": status])
    }

    /// The viewer's whole anime list by media id, so a sync asks once instead of once per title.
    static func list(userID: Int) async throws -> [Int: AniListProgress] {
        var out: [Int: AniListProgress] = [:]
        var chunk = 1
        while chunk <= 20 {
            let data = try await graphql("""
                query ($userId: Int, $chunk: Int) {
                  MediaListCollection(userId: $userId, type: ANIME, chunk: $chunk, perChunk: 500) {
                    hasNextChunk
                    lists { entries { mediaId progress status media { episodes } } }
                  }
                }
                """, ["userId": userID, "chunk": chunk])
            let collection = data["MediaListCollection"]
            for list in collection?["lists"]?.array ?? [] {
                for row in list["entries"]?.array ?? [] {
                    guard let id = row["mediaId"]?.int else { continue }
                    out[id] = AniListProgress(progress: row["progress"]?.int ?? 0, status: row["status"]?.string,
                                           total: row["media"]?["episodes"]?.int)
                }
            }
            guard collection?["hasNextChunk"]?.bool == true else { break }
            chunk += 1
        }
        return out
    }
}
