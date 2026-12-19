import Foundation

extension SettingKey where Value == [OwnServer] {
    /// The viewer's own book, comic and audiobook servers. Their passwords and keys are in the Keychain.
    static var ownServers: SettingKey { SettingKey("ownServers", default: []) }
}

/// The viewer's own servers: adding, changing, testing, and the clients that talk to them.
enum OwnServers {
    static var all: [OwnServer] { AppSettings.shared[.ownServers] }
    static func server(_ id: String) -> OwnServer? { all.first { $0.id == id } }
    static var withManga: [OwnServer] { all.filter(\.kind.hasManga) }
    static var withBooks: [OwnServer] { all.filter(\.kind.hasBooks) }
    static var withAudio: [OwnServer] { all.filter { $0.kind == .audiobookshelf } }

    // MARK: Clients

    private static let lock = NSLock()
    private static var clients: [OwnServer: any OwnServerFiles] = [:]

    /// The client of a saved server.
    static func client(_ id: String) -> (any OwnServerFiles)? {
        guard let server = server(id) else { return nil }
        if let held = lock.withLock({ clients[server] }) { return held }
        guard let made = client(for: server, secret: OwnServerSecrets.read(id) ?? OwnServerSecret()) else { return nil }
        return lock.withLock {
            if let held = clients[server] { return held }
            clients[server] = made
            return made
        }
    }
    static func manga(_ id: String) -> (any MangaSourceProvider)? { client(id) as? any MangaSourceProvider }
    /// A server's books, or a free library's.
    static func books(_ id: String) -> (any BookCatalog)? { FreeLibrary(serverId: id)?.catalog ?? client(id) as? any BookCatalog }
    static func audio(_ id: String) -> AudiobookshelfClient? { client(id) as? AudiobookshelfClient }

    private static func client(for server: OwnServer, secret: OwnServerSecret) -> (any OwnServerFiles)? {
        guard let base = URL(string: server.base) else { return nil }
        switch server.kind {
        case .komga: return KomgaClient(serverId: server.id, name: server.name, base: base, username: server.username, secret: secret)
        case .kavita: return KavitaClient(serverId: server.id, name: server.name, base: base, username: server.username, secret: secret)
        case .audiobookshelf: return AudiobookshelfClient(serverId: server.id, base: base, username: server.username, secret: secret)
        case .opds:
            let feed = secret.feed.flatMap { URL(string: $0) } ?? base
            return OPDSClient(serverId: server.id, name: server.name, feed: feed, username: server.username, password: secret.password)
        }
    }

    // MARK: Connecting

    /// What the form holds.
    struct Draft: Equatable, Sendable {
        var kind: OwnServerKind
        var name = ""
        var address = ""
        var username = ""
        var password = ""
        var key = ""
    }

    static func draft(_ server: OwnServer) -> Draft {
        let secret = OwnServerSecrets.read(server.id)
        return Draft(kind: server.kind, name: server.name, address: secret?.feed ?? server.base, username: server.username ?? "")
    }

    /// Finds the server, signs in and looks around. Nothing is saved. `id` is the server being changed; what was left
    /// empty keeps its old password or key.
    static func check(_ draft: Draft, changing id: String? = nil) async throws -> (server: OwnServer, secret: OwnServerSecret, message: String) {
        guard let parsed = OwnServerAddress.parse(draft.address, kind: draft.kind), !parsed.candidates.isEmpty else { throw OwnServerError.address }
        var username = (draft.username.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? parsed.user)
        var secret = OwnServerSecret(password: draft.password.nilIfEmpty ?? parsed.password, key: draft.key.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)
        if secret.key != nil { username = nil; secret.password = nil }
        else if secret.password == nil, let id, let old = OwnServerSecrets.read(id), let was = server(id) {
            // The old password only goes to the server it belongs to.
            let sameHost = URL(string: was.base)?.host?.lowercased() == parsed.candidates[0].host?.lowercased()
            if sameHost, was.username == username { (secret.password, secret.key) = (old.password, old.key) }
        }
        let usesKey = username == nil && secret.key != nil
        if draft.kind != .opds, secret.key == nil, username == nil { throw OwnServerError.plain("Enter your user name and password, or a key made on the server.") }

        // Which address it is, is found out before anything secret is sent.
        var base = parsed.candidates.count == 1 || draft.kind == .opds ? parsed.candidates[0] : nil
        if base == nil {
            for candidate in parsed.candidates {
                if await answers(draft.kind, at: candidate) { base = candidate; break }
                try Task.checkCancellation()
            }
        }
        var problem: Error = OwnServerError.unreachable
        for candidate in draft.kind == .opds ? parsed.candidates : [base ?? parsed.candidates[0]] {
            let origin = draft.kind == .opds ? OwnServerHTTP.origin(candidate) : candidate.absoluteString
            var server = OwnServer(id: "", kind: draft.kind, name: draft.name.trimmingCharacters(in: .whitespaces), base: origin, username: username, usesKey: usesKey)
            server.id = id ?? self.id(draft.kind, candidate, username)
            var held = secret
            if draft.kind == .opds { held.feed = candidate.absoluteString }
            do {
                let found: (name: String?, summary: String)
                switch client(for: server, secret: held) {
                case let c as KomgaClient: found = try await c.test()
                case let c as KavitaClient:
                    let r = try await c.test()
                    // The password isn't needed once the server has told the key.
                    if let key = r.key { held.key = key; held.password = nil }
                    found = (r.name, r.summary)
                case let c as OPDSClient: found = try await c.test()
                case let c as AudiobookshelfClient: found = try await c.test()
                default: throw OwnServerError.address
                }
                if server.name.isEmpty { server.name = (draft.kind == .opds ? found.name.map { String($0.prefix(40)) } : nil) ?? "\(draft.kind.name) on \(server.host)" }
                let who = draft.kind == .opds ? nil : found.name.map { "signed in as \($0)" }
                return (server, held, "Connected" + [who, found.summary].compactMap { $0 }.map { ", \($0)" }.joined() + ".")
            } catch let error as CancellationError { throw error }
            catch {
                // "Wrong password" says more than "nothing at the other address".
                if let e = problem as? OwnServerError, e.kind == .unreachable { problem = error }
                if (error as? OwnServerError)?.kind == .signIn { break }
            }
        }
        if (problem as? OwnServerError)?.kind == .unreachable, let first = parsed.candidates.first, let host = first.host, !OwnServerAddress.isLocal(host),
           first.scheme == "https", !draft.address.lowercased().hasPrefix("https://") {
            throw OwnServerError(kind: .unreachable, message: "Can't reach the server over a secure connection. If it has none, type http:// in front of the address. Your sign-in would then travel unprotected.")
        }
        throw problem
    }

