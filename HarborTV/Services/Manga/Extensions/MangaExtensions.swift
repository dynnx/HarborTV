import Foundation

/// A Seanime extension manifest (seanime.app → extensions). Only "manga-provider" ones run in Harbor.
struct MangaExtensionManifest: Codable, Hashable, Identifiable {
    struct Config: Codable, Hashable {
        var version: Int = 0
        var requiresConfig: Bool = false
        var fields: [Field] = []

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? c.decode(Int.self, forKey: .version)) ?? 0
            requiresConfig = (try? c.decode(Bool.self, forKey: .requiresConfig)) ?? false
            fields = (try? c.decode([Field].self, forKey: .fields)) ?? []
        }
    }
    struct Field: Codable, Hashable, Identifiable {
        struct Option: Codable, Hashable { var value: String; var label: String }
        var type: String
        var name: String
        var label: String
        var options: [Option]
        var `default`: String
        var id: String { name }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            type = (try? c.decode(String.self, forKey: .type)) ?? "text"
            label = (try? c.decode(String.self, forKey: .label)) ?? name
            options = (try? c.decode([Option].self, forKey: .options)) ?? []
            // Switches are sometimes published with a real boolean.
            self.default = (try? c.decode(String.self, forKey: .default)) ?? (try? c.decode(Bool.self, forKey: .default)).map(String.init)
                ?? (try? c.decode(Int.self, forKey: .default)).map(String.init) ?? ""
        }
    }

    var id: String
    var name: String
    var version: String
    var manifestURI: String?
    var language: String?
    var type: String
    var description: String?
    var author: String?
    var icon: String?
    var website: String?
    var lang: String?
    var notes: String?
    var userConfig: Config?
    var payload: String?
    var payloadURI: String?
    var isDevelopment: Bool?

    var isManga: Bool { type == "manga-provider" }
    var languageName: String? {
        switch lang?.lowercased() {
        case nil, "": nil
        case "multi", "all": "Multiple languages"
        case let code?: MangaLanguage.name(code)
        }
    }
}

/// An installed extension. Its code isn't part of this: see `MangaExtensions.code(of:)`.
struct MangaExtension: Codable, Hashable, Identifiable {
    var manifest: MangaExtensionManifest
    var values: [String: String] = [:]
    var isEnabled = true
    /// Version offered at the manifest's address, when newer.
    var update: String?

    var id: String { manifest.id }
    var sourceID: String { MangaExtensions.prefix + manifest.id }
    var needsSetup: Bool {
        manifest.userConfig?.requiresConfig == true && (manifest.userConfig?.fields ?? []).contains { (values[$0.name] ?? $0.default).isEmpty }
    }
    var preferences: [String: String] {
        Dictionary((manifest.userConfig?.fields ?? []).map { ($0.name, values[$0.name] ?? $0.default) }, uniquingKeysWith: { a, _ in a })
    }
    var source: MangaSource {
        // An extension that reads a built-in source must not pass for it.
        let name = manifest.name == MangaSource.mangaDex.name ? manifest.name + " (extension)" : manifest.name
        return MangaSource(id: sourceID, name: name, kind: .extensionScript, detail: "Extension · v\(manifest.version)")
    }
}

/// The active profile's manga extensions: adding from a link, settings, updates.
@MainActor
enum MangaExtensions {
    nonisolated static let prefix = "sx:"

    struct Failure: LocalizedError { var message: String; var errorDescription: String? { message } }

    nonisolated static var installed: [MangaExtension] { AppSettings.shared[.mangaExtensions] }
    /// Harbor can't tell which of an extension's titles are adult, so a kid profile gets none of them.
    nonisolated static var isBlocked: Bool { ParentalGate.isActive }
    nonisolated static var usable: [MangaExtension] { isBlocked ? [] : installed.filter { $0.isEnabled && !$0.needsSetup } }
    nonisolated static func isInstalled(_ id: String) -> Bool { installed.contains { $0.id == id } }

    // MARK: Finding

