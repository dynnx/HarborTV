import Foundation
import Observation

/// What is persisted per installed addon. Manifests live in the purgeable disk cache and are refetched when missing.
struct AddonStoreEntry: Codable, Hashable {
    var url: String
    var official: Bool = false
    var protected: Bool = false
    /// True when the entry is only known from the Stremio account (never installed on this device), so signing out drops it.
    var fromAccount: Bool = false
}

extension SettingKey where Value == [AddonStoreEntry] {
    static let installedAddons = SettingKey("addons.installed", default: AddonStore.defaultEntries)
}

extension SettingKey where Value == [String] {
    /// Transport URLs the user switched off without uninstalling.
    static let disabledAddons = SettingKey("addons.disabled", default: [String]())
}

enum AddonStoreError: LocalizedError {
    case protected(String)
    case invalidManifest(String)
    case manifestFetch(Int)

    var errorDescription: String? {
        switch self {
        case .protected(let name): return "\(name) is a protected addon and cannot be removed."
        case .invalidManifest(let why): return why
        case .manifestFetch(let code): return "Manifest fetch failed (HTTP \(code)). Check the URL."
        }
    }
}

/// The active profile's installed addons, in order, mirrored to the Stremio account's addon collection when signed in.
@MainActor
@Observable
final class AddonStore {
    static let shared = AddonStore()

    /// Installed addons in display and query order, including disabled ones.
    private(set) var addons: [InstalledAddon] = []
    private(set) var disabled: Set<String> = []
    private(set) var isSyncing = false
    /// Whether the last change reached the Stremio account (always true when signed out).
    private(set) var lastPushSucceeded = true

    @ObservationIgnored private var entries: [AddonStoreEntry] = []
    @ObservationIgnored private var manifests: [String: AddonManifest] = [:]
    @ObservationIgnored private var generation = 0

    // MARK: Defaults

    static let cinemetaURL = "https://v3-cinemeta.strem.io/manifest.json"
    static let openSubtitlesURL = "https://opensubtitles-v3.strem.io/manifest.json"

    /// Upstream installs nothing by default and instead hard-codes Cinemeta (metadata) and OpenSubtitles v3 (subtitles)
    /// as built-in sources. Here the same two are ordinary, pre-installed addons so every lookup goes through one list.
    nonisolated static let defaultEntries: [AddonStoreEntry] = [
        AddonStoreEntry(url: "https://v3-cinemeta.strem.io/manifest.json", official: true, protected: true),
        AddonStoreEntry(url: "https://opensubtitles-v3.strem.io/manifest.json", official: true, protected: false),
    ]

    /// Enough of the two default manifests to work before the first network refresh replaces them.
    private static let bootstrapManifests: [String: AddonManifest] = {
        func top(_ type: String) -> AddonCatalog {
            AddonCatalog(type: type, id: "top", name: "Popular", extra: [
                .init(name: "genre", isRequired: nil, options: nil, optionsLimit: nil),
                .init(name: "search", isRequired: nil, options: nil, optionsLimit: nil),
                .init(name: "skip", isRequired: nil, options: nil, optionsLimit: nil),
            ], extraSupported: ["search", "genre", "skip"], extraRequired: nil)
        }
        return [
            cinemetaURL: AddonManifest(id: "com.linvo.cinemeta", name: "Cinemeta", version: nil,
                                       description: "The official addon for movie and series catalogs", logo: nil, background: nil,
                                       types: ["movie", "series"], idPrefixes: ["tt"],
                                       resources: [AddonResource(name: "catalog"), AddonResource(name: "meta")],
                                       catalogs: [top("movie"), top("series")], behaviorHints: nil),
            openSubtitlesURL: AddonManifest(id: "org.stremio.opensubtitlesv3", name: "OpenSubtitles v3", version: nil,
                                            description: "OpenSubtitles v3 Addon for Stremio", logo: nil, background: nil,
                                            types: ["movie", "series"], idPrefixes: ["tt"],
                                            resources: [AddonResource(name: "subtitles")], catalogs: nil, behaviorHints: nil),
        ]
    }()

