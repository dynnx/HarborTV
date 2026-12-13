import Foundation
import Observation

/// A short message shown at the top of the Addons room after an action.
struct AddonsNotice: Equatable, Identifiable {
    let id = UUID()
    var text: String
    var isError = false
}

/// An install asked for from outside the room (a stremio:// or harbor:// link), waiting for the viewer's confirmation.
struct AddonPendingInstall: Identifiable, Equatable {
    let id = UUID()
    var manifestURL: String
}

/// Shared state of the Addons room: the Discover feed, everything the directory has told us so far, and pending installs.
@MainActor
@Observable
final class AddonsRoomModel {
    static let shared = AddonsRoomModel()

    private(set) var spotlight: AddonSummary?
    private(set) var spotlightIsTrending = false
    private(set) var trending: [AddonSummary] = []
    private(set) var top: [AddonSummary] = []
    private(set) var newest: [AddonSummary] = []
    private(set) var isLoadingDiscover = false
    private(set) var hasLoadedDiscover = false
    private(set) var categories = AddonCatalogIndex.defaultCategories

    var pendingInstall: AddonPendingInstall?
    private(set) var notice: AddonsNotice?
    /// Set by a category tile in Discover; the room switches to Browse and applies it.
    var requestedCategory: String?

    /// Every directory entry seen this session, by manifest id. Feeds addon pages and recommendations.
    @ObservationIgnored private var known: [String: AddonSummary] = [:]
    @ObservationIgnored private var loadedWithAdult: Bool?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    private init() {}

    // MARK: Discover

    func loadDiscover(force: Bool = false) async {
        let adult = AppSettings.shared[.showAdult]
        if hasLoadedDiscover, !force, loadedWithAdult == adult { return }
        guard !isLoadingDiscover else { return }
        isLoadingDiscover = true
        defer { isLoadingDiscover = false }

        async let spotlightPick = AddonCatalogIndex.spotlight(showAdult: adult)
        async let rising = AddonCatalogIndex.trending(showAdult: adult)
        async let best = AddonCatalogIndex.top(showAdult: adult)
        async let fresh = AddonCatalogIndex.newest(showAdult: adult)
        async let listedCategories = AddonCatalogIndex.categories()

        let pick = await spotlightPick
        trending = remember(await rising)
        top = remember(await best.entries)
        newest = remember(await fresh.entries)
        categories = await listedCategories
        if let pick {
            spotlight = remember([pick.entry]).first
            spotlightIsTrending = pick.isTrending
        } else {
            spotlight = nil
        }
        loadedWithAdult = adult
        hasLoadedDiscover = true
    }

    var discoverIsEmpty: Bool { trending.isEmpty && top.isEmpty && newest.isEmpty }

    // MARK: Directory memory

    @discardableResult
    func remember(_ entries: [AddonIndexEntry]) -> [AddonSummary] {
        let summaries = entries.map(AddonSummary.init(entry:))
        for summary in summaries {
            // A trending row also carries recent stars; keep those when a plain listing repeats the addon.
            var next = summary
            if next.recentStars == nil { next.recentStars = known[summary.manifestID]?.recentStars }
            known[summary.manifestID] = next
        }
        return summaries
    }

    func listed(manifestID: String) -> AddonSummary? { known[manifestID] }

    func listed(manifestURL: String) -> AddonSummary? {
        let key = StremioAddonURL.instanceKey(manifestURL)
        return known.values.first { $0.manifestURL == manifestURL || (key != nil && StremioAddonURL.instanceKey($0.manifestURL) == key) }
    }

    /// The directory's record for a manifest, asking the directory by name when it has not been seen yet.
    func directoryRecord(manifestID: String, name: String) async -> AddonSummary? {
        if let hit = known[manifestID] { return hit }
        let page = await AddonCatalogIndex.search(query: name, showAdult: true)
        remember(page.entries)
        return known[manifestID]
    }

    /// Candidates for the "More like this" rails of an addon page.
    func recommendationPool(for target: AddonSummary) async -> [AddonSummary] {
        await loadDiscover()
        if let slug = target.categories.first?.slug {
            remember(await AddonCatalogIndex.browse(category: slug, showAdult: target.isAdult).entries)
        }
        let adult = AppSettings.shared[.showAdult]
        return known.values.filter { adult || !$0.isAdult }.sorted { ($0.stars ?? 0) > ($1.stars ?? 0) }
    }