    /// Reads a link: one extension's manifest, a repository (`{"urls": […]}`) or a marketplace list. Returns its manga extensions.
    nonisolated static func lookUp(_ text: String) async throws -> [MangaExtensionManifest] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let data: Data
        if text.hasPrefix("{") || text.hasPrefix("[") { data = Data(text.utf8) } else { data = try await Self.download(text) }
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw Failure(message: "That link isn't an extension. It should end in .json: the extension's manifest, or a list of them.")
        }
        var found: [MangaExtensionManifest] = []
        if let list = json as? [[String: Any]] {
            found = list.compactMap(Self.manifest)
        } else if let urls = (json as? [String: Any])?["urls"] as? [String] {
            found = await withTaskGroup(of: (Int, MangaExtensionManifest?).self) { group in
                for (i, url) in urls.prefix(200).enumerated() {
                    group.addTask {
                        guard let d = try? await Self.download(url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return (i, nil) }
                        var m = Self.manifest(o)
                        if m?.manifestURI?.nilIfEmpty == nil { m?.manifestURI = url }
                        return (i, m)
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.compactMap(\.1)
            }
        } else if let one = (json as? [String: Any]).flatMap(Self.manifest) {
            var one = one
            if one.manifestURI?.nilIfEmpty == nil, !text.hasPrefix("{") { one.manifestURI = text }
            found = [one]
        }
        let manga = found.filter { $0.isManga && $0.language != "go" }
        if manga.isEmpty {
            throw Failure(message: found.isEmpty ? "There are no extensions at that link."
                          : found.count == 1 ? "\(found[0].name) is a Seanime \(found[0].type.replacingOccurrences(of: "-", with: " ")). Harbor runs manga extensions only."
                          : "That list has \(found.count) extensions, but none of them are for manga.")
        }
        return manga
    }

    private nonisolated static func manifest(_ raw: [String: Any]) -> MangaExtensionManifest? {
        // Marketplace lists leave the version to the extension's own manifest, which is read before it is added.
        (try? JSONSerialization.data(withJSONObject: raw.merging(["version": ""]) { own, _ in own })).flatMap { try? JSONDecoder().decode(MangaExtensionManifest.self, from: $0) }
    }

    private nonisolated static func download(_ text: String) async throws -> Data {
        var text = text
        if !text.contains("://") { text = "https://" + text }
        guard var url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else {
            throw Failure(message: "That isn't a web address.")
        }
        // github.com/user/repo/blob/main/x.json is the page about the file; the file is on the raw host.
        var parts = url.pathComponents
        if url.host == "github.com", parts.count > 5, parts[3] == "blob" || parts[3] == "raw" {
            parts.removeFirst()
            parts.remove(at: 2)
            url = URL(string: "https://raw.githubusercontent.com/" + parts.joined(separator: "/"))
                ?? url
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await HTTP.session.data(for: req) else { throw Failure(message: "Couldn't reach that link. Check your connection.") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw Failure(message: "That link answered with an error (\(status)).") }
        return data
    }

    // MARK: Installing

    /// The listed extension as its own address has it now, and its code.
    private nonisolated static func fetch(_ listed: MangaExtensionManifest) async throws -> (MangaExtensionManifest, String) {
        var m = listed
        if let uri = listed.manifestURI?.nilIfEmpty, let data = try? await download(uri),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let fresh = manifest(o), fresh.id == listed.id {
            m = fresh
            m.manifestURI = uri
        }
        guard m.isManga else { throw Failure(message: "Harbor runs manga extensions only.") }
        guard m.isDevelopment != true else { throw Failure(message: "This is a development copy, which can't be installed.") }
        guard m.id.range(of: "^[A-Za-z][A-Za-z0-9-]{1,38}[A-Za-z0-9]$", options: .regularExpression) != nil else {
            throw Failure(message: "The extension's manifest has an invalid id.")
        }
        var source = m.payload ?? ""
        if let uri = m.payloadURI?.nilIfEmpty { source = String(decoding: try await download(uri), as: UTF8.self) }
        guard !source.isEmpty else { throw Failure(message: "The extension's manifest has no code in it.") }
        m.payload = nil
        return (m, source)
    }

    private nonisolated static func file(_ m: MangaExtensionManifest) -> String { "manga-extension-\(m.id)-\(m.version)" }

    /// Downloads the extension's current code, checks that it runs, and adds it or replaces the older copy.
    static func install(_ listed: MangaExtensionManifest) async throws {
        let profile = AppSettings.shared.activeProfileID
        let (m, code) = try await fetch(listed)
        let old = installed.first { $0.id == m.id }
        let next = MangaExtension(manifest: m, values: old?.values ?? [:], isEnabled: old?.isEnabled ?? true)
        _ = try await script(next, source: code)     // throws when the code can't run here
        guard AppSettings.shared.activeProfileID == profile else { return }
        DiskCache.data.write(file(m), Data(code.utf8))
        var list = installed
        if let i = list.firstIndex(where: { $0.id == m.id }) { list[i] = next } else { list.append(next) }
        save(list)
    }

    /// The extension's code as it was installed. When tvOS has cleared the Caches folder it is downloaded again, and
    /// whatever version its address has by then is the installed one.
    nonisolated static func code(of e: MangaExtension) async throws -> String {
        if let data = DiskCache.data.read(file(e.manifest)) { return String(decoding: data, as: UTF8.self) }
        let profile = AppSettings.shared.activeProfileID
        let (m, code) = try await fetch(e.manifest)
        DiskCache.data.write(file(m), Data(code.utf8))
        if m != e.manifest {
            await MainActor.run {
                guard AppSettings.shared.activeProfileID == profile else { return }
                change(e.id) { $0.manifest = m; $0.update = nil }
            }
        }
        return code
    }

    /// Settings are written into the code's `{{name}}` placeholders, as Seanime does, and offered to `$getUserPreference`.
    nonisolated static func script(_ e: MangaExtension, source code: String) async throws -> MangaScript {
        try await Task.detached(priority: .userInitiated) {
            let preferences = e.preferences
            var source = code
            for (name, value) in preferences {
                // The placeholder sits inside a string in the code; the value must not be able to end that string.
                let safe = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                    .replacingOccurrences(of: "'", with: "\\'").replacingOccurrences(of: "`", with: "\\`").replacingOccurrences(of: "\n", with: "\\n")
                source = source.replacingOccurrences(of: "{{\(name)}}", with: safe)
            }
            if e.manifest.language != "javascript" { source = try MangaScript.stripTypes(source) }
            return try MangaScript(name: e.manifest.name, source: source, preferences: preferences)
        }.value
    }

    static func remove(_ id: String) { save(installed.filter { $0.id != id }) }
    static func setEnabled(_ id: String, _ on: Bool) { change(id) { $0.isEnabled = on } }
    static func setValues(_ id: String, _ values: [String: String]) { change(id) { $0.values = values } }

    private static func change(_ id: String, _ edit: (inout MangaExtension) -> Void) {
        var list = installed
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        edit(&list[i])
        if list != installed { save(list) }
    }

    private static func save(_ list: [MangaExtension]) {
        AppSettings.shared[.mangaExtensions] = list
        MangaCatalog.sourcesChanged()
    }

    // MARK: Updates

    /// Looks for newer versions, at most once a day unless asked. Updates are installed only when the viewer says so.
    static func checkForUpdates(force: Bool = false) async {
        let profile = AppSettings.shared.activeProfileID
        if !force, Date().timeIntervalSince(AppSettings.shared[.mangaExtensionsChecked]) < 86_400 { return }
        guard !installed.isEmpty else { return }
        var offers: [String: String] = [:]
        for e in installed {
            guard let uri = e.manifest.manifestURI?.nilIfEmpty, let data = try? await download(uri),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let fresh = manifest(o), fresh.id == e.id else { continue }
            offers[e.id] = fresh.version
        }
        guard AppSettings.shared.activeProfileID == profile else { return }
        var list = installed
        for i in list.indices {
            guard let version = offers[list[i].id] else { continue }
            list[i].update = version.compare(list[i].manifest.version, options: .numeric) == .orderedDescending ? version : nil
        }
        AppSettings.shared[.mangaExtensionsChecked] = Date()
        if list != installed { AppSettings.shared[.mangaExtensions] = list }
    }
}

extension SettingKey where Value == Date {
    static let mangaExtensionsChecked = SettingKey("manga.extensions.checked", default: .distantPast)
}
