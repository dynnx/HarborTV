import Foundation

/// A Simkl session. Simkl access tokens do not expire; an empty token means "not connected".
struct SimklSession: Codable, Hashable {
    var accessToken: String
    var username: String?
    static let none = SimklSession(accessToken: "", username: nil)
    var isConnected: Bool { !accessToken.isEmpty }
}

/// What the TV shows while the user enters the PIN on another device.
struct SimklPin: Hashable {
    var userCode: String
    /// "https://simkl.com/pin"
    var verificationURL: String
    /// "https://simkl.com/pin/<code>", handy for a QR code.
    var deepLinkURL: String
    var expiresIn: Double
    var pollInterval: Double
}

/// Simkl REST access with upstream's pacing (110 ms between reads, 1050 ms between writes), retries and cool-downs.
actor SimklAPI {
    static let shared = SimklAPI()

    static let base = "https://api.simkl.com"
    static let clientID = "9609ef0a6051b6fdcf3290fd962fd65e0f8e969c942555410cffd37afca91997"
    static let appName = "harbor"
    static let appVersion = "1.0.4"
    static let userAgent = "Harbor/\(appVersion) (+https://harborcommunity.site)"

    struct Failure: LocalizedError {
        var status: Int
        var body: String
        var retryAt: Date?
        var errorDescription: String? { status == 0 ? body : "Simkl answered \(status)" }
    }

    private var tail: Task<Void, Never>?
    private var lastGet = Date.distantPast
    private var lastPost = Date.distantPast
    private var appCooldown: (until: Date, failure: Failure)?
    private var userCooldowns: [String: (until: Date, failure: Failure)] = [:]

    // MARK: Session storage

    nonisolated static var session: SimklSession? {
        let stored = AppSettings.shared[.simklSession]
        return stored.isConnected ? stored : nil
    }

    nonisolated static func store(_ session: SimklSession?) {
        AppSettings.shared[.simklSession] = session ?? .none
        NotificationCenter.default.post(name: .harborTrackersChanged, object: nil)
    }

    // MARK: Requests

    /// Queues one request behind the previous one. `token` overrides the stored session (used while signing in).
    func request(_ path: String, method: String = "GET", body: [String: Any]? = nil,
                 authed: Bool = true, token: String? = nil) async throws -> JSONValue {
        let usesSession = token == nil && authed
        let profile = AppSettings.shared.activeProfileID
        let owner = usesSession ? SimklAPI.session : nil
        let bearer = token ?? owner?.accessToken
        if usesSession, bearer == nil { throw Failure(status: 0, body: "no connected Simkl session") }

        let previous = tail
        let work = Task { [bearer] () throws -> JSONValue in
            await previous?.value
            func assertOwner() throws {
                guard usesSession else { return }
                guard AppSettings.shared.activeProfileID == profile, SimklAPI.session == owner else {
                    throw CancellationError()
                }
            }
            try assertOwner()
            if let blocked = self.cooldown(for: bearer) { throw blocked }
            return try await self.perform(path, method: method, body: body, bearer: bearer, usesSession: usesSession, assertOwner: assertOwner)
        }
        tail = Task { _ = try? await work.value }
        return try await work.value
    }

    private func cooldown(for token: String?) -> Failure? {
        let now = Date()
        if let app = appCooldown, app.until <= now { appCooldown = nil }
        userCooldowns = userCooldowns.filter { $0.value.until > now }
        return appCooldown?.failure ?? userCooldowns[token ?? ""]?.failure
    }

    var isBlocked: Bool { cooldown(for: SimklAPI.session?.accessToken) != nil }

    private func pace(_ method: String) async {
        let isGet = method == "GET"
        let gap: TimeInterval = isGet ? 0.110 : 1.050
        let wait = gap - Date().timeIntervalSince(isGet ? lastGet : lastPost)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        if isGet { lastGet = Date() } else { lastPost = Date() }
    }

    private func send(_ path: String, method: String, body: [String: Any]?, bearer: String?) async throws -> IntegrationResponse {
        var headers = ["simkl-api-key": SimklAPI.clientID, "User-Agent": SimklAPI.userAgent]
        if let bearer { headers["Authorization"] = "Bearer \(bearer)" }
        let extra = IntegrationHTTP.query([("client_id", SimklAPI.clientID), ("app-name", SimklAPI.appName), ("app-version", SimklAPI.appVersion)])
        let url = SimklAPI.base + path + (path.contains("?") ? "&" : "?") + extra
        // POST and PUT always carry a JSON content type, even with an empty body.
        let payload: [String: Any]? = body ?? (method == "POST" || method == "PUT" ? [:] : nil)
        return try await IntegrationHTTP.request(url, method: method, headers: headers, body: payload)
    }

    private func perform(_ path: String, method: String, body: [String: Any]?, bearer: String?,
                         usesSession: Bool, assertOwner: () throws -> Void) async throws -> JSONValue {
        var answer: IntegrationResponse
        var attempt = 0
        while true {
            try assertOwner()
            await pace(method)
            try assertOwner()
            answer = try await send(path, method: method, body: body, bearer: bearer)
            try assertOwner()
            guard [429, 500, 502, 503].contains(answer.status) else { break }
            let policy = SimklAPI.retryPolicy(status: answer.status, body: answer.text, retryAfter: answer.headers["retry-after"], attempt: attempt)
            if let scope = policy.cooldown {
                let failure = Failure(status: answer.status, body: answer.text, retryAt: Date().addingTimeInterval(policy.delay))
                if scope == .app { appCooldown = (failure.retryAt ?? Date(), failure) }
                else { userCooldowns[bearer ?? ""] = (failure.retryAt ?? Date(), failure) }
                throw failure
            }
            if attempt >= 5 { break }
            try await Task.sleep(nanoseconds: UInt64(policy.delay * 1_000_000_000))
            attempt += 1
        }
        if answer.status == 412 {
            // The client id was refused: stop hammering for a minute.
            let failure = Failure(status: 412, body: answer.text, retryAt: Date().addingTimeInterval(60))
            appCooldown = (failure.retryAt ?? Date(), failure)
            throw failure
        }
        if answer.status == 401, usesSession {
            // Only drop the session when Simkl confirms the token itself is dead.
            if let bearer, let check = try? await send("/users/settings", method: "POST", body: nil, bearer: bearer),
               check.status == 401 || check.status == 403 {
                try assertOwner()
                SimklAPI.store(nil)
            }
            throw Failure(status: 401, body: "unauthorized")
        }
        guard answer.isOK else { throw Failure(status: answer.status, body: String(answer.text.prefix(200))) }
        return answer.status == 204 ? .null : answer.json
    }

    enum CooldownScope { case app, user }

    /// Upstream `simklRetryPolicy`: quota errors start a cool-down, burst limits and 5xx back off and retry.
    nonisolated static func retryPolicy(status: Int, body: String, retryAfter: String?, attempt: Int) -> (delay: TimeInterval, cooldown: CooldownScope?) {
        let error = (try? JSONDecoder().decode(JSONValue.self, from: Data(body.utf8)))?["error"]?.string
        let serverDelay = IntegrationHTTP.retryAt(retryAfter).map { max(0, $0.timeIntervalSinceNow) }
        if status == 429, error == "user_limit_exceeded" || error == "app_limit_exceeded" {
            return (max(1, serverDelay ?? 60), error == "user_limit_exceeded" ? .user : .app)
        }
        // A burst 429 header can carry the daily reset; only quota errors use that wait.
        let baseDelay: TimeInterval = status == 429 ? 1 : Double(min(16, 1 << min(attempt, 4)))
        let delay = max(baseDelay, status == 429 ? 0 : (serverDelay ?? 0))
        if delay > 30 { return (delay, .app) }
        return (delay + Double.random(in: 0..<1), nil)
    }

    // MARK: PIN flow

    nonisolated static func requestPin() async throws -> SimklPin {
        let json = try await shared.request("/oauth/pin", authed: false)
        guard let code = json["user_code"]?.string else { throw HTTP.Failure.decoding("Simkl PIN") }
        return SimklPin(userCode: code, verificationURL: json["verification_url"]?.string ?? "https://simkl.com/pin",
                        deepLinkURL: "https://simkl.com/pin/\(code)",
                        expiresIn: json["expires_in"]?.double ?? 900, pollInterval: json["interval"]?.double ?? 5)
    }

    /// The access token once the user has entered the PIN, otherwise nil.
    nonisolated static func pollPin(_ userCode: String) async -> String? {
        guard let json = try? await shared.request("/oauth/pin/\(userCode)", authed: false),
              json["result"]?.string == "OK" else { return nil }
        return json["access_token"]?.string?.nilIfEmpty
    }
}