    // MARK: Actions

    func announce(_ text: String, isError: Bool = false) {
        let next = AddonsNotice(text: text, isError: isError)
        notice = next
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled, self?.notice?.id == next.id { self?.notice = nil }
        }
    }

    /// Installs and reports the outcome in the room. Returns the error text when it fails.
    @discardableResult
    func install(manifestURL: String) async -> String? {
        do {
            let addon = try await AddonStore.shared.install(manifestURL: manifestURL)
            if StremioAccount.shared.isSignedIn, !AddonStore.shared.lastPushSucceeded {
                announce("\(addon.manifest.name) is installed on this Apple TV, but saving it to your Stremio account failed.", isError: true)
            } else {
                announce(StremioAccount.shared.isSignedIn
                         ? "\(addon.manifest.name) installed and saved to your Stremio account."
                         : "\(addon.manifest.name) installed.")
            }
            return nil
        } catch is CancellationError {
            return "The profile changed while installing. Try again."
        } catch {
            return error.localizedDescription
        }
    }

    @discardableResult
    func remove(_ addon: InstalledAddon) async -> String? {
        do {
            try await AddonStore.shared.remove(addon)
            announce("\(addon.manifest.name) removed.")
            return nil
        } catch {
            announce(error.localizedDescription, isError: true)
            return error.localizedDescription
        }
    }

    /// Pulls the account's addon collection. Returns how many addons arrived, or nil when signed out.
    func syncFromAccount() async -> Int? {
        guard StremioAccount.shared.isSignedIn else { return nil }
        let before = Set(AddonStore.shared.addons.map(\.transportUrl))
        await AddonStore.shared.sync()
        return AddonStore.shared.addons.filter { !before.contains($0.transportUrl) }.count
    }
}

@MainActor
extension AddonStore {
    /// The installed copy of an addon: the same manifest URL, or the same manifest id under another (configured) URL.
    func installedCopy(of summary: AddonSummary) -> InstalledAddon? {
        addons.first { $0.transportUrl == summary.manifestURL } ?? addons.first { $0.manifest.id == summary.manifestID }
    }
}

/// stremio:// and harbor:// addon install links.
///
///     DeepLinks.handlers.append(AddonDeepLink.handle)
enum AddonDeepLink {
    /// The https manifest URL an install link points at, or nil when the link is not an addon install.
    ///
    /// Accepted: `stremio://host/…/manifest.json`, `harbor://host/…/manifest.json`,
    /// `harbor://addon?url=<manifest or stremio link>` (also `harbor://install?url=…`, `harbor://addons/install?url=…`),
    /// and a plain https link to a manifest.json.
    static func manifestURL(from url: URL) -> String? {
        let raw = url.absoluteString
        let scheme = url.scheme?.lowercased() ?? ""
        let pointsAtManifest = raw.range(of: #"manifest\.json(\?.*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil

        switch scheme {
        case "stremio":
            guard pointsAtManifest else { return nil }
            return try? StremioAddonURL.manifestURL(from: raw)
        case "harbor":
            if ["addon", "addons", "install"].contains(url.host?.lowercased() ?? ""),
               let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
               let target = items.first(where: { ["url", "manifest"].contains($0.name.lowercased()) })?.value?.nilIfEmpty {
                return try? StremioAddonURL.manifestURL(from: target)
            }
            guard pointsAtManifest else { return nil }
            return try? StremioAddonURL.manifestURL(from: "stremio://" + raw.dropFirst("harbor://".count))
        case "http", "https":
            guard pointsAtManifest else { return nil }
            return try? StremioAddonURL.manifestURL(from: raw)
        default:
            return nil
        }
    }

    /// Queues the install for confirmation and brings the Addons room forward. Nothing is installed until the viewer agrees.
    @discardableResult
    static func handle(_ url: URL) -> Bool {
        guard let manifest = manifestURL(from: url) else { return false }
        Task { @MainActor in
            AddonsRoomModel.shared.pendingInstall = AddonPendingInstall(manifestURL: manifest)
            // `.harborOpenRoom`, spelled out because the app shell that declares it is outside this feature's typecheck.
            NotificationCenter.default.post(name: Notification.Name("harbor.openRoom"), object: RoomID.addons.rawValue)
        }
        return true
    }
}
