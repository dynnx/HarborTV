import Foundation

/// A Stremio account as api.strem.io returns it.
struct StremioUser: Codable, Hashable {
    var id: String
    var email: String
    var fullname: String?
    var avatar: String?

    enum CodingKeys: String, CodingKey { case id = "_id", email, fullname, avatar }

    init(id: String, email: String, fullname: String? = nil, avatar: String? = nil) {
        self.id = id; self.email = email; self.fullname = fullname; self.avatar = avatar
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        email = (try? c.decode(String.self, forKey: .email)) ?? ""
        fullname = try? c.decodeIfPresent(String.self, forKey: .fullname)
        avatar = try? c.decodeIfPresent(String.self, forKey: .avatar)
    }

    var avatarURL: URL? { avatar?.nilIfEmpty.flatMap { URL(string: $0) } }
}

/// One addon of the account's addon collection. `raw` is kept verbatim so writing the collection back
/// never strips manifest fields this app does not model.
struct StremioCollectionAddon {
    var raw: JSONValue
    var transportUrl: String
    var manifest: AddonManifest?
    var flags: InstalledAddon.Flags

    init?(raw: JSONValue) {
        guard let url = raw["transportUrl"]?.string, !url.isEmpty else { return nil }
        self.raw = raw
        transportUrl = url
        manifest = raw["manifest"].flatMap { StremioManifestParsing.manifest(from: $0) }
        flags = InstalledAddon.Flags(official: raw["flags"]?["official"]?.bool, protected: raw["flags"]?["protected"]?.bool)
    }

    init(transportUrl: String, rawManifest: JSONValue, flags: InstalledAddon.Flags = .init(official: false, protected: false)) {
        self.transportUrl = transportUrl
        self.flags = flags
        manifest = StremioManifestParsing.manifest(from: rawManifest)
        raw = .object([
            "transportUrl": .string(transportUrl),
            "transportName": .string(""),
            "manifest": rawManifest,
            "flags": .object(["official": .bool(flags.official ?? false), "protected": .bool(flags.protected ?? false)]),
        ])
    }

    var installed: InstalledAddon? {
        manifest.map { InstalledAddon(transportUrl: transportUrl, manifest: $0, flags: flags) }
    }
}

/// The api.strem.io calls Harbor makes: every one is a JSON POST to `/api/<method>` answering `{ result }` or `{ error }`.
enum StremioAPI {
    static let endpoint = "https://api.strem.io/api"
    static let libraryCollection = "libraryItem"

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    struct LoginResult: Decodable {
        var authKey: String
        var user: StremioUser
    }

    private struct Envelope<Result: Decodable>: Decodable {
        var result: Result?
        var error: ErrorBody?
        struct ErrorBody: Decodable { var message: String? }

