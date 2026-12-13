import Foundation

struct DebridRealDebrid: Sendable {
    let key: String
    private static let base = "https://api.real-debrid.com/rest/1.0"
    private static let premiumWords = StreamRx.i(#"subscription|premium"#)
    private static let pollDelay = 0.6
    private static let pollAttempts = 18

    private func call(_ method: String = "GET", _ path: String, form: [(String, String)]? = nil) async throws -> JSONValue? {
        let r = try await DebridTransport.call(method, Self.base + path, headers: ["Authorization": "Bearer \(key)"], form: form)
        switch r.status {
        case 401, 403:
            // error_code 20: the account is not premium.
            let errorCode = r.json?["error_code"]?.int
            if errorCode == 20 || errorCode == 9 { throw DebridFailure("not-premium", status: r.status) }
            if errorCode == 34 || errorCode == 5 { throw DebridFailure("rate-limited", status: r.status) }
            throw DebridFailure(Self.premiumWords.test(r.errorText("error") ?? "") ? "not-premium" : "unauthorized", status: r.status)
        case 402: throw DebridFailure("not-premium", status: 402)
        case 429: throw DebridFailure("rate-limited", status: 429)
        case 509: throw DebridFailure("traffic-limit", status: 509)
        case 503, 504: throw DebridFailure("upstream-unavailable", status: r.status)
        case 204: return nil
        default:
            guard r.isOK else { throw DebridFailure(r.errorText("error") ?? "http-\(r.status)", status: r.status) }
            guard let json = r.json else { throw DebridFailure("parse-error", status: r.status) }
            return json
        }
    }

    func account() async throws -> DebridAccount {
        let user = try await call("GET", "/user")
        guard user?["username"] != nil || user?["email"] != nil else { throw DebridFailure("parse-error") }
        return DebridAccount(service: .realDebrid, username: user?["username"]?.string, email: user?["email"]?.string,
                             premium: (user?["premium"]?.double ?? 0) > 0,
                             premiumUntil: DebridTransport.date(iso: user?["expiration"]?.string))
    }

    private struct File {
        var id: Int
        var path: String
        var bytes: Int64
        var selected: Bool
    }

    private func files(_ info: JSONValue?) -> [File] {
        (info?["files"]?.array ?? []).compactMap { f in
            guard let id = f["id"]?.int else { return nil }
            return File(id: id, path: f["path"]?.string ?? "", bytes: Int64(f["bytes"]?.double ?? 0), selected: f["selected"]?.int == 1)
        }
    }

    private func remove(_ id: String) async {
        // Runs after cancellation too, so the user's account is not left with a half-added torrent.
        _ = await Task.detached { try? await call("DELETE", "/torrents/delete/\(id)") }.value
    }

    func link(_ request: DebridFileRequest) async throws -> DebridLink {
        let added = try await call("POST", "/torrents/addMagnet", form: [("magnet", request.magnet)])
        guard let id = added?["id"]?.string, !id.isEmpty else { throw DebridFailure("magnet-error") }

        var chosenFileID: Int?
        var info: JSONValue?
        do {
            var selected = false
            var ready = false
            for _ in 0..<Self.pollAttempts {
                try Task.checkCancellation()
                info = try await call("GET", "/torrents/info/\(id)")
                let status = info?["status"]?.string ?? ""
                if status == "magnet_error" { throw DebridFailure("magnet-error") }
                if (status == "magnet_conversion" || status == "waiting_files_selection") && !selected {
                    let listing = files(info)
                    // The listing is empty until the magnet's metadata arrives.
                    if !listing.isEmpty {
                        let index = try request.pick(listing.map { StreamFilePicker.Entry(id: String($0.id), path: $0.path, size: $0.bytes) })
                        chosenFileID = listing[index].id
                        _ = try await call("POST", "/torrents/selectFiles/\(id)", form: [("files", String(listing[index].id))])
                        selected = true
                    }
                    try await DebridTransport.pause(Self.pollDelay)
                    continue
                }
                if status == "downloaded" { ready = true; break }
                if status == "downloading" || status == "queued" { throw DebridFailure("not-cached") }
                if status == "error" || status == "virus" || status == "dead" { throw DebridFailure(status) }
                try await DebridTransport.pause(Self.pollDelay)
            }
            if !ready { throw DebridFailure("timeout") }
        } catch {
            await remove(id)
            throw error
        }

        let listing = files(info)
        let links = (info?["links"]?.array ?? []).compactMap { $0.string }
        guard !links.isEmpty else { throw DebridFailure("link-failure") }
        // Links are listed for the selected files only, in file order.
        var chosen = chosenFileID
        if chosen == nil {
            // The torrent was ready before a file was selected: check the selected files instead of trusting the first.
            let pool = listing.contains(where: \.selected) ? listing.filter(\.selected) : listing
            let index = try request.pick(pool.map { StreamFilePicker.Entry(id: String($0.id), path: $0.path, size: $0.bytes) })
            chosen = pool[index].id
        }
        // Never fall back to the first link: that could be another episode.
        guard let offset = listing.filter(\.selected).firstIndex(where: { $0.id == chosen }) else { throw DebridFailure("link-failure") }
        guard offset < links.count else { throw DebridFailure("link-failure") }

        let unrestricted: JSONValue?
        do {
            unrestricted = try await call("POST", "/unrestrict/link", form: [("link", links[offset])])
        } catch let failure as DebridFailure {
            throw failure.isAccountProblem ? failure : DebridFailure("link-failure", status: failure.status)
        }
        guard let url = unrestricted?["download"]?.url else { throw DebridFailure("link-failure") }
        return DebridLink(url: url, filename: unrestricted?["filename"]?.string,
                          filesize: unrestricted?["filesize"]?.double.map { Int64($0) })
    }
}
