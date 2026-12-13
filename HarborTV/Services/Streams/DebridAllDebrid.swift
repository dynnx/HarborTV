import Foundation

struct DebridAllDebrid: Sendable {
    let key: String
    private static let base = "https://api.alldebrid.com/"
    private static let agent = "Harbor"
    private static let readyStatus = 4
    private static let failedStatuses = 5...15

    private func call(_ method: String = "GET", _ path: String, form: [(String, String)]? = nil, version: String = "v4") async throws -> JSONValue? {
        let url = Self.base + version + path + (path.contains("?") ? "&" : "?") + "agent=\(Self.agent)"
        let r = try await DebridTransport.call(method, url, headers: ["Authorization": "Bearer \(key)"], form: form)
        if r.status == 429 { throw DebridFailure("rate-limited", status: 429) }
        if r.status == 401 || r.status == 403 { throw DebridFailure("unauthorized", status: r.status) }
        guard r.isOK else { throw DebridFailure("http-\(r.status)", status: r.status) }
        guard let body = r.json else { throw DebridFailure("parse-error", status: r.status) }
        guard body["status"]?.string == "success" else {
            throw DebridFailure(Self.code(body["error"]?["code"]?.string), status: r.status)
        }
        return body["data"]
    }

    private static func code(_ raw: String?) -> String {
        guard let raw else { return "ad-error" }
        if raw.hasPrefix("AUTH_") { return raw == "AUTH_USER_BANNED" || raw == "AUTH_BLOCKED" ? raw : "unauthorized" }
        if ["MUST_BE_PREMIUM", "MAGNET_MUST_BE_PREMIUM", "FREE_TRIAL_LIMIT_REACHED"].contains(raw) { return "not-premium" }
        return raw
    }

    func account() async throws -> DebridAccount {
        let user = try await call("GET", "/user")?["user"]
        guard user?.object != nil else { throw DebridFailure("parse-error") }
        return DebridAccount(service: .allDebrid, username: user?["username"]?.string, email: user?["email"]?.string,
                             premium: user?["isPremium"]?.bool == true,
                             premiumUntil: user?["premiumUntil"]?.double.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil })
    }

    func cached(_ batch: [String]) async throws -> Set<String> {
        let data = try await call("POST", "/magnet/instant", form: batch.map { ("magnets[]", $0) })
        var out: Set<String> = []
        for magnet in data?["magnets"]?.array ?? [] where magnet["instant"]?.bool == true {
            if let hash = magnet["hash"]?.string { out.insert(hash.lowercased()) }
        }
        return out
    }

    private struct Row { var path: String; var size: Int64; var link: String }

    /// Flattens AllDebrid's file tree (`n` name, `s` size, `l` link, `e` children).
    private static func flatten(_ tree: JSONValue?, _ prefix: String = "") -> [Row] {
        var out: [Row] = []
        for node in tree?.array ?? [] {
            let path = prefix + (node["n"]?.string ?? "")
            if let children = node["e"] { out += flatten(children, path + "/") }
            else if let link = node["l"]?.string, !link.isEmpty { out.append(Row(path: path, size: Int64(node["s"]?.double ?? 0), link: link)) }
        }
        return out
    }

    func link(_ request: DebridFileRequest) async throws -> DebridLink {
        let added = try await call("POST", "/magnet/upload", form: [("magnets[]", request.magnet)])
        guard let first = added?["magnets"]?[0] else { throw DebridFailure("no-result") }
        if let error = first["error"] {
            let raw = error["code"]?.string ?? "magnet-error"
            throw DebridFailure(raw.contains("PREMIUM") ? "not-premium" : Self.code(raw))
        }
        guard let id = first["id"]?.string else { throw DebridFailure("no-result") }
        let readyAtUpload = first["ready"]?.bool ?? false

        var rows: [Row] = []
        var ready = false
        var fresh = false
        do {
            for attempt in 0..<6 {
                try Task.checkCancellation()
                // v4 magnet/status is deprecated; v4.1 is POST and carries the file tree for a single id.
                let status = try await call("POST", "/magnet/status", form: [("id", id)], version: "v4.1")
                // The answer is one object or a list; never resolve another magnet's files.
                let magnets = status?["magnets"]?.array ?? [status?["magnets"]].compactMap { $0 }
                if let entry = magnets.first(where: { $0["id"]?.string == id }) {
                    let code = entry["statusCode"]?.int ?? -1
                    if code == Self.readyStatus {
                        ready = true
                        rows = Self.flatten(entry["files"])
                        if rows.isEmpty {
                            // The deprecated v4 shape: a flat `links` list.
                            rows = (entry["links"]?.array ?? []).compactMap { l in
                                guard let link = l["link"]?.string else { return nil }
                                return Row(path: l["filename"]?.string ?? "", size: Int64(l["size"]?.double ?? 0), link: link)
                            }
                        }
                        break
                    }
                    if Self.failedStatuses.contains(code) { throw DebridFailure("status-\(code)") }
                    // Nothing downloaded yet: this call started it, so it can be removed again.
                    fresh = (entry["downloaded"]?.double ?? 0) <= 0
                    if !readyAtUpload || attempt >= 3 { throw DebridFailure("not-cached") }
                }
                try await DebridTransport.pause(1.5)
            }
            if !ready { throw DebridFailure("not-cached") }
        } catch {
            // Don't leave a magnet this call started downloading on the account.
            if !readyAtUpload, fresh { await remove(id) }
            throw error
        }
        if rows.isEmpty {
            let listed = try await call("POST", "/magnet/files", form: [("id[]", id)])
            if let entry = (listed?["magnets"]?.array ?? []).first(where: { $0["id"]?.string == id }) { rows = Self.flatten(entry["files"]) }
        }
        let index = try request.pick(rows.map { StreamFilePicker.Entry(id: nil, path: $0.path, size: $0.size) })
        let chosen = rows[index]

        var unlocked: JSONValue?
        do {
            unlocked = try await call("POST", "/link/unlock", form: [("link", chosen.link)])
            if let delayed = unlocked?["delayed"]?.int, delayed > 0 { unlocked = try await settle(delayed) }
        } catch let failure as DebridFailure {
            throw failure.isAccountProblem ? failure : DebridFailure("link-failure", status: failure.status)
        }
        guard let url = unlocked?["link"]?.url else { throw DebridFailure("link-failure") }
        return DebridLink(url: url, filename: unlocked?["filename"]?.string ?? chosen.path.split(separator: "/").last.map(String.init),
                          filesize: unlocked?["filesize"]?.double.map { Int64($0) } ?? (chosen.size > 0 ? chosen.size : nil))
    }

    private func remove(_ id: String) async {
        _ = await Task.detached { try? await call("POST", "/magnet/delete", form: [("id", id)]) }.value
    }

    private func settle(_ delayedID: Int) async throws -> JSONValue? {
        for _ in 0..<12 {
            try await DebridTransport.pause(2.5)
            let r = try await call("POST", "/link/delayed", form: [("id", String(delayedID))])
            if r?["status"]?.int == 2 { return r }
            if r?["status"]?.int == 3 { throw DebridFailure("delayed-error") }
        }
        throw DebridFailure("timeout")
    }
}