    // MARK: Lifecycle

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        center.addObserver(forName: .stremioSessionChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sessionChanged() }
        }
        reload()
    }

    private var manifestFile: String { AppSettings.shared.profileFile("addon-manifests.json") }

    private func reload() {
        generation += 1
        entries = AppSettings.shared[.installedAddons]
        disabled = Set(AppSettings.shared[.disabledAddons])
        manifests = DiskCache.data.load([String: AddonManifest].self, manifestFile) ?? [:]
        publish()
        Task {
            await sync()
            await refreshManifests(onlyMissing: true)
        }
    }

    private func sessionChanged() {
        if StremioAccount.shared.isSignedIn {
            Task { await sync() }
        } else {
            // Addons known only from the account leave with it; what was installed here stays.
            entries.removeAll { $0.fromAccount }
            for entry in Self.defaultEntries where !entries.contains(where: { $0.url == entry.url }) { entries.append(entry) }
            persist()
        }
    }

    private func publish() {
        addons = entries.compactMap { entry in
            guard let manifest = manifests[entry.url] ?? Self.bootstrapManifests[entry.url] else { return nil }
            return InstalledAddon(transportUrl: entry.url, manifest: manifest,
                                  flags: .init(official: entry.official, protected: entry.protected))
        }
    }

    private func persist(notify: Bool = true) {
        AppSettings.shared[.installedAddons] = entries
        let known = Set(entries.map(\.url))
        manifests = manifests.filter { known.contains($0.key) }
        DiskCache.data.save(manifestFile, manifests)
        publish()
        if notify { NotificationCenter.default.post(name: .harborSourcesChanged, object: nil) }
    }

    // MARK: Queries

    func isEnabled(_ addon: InstalledAddon) -> Bool { !disabled.contains(addon.transportUrl) }
    func isInstalled(manifestURL: String) -> Bool { entries.contains { $0.url == manifestURL } }
    func isInstalled(manifestID: String) -> Bool { addons.contains { $0.manifest.id == manifestID } }
    /// Addons whose manifest has not been fetched yet (the cache was purged or the host is down).
    var pendingManifestURLs: [String] { entries.map(\.url).filter { manifests[$0] == nil && Self.bootstrapManifests[$0] == nil } }

    /// Installed and switched on, in order.
    var enabledAddons: [InstalledAddon] { addons.filter { !disabled.contains($0.transportUrl) } }

    /// Enabled addons that declare `resource` for this type (and id prefix, when an id is given), in order.
    func addons(providing resource: String, type: String, id: String? = nil) -> [InstalledAddon] {
        enabledAddons.filter { StremioAddonMatch.accepts($0, resource: resource, type: type, id: id) }
    }

    /// Every catalog that can be shown as a row without user input, in addon order. Adult addons are left out unless enabled.
    var browsableCatalogs: [(addon: InstalledAddon, catalog: AddonCatalog)] {
        let showAdult = AppSettings.shared[.showAdult]
        return enabledAddons.flatMap { addon -> [(addon: InstalledAddon, catalog: AddonCatalog)] in
            if !showAdult, addon.manifest.behaviorHints?.adult == true { return [] }
            return StremioAddonMatch.contentCatalogs(addon)
                .filter { StremioAddonMatch.requiredExtras($0) != nil }
                .map { (addon: addon, catalog: $0) }
        }
    }

    /// Catalogs that accept a search query, in addon order.
    var searchableCatalogs: [(addon: InstalledAddon, catalog: AddonCatalog)] {
        enabledAddons.flatMap { addon in
            (addon.manifest.catalogs ?? []).filter(StremioAddonMatch.isSearchable).map { (addon: addon, catalog: $0) }
        }
    }

    // MARK: Changes

    func setEnabled(_ addon: InstalledAddon, _ enabled: Bool) {
        if enabled { disabled.remove(addon.transportUrl) } else { disabled.insert(addon.transportUrl) }
        AppSettings.shared[.disabledAddons] = disabled.sorted()
        NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
    }

    /// Installs from "https://…/manifest.json", a bare addon URL, a /configure page or a stremio:// link.
    /// Re-installing a URL, or a new URL for the only installed instance of the same manifest id, replaces it in place.
    @discardableResult
    func install(manifestURL input: String) async throws -> InstalledAddon {
        let url = try StremioAddonURL.manifestURL(from: input)
        let token = generation
        let fetched = try await Self.fetchManifest(url)
        guard token == generation else { throw CancellationError() }

        let sameIDCount = addons.filter { $0.manifest.id == fetched.manifest.id }.count
        let replacedURLs = entries.map(\.url).filter { existing in
            existing == url || (sameIDCount <= 1 && manifests[existing]?.id == fetched.manifest.id)
        }
        let position = entries.firstIndex { replacedURLs.contains($0.url) }
        let inherited = entries.first { replacedURLs.contains($0.url) }
        entries.removeAll { replacedURLs.contains($0.url) }
        let entry = AddonStoreEntry(url: url, official: inherited?.official ?? false, protected: inherited?.protected ?? false)
        entries.insert(entry, at: min(position ?? entries.count, entries.count))
        manifests[url] = StremioManifestParsing.slim(fetched.manifest)
        for old in replacedURLs where old != url { disabled.remove(old) }
        AppSettings.shared[.disabledAddons] = disabled.sorted()
        persist()

        let pushed = StremioCollectionAddon(transportUrl: url, rawManifest: fetched.raw)
        lastPushSucceeded = await pushToAccount { remote in
            let index = remote.firstIndex { $0.transportUrl == url || replacedURLs.contains($0.transportUrl) }
            var next = remote.filter { $0.transportUrl != url && !replacedURLs.contains($0.transportUrl) }
            next.insert(pushed, at: min(index ?? next.count, next.count))
            return next
        }
        return InstalledAddon(transportUrl: url, manifest: fetched.manifest, flags: .init(official: entry.official, protected: entry.protected))
    }

    func remove(_ addon: InstalledAddon) async throws {
        guard let entry = entries.first(where: { $0.url == addon.transportUrl }) else { return }
        if entry.protected { throw AddonStoreError.protected(addon.manifest.name) }
        entries.removeAll { $0.url == addon.transportUrl }
        disabled.remove(addon.transportUrl)
        AppSettings.shared[.disabledAddons] = disabled.sorted()
        persist()
        lastPushSucceeded = await pushToAccount { remote in
            // By transport URL only: two installs of one manifest id are separate addons, here and in Stremio.
            remote.filter { $0.transportUrl != addon.transportUrl }
        }
    }

    /// Moves `addon` to `index` in the installed order.
    func move(_ addon: InstalledAddon, to index: Int) {
        guard let from = entries.firstIndex(where: { $0.url == addon.transportUrl }) else { return }
        let entry = entries.remove(at: from)
        entries.insert(entry, at: max(0, min(index, entries.count)))
        persist()
        pushOrder()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let visible = addons.map(\.transportUrl)
        var order = visible
        let moving = source.sorted().filter { order.indices.contains($0) }.map { order[$0] }
        let target = destination - source.filter { $0 < destination }.count
        order.removeAll { moving.contains($0) }
        order.insert(contentsOf: moving, at: max(0, min(target, order.count)))
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        // Entries without a manifest are not on screen; they keep their place after the visible ones.
        entries = entries.enumerated().sorted { a, b in
            let ra = rank[a.element.url] ?? order.count + a.offset, rb = rank[b.element.url] ?? order.count + b.offset
            return ra < rb
        }.map(\.element)
        persist()
        pushOrder()
    }

    private func pushOrder() {
        let order = entries.map(\.url)
        Task {
            lastPushSucceeded = await pushToAccount { remote in
                let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
                return remote.enumerated().sorted { a, b in
                    let ra = rank[a.element.transportUrl] ?? order.count + a.offset
                    let rb = rank[b.element.transportUrl] ?? order.count + b.offset
                    return ra < rb
                }.map(\.element)
            }
        }
    }

    // MARK: Manifests

    /// Refetches every installed manifest (catalog lists, genres and versions change over time).
    func refreshManifests() async { await refreshManifests(onlyMissing: false) }

    private func refreshManifests(onlyMissing: Bool) async {
        let token = generation
        let urls = entries.map(\.url).filter { !onlyMissing || manifests[$0] == nil }
        guard !urls.isEmpty else { return }
        let fetched = await withTaskGroup(of: (String, AddonManifest?).self) { group -> [String: AddonManifest] in
            for url in urls {
                group.addTask { (url, try? await Self.fetchManifest(url).manifest) }
            }
            var out: [String: AddonManifest] = [:]
            for await (url, manifest) in group { if let manifest { out[url] = manifest } }
            return out
        }
        guard token == generation, !fetched.isEmpty else { return }
        var changed = false
        for (url, manifest) in fetched where entries.contains(where: { $0.url == url }) {
            let slim = StremioManifestParsing.slim(manifest)
            if manifests[url] != slim { manifests[url] = slim; changed = true }
        }
        if changed { persist() }
    }

    nonisolated static func fetchManifest(_ url: String) async throws -> (manifest: AddonManifest, raw: JSONValue) {
        let data: Data
        do {
            data = try await HTTP.data(url, headers: ["Accept": "application/json"], timeout: 15)
        } catch let failure as HTTP.Failure {
            if let code = failure.statusCode { throw AddonStoreError.manifestFetch(code) }
            throw failure
        }
        guard let raw = try? JSONDecoder().decode(JSONValue.self, from: data), raw.object != nil else {
            throw AddonStoreError.invalidManifest("Response wasn't valid JSON. The URL may not be a Stremio manifest.")
        }
        guard raw["id"]?.string?.nilIfEmpty != nil else { throw AddonStoreError.invalidManifest("Manifest is missing an `id`.") }
        guard raw["name"]?.string?.nilIfEmpty != nil else { throw AddonStoreError.invalidManifest("Manifest is missing a `name`.") }
        guard let manifest = StremioManifestParsing.manifest(from: raw) else {
            throw AddonStoreError.invalidManifest("The manifest could not be read.")
        }
        return (manifest, raw)
    }

    // MARK: Stremio account sync

    /// Pulls the account's addon collection: its order and flags win, addons installed only on this device follow it.
    func sync() async {
        guard let authKey = StremioAccount.shared.authKey else { return }
        let token = generation
        isSyncing = true
        defer { isSyncing = false }
        guard let remote = try? await StremioAPI.addonCollectionGet(authKey: authKey),
              token == generation, StremioAccount.shared.authKey == authKey else { return }

        let remoteURLs = Set(remote.map(\.transportUrl))
        let before = entries
        var next: [AddonStoreEntry] = remote.map { addon in
            let local = before.first { $0.url == addon.transportUrl }
            return AddonStoreEntry(url: addon.transportUrl, official: addon.flags.official ?? false,
                                   protected: addon.flags.protected ?? false, fromAccount: local?.fromAccount ?? true)
        }
        // A device-installed addon that is not in the account stays local; one that came from the account and is gone was removed elsewhere.
        next.append(contentsOf: before.filter { !remoteURLs.contains($0.url) && !$0.fromAccount })
        var changed = next != before
        for addon in remote {
            guard let manifest = addon.manifest else { continue }
            let slim = StremioManifestParsing.slim(manifest)
            if manifests[addon.transportUrl] != slim { manifests[addon.transportUrl] = slim; changed = true }
        }
        entries = next
        if changed { persist() }
    }

    /// Read-modify-write of the account collection. True when signed out (nothing to push) or when the write landed.
    private func pushToAccount(_ transform: @escaping ([StremioCollectionAddon]) -> [StremioCollectionAddon]) async -> Bool {
        guard let authKey = StremioAccount.shared.authKey else { return true }
        do {
            let current = try await StremioAPI.addonCollectionGet(authKey: authKey)
            let next = transform(current)
            guard next.map(\.transportUrl) != current.map(\.transportUrl) else { return true }
            try await StremioAPI.addonCollectionSet(authKey: authKey, addons: next)
            return true
        } catch {
            return false
        }
    }

    /// Copies an addon that only exists on this device into the signed-in account's collection.
    func moveToAccount(_ addon: InstalledAddon) async -> Bool {
        guard StremioAccount.shared.isSignedIn, let fetched = try? await Self.fetchManifest(addon.transportUrl) else { return false }
        let pushed = StremioCollectionAddon(transportUrl: addon.transportUrl, rawManifest: fetched.raw)
        return await pushToAccount { remote in
            remote.contains { $0.transportUrl == addon.transportUrl } ? remote : remote + [pushed]
        }
    }

    // MARK: Sealed sync (`key|addon|<id>`, see CloudAddons)

    @ObservationIgnored private var syncInstalling: Set<String> = []
    @ObservationIgnored private var syncWaiting: [String: LinkValue] = [:]
    /// An address that couldn't be installed is tried again after a while, not on every look.
    @ObservationIgnored private var syncFailed: [String: Date] = [:]

    /// Every app has these itself, so they never travel.
    func isSyncBuiltIn(_ url: String) -> Bool {
        CloudAddons.same(url, Self.cinemetaURL) || CloudAddons.same(url, Self.openSubtitlesURL)
            || entries.contains { $0.protected && CloudAddons.same($0.url, url) }
    }
    private var syncEntries: [CloudAddons.Entry] { entries.map { CloudAddons.Entry(url: $0.url, off: disabled.contains($0.url)) } }
    var syncValues: [String: LinkValue] {
        // `entries` isn't observed; every change to it publishes `addons`.
        _ = addons
        return CloudAddons.values(syncEntries, builtIn: isSyncBuiltIn)
    }

    /// Addons added, removed, moved or switched off on another device. Missing ones are installed from their address
    /// first. With a Stremio account the account gets the same, or its next read would bring them back.
    func applySynced(_ changes: [String: LinkValue]) {
        for (key, value) in changes where value.isNull { syncWaiting[key] = nil }
        let (list, missing) = CloudAddons.applied(changes, to: syncEntries, builtIn: isSyncBuiltIn)
        var byURL = Dictionary(entries.map { ($0.url, $0) }) { a, _ in a }
        var next = list.compactMap { byURL.removeValue(forKey: $0.url) }
        // A protected addon is never taken away.
        let kept = entries.filter { $0.protected && byURL[$0.url] != nil }
        next += kept
        let gone = Set(byURL.keys).subtracting(kept.map(\.url))
        let off = Set(list.filter(\.off).map(\.url))
        let switched = off != disabled
        if switched { disabled = off; AppSettings.shared[.disabledAddons] = off.sorted() }
        if next != entries {
            entries = next
            persist()
            let order = next.map(\.url)
            Task {
                lastPushSucceeded = await pushToAccount { remote in
                    let rank = Dictionary(order.enumerated().map { ($1, $0) }) { a, _ in a }
                    return remote.filter { !gone.contains($0.transportUrl) }.enumerated().sorted { a, b in
                        (rank[a.element.transportUrl] ?? order.count + a.offset) < (rank[b.element.transportUrl] ?? order.count + b.offset)
                    }.map(\.element)
                }
            }
        } else if switched {
            NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
        }
        for entry in missing where !syncInstalling.contains(entry.url) && (syncFailed[entry.url].map { Date().timeIntervalSince($0) > 600 } ?? true) {
            let key = CloudAddons.family + CloudAddons.id(entry.url)
            guard let value = changes[key] else { continue }
            syncInstalling.insert(entry.url)
            syncWaiting[key] = value
            let token = generation
            Task {
                let installed = try? await install(manifestURL: entry.url)
                syncInstalling.remove(entry.url)
                // Someone else's profile by now: not theirs to get.
                guard token == generation else { return }
                if installed == nil { syncFailed[entry.url] = Date() }
                guard installed != nil, let wanted = syncWaiting.removeValue(forKey: key) else { return }
                applySynced([key: wanted])
            }
        }
    }
}
