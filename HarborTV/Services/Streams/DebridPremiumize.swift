import Foundation

struct DebridPremiumize: Sendable {
    let key: String
    private static let base = "https://www.premiumize.me/api"

    private func call(_ method: String = "GET", _ path: String, form: [(String, String)]? = nil) async throws -> JSONValue {
        let url = Self.base + path + (path.contains("?") ? "&" : "?") + "apikey=\(DebridTransport.encode(key))"
        let r = try await DebridTransport.call(method, url, form: form)
        if r.status == 429 { throw DebridFailure("rate-limited", status: 429) }
        if r.status == 401 || r.status == 403 { throw DebridFailure("unauthorized", status: r.status) }
        guard r.isOK else { throw DebridFailure("http-\(r.status)", status: r.status) }
        guard let body = r.json else { throw DebridFailure("parse-error", status: r.status) }
        if body["status"]?.string == "error" {
            let message = (body["message"]?.string ?? "").lowercased()
            let code: String
            switch body["code"]?.string ?? "" {
            case "authentication_failed": throw DebridFailure("unauthorized", status: r.status)
            case "permission_denied": throw DebridFailure("not-premium", status: r.status)
            case "rate_limit_reached": throw DebridFailure("rate-limited", status: r.status)
            case "account_limit_reached": throw DebridFailure("traffic-limit", status: r.status)
            default: break
            }
            if message.contains("not_logged_in") || message.contains("invalid api") || message.contains("not logged in") { code = "unauthorized" }
            else if message.contains("not_premium") || message.contains("expired") { code = "not-premium" }
            else if message.contains("rate") { code = "rate-limited" }
            else { code = "pm-error" }
            throw DebridFailure(code, status: r.status)
        }
        return body
    }

    func account() async throws -> DebridAccount {
        let info = try await call("GET", "/account/info")
        guard info["customer_id"] != nil else { throw DebridFailure("parse-error") }
        let until = info["premium_until"]?.double.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        return DebridAccount(service: .premiumize, username: info["customer_id"]?.string, email: nil,
                             premium: until.map { $0 > Date() } ?? false, premiumUntil: until)
    }

    func cached(_ batch: [String]) async throws -> Set<String> {
        let answer = try await call("GET", "/cache/check?" + DebridTransport.query(batch.map { ("items[]", $0) }))
        let flags = answer["response"]?.array ?? []
        var out: Set<String> = []
        for (index, hash) in batch.enumerated() where index < flags.count && flags[index].bool == true { out.insert(hash) }
        return out
    }

    func link(_ request: DebridFileRequest) async throws -> DebridLink {
        let direct: JSONValue
        do {
            direct = try await call("POST", "/transfer/directdl", form: [("src", request.magnet)])
        } catch let failure as DebridFailure where failure.code == "pm-error" {
            // An unexplained refusal of a torrent the cache does not hold is "not cached", not a fault.
            if let held = try? await cached([request.hash]), held.isEmpty { throw DebridFailure("not-cached") }
            throw failure
        }
        let content = direct["content"]?.array ?? []
        // Premiumize only lists files for torrents it already holds.
        if content.isEmpty { throw DebridFailure("not-cached") }
        let index = try request.pick(content.map {
            StreamFilePicker.Entry(id: nil, path: $0["path"]?.string ?? "", size: Int64($0["size"]?.double ?? 0))
        })
        let file = content[index]
        guard let url = file["link"]?.url ?? file["stream_link"]?.url else { throw DebridFailure("link-failure") }
        return DebridLink(url: url, filename: file["path"]?.string?.split(separator: "/").last.map(String.init),
                          filesize: file["size"]?.double.map { Int64($0) })
    }
}
