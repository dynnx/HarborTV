import Foundation

struct DebridTorBox: Sendable {
    let key: String
    private static let base = "https://api.torbox.app/v1/api"

    private func call(_ method: String = "GET", _ path: String, form: [(String, String)]? = nil, json: JSONValue? = nil) async throws -> JSONValue? {
        let r = try await DebridTransport.call(method, Self.base + path, headers: ["Authorization": "Bearer \(key)"], form: form, json: json)
        // TorBox names the reason in `error`; several reasons share one HTTP status.
        switch r.errorText("error") ?? "" {
        case "DOWNLOAD_NOT_CACHED": throw DebridFailure("not-cached", status: r.status)
        case "PLAN_RESTRICTED_FEATURE", "UPGRADE_REQUIRED": throw DebridFailure("not-premium", status: r.status)
        case "DAILY_BANDWIDTH_LIMIT_EXCEEDED": throw DebridFailure("traffic-limit", status: r.status)
        case "BAD_TOKEN", "NO_AUTH", "AUTH_ERROR": throw DebridFailure("unauthorized", status: r.status)
        case "RATE_LIMIT_EXCEEDED": throw DebridFailure("rate-limited", status: r.status)
        // Account limits also answer 429, but waiting a moment does not lift them.
        case "ACTIVE_LIMIT", "MONTHLY_LIMIT", "COOLDOWN_LIMIT", "DOWNLOAD_LIMIT_REACHED":
            throw DebridFailure("TorBox: " + (r.errorText("detail") ?? "account limit reached"), status: r.status)
        default: break
        }
        switch r.status {
        case 401, 403: throw DebridFailure("unauthorized", status: r.status)
        case 402: throw DebridFailure("not-premium", status: 402)
        case 429: throw DebridFailure("rate-limited", status: 429)
        default:
            guard r.isOK else { throw DebridFailure(r.errorText("error", "detail") ?? "http-\(r.status)", status: r.status) }
            guard let body = r.json else { throw DebridFailure("parse-error", status: r.status) }
            return body["data"]
        }
    }

    func account() async throws -> DebridAccount {
        let user = try await call("GET", "/user/me")
        guard user?.object != nil else { throw DebridFailure("parse-error") }
        return DebridAccount(service: .torBox, username: user?["customer"]?.string ?? user?["email"]?.string,
                             email: user?["email"]?.string, premium: (user?["plan"]?.double ?? 0) > 0,
                             premiumUntil: DebridTransport.date(iso: user?["premium_expires_at"]?.string))
    }

    func cached(_ batch: [String]) async throws -> Set<String> {
        let query = DebridTransport.query(batch.map { ("hash", $0) } + [("format", "object"), ("list_files", "false")])
        let data = try await call("GET", "/torrents/checkcached?\(query)")
        let requested = Set(batch)
        var out: Set<String> = []
        func tag(_ hash: String) { if requested.contains(hash.lowercased()) { out.insert(hash.lowercased()) } }
        if let object = data?.object {
            for (hash, value) in object {
                switch value {
                case .null, .bool(false): continue
                case .object: tag(value["hash"]?.string ?? hash)
                default: tag(hash)
                }
            }
        } else {
            for item in data?.array ?? [] { if let hash = item["hash"]?.string { tag(hash) } }
        }
        return out
    }

    private static func isReady(_ t: JSONValue?) -> Bool {
        t?["download_finished"]?.bool == true || t?["download_present"]?.bool == true
    }
    private static func isBroken(_ t: JSONValue?) -> Bool {
        let state = (t?["download_state"]?.string ?? "").lowercased()
        return state == "error" || state == "missingfiles" || state.hasPrefix("stalled")
    }
    private static func rank(_ t: JSONValue) -> Int { isReady(t) ? 2 : isBroken(t) ? 0 : 1 }

