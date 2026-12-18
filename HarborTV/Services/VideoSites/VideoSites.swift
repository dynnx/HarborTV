import Foundation

/// The active profile's video sites, made for the Grayjay app. What runs them is in `ForeignAddons/Shared`.
@MainActor
enum VideoSites {
    nonisolated static var added: [ForeignSite] { AppSettings.shared[.videoSites] }
    /// Harbor can't tell what a site will show, so a kid profile gets none of them.
    nonisolated static var usable: [ForeignSite] { ForeignAddons.isBlocked ? [] : added.filter(\.isOn) }
    nonisolated static func site(_ id: String) -> ForeignSite? { added.first { $0.id == id } }

    nonisolated static let sites = ForeignSites(formats: ForeignAddons.formats, web: ForeignAddons.web)

    // MARK: Files. Both can be cleared by tvOS: the code is downloaded again, and the site makes new visitor keys.

    private nonisolated static func codeFile(_ site: ForeignSite, _ profile: String) -> String {
        "video-site-" + ForeignSite.fileName("\(profile)\n\(site.id)\n\(site.version)")
    }
    private nonisolated static func stateFile(_ site: ForeignSite, _ profile: String) -> String {
        "video-site-state-" + ForeignSite.fileName("\(profile)\n\(site.id)")
    }
    /// What running a site takes, as it was when it was added.
    nonisolated static func file(of site: ForeignSite) async throws -> ForeignSite.File {
        let profile = "\(AppSettings.shared.activeProfileID)"
        if let data = DiskCache.data.read(codeFile(site, profile)), let file = try? JSONDecoder().decode(ForeignSite.File.self, from: data) { return file }
        let offer = try await sites.files(of: site)
        if let data = try? JSONEncoder().encode(offer.file) { DiskCache.data.write(codeFile(offer.site, profile), data) }
        if offer.site.version != site.version {
            await MainActor.run { change(site.id) { if $0.version == site.version { $0.config = offer.site.config; $0.isSigned = offer.site.isSigned; $0.update = nil } } }
        }
        return offer.file
    }

    // MARK: Running

    private nonisolated static let lock = NSLock()
    private nonisolated(unsafe) static var running: [String: (site: ForeignSite, runner: ForeignSiteRunner)] = [:]

    /// The running site. Another version or other settings make a new one.
    nonisolated static func runner(_ site: ForeignSite) -> ForeignSiteRunner {
        let profile = "\(AppSettings.shared.activeProfileID)", key = profile + "/" + site.id, state = stateFile(site, profile)
        return lock.withLock {
            if let hit = running[key], hit.site.config == site.config, hit.site.settings == site.settings { return hit.runner }
            let made = sites.runner(site, file: { try await file(of: site) }, state: { DiskCache.data.read(state).map { String(decoding: $0, as: UTF8.self) } },
                                    keep: { DiskCache.data.write(state, Data($0.utf8)) })
            running[key] = (site, made)
            return made
        }
    }

    // MARK: Adding and changing

    /// Starts the site once, then adds it or replaces the older copy. The viewer has said yes by now.
    static func add(_ offer: ForeignSite.Offer) async throws {
        let profile = AppSettings.shared.activeProfileID
        _ = try await sites.runner(offer.site, file: { offer.file }, state: { nil }, keep: { _ in }).abilities()
        guard AppSettings.shared.activeProfileID == profile, !ForeignAddons.isBlocked else { return }
        DiskCache.data.write(codeFile(offer.site, "\(profile)"), try JSONEncoder().encode(offer.file))
        var all = added
        if let i = all.firstIndex(where: { $0.id == offer.site.id }) {
            if all[i].version != offer.site.version { DiskCache.data.remove(codeFile(all[i], "\(profile)")) }
            all[i] = offer.site
        } else { all.append(offer.site) }
        AppSettings.shared[.videoSites] = all
    }
    static func remove(_ id: String) {
        guard let site = site(id) else { return }
        let profile = "\(AppSettings.shared.activeProfileID)"
        AppSettings.shared[.videoSites] = added.filter { $0.id != id }
        lock.withLock { running[profile + "/" + id] = nil }
        DiskCache.data.remove(codeFile(site, profile))
        DiskCache.data.remove(stateFile(site, profile))
    }
    static func setOn(_ id: String, _ on: Bool) { change(id) { $0.isOn = on } }
    static func set(_ id: String, _ key: String, _ value: String) { change(id) { $0.settings[key] = value } }

    private static func change(_ id: String, _ edit: (inout ForeignSite) -> Void) {
        var list = added
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        edit(&list[i])
        if list != added { AppSettings.shared[.videoSites] = list }
    }

    // MARK: Updates

    /// Looks for newer versions, at most once a day unless asked. They are added only when the viewer says so.
    static func checkForUpdates(force: Bool = false) async {
        let profile = AppSettings.shared.activeProfileID, list = added
        guard !list.isEmpty, !ForeignAddons.isBlocked, force || Date().timeIntervalSince(AppSettings.shared[.videoSitesChecked]) > 86_400 else { return }
        let newer = await withTaskGroup(of: (String, String?).self) { group in
            for site in list { group.addTask { (site.id, await sites.newerVersion(of: site)) } }
            return await group.reduce(into: [String: String]()) { $0[$1.0] = $1.1 }
        }
        guard AppSettings.shared.activeProfileID == profile else { return }
        AppSettings.shared[.videoSitesChecked] = Date()
        for (id, version) in newer { change(id) { $0.update = version } }
    }
    /// Updates a site. When the new version wants to contact more addresses, it comes back to be shown to the viewer first.
    static func update(_ id: String) async throws -> ForeignSite.Offer? {
        guard let held = site(id) else { return nil }
        guard let offer = try await sites.update(held) else { change(id) { $0.update = nil }; return nil }
        if !offer.newAddresses.isEmpty { return offer }
        try await add(offer)
        return nil
    }
}

extension SettingKey where Value == [ForeignSite] {
    static let videoSites = SettingKey("videoSites", default: [])
}
extension SettingKey where Value == Date {
    static let videoSitesChecked = SettingKey("videoSites.checked", default: .distantPast)
}
extension SettingKey where Value == String {
    /// The site the room opens on.
    static let videoSite = SettingKey("videoSites.last", default: "")
}