    /// Two people of one household can each add the same server; a feed is told apart by its whole address.
    static func id(_ kind: OwnServerKind, _ address: URL, _ username: String?) -> String {
        kind == .opds ? OwnServer.makeId(kind, OwnServerHTTP.origin(address), (username ?? "") + String(BookFiles.name(for: address.absoluteString).prefix(6)))
            : OwnServer.makeId(kind, address.absoluteString, username ?? "key")
    }

    private static func answers(_ kind: OwnServerKind, at base: URL) async -> Bool {
        switch kind {
        case .komga: return await KomgaClient.answers(at: base)
        case .kavita: return await KavitaClient.answers(at: base)
        case .audiobookshelf: return await AudiobookshelfClient.answers(at: base)
        case .opds: return true
        }
    }

    /// Checks a saved server and says how it is doing.
    static func test(_ server: OwnServer) async throws -> String {
        switch client(for: server, secret: OwnServerSecrets.read(server.id) ?? OwnServerSecret()) {
        case let c as KomgaClient: return "Working: \(try await c.test().summary)."
        case let c as KavitaClient: return "Working: \(try await c.test().summary)."
        case let c as OPDSClient: return "Working: \(try await c.test().summary)."
        case let c as AudiobookshelfClient: return "Working: \(try await c.test().summary)."
        default: throw OwnServerError.address
        }
    }

    // MARK: Saving

    static func save(_ server: OwnServer, secret: OwnServerSecret) throws {
        guard OwnServerSecrets.write(secret, for: server.id) else { throw OwnServerError.plain("The password could not be stored safely on this Apple TV, so the server was not added.") }
        var list = all
        if let at = list.firstIndex(where: { $0.id == server.id }) { list[at] = server } else { list.append(server) }
        AppSettings.shared[.ownServers] = list
        changed()
    }

    static func remove(_ id: String) {
        AppSettings.shared[.ownServers] = all.filter { $0.id != id }
        OwnServerSecrets.delete(id)
        changed()
    }

    private static func changed() {
        lock.withLock { clients = [:] }
        MangaCatalog.sourcesChanged()
    }
}

/// Passwords and keys, one Keychain item per profile and server. They never leave this device on their own.
enum OwnServerSecrets {
    private static let service = "harbor.own-servers"
    private static let lock = NSLock()
    private static var held: [String: OwnServerSecret] = [:]

    private static func account(_ id: String) -> String { "\(AppSettings.shared.activeProfileID)/\(id)" }
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read(_ id: String) -> OwnServerSecret? {
        let account = account(id)
        if let hit = lock.withLock({ held[account] }) { return hit }
        var result: CFTypeRef?
        guard SecItemCopyMatching(query(account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let secret = try? JSONDecoder().decode(OwnServerSecret.self, from: data) else { return nil }
        lock.withLock { held[account] = secret }
        return secret
    }

    static func write(_ secret: OwnServerSecret, for id: String) -> Bool {
        let account = account(id)
        guard let data = try? JSONEncoder().encode(secret) else { return false }
        SecItemDelete(query(account) as CFDictionary)
        let added = SecItemAdd(query(account).merging([kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil) == errSecSuccess
        lock.withLock { held[account] = added ? secret : nil }
        return added
    }

    static func delete(_ id: String) {
        let account = account(id)
        SecItemDelete(query(account) as CFDictionary)
        lock.withLock { held[account] = nil }
    }
}

extension OwnServerImage {
    /// The picture behind an "own://" address.
    static func data(_ url: URL) async -> Data? {
        guard let place = parse(url), let client = OwnServers.client(place.serverId) else { return nil }
        return try? await client.file(place.path)
    }
}

extension OwnServer {
    var mangaSource: MangaSource { MangaSource(id: id, name: name, kind: .ownServer(kind), detail: "\(kind.name) · \(host)") }
}