    func link(_ request: DebridFileRequest) async throws -> DebridLink {
        // Adding a torrent the account already holds creates a duplicate, so look first.
        let existing = ((try? await call("GET", "/torrents/mylist?bypass_cache=true"))?.array ?? [])
            .filter { ($0["hash"]?.string ?? "").lowercased() == request.hash }
            .sorted { a, b in
                if Self.rank(a) != Self.rank(b) { return Self.rank(a) > Self.rank(b) }
                return (a["progress"]?.double ?? 0) > (b["progress"]?.double ?? 0)
            }
        if let keep = existing.first, let id = keep["id"]?.int {
            if Self.rank(keep) == 0 {
                // A failed copy blocks a fresh attempt.
                for broken in existing.prefix(15) {
                    guard let brokenID = broken["id"]?.int else { continue }
                    _ = try? await call("POST", "/torrents/controltorrent",
                                        json: .object(["torrent_id": .number(Double(brokenID)), "operation": .string("delete")]))
                }
            } else if Self.rank(keep) == 1 {
                // The account is still downloading it; adding it again would only duplicate it.
                throw DebridFailure("still-downloading")
            } else if let link = try await finish(id, request, bailOnMissing: true) {
                return link
            }
        }

        let created = try await call("POST", "/torrents/createtorrent",
                                     form: [("magnet", request.magnet), ("allow_zip", "false"), ("as_queued", "false"),
                                            // Never start a download on the account: an uncached torrent is refused instead.
                                            ("add_only_if_cached", "true")])
        // A queued id is not a torrent id: the torrent is waiting, so it is not cached.
        guard let id = created?["torrent_id"]?.int else { throw DebridFailure(created?["queued_id"] != nil ? "not-cached" : "no-id") }
        do {
            guard let link = try await finish(id, request, bailOnMissing: false) else { throw DebridFailure("still-downloading") }
            return link
        } catch let failure as DebridFailure where failure.isNotCached {
            // This call added it and it is not ready: take it off the account again.
            _ = await Task.detached { try? await call("POST", "/torrents/controltorrent",
                                                      json: .object(["torrent_id": .number(Double(id)), "operation": .string("delete")])) }.value
            throw failure
        }
    }

    /// Waits for the torrent to be present and asks for the file's link. Nil when the torrent vanished from the account.
    private func finish(_ id: Int, _ request: DebridFileRequest, bailOnMissing: Bool) async throws -> DebridLink? {
        var info: JSONValue?
        for attempt in 0..<30 {
            try Task.checkCancellation()
            let listed = try await call("GET", "/torrents/mylist?id=\(id)&bypass_cache=true")
            info = listed?.object != nil ? listed : nil
            // Never play another torrent's files.
            if let other = info?["hash"]?.string, !other.isEmpty, other.lowercased() != request.hash { throw DebridFailure("link-failure") }
            if info == nil {
                if bailOnMissing && attempt >= 1 { return nil }
            } else {
                if Self.isReady(info) { break }
                if Self.isBroken(info) { throw DebridFailure((info?["download_state"]?.string ?? "").lowercased().hasPrefix("stalled") ? "stalled" : "error") }
            }
            try await DebridTransport.pause(1)
        }
        guard Self.isReady(info) else { throw DebridFailure("still-downloading") }

        let files = info?["files"]?.array ?? []
        let index = try request.pick(files.map {
            StreamFilePicker.Entry(id: $0["id"]?.string, path: $0["name"]?.string ?? $0["short_name"]?.string ?? "",
                                   size: Int64($0["size"]?.double ?? 0))
        })
        guard let fileID = files[index]["id"]?.int else { throw DebridFailure("link-failure") }
        let query = DebridTransport.query([("token", key), ("torrent_id", String(id)), ("file_id", String(fileID)), ("zip_link", "false")])
        let data: JSONValue?
        do {
            data = try await call("GET", "/torrents/requestdl?\(query)")
        } catch let failure as DebridFailure {
            throw failure.isAccountProblem ? failure : DebridFailure("link-failure", status: failure.status)
        }
        guard case .string(let text)? = data, let url = URL(string: text) else { throw DebridFailure("link-failure") }
        return DebridLink(url: url, filename: files[index]["name"]?.string, filesize: files[index]["size"]?.double.map { Int64($0) })
    }
}