        enum CodingKeys: String, CodingKey { case result, error }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            error = try? c.decodeIfPresent(ErrorBody.self, forKey: .error)
            // An error answer has no usable result; only a success must decode strictly.
            result = error == nil ? try c.decodeIfPresent(Result.self, forKey: .result) : nil
        }
    }

    private static func envelope<Result: Decodable>(_ method: String, _ body: [String: JSONValue]) async throws -> Envelope<Result> {
        let data: Data
        do {
            data = try await HTTP.send("\(endpoint)/\(method)", json: JSONValue.object(body), timeout: 25)
        } catch let failure as HTTP.Failure {
            if let code = failure.statusCode { throw Failure(message: "stremio \(method) failed (\(code))") }
            throw failure
        }
        guard let envelope = try? JSONDecoder().decode(Envelope<Result>.self, from: data) else {
            throw Failure(message: "stremio \(method): invalid response")
        }
        if let error = envelope.error { throw Failure(message: error.message ?? "Request failed") }
        return envelope
    }

    static func call<Result: Decodable>(_ method: String, _ body: [String: JSONValue], as type: Result.Type = Result.self) async throws -> Result {
        let answer: Envelope<Result> = try await envelope(method, body)
        guard let result = answer.result else { throw Failure(message: "stremio \(method): invalid response") }
        return result
    }

    /// A call whose result carries nothing Harbor reads; only an error answer fails it.
    static func perform(_ method: String, _ body: [String: JSONValue]) async throws {
        let _: Envelope<JSONValue> = try await envelope(method, body)
    }

    // MARK: Account

    static func login(email: String, password: String) async throws -> LoginResult {
        try await call("login", ["email": .string(email), "password": .string(password), "facebook": .bool(false)])
    }

    static func getUser(authKey: String) async throws -> StremioUser {
        try await call("getUser", ["authKey": .string(authKey)])
    }

    static func logout(authKey: String) async throws {
        try await perform("logout", ["authKey": .string(authKey)])
    }

    // MARK: Addon collection

    static func addonCollectionGet(authKey: String) async throws -> [StremioCollectionAddon] {
        let result: JSONValue = try await call("addonCollectionGet", ["authKey": .string(authKey), "type": .string("user"), "update": .bool(false)])
        guard let list = result["addons"]?.array else { throw Failure(message: "stremio addonCollectionGet: invalid response") }
        return list.compactMap(StremioCollectionAddon.init(raw:))
    }

    /// Replaces the account's addon collection. Refuses an empty list, which would wipe the account.
    static func addonCollectionSet(authKey: String, addons: [StremioCollectionAddon]) async throws {
        guard !addons.isEmpty else { throw Failure(message: "Refusing to save an empty addon collection.") }
        let payload: [JSONValue] = addons.map { addon in
            .object([
                "transportUrl": .string(addon.transportUrl),
                "transportName": .string(addon.raw["transportName"]?.string ?? ""),
                "manifest": addon.raw["manifest"] ?? .null,
                "flags": addon.raw["flags"]?.object != nil ? addon.raw["flags"]! : .object(["official": .bool(false), "protected": .bool(false)]),
            ])
        }
        try await perform("addonCollectionSet", ["authKey": .string(authKey), "type": .string("user"), "addons": .array(payload)])
    }

    // MARK: Datastore (libraryItem)

    /// `[id, modified]` for every record of the collection, the cheap way to see whether anything changed.
    static func datastoreMeta(authKey: String, collection: String = libraryCollection) async throws -> [(id: String, modified: String)] {
        let rows: [[JSONValue]] = try await call("datastoreMeta", ["authKey": .string(authKey), "collection": .string(collection)])
        return rows.compactMap { row in
            guard let id = row.first?.string else { return nil }
            return (id, row.count > 1 ? (row[1].string ?? "") : "")
        }
    }

    static func datastoreGet(authKey: String, collection: String = libraryCollection, ids: [String], all: Bool) async throws -> [StremioLibraryItem] {
        let rows: [JSONValue] = try await call("datastoreGet", [
            "authKey": .string(authKey), "collection": .string(collection),
            "ids": .array(ids.map { .string($0) }), "all": .bool(all),
        ])
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        return rows.compactMap { row in
            guard let data = try? encoder.encode(row) else { return nil }
            return try? decoder.decode(StremioLibraryItem.self, from: data)
        }
    }

    static func datastorePut(authKey: String, collection: String = libraryCollection, changes: [StremioLibraryItem]) async throws {
        guard !changes.isEmpty else { return }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let payload: [JSONValue] = try changes.map { try decoder.decode(JSONValue.self, from: encoder.encode($0)) }
        try await perform("datastorePut", ["authKey": .string(authKey), "collection": .string(collection), "changes": .array(payload)])
    }

    /// The whole library: ids from `datastoreMeta`, then the records.
    static func library(authKey: String) async throws -> [StremioLibraryItem] {
        let ids = try await datastoreMeta(authKey: authKey).map(\.id)
        guard !ids.isEmpty else { return [] }
        return try await datastoreGet(authKey: authKey, ids: ids, all: true)
    }
}
