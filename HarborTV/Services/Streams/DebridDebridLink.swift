import Foundation

struct DebridDebridLink: Sendable {
    let key: String
    private static let base = "https://debrid-link.com/api/v2"
    private static let premiumWords = StreamRx.i(#"subscription|premium"#)

    private func call(_ method: String = "GET", _ path: String, form: [(String, String)]? = nil) async throws -> JSONValue? {
        let r = try await DebridTransport.call(method, Self.base + path, headers: ["Authorization": "Bearer \(key)"], form: form)
        let message = r.errorText("error", "message") ?? ""
        if message == "floodDetected" { throw DebridFailure("rate-limited", status: r.status) }
        if message == "notDebrid" { throw DebridFailure("not-premium", status: r.status) }
        switch r.status {
        case 401, 403: throw DebridFailure(Self.premiumWords.test(message) ? "not-premium" : "unauthorized", status: r.status)
        case 402: throw DebridFailure("not-premium", status: 402)
        case 429: throw DebridFailure("rate-limited", status: 429)
        case 503, 504: throw DebridFailure("upstream-unavailable", status: r.status)
        case 204: return nil
        default:
            guard r.isOK else {
                if Self.premiumWords.test(message) { throw DebridFailure("not-premium", status: r.status) }
                throw DebridFailure(r.errorText("error") ?? "http-\(r.status)", status: r.status)
            }
            guard let json = r.json else { throw DebridFailure("parse-error", status: r.status) }
            return json["value"]
        }
    }

    func account() async throws -> DebridAccount {
        let user = try await call("GET", "/account/infos")
        guard user?.object != nil else { throw DebridFailure("parse-error") }
        let left = user?["premiumLeft"]?.double
        return DebridAccount(service: .debridLink, username: user?["username"]?.string, email: user?["email"]?.string,
                             premium: (user?["accountType"]?.double ?? 0) > 0 || (left ?? 0) > 0,
                             premiumUntil: left.flatMap { $0 > 0 ? Date(timeIntervalSinceNow: $0) : nil })
    }

    func cached(_ batch: [String]) async throws -> Set<String> {
        let value = try await call("GET", "/seedbox/cached?url=\(DebridTransport.encode(batch.joined(separator: ",")))")
        return Set(batch.filter { value?[$0]?.object != nil })
    }

    private func remove(_ id: String) async {
        _ = await Task.detached { try? await call("DELETE", "/seedbox/\(DebridTransport.encode(id))/remove") }.value
    }

    private static func isDone(_ info: JSONValue?) -> Bool {
        info?["status"]?.int == 100 || info?["downloadPercent"]?.double == 100
    }

    func link(_ request: DebridFileRequest) async throws -> DebridLink {
        var info = try await call("POST", "/seedbox/add", form: [("url", request.magnet), ("async", "true")])
        guard let id = info?["id"]?.string, !id.isEmpty else { throw DebridFailure("no-id") }
        do {
            for attempt in 0..<24 {
                try Task.checkCancellation()
                let listed = try await call("GET", "/seedbox/list?ids=\(DebridTransport.encode(id))")
                info = listed?.array != nil ? listed?[0] : listed
                if info != nil {
                    if Self.isDone(info) { break }
                    // A torrent the seedbox already holds is complete at once; one still fetching is not cached.
                    if attempt >= 3 { throw DebridFailure("not-cached") }
                }
                try await DebridTransport.pause(0.8)
            }
            // Still downloading after the wait: the seedbox does not have it, so don't leave it queued.
            if !Self.isDone(info) { throw DebridFailure("not-cached") }
        } catch {
            await remove(id)
            throw error
        }
        let files = info?["files"]?.array ?? []
        let index = try request.pick(files.map {
            StreamFilePicker.Entry(id: $0["id"]?.string, path: $0["name"]?.string ?? "", size: Int64($0["size"]?.double ?? 0))
        })
        guard let url = files[index]["downloadUrl"]?.url else { throw DebridFailure("link-failure") }
        return DebridLink(url: url, filename: files[index]["name"]?.string, filesize: files[index]["size"]?.double.map { Int64($0) })
    }
}
