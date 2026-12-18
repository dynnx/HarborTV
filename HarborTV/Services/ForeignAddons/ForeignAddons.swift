import Foundation
import Security

/// The active profile's extensions from other apps: Nuvio, Seanime streams, Sora, Mangayomi, Aidoku and LNReader.
/// What runs them is in `Shared`, which knows nothing of this app.
@MainActor
enum ForeignAddons {
    nonisolated static let mangaPrefix = "fx-manga:", novelPrefix = "fx-novel:"

    nonisolated static var installed: [ForeignAddon] { AppSettings.shared[.foreignAddons] }
    /// Harbor can't tell what an extension will show, so a kid profile gets none of them.
    nonisolated static var isBlocked: Bool { ParentalGate.isActive }
    nonisolated static func usable(_ kind: ForeignKind) -> [ForeignAddon] {
        if isBlocked { return [] }
        let adult = ParentalGate.includeAdult
        return installed.filter { $0.kind == kind && $0.isOn && !$0.isPaused && (adult || !$0.entry.nsfw) && !needsSetup($0) }
    }
    nonisolated static func addon(_ id: String) -> ForeignAddon? { installed.first { $0.id == id } }
    nonisolated static func needsSetup(_ a: ForeignAddon) -> Bool { a.entry.requiresConfig == true && a.needsSetup(secrets: ForeignSecrets.read(a.id)) }

    // MARK: Running

    nonisolated static let web = ForeignWeb()
    private nonisolated static let novelWeb = ForeignWeb(limit: ForeignWeb.limit("lnreader"))
    private nonisolated static let aidokuWeb = ForeignWeb(limit: ForeignWeb.limit("aidoku"))
    nonisolated static func web(_ e: ForeignEntry) -> ForeignWeb { e.format == "lnreader" || e.format == "harbor-ebook" ? novelWeb : e.format == "aidoku" ? aidokuWeb : web }
    nonisolated static let formats = ForeignFormats(source: { script("addon-formats", in: "AddonFormats") }, aidoku: { script("aidoku-host", in: "AddonFormats") })
    /// A link can lead straight to an Aidoku source, which is larger than a list.
    nonisolated static var webForLinks: ForeignWeb { aidokuWeb }
    /// Harbor's page reader, for extensions that ask Harbor to take a page apart.
    nonisolated static let reader: @Sendable () -> String? = { script("runtime", in: "MangaExtensions") }

    private nonisolated static func script(_ name: String, in folder: String) -> String? {
        (Bundle.main.url(forResource: name, withExtension: "js", subdirectory: folder) ?? Bundle.main.url(forResource: name, withExtension: "js"))
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    private nonisolated static let lock = NSLock()
    private nonisolated(unsafe) static var running: [String: (state: Int, plugin: ForeignPlugin)] = [:]

    /// The running extension. Another version or other settings make a new one.
    nonisolated static func plugin(_ a: ForeignAddon) -> ForeignPlugin {
        let secrets = ForeignSecrets.read(a.id)
        var h = Hasher()
        h.combine(a.entry.version)
        h.combine(a.values)
        h.combine(secrets)
        let state = h.finalize(), key = "\(AppSettings.shared.activeProfileID)/\(a.id)"
        return lock.withLock {
            if let hit = running[key], hit.state == state { return hit.plugin }
            let made = ForeignPlugin(patience: a.entry.format == "aidoku" ? ForeignAidoku.patience : 45) {
                let source = try await code(of: a)
                return try await ForeignScript(name: a.entry.name, script: formats.compose(a, code: source, secrets: secrets), web: web(a.entry),
                                               rules: .of(a.entry.format), reader: reader)
            }
            running[key] = (state, made)
            return made
        }
    }

    private nonisolated static func file(_ e: ForeignEntry) -> String {
        "foreign-addon-\(e.key)-" + e.version.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "." }
    }

    /// The code as it was added. When tvOS has cleared the Caches folder it is downloaded again.
    private nonisolated static func code(of a: ForeignAddon) async throws -> String {
        if let data = DiskCache.data.read(file(a.entry)) { return String(decoding: data, as: UTF8.self) }
        var listed = a.entry
        if listed.codeUrl == nil, listed.manifestUrl == nil, let list = a.listUrl,
           let there = try await formats.lookUp(list, web: web(a.entry)).entries.first(where: { $0.key == a.id }) { listed = there }
        let (entry, code) = try await formats.fetch(listed, web: web(a.entry))
        DiskCache.data.write(file(a.entry), Data(code.utf8))
        if entry.version != a.entry.version {
            DiskCache.data.write(file(entry), Data(code.utf8))
            await change(a.id) { if $0.entry.version == a.entry.version { $0.entry = entry; $0.update = nil } }
        }
        return code
    }

    /// A page some Aidoku sources cut into pieces, put back together.
    nonisolated static func finished(_ data: Data, _ paint: MangaPagePaint) async throws -> Data {
        guard let a = addon(paint.addon) else { throw ForeignError(message: "That extension was removed.") }
        return try await plugin(a).finished(data, of: paint.page)
    }

    /// Three failures in a row pause a stream extension until the viewer says "Try again".
    nonisolated static func record(_ id: String, _ error: Error?) {
        let offline = (error as? ForeignError)?.isOffline == true || error is CancellationError
        guard !offline, let held = addon(id), error != nil || held.failures > 0 else { return }
        let text = error?.localizedDescription
        Task { @MainActor in
            var list = installed
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            list[i].failures = text == nil ? 0 : list[i].failures + 1
            list[i].lastProblem = text
            AppSettings.shared[.foreignAddons] = list      // not `save`: nothing on screen has to load again
        }
    }

