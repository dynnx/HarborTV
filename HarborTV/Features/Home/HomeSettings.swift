import Foundation

extension SettingKey where Value == Bool {
    /// "Classic Stremio" Home: Continue Watching followed by every installed addon catalog, nothing else.
    static let homeClassicMode = SettingKey("home.classicMode", default: false)
    /// Show the "New episodes" row for shows in Continue Watching. Off by default, as upstream.
    static let homeNewEpisodes = SettingKey("home.newEpisodes", default: false)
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
}

/// Ids of the Home rows that are not catalog rails.
enum HomeRowID {
    static let continueWatching = "cw"
    static let continueReading = "reading"
    static let top10 = "top10"
    static let newEpisodes = "new-episodes"
}

/// The viewer's arrangement of Home: order and hidden rows, stored per profile.
enum HomeLayout {
    static var order: [String] {
        get { AppSettings.shared[.homeRowOrder] }
        set { AppSettings.shared[.homeRowOrder] = newValue }
    }

    static var hidden: Set<String> { Set(AppSettings.shared[.homeHiddenRows]) }

    static func isHidden(_ id: String) -> Bool { AppSettings.shared[.homeHiddenRows].contains(id) }

    static func setHidden(_ id: String, _ hide: Bool) {
        var list = AppSettings.shared[.homeHiddenRows].filter { $0 != id }
        if hide { list.append(id) }
        AppSettings.shared[.homeHiddenRows] = list
    }

    /// `ids` in the saved order; ids the saved order does not name keep their relative default order at the end.
    static func arranged(_ ids: [String]) -> [String] {
        let saved = order
        guard !saved.isEmpty else { return ids }
        let live = Set(ids)
        var out = saved.filter { live.contains($0) }
        let placed = Set(out)
        out.append(contentsOf: ids.filter { !placed.contains($0) })
        return out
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
    }
}
