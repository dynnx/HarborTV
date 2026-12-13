import Foundation

/// Trakt REST access: request signing, the one-shot 401 refresh and the one-shot 429 retry.
/// Tokens are exchanged through Harbor's proxy, exactly as the desktop app does (it holds the client secret).
enum TraktAPI {
    static let base = "https://api.trakt.tv"
    static let apiVersion = "2"
    static let clientID = "wL17DxIVWSRSKgCXLJGnRvwT2c8vUcqUtxSo5u4Mt7Q"
    static let tokenProxy = "https://harborcommunity.site/api/trakt/token"
    static let deviceTokenProxy = "https://harborcommunity.site/api/trakt/device-token"

    struct Failure: LocalizedError {
        var status: Int
        var body: String
        var retryAt: Date?
        var errorDescription: String? { "Trakt answered \(status)" }
    }

    // MARK: Session storage

    static var session: TraktSession? {
        let stored = AppSettings.shared[.traktSession]
        return stored.isConnected ? stored : nil
    }

    static func store(_ session: TraktSession?) {
        AppSettings.shared[.traktSession] = session ?? .none
        NotificationCenter.default.post(name: .harborTrackersChanged, object: nil)
    }

    // MARK: Requests

    private static func headers(authed: Bool) -> [String: String] {
        var out = ["Content-Type": "application/json", "trakt-api-version": apiVersion, "trakt-api-key": clientID]
        if authed, let session { out["Authorization"] = "Bearer \(session.accessToken)" }
        return out
    }

    private static func send(_ path: String, method: String, body: [String: Any]?, authed: Bool) async throws -> IntegrationResponse {
        try await IntegrationHTTP.request(base + path, method: method, headers: headers(authed: authed), body: body)
    }

    /// Performs a request and returns the answer with its headers (pagination, Retry-After). Throws `Failure` on an error status.
    static func response(_ path: String, method: String = "GET", body: [String: Any]? = nil, authed: Bool = true) async throws -> IntegrationResponse {
        let profile = AppSettings.shared.activeProfileID
        let owner = authed ? session : nil
        // A write started for one account must not finish on another after a profile switch or a new sign-in.
        func assertCurrent() throws {
            guard authed, let owner else { return }
            guard AppSettings.shared.activeProfileID == profile, let current = session,
                  owner.username != nil ? current.username == owner.username : current.refreshToken == owner.refreshToken || current.createdAt >= owner.createdAt
            else { throw Failure(status: 0, body: "Trakt account changed") }
        }
        var answer = try await send(path, method: method, body: body, authed: authed)
        if answer.status == 401, authed {
            try assertCurrent()
            if await TraktRefresher.shared.refresh() != nil {
                try assertCurrent()
                answer = try await send(path, method: method, body: body, authed: authed)
            }
        }
        if answer.status == 429 {
            try await Task.sleep(nanoseconds: UInt64(IntegrationHTTP.retryDelay(answer.headers["retry-after"]) * 1_000_000_000))
            try assertCurrent()
            answer = try await send(path, method: method, body: body, authed: authed)
        }
        guard answer.isOK else {
            throw Failure(status: answer.status, body: String(answer.text.prefix(200)), retryAt: IntegrationHTTP.retryAt(answer.headers["retry-after"]))
        }
        return answer
    }

    static func json(_ path: String, method: String = "GET", body: [String: Any]? = nil, authed: Bool = true) async throws -> JSONValue {
        try await response(path, method: method, body: body, authed: authed).json
    }

    /// A list endpoint that answers `[]` when it fails, as upstream's readers do.
    static func list(_ path: String, authed: Bool = true) async -> [JSONValue] {
        ((try? await json(path, authed: authed))?.array) ?? []
    }

    // MARK: Device-code flow

    static func requestDeviceCode() async throws -> TraktDeviceCode {
        let answer = try await IntegrationHTTP.request(base + "/oauth/device/code", method: "POST",
                                                       headers: ["Content-Type": "application/json"], body: ["client_id": clientID])
        guard answer.isOK else { throw Failure(status: answer.status, body: "device-code request failed") }
        let json = answer.json
        guard let device = json["device_code"]?.string, let user = json["user_code"]?.string else {
            throw HTTP.Failure.decoding("Trakt device code")
        }
        return TraktDeviceCode(deviceCode: device, userCode: user,
                               verificationURL: json["verification_url"]?.string ?? "https://trakt.tv/activate",
                               expiresIn: json["expires_in"]?.double ?? 600, pollInterval: json["interval"]?.double ?? 5)
    }

    enum PollResult {
        case authorized(TraktSession), pending, slowDown, expired, denied, failed(String)
    }

    static func pollDeviceToken(_ deviceCode: String) async -> PollResult {
        do {
            let answer = try await IntegrationHTTP.request(deviceTokenProxy, method: "POST",
                                                           headers: ["Content-Type": "application/json"], body: ["code": deviceCode])
            switch answer.status {
            case 200:
                guard let session = sessionFromToken(answer.json, username: nil) else { return .failed("Unexpected token response") }
                return .authorized(session)
            case 400: return .pending
            case 429: return .slowDown
            case 410: return .expired
            case 418: return .denied
            default: return .failed("HTTP \(answer.status)")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func sessionFromToken(_ json: JSONValue, username: String?) -> TraktSession? {
        guard let access = json["access_token"]?.string, let refresh = json["refresh_token"]?.string else { return nil }
        return TraktSession(accessToken: access, refreshToken: refresh,
                            createdAt: json["created_at"]?.double ?? Date().timeIntervalSince1970,
                            expiresIn: json["expires_in"]?.double ?? 0, username: username)
    }

    static func fetchUsername(_ session: TraktSession) async -> String? {
        let headers = ["Content-Type": "application/json", "trakt-api-version": apiVersion, "trakt-api-key": clientID,
                       "Authorization": "Bearer \(session.accessToken)"]
        guard let answer = try? await IntegrationHTTP.request(base + "/users/me", headers: headers), answer.isOK else { return nil }
        return answer.json["username"]?.string
    }
}

/// Serialises token refreshes so concurrent 401s share one exchange (refresh tokens rotate on every use).
actor TraktRefresher {
    static let shared = TraktRefresher()
    private var inflight: Task<TraktSession?, Never>?

    func refresh() async -> TraktSession? {
        if let inflight { return await inflight.value }
        let task = Task { await Self.exchange() }
        inflight = task
        let result = await task.value
        inflight = nil
        return result
    }

    private static func exchange() async -> TraktSession? {
        let profile = AppSettings.shared.activeProfileID
        guard let current = TraktAPI.session else { return nil }
        // The proxy only accepts a Content-Type header.
        guard let answer = try? await IntegrationHTTP.request(
            TraktAPI.tokenProxy, method: "POST", headers: ["Content-Type": "application/json"],
            body: ["refresh_token": current.refreshToken, "grant_type": "refresh_token"]) else {
            // A transport failure says nothing about the grant, so the stored session stays.
            return nil
        }
        // The refresh belongs to the session it started with; a new sign-in or a profile switch wins.
        guard AppSettings.shared.activeProfileID == profile, TraktAPI.session == current else { return nil }
        guard answer.isOK else {
            // Only Trakt's own refusal ends the connection; a proxy hiccup or rate limit keeps the refresh token.
            if [400, 401, 403].contains(answer.status) { TraktAPI.store(nil) }
            return nil
        }
        guard let next = TraktAPI.sessionFromToken(answer.json, username: current.username) else { return nil }
        TraktAPI.store(next)
        return next
    }
}