    // MARK: Adding and changing

    /// Downloads the extension's current code, checks that it runs here, and adds it or replaces the older copy.
    static func add(_ listed: ForeignEntry, from list: String?) async throws {
        let profile = AppSettings.shared.activeProfileID
        let (entry, code) = try await formats.fetch(listed, web: web(listed))
        let old = installed.first { $0.id == entry.key }
        var next = ForeignAddon(entry: entry, listUrl: list ?? old?.listUrl, fields: [], values: old?.values ?? [:], isOn: old?.isOn ?? true)
        next.fields = try await formats.tryOut(next, code: code, secrets: ForeignSecrets.read(next.id), web: web(entry), reader: reader)
        guard AppSettings.shared.activeProfileID == profile else { return }
        DiskCache.data.write(file(entry), Data(code.utf8))
        var all = installed
        if let i = all.firstIndex(where: { $0.id == next.id }) { all[i] = next } else { all.append(next) }
        save(all)
    }

    static func remove(_ id: String) {
        ForeignSecrets.write([:], for: id)
        save(installed.filter { $0.id != id })
    }
    static func setOn(_ id: String, _ on: Bool) { change(id) { $0.isOn = on } }
    static func tryAgain(_ id: String) { change(id) { $0.failures = 0; $0.lastProblem = nil } }

    /// What was typed on the settings page. Passwords go to the Keychain, the rest to the profile's settings.
    static func setValues(_ id: String, _ values: [String: ForeignJSON]) {
        guard let held = addon(id) else { return }
        let hidden = Set(held.fields.filter(\.isSecret).map(\.key))
        ForeignSecrets.write(values.filter { hidden.contains($0.key) }.compactMapValues { $0.text?.nilIfEmpty }, for: id)
        change(id, always: true) { $0.values = values.filter { !hidden.contains($0.key) }; $0.failures = 0; $0.lastProblem = nil }
    }
    static func values(_ a: ForeignAddon) -> [String: ForeignJSON] {
        let secrets = ForeignSecrets.read(a.id)
        return Dictionary(a.fields.map { ($0.key, a.value($0, secrets: secrets)) }, uniquingKeysWith: { x, _ in x })
    }

    private static func change(_ id: String, always: Bool = false, _ edit: (inout ForeignAddon) -> Void) {
        var list = installed
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        edit(&list[i])
        if always || list != installed { save(list) }
    }
    private static func save(_ list: [ForeignAddon]) {
        AppSettings.shared[.foreignAddons] = list
        syncNovels()
        MangaCatalog.sourcesChanged()
    }

    /// Gives the novel room the profile's LNReader sources.
    static func syncNovels() {
        let usable = usable(.novels)
        for s in NovelSources.shared.all where s.id.hasPrefix(novelPrefix) && !usable.contains(where: { novelPrefix + $0.id == s.id }) {
            NovelSources.shared.remove(s.id)
        }
        for a in usable { NovelSources.shared.register(ForeignNovelSource(id: novelPrefix + a.id, name: a.entry.name, plugin: plugin(a), web: web(a.entry))) }
    }

    /// At launch. A profile brings its own extensions.
    static func install() {
        syncNovels()
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { syncNovels() }
        }
    }

    // MARK: Updates

    /// Looks for newer versions, at most once a day unless asked. They are added only when the viewer says so.
    static func checkForUpdates(force: Bool = false) async {
        let profile = AppSettings.shared.activeProfileID
        guard !installed.isEmpty, force || Date().timeIntervalSince(AppSettings.shared[.foreignAddonsChecked]) > 86_400 else { return }
        let offers = await formats.updates(for: installed, web: web)
        guard AppSettings.shared.activeProfileID == profile else { return }
        AppSettings.shared[.foreignAddonsChecked] = Date()
        var list = installed
        for i in list.indices { if let offer = offers[list[i].id] { list[i].update = offer.version } }
        if list != installed { AppSettings.shared[.foreignAddons] = list }
    }
    static func update(_ id: String) async throws {
        guard let held = addon(id) else { return }
        guard let entry = await formats.updates(for: [held], web: web)[id] else { throw ForeignError(message: "Couldn't reach the list this came from.") }
        try await add(entry, from: held.listUrl)
    }
}

/// Passwords and keys typed into an extension's settings: one Keychain item per profile and extension.
enum ForeignSecrets {
    private static let service = "harbor.foreign-addons"
    private static let lock = NSLock()
    private static var held: [String: [String: String]] = [:]

    private static func account(_ id: String) -> String { "\(AppSettings.shared.activeProfileID)/\(id)" }
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read(_ id: String) -> [String: String] {
        let account = account(id)
        if let hit = lock.withLock({ held[account] }) { return hit }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query(account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &result)
        let found = (result as? Data).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        // A locked device answers with an error; that mustn't be remembered as "nothing saved".
        if status == errSecSuccess || status == errSecItemNotFound { lock.withLock { held[account] = found } }
        return found
    }
    static func write(_ secrets: [String: String], for id: String) {
        let account = account(id)
        SecItemDelete(query(account) as CFDictionary)
        if !secrets.isEmpty, let data = try? JSONEncoder().encode(secrets) {
            SecItemAdd(query(account).merging([kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        }
        lock.withLock { held[account] = secrets }
    }
}

extension SettingKey where Value == [ForeignAddon] {
    static let foreignAddons = SettingKey("foreign.addons", default: [])
}
extension SettingKey where Value == Date {
    static let foreignAddonsChecked = SettingKey("foreign.addons.checked", default: .distantPast)
}
