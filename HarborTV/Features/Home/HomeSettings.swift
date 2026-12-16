import Foundation

extension SettingKey where Value == Bool {
    /// "Classic Stremio" Home: Continue Watching followed by every installed addon catalog, nothing else.
    static let homeClassicMode = SettingKey("home.classicMode", default: false)
    /// The quiet "New for you" row: episodes that came out of shows being watched. tvOS lets no app send a notification.
    static let homeNewEpisodes = SettingKey("home.newEpisodes", default: true)
    /// Keep addon catalogs whose name duplicates one of Harbor's own rows.
    static let homeShowAllAddonRows = SettingKey("home.showAllAddonRows", default: false)
    /// The first-run "add a TMDB key / sign in" banner was dismissed.
    static let homeSetupBannerDismissed = SettingKey("home.setupBannerDismissed", default: false)
}

extension SettingKey where Value == [String] {
    /// Row ids in the order the viewer arranged them. Rows it does not name follow in their default order.
    static let homeRowOrder = SettingKey("home.rowOrder", default: [])
    /// Row ids hidden from Home (rails plus the fixed ids in `HomeRowID`).
    static let homeHiddenRows = SettingKey("home.hiddenRows", default: [])
    /// "tt…:season:episode" keys dismissed from the New episodes row.
    static let homeDismissedEpisodes = SettingKey("home.dismissedEpisodes", default: [])
    /// Extra rows (Airing Today, the anime rows) the viewer switched on.
    static let homeExtraRows = SettingKey("home.extraRows", default: [])
}

extension SettingKey where Value == [String: String] {
    /// Row id to the viewer's own name for it.
    static let homeRowNames = SettingKey("home.rowNames", default: [:])
}

extension SettingKey where Value == [String: Bool] {
    /// Row id to whether it is a numbered Top 10. Rows it does not name keep Harbor's choice.
    static let homeNumberedRows = SettingKey("home.numberedRows", default: [:])
}

/// Ids of the Home rows that are not catalog rails.
enum HomeRowID {
    static let continueWatching = "cw"
    static let continueReading = "reading"
    static let top10 = "top10"
    static let newEpisodes = "new-episodes"
    static let newChapters = "new-chapters"
    static let sports = "sports"
    static let top10Today = "tmdb-top10-today"
    static let airingToday = "tmdb-airing-today"
    static let animeRows = ["a-tmdb-crunchyroll", "a-tmdb-netflix", "a-tmdb-manga", "a-tmdb-long"]
    /// Rows that wait in Customize Home until the viewer switches them on.
    static let extras: Set<String> = Set([airingToday] + animeRows)
}

/// The viewer's arrangement of Home: order and hidden rows, stored per profile.
enum HomeLayout {
    static var order: [String] {
        get { AppSettings.shared[.homeRowOrder] }
        set { AppSettings.shared[.homeRowOrder] = newValue }
    }

    static var hidden: Set<String> {
        Set(AppSettings.shared[.homeHiddenRows]).union(HomeRowID.extras.subtracting(AppSettings.shared[.homeExtraRows]))
    }

    static func isHidden(_ id: String) -> Bool {
        HomeRowID.extras.contains(id) ? !AppSettings.shared[.homeExtraRows].contains(id) : AppSettings.shared[.homeHiddenRows].contains(id)
    }

    static func name(_ id: String) -> String? { AppSettings.shared[.homeRowNames][id] }

    /// An empty name brings Harbor's own back.
    static func rename(_ id: String, to name: String) {
        var names = AppSettings.shared[.homeRowNames]
        names[id] = name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        AppSettings.shared[.homeRowNames] = names
    }

    static func numbered(_ id: String) -> Bool? { AppSettings.shared[.homeNumberedRows][id] }

    static func setNumbered(_ id: String, _ on: Bool) {
        var rows = AppSettings.shared[.homeNumberedRows]
        rows[id] = on
        AppSettings.shared[.homeNumberedRows] = rows
    }

    static func setHidden(_ id: String, _ hide: Bool) {
        if HomeRowID.extras.contains(id) {
            AppSettings.shared[.homeExtraRows] = AppSettings.shared[.homeExtraRows].filter { $0 != id } + (hide ? [] : [id])
            return
        }
        var list = AppSettings.shared[.homeHiddenRows].filter { $0 != id }
        if hide { list.append(id) }
        AppSettings.shared[.homeHiddenRows] = list
    }

    /// `ids` in the saved order. Of the ids it does not name, the ones that lead Home by default lead here too, and the
    /// rest follow at the end.
    static func arranged(_ ids: [String]) -> [String] {
        let saved = order
        guard !saved.isEmpty else { return ids }
        let live = Set(ids)
        var out = saved.filter { live.contains($0) }
        let placed = Set(out)
        let leading = Array(ids.prefix { !placed.contains($0) })
        out.append(contentsOf: ids.dropFirst(leading.count).filter { !placed.contains($0) })
        return leading.count == ids.count ? ids : leading + out
    }

    /// Moves `id` to `index` within the arrangement of `ids` and saves the whole order.
    /// Ids saved earlier that are not live right now (another mode's rows, a disabled addon) keep their place at the end.
    static func move(_ id: String, to index: Int, among ids: [String]) {
        var list = arranged(ids)
        guard let from = list.firstIndex(of: id) else { return }
        list.remove(at: from)
        list.insert(id, at: min(max(0, index), list.count))
        let live = Set(list)
        order = list + order.filter { !live.contains($0) }
    }

    static func reset() {
        AppSettings.shared.reset(.homeRowOrder)
        AppSettings.shared.reset(.homeHiddenRows)
        AppSettings.shared.reset(.homeExtraRows)
        AppSettings.shared.reset(.homeRowNames)
        AppSettings.shared.reset(.homeNumberedRows)
    }
}
