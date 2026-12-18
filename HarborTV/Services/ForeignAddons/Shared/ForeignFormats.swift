import Foundation
import JavaScriptCore

/// Any JSON value, kept as it is.
enum ForeignJSON: Codable, Hashable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([ForeignJSON]), object([String: ForeignJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([ForeignJSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: ForeignJSON].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): if let i = Int64(exactly: v) { try c.encode(i) } else { try c.encode(v.isFinite ? v : 0) }
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    static func parse(_ data: Data) -> ForeignJSON? { try? JSONDecoder().decode(ForeignJSON.self, from: data) }
    static func text(_ v: String?) -> ForeignJSON { v.map(ForeignJSON.string) ?? .null }
    static func number(_ v: Int?) -> ForeignJSON { v.map { .number(Double($0)) } ?? .null }

    subscript(_ key: String) -> ForeignJSON? { if case .object(let o) = self { o[key] } else { nil } }
    var array: [ForeignJSON] { if case .array(let a) = self { a } else { [] } }
    var object: [String: ForeignJSON] { if case .object(let o) = self { o } else { [:] } }
    /// Words, numbers and switches as text. Nil when empty.
    var text: String? {
        switch self {
        case .string(let s): s.isEmpty ? nil : s
        case .number(let n): Int64(exactly: n).map { String($0) } ?? String(n)
        case .bool(let b): b ? "true" : "false"
        default: nil
        }
    }
    var number: Double? {
        switch self {
        case .number(let n): n
        case .string(let s): Double(s.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }
    var isTrue: Bool { self == .bool(true) || self == .string("true") }
    var json: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null" }
}

/// One of an add-on's own settings.
struct ForeignField: Codable, Hashable, Identifiable, Sendable {
    struct Option: Codable, Hashable, Sendable { var value: String; var label: String }
    enum Kind: String, Codable, Sendable { case text, select, toggle }

    var key: String
    var label: String
    var type: Kind
    var defaultValue: ForeignJSON
    var options: [Option]?
    var isPassword: Bool?
    var description: String?
    var id: String { key }
    var isSecret: Bool { isPassword == true }

    init?(_ json: ForeignJSON) {
        guard let key = json["key"]?.text else { return nil }
        self.key = key
        label = json["label"]?.text ?? key
        defaultValue = json["defaultValue"] ?? json["default"] ?? .string("")
        let choices = (json["options"]?.array ?? []).compactMap { o in (o["value"] ?? o).text.map { Option(value: $0, label: o["label"]?.text ?? $0) } }
        options = choices.isEmpty ? nil : choices
        // Scrapers name the kinds in their own ways.
        switch json["type"]?.text?.lowercased() {
        case "toggle", "switch", "boolean", "checkbox": type = .toggle
        case "select" where !choices.isEmpty: type = .select
        default: type = choices.isEmpty ? .text : .select
        }
        isPassword = json["isPassword"]?.isTrue == true || json["type"]?.text?.lowercased() == "password" ? true : nil
        description = json["description"]?.text
    }
}

/// An add-on as a list or its own manifest describes it.
struct ForeignEntry: Codable, Hashable, Sendable {
    var format: String
    var id: String
    var name: String
    var version: String
    var manifestUrl: String?
    var codeUrl: String?
    /// Only while it is being added: the code is kept in a file of its own.
    var code: String?
    var codeLanguage: String?
    var icon: String?
    var description: String?
    var author: String?
    var lang: [String]
    var types: [String]
    var animeOnly: Bool
    var nsfw: Bool
    var fields: [ForeignJSON]
    var requiresConfig: Bool?
    var module: ForeignJSON?
    /// Why it can't run here.
    var problem: String?

    var kind: ForeignKind? { ForeignKind(format: format) }
    /// The same add-on in another list, or a later version, has the same one.
    var key: String {
        // Ids are whatever their author wrote. The hash keeps two of them apart that read the same once cleaned.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in (format + "\n" + id).utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let word = String(id.lowercased().unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) }.prefix(24).map(Character.init))
        return "fx-\(format)-\(word)-\(String(hash, radix: 36))"
    }
}

/// What an add-on brings.
enum ForeignKind: String, Codable, CaseIterable, Sendable {
    case streams, manga, novels
    init?(format: String) {
        switch format {
        case "nuvio", "seanime-stream", "seanime-torrent", "sora": self = .streams
        case "mangayomi", "aidoku": self = .manga
        case "lnreader", "harbor-ebook": self = .novels
        default: return nil
        }
    }
}

/// An add-on the person added.
struct ForeignAddon: Codable, Hashable, Identifiable, Sendable {
    /// Failures in a row after which it is left alone until the person says otherwise.
    static let patience = 3

    var entry: ForeignEntry
    /// The list it was chosen from.
    var listUrl: String?
    var fields: [ForeignField]
    /// What the person changed, passwords left out.
    var values: [String: ForeignJSON] = [:]
    var isOn = true
    /// A newer version its list offers.
    var update: String?
    var failures = 0
    var lastProblem: String?

    var id: String { entry.key }
    var kind: ForeignKind { entry.kind ?? .streams }
    var isPaused: Bool { failures >= Self.patience }
    /// Where a newer version would be listed.
    var home: String? { entry.manifestUrl ?? listUrl }

    func value(_ field: ForeignField, secrets: [String: String]) -> ForeignJSON {
        field.isSecret ? secrets[field.key].map(ForeignJSON.string) ?? field.defaultValue : values[field.key] ?? field.defaultValue
    }
    func needsSetup(secrets: [String: String]) -> Bool {
        entry.requiresConfig == true && fields.contains { $0.type != .toggle && (value($0, secrets: secrets).text ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// The `meta` that `HarborFormats.compose` reads.
    func meta(secrets: [String: String]) -> ForeignJSON {
        var meta: [String: ForeignJSON] = entry.format == "mangayomi" ? entry.module?.object ?? [:] : [:]
        meta["id"] = .string(entry.id)
        meta["name"] = .string(entry.name)
        meta["version"] = .string(entry.version)
        meta["isNsfw"] = .bool(entry.nsfw)
        meta["codeLanguage"] = .string(entry.codeLanguage ?? "javascript")
        meta["fields"] = .array(entry.fields)
        meta["requiresConfig"] = .bool(entry.requiresConfig == true)
        // An LNReader list gives the site as the description.
        if entry.format == "lnreader" { meta["site"] = .text(entry.description) }
        if let module = entry.module { meta["module"] = module }
        let known = Set(fields.map(\.key))
        var settings = values.filter { known.contains($0.key) }
        for (key, value) in secrets where known.contains(key) { settings[key] = .string(value) }
        meta["settings"] = .object(settings)
        return .object(meta)
    }
}

/// One of Harbor's own JavaScript files, in an engine to itself: no add-on ever runs beside it.
final class ForeignTool: @unchecked Sendable {
    private let name: String
    private let source: @Sendable () -> String?
    private let lock = NSLock()
    private var engine: ForeignEngine?
    private var uses = 0

    /// `name` is what the file calls its functions together.
    init(_ name: String, source: @escaping @Sendable () -> String?) { self.name = name; self.source = source }

    func call(_ name: String, _ arguments: [String]) async throws -> String {
        let (engine, isNew) = lock.withLock { () -> (ForeignEngine, Bool) in
            uses += 1
            if let engine, engine.reason == nil { return (engine, false) }
            let made = ForeignEngine(name: self.name)
            engine = made
            return (made, true)
        }
        defer { release() }
        return try await withCheckedThrowingContinuation { c in
            engine.queue.async {
                c.resume(with: Result {
                    if isNew {
                        guard let source = self.source() else { throw ForeignError(message: "Harbor is missing a part it needs for this.") }
                        try engine.run(limit: 30) { _ = $0.evaluateScript(source) }
                    }
                    return try engine.run(limit: 40) { context in
                        context.objectForKeyedSubscript(self.name)?.invokeMethod(name, withArguments: arguments)?.toString() ?? ""
                    }
                })
            }
        }
    }
    /// It holds a whole TypeScript reader, so it goes when it hasn't been needed for a minute.
    private func release() {
        let mine = lock.withLock { uses }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self else { return }
            let old = lock.withLock { () -> ForeignEngine? in
                guard self.uses == mine else { return nil }
                defer { self.engine = nil }
                return self.engine
            }
            old?.kill("it is closed")
        }
    }
}

/// Reads other apps' lists and turns their add-ons into scripts Harbor can run.
final class ForeignFormats: @unchecked Sendable {
    struct Found: Sendable {
        /// Where it really came from.
        var address: String
        var text: String
        var entries: [ForeignEntry]
    }

    private let tool: ForeignTool
    private let aidoku: ForeignAidoku

    /// `source` is the text of addon-formats.js, `aidoku` that of aidoku-host.js. Without the second there are no Aidoku sources.
    init(source: @escaping @Sendable () -> String?, aidoku: @escaping @Sendable () -> String? = { nil }) {
        tool = ForeignTool("HarborFormats", source: source)
        self.aidoku = ForeignAidoku(source: aidoku)
    }

    /// One of the functions of addon-formats.js.
    func call(_ name: String, _ arguments: [String]) async throws -> String { try await tool.call(name, arguments) }

    func compose(_ addon: ForeignAddon, code: String, secrets: [String: String]) async throws -> String {
        if addon.entry.format == "aidoku" { return try await aidoku.compose(addon, source: code, secrets: secrets) }
        return try await call("compose", [addon.entry.format, code, addon.meta(secrets: secrets).json])
    }

    func entries(in text: String, at url: String) async throws -> [ForeignEntry] {
        var found: [ForeignEntry] = [], seen: Set<String> = [], lists: [String] = []
        for format in try await call("detect", [text, url]).split(separator: ",").map(String.init) { lists.append(try await call("parseListing", [format, text, url])) }
        if let list = try await aidoku.listing(text, at: url) { lists.append(list) }
        for json in lists {
            for row in ForeignJSON.parse(Data(json.utf8))?.array ?? [] {
                guard let data = try? JSONEncoder().encode(row), let entry = try? JSONDecoder().decode(ForeignEntry.self, from: data),
                      seen.insert(entry.key).inserted else { continue }
                found.append(entry)
            }
        }
        return found
    }

    // MARK: Links

    /// The web address a typed or sent link stands for, so it can be shown before anything is read from it.
    /// Takes what the other apps use too: "sora://…?url=…", and GitHub's page about a file.
    func address(_ typed: String) async -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("sora:") || text.lowercased().hasPrefix("luna:") {
            text = (try? await call("linkTarget", [text])) ?? ""
        } else if text.lowercased().hasPrefix("grayjay:") {
            text = (try? await call("grayjayLink", [text])) ?? ""
        } else if let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), !["http", "https"].contains(scheme), text.contains("://") {
            // "mangayomi://add-repo?…manga_url=…", "nuvio://…"
            text = parts.queryItems?.first { $0.name.lowercased().hasSuffix("url") && $0.value?.contains("://") == true }?.value
                ?? "https" + text.dropFirst(scheme.count)
        } else if !text.contains("://") { text = "https://" + text }
        guard let url = ForeignWeb.address(text), let host = url.host?.lowercased() else { return nil }
        var parts = url.pathComponents
        if host == "github.com" || host == "www.github.com", parts.count > 5, parts[3] == "blob" || parts[3] == "raw" {
            parts.removeFirst()
            parts.remove(at: 2)
            return URL(string: "https://raw.githubusercontent.com/")?.appendingPathComponent(parts.joined(separator: "/")).absoluteString
        }
        return url.absoluteString
    }

    private static func download(_ address: String, _ web: ForeignWeb) async throws -> String {
        let answer = try await web.send(.init(url: address, headers: ["Accept": "application/json, text/plain, */*", "Cache-Control": "no-cache"], timeout: 25))
        guard answer.isOK else { throw ForeignError(message: "That link answered with an error (\(answer.status)).") }
        return answer.text
    }

    /// Everything at an address that came from `address(_:)`: one add-on, a list, or a list of lists.
    func lookUp(_ address: String, web: ForeignWeb) async throws -> Found {
        if let entry = try await aidoku.entry(at: address, web: web) { return Found(address: address, text: "", entries: [entry]) }
        var address = address, text = "", failure: Error?
        do { text = try await Self.download(address, web) } catch { failure = error }
        // Nuvio's lists are given as the folder they are in.
        if ForeignJSON.parse(Data(text.utf8)) == nil, !address.contains("?"), !address.hasSuffix(".json") {
            let inside = address.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/manifest.json"
            if let other = try? await Self.download(inside, web), ForeignJSON.parse(Data(other.utf8)) != nil { (address, text, failure) = (inside, other, nil) }
        }
        if let failure { throw failure }
        guard let json = ForeignJSON.parse(Data(text.utf8)) else {
            throw ForeignError(message: "That link isn't an extension. It should end in .json: the extension's own file, or a list of them.")
        }
        var entries = try await entries(in: text, at: address)
        let links = (json["urls"]?.array ?? json.array).compactMap(\.text).filter { $0.hasPrefix("http") }
        if entries.isEmpty, !links.isEmpty {
            entries = await withTaskGroup(of: (Int, [ForeignEntry]).self) { group in
                for (i, link) in links.prefix(200).enumerated() {
                    group.addTask {
                        guard let text = try? await Self.download(link, web) else { return (i, []) }
                        return (i, (try? await self.entries(in: text, at: link)) ?? [])
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.flatMap(\.1)
            }
        }
        return Found(address: address, text: text, entries: entries)
    }

    /// The add-on another of the person's devices has. `url` is its `home` there: its own address, or the list it is in.
    func sent(_ url: String, format: String, id: String, web: ForeignWeb) async throws -> (entry: ForeignEntry, list: String) {
        guard let address = await address(url) else { throw ForeignError(message: "That isn't a web address.") }
        let found = try await lookUp(address, web: web)
        guard var entry = found.entries.first(where: { $0.format == format && ($0.id == id || format == "sora" && found.entries.count == 1) }) else {
            throw ForeignError(message: "That extension isn't at its address any more.")
        }
        if let problem = entry.problem { throw ForeignError(message: problem) }
        entry.id = id
        return (entry, found.address)
    }

    /// An add-on's description as its own address has it now, and its code.
    func fetch(_ listed: ForeignEntry, web: ForeignWeb) async throws -> (ForeignEntry, code: String) {
        var entry = listed
        if entry.code == nil, entry.codeUrl == nil, let manifest = entry.manifestUrl {
            let found = try await entries(in: Self.download(manifest, web), at: manifest)
            guard var full = found.first(where: { $0.format == listed.format && ($0.id == listed.id || listed.format == "sora") }) else {
                throw ForeignError(message: "The extension isn't at its own address any more.")
            }
            // The list's name for it is the one it is known by here.
            full.id = listed.id
            full.manifestUrl = manifest
            if full.lang.isEmpty { full.lang = listed.lang }
            full.nsfw = full.nsfw || listed.nsfw
            entry = full
        }
        if let problem = entry.problem { throw ForeignError(message: problem) }
        guard entry.kind != nil else { throw ForeignError(message: "Harbor can't run this kind of extension.") }
        var code = entry.code ?? ""
        if entry.format == "aidoku" { code = try await aidoku.open(entry.codeUrl ?? "", web: web).json }
        if code.isEmpty, let url = entry.codeUrl { code = try await Self.download(url, web) }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ForeignError(message: "The extension has no code in it.") }
        entry.code = nil
        return (entry, code)
    }

    /// Runs the code once to see that it works here, and reads the settings only the code knows.
    func tryOut(_ addon: ForeignAddon, code: String, secrets: [String: String], web: ForeignWeb, reader: @escaping @Sendable () -> String?) async throws -> [ForeignField] {
        let script = try await ForeignScript(name: addon.entry.name, script: compose(addon, code: code, secrets: secrets), web: web, rules: .of(addon.entry.format), reader: reader)
        defer { script.close() }
        if addon.entry.format == "aidoku" {
            _ = try await script.call("check", [], timeout: ForeignAidoku.patience)
            return try await aidoku.fields(code)
        }
        let named = addon.entry.fields.compactMap(ForeignField.init)
        guard named.isEmpty, await script.has("settings"), let data = try? await script.call("settings", [], timeout: 10) else { return named }
        return (ForeignJSON.parse(data)?.array ?? []).prefix(80).compactMap(ForeignField.init)
    }

    /// The newer version each add-on's own list offers now, by add-on id. Lists that can't be reached say nothing.
    func updates(for addons: [ForeignAddon], web: ForeignWeb) async -> [String: ForeignEntry] {
        var offers: [String: ForeignEntry] = [:]
        for (home, owners) in Dictionary(grouping: addons.filter { $0.home != nil }, by: { $0.home! }) {
            guard let found = try? await lookUp(home, web: web) else { continue }
            for a in owners {
                guard var entry = found.entries.first(where: { $0.format == a.entry.format && ($0.id == a.entry.id || a.entry.format == "sora" && found.entries.count == 1) }),
                      entry.version.compare(a.entry.version, options: .numeric) == .orderedDescending else { continue }
                entry.id = a.entry.id
                entry.manifestUrl = a.entry.manifestUrl
                offers[a.id] = entry
            }
        }
        return offers
    }
}
