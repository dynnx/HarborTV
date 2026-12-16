import Foundation
import Observation

/// Live TV state: the configured playlists, their load state, and the merged lineup the screens show.
///
/// Playlist definitions and viewer preferences live in settings (per profile); parsed channels live in
/// `DiskCache.data` and are restored at launch, then refreshed when older than six hours (upstream's lifetime).
/// All downloading, parsing and lineup building happens off the main actor.
@MainActor
@Observable
final class IPTVStore {
    static let shared = IPTVStore()

    /// Cached channels older than this are shown immediately and refreshed in the background.
    nonisolated static let playlistLifetime: TimeInterval = 6 * 60 * 60
    /// Plays before a channel counts as "most watched".
    nonisolated static let mostWatchedMinimum = 3
    nonisolated static let maxStats = 200

    // MARK: Observable state

    private(set) var playlists: [IPTVPlaylist] = []
    private(set) var states: [String: IPTVLoadState] = [:]
    /// Account details of Xtream playlists, known after a successful refresh in this session.
    private(set) var accounts: [String: XtreamAccount] = [:]
    /// Channels, groups, network rows and rails for the current scope.
    private(set) var lineup = IPTVLineup.empty
    /// `lineup.channels` reordered for the guide: favourites, pins, most-watched, major networks, the rest.
    private(set) var guideOrder: [IPTVChannel] = []
    /// True while the lineup is being rebuilt after a change.
    private(set) var isBuilding = false
    private(set) var favorites: [IPTVFavorite] = []
    private(set) var favoriteIDs: Set<String> = []
    private(set) var stats: [IPTVChannelStat] = []
    private(set) var pinnedChannels: [String] = []
    private(set) var pinnedGroups: [String] = []
    private(set) var hiddenGroups: [String] = []
    private(set) var selectedCountries: [String] = []
    /// The playlist Live TV shows; nil merges every enabled playlist.
    private(set) var activePlaylistID: String?

    // MARK: Private state

    @ObservationIgnored private var data: [String: PlaylistData] = [:]
    @ObservationIgnored private var loadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var buildGeneration = 0
    @ObservationIgnored private var orderGeneration = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var maintenance: Task<Void, Never>?
    @ObservationIgnored private var lastRegion = ""
    @ObservationIgnored private var lastLanguages: [String] = []

    private struct PlaylistData {
        var live: [IPTVChannel]
        var vod: [IPTVChannel]
        var fetchedAt: Date
    }

    private init() {
        reloadSettings()
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.profileChanged() }
        }
    }

    // MARK: Derived accessors

    var channels: [IPTVChannel] { lineup.channels }
    var groups: [IPTVGroup] { lineup.groups }
    var topNetworks: [IPTVNetworkRow] { lineup.topNetworks }
    var countries: [IPTVCountry] { lineup.countries }
    /// Playlists that carry channels (guide-only sources excluded).
    var sources: [IPTVPlaylist] { playlists.filter { $0.kind != .epg } }
    var hasPlaylists: Bool { !sources.isEmpty }
    var activePlaylist: IPTVPlaylist? { activePlaylistID.flatMap { id in playlists.first { $0.id == id } } }
    /// Playlists whose channels are in the lineup.
    var scope: [IPTVPlaylist] {
        if let active = activePlaylist, active.kind != .epg { return [active] }
        return sources.filter(\.enabled)
    }
    /// True while a playlist in scope is loading and there is nothing to show yet.
    var isLoading: Bool { lineup.isEmpty && (isBuilding || scope.contains { states[$0.id]?.isLoading == true }) }
    /// The first load error among playlists in scope, when nothing could be shown.
    var error: String? { lineup.isEmpty ? scope.lazy.compactMap { self.states[$0.id]?.error }.first : nil }

    func state(of playlistID: String) -> IPTVLoadState { states[playlistID] ?? .idle }
    func playlist(id: String) -> IPTVPlaylist? { playlists.first { $0.id == id } }
    func playlist(for channel: IPTVChannel) -> IPTVPlaylist? { playlist(id: channel.playlistID) }
    func channel(id: String) -> IPTVChannel? { lineup.channel(id: id) }
    func channels(inGroup group: String?) -> [IPTVChannel] { lineup.channels(inGroup: group) }
    /// Live channels of one playlist in playlist order, whether or not it is in scope.
    func liveChannels(of playlistID: String) -> [IPTVChannel] { data[playlistID]?.live ?? [] }
    /// Movie and episode entries an M3U playlist mixed in with its channels.
    func vodEntries(of playlistID: String) -> [IPTVChannel] { data[playlistID]?.vod ?? [] }

    /// Search name and group in the current lineup, off the main actor.
    func search(_ query: String, group: String? = nil, limit: Int = 300) async -> [IPTVChannel] {
        let lineup = self.lineup
        return await Task.detached(priority: .userInitiated) { lineup.search(query, group: group, limit: limit) }.value
    }

    /// The channel's number: the playlist's own (`tvg-chno`) when it has one, else its 1-based position in the lineup.
    func number(for channel: IPTVChannel) -> String? {
        if let declared = channel.declaredNumber?.nilIfEmpty { return declared }
        return lineup.index(of: channel.id).map { String($0 + 1) }
    }

    // MARK: Lifecycle

    /// Restore cached playlists and refresh stale ones. Call when Live TV (or the app) appears; later calls are cheap.
    func start() {
        guard !started else { refreshStale(); return }
        started = true
        observeSettings()
        for playlist in playlists where playlist.enabled && playlist.kind != .epg { beginLoad(playlist.id, force: false) }
        maintenance = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(600))
                self?.refreshStale()
            }
        }
    }

    /// Refetch playlists past their lifetime and guides past theirs.
    func refreshStale() {
        guard started else { return }
        for playlist in playlists where playlist.enabled && playlist.kind != .epg {
            if let loaded = data[playlist.id] {
                if Date().timeIntervalSince(loaded.fetchedAt) > Self.playlistLifetime { beginLoad(playlist.id, force: true) }
                else { refreshGuide(playlist.id) }
            } else if loadTasks[playlist.id] == nil {
                beginLoad(playlist.id, force: false)
            }
        }
    }

    private func profileChanged() {
        for task in loadTasks.values { task.cancel() }
        loadTasks.removeAll()
        data.removeAll()
        states.removeAll()
        accounts.removeAll()
        lineup = .empty
        guideOrder = []
        IPTVEPGStore.shared.clearMemory()
        reloadSettings()
        if started {
            for playlist in playlists where playlist.enabled && playlist.kind != .epg { beginLoad(playlist.id, force: false) }
        }
    }

    private func reloadSettings() {
        let settings = AppSettings.shared
        playlists = settings[.iptvPlaylists]
        favorites = settings[.iptvFavorites]
        favoriteIDs = Set(favorites.map(\.id))
        stats = settings[.iptvChannelStats]
        pinnedChannels = settings[.iptvPinnedChannels]
        pinnedGroups = settings[.iptvPinnedGroups]
        hiddenGroups = settings[.iptvHiddenGroups]
        selectedCountries = settings[.iptvCountries]
        activePlaylistID = settings[.iptvActivePlaylist].nilIfEmpty
        lastRegion = settings[.region]
        lastLanguages = settings[.audioLanguages]
    }

    /// Region and languages decide the lineup order; rebuild when either changes in Settings.
    private func observeSettings() {
        withObservationTracking {
            _ = AppSettings.shared[.region]
            _ = AppSettings.shared[.audioLanguages]
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                let settings = AppSettings.shared
                if settings[.region] != self.lastRegion || settings[.audioLanguages] != self.lastLanguages {
                    self.lastRegion = settings[.region]
                    self.lastLanguages = settings[.audioLanguages]
                    self.rebuild()
                }
                self.observeSettings()
            }
        }
    }

    // MARK: Playlists

    @discardableResult
    func addPlaylist(_ playlist: IPTVPlaylist) -> IPTVPlaylist {
        var playlist = playlist
        if playlist.name.trimmingCharacters(in: .whitespaces).isEmpty { playlist.name = "My playlist" }
        playlists.append(playlist)
        persistPlaylists()
        if playlist.kind == .epg { refreshGuides() } else if playlist.enabled { beginLoad(playlist.id, force: true) }
        return playlist
    }

    /// Replace a playlist definition. Cached channels and guide are dropped and refetched when the source changed.
    func updatePlaylist(_ playlist: IPTVPlaylist) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        let previous = playlists[index]
        var next = playlist
        let sourceChanged = previous.signature != next.signature
        if sourceChanged { next.epgHeaderChecked = false; next.lastRefresh = nil }
        playlists[index] = next
        persistPlaylists()
        if next.kind == .epg {
            if sourceChanged || previous.enabled != next.enabled { refreshGuides(force: true) }
            return
        }
        if sourceChanged {
            dropCaches(next.id)
            if next.enabled { beginLoad(next.id, force: true) } else { rebuild() }
        } else if previous.enabled != next.enabled {
            if next.enabled, data[next.id] == nil { beginLoad(next.id, force: false) } else { rebuild() }
        }
    }

    func setEnabled(_ enabled: Bool, playlistID: String) {
        guard var playlist = playlist(id: playlistID), playlist.enabled != enabled else { return }
        playlist.enabled = enabled
        updatePlaylist(playlist)
    }

    /// False until a playlist's channels have been loaded once.
    func hasLoaded(_ id: String) -> Bool { data[id] != nil }

    /// Remove a playlist and everything remembered about it: caches, guide, favourites, pins and play history.
    func removePlaylist(_ id: String) {
        guard let removed = playlist(id: id) else { return }
        playlists.removeAll { $0.id == id }
        persistPlaylists()
        dropCaches(id)
        states[id] = nil
        accounts[id] = nil
        let prefix = "\(id)::"
        if favorites.contains(where: { $0.id.hasPrefix(prefix) }) {
            favorites.removeAll { $0.id.hasPrefix(prefix) }
            persistFavorites()
        }
        if pinnedChannels.contains(where: { $0.hasPrefix(prefix) }) {
            pinnedChannels.removeAll { $0.hasPrefix(prefix) }
            AppSettings.shared[.iptvPinnedChannels] = pinnedChannels
        }
        if stats.contains(where: { $0.id.hasPrefix(prefix) }) {
            stats.removeAll { $0.id.hasPrefix(prefix) }
            AppSettings.shared[.iptvChannelStats] = stats
        }
        IPTVEPGStore.shared.clearMatches(playlistID: id)
        LiveReminders.shared.forget(playlistID: id)
        LiveRecordingScheduler.shared.forget(playlistID: id)
        if activePlaylistID == id { setActivePlaylist(nil) }
        if removed.kind == .epg { refreshGuides(force: true) } else { rebuild() }
    }

    /// Show one playlist in Live TV, or pass nil to merge every enabled playlist.
    func setActivePlaylist(_ id: String?) {
        guard activePlaylistID != id else { return }
        activePlaylistID = id
        AppSettings.shared[.iptvActivePlaylist] = id ?? ""
        if let id, data[id] == nil, let playlist = playlist(id: id), playlist.kind != .epg { beginLoad(id, force: false) }
        rebuild()
    }

    /// Moves a playlist up (-1) or down (+1). The order decides which of two playlists with the same channel shows it.
    func movePlaylist(_ id: String, by offset: Int) {
        guard let from = playlists.firstIndex(where: { $0.id == id }), playlists.indices.contains(from + offset) else { return }
        playlists.swapAt(from, from + offset)
        persistPlaylists()
        rebuild()
    }

    /// Deletes the saved channel lists and guides and downloads them again. Playlists and everything the viewer
    /// picked stay.
    func clearCaches() {
        let sources = self.sources
        for playlist in sources { dropCaches(playlist.id) }
        rebuild()
        for playlist in sources where playlist.enabled { beginLoad(playlist.id, force: true, forceGuide: true) }
    }

    /// Bytes the saved channel lists and guides take.
    func cacheSize() async -> Int64 {
        let keys = sources.flatMap { [IPTVDiskFormat.channelsKey($0.id), IPTVDiskFormat.epgKey($0.id), IPTVGuideDirectory.key($0.id)] }
        return await Task.detached(priority: .utility) { keys.reduce(Int64(0)) { $0 + Int64(DiskCache.data.read($1)?.count ?? 0) } }.value
    }

    private func persistPlaylists() { AppSettings.shared[.iptvPlaylists] = playlists }

    private func dropCaches(_ id: String) {
        loadTasks[id]?.cancel()
        loadTasks[id] = nil
        data[id] = nil
        DiskCache.data.remove(IPTVDiskFormat.channelsKey(id))
        IPTVEPGStore.shared.clear(id)
        IPTVVodStore.shared.clear(id)
    }

    // MARK: Loading

    /// Download and parse a playlist now. Returns when it has loaded or failed (see `state(of:)`).
    func refresh(_ id: String) async {
        beginLoad(id, force: true, forceGuide: true)
        await loadTasks[id]?.value
    }

    /// Refresh every enabled playlist.
    func refreshAll() async {
        let ids = playlists.filter { $0.enabled && $0.kind != .epg }.map(\.id)
        for id in ids { beginLoad(id, force: true, forceGuide: true) }
        for id in ids { await loadTasks[id]?.value }
    }

    private func beginLoad(_ id: String, force: Bool, forceGuide: Bool = false) {
        if let running = loadTasks[id] {
            guard force else { return }
            running.cancel()
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.load(id, force: force, forceGuide: forceGuide)
        }
        loadTasks[id] = task
        Task { [weak self] in
            await task.value
            if let self, self.loadTasks[id] == task { self.loadTasks[id] = nil }
        }
    }

    private func load(_ id: String, force: Bool, forceGuide: Bool) async {
        guard let playlist = playlist(id: id), playlist.kind != .epg else { return }
        let signature = playlist.signature

        if !force, data[id] == nil {
            states[id] = .loading(channels: 0)
            let restored = await Task.detached(priority: .userInitiated) { () -> (PlaylistData, String?)? in
                guard let bytes = DiskCache.data.read(IPTVDiskFormat.channelsKey(id)),
                      let decoded = IPTVDiskFormat.decodeChannels(bytes), decoded.header.signature == signature else { return nil }
                var live: [IPTVChannel] = [], vod: [IPTVChannel] = []
                live.reserveCapacity(decoded.channels.count)
                for channel in decoded.channels {
                    if IPTVClassifier.isLive(channel) { live.append(channel) } else { vod.append(channel) }
                }
                return (PlaylistData(live: live, vod: vod, fetchedAt: decoded.header.savedAt), decoded.epgURL)
            }.value
            guard !Task.isCancelled else { return }
            if let (restored, _) = restored {
                data[id] = restored
                states[id] = .ready
                rebuild()
                refreshGuide(id)
                if Date().timeIntervalSince(restored.fetchedAt) <= Self.playlistLifetime { return }
            }
        }

        let hadData = data[id] != nil
        if !hadData { states[id] = .loading(channels: 0) }
        let container = AppSettings.shared[.iptvLiveContainer] == "m3u8" ? "m3u8" : "ts"
        let report: @Sendable (Int) -> Void = { [weak self] count in
            guard !hadData else { return }
            Task { @MainActor in
                if let self, self.states[id]?.isLoading == true { self.states[id] = .loading(channels: count) }
            }
        }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<IPTVLoader.Output, Error> in
            do {
                let output = try await IPTVLoader.load(playlist, container: container, progress: report)
                let now = Date()
                DiskCache.data.write(IPTVDiskFormat.channelsKey(id), IPTVDiskFormat.encode(
                    channels: output.live + output.vod, signature: signature, savedAt: now, epgURL: output.discoveredEPG))
                return .success(output)
            } catch {
                return .failure(error)
            }
        }.value

        guard !Task.isCancelled, let index = playlists.firstIndex(where: { $0.id == id }), playlists[index].signature == signature else { return }
        switch result {
        case .success(let output):
            data[id] = PlaylistData(live: output.live, vod: output.vod, fetchedAt: Date())
            if let account = output.account { accounts[id] = account }
            states[id] = .ready
            var updated = playlists[index]
            updated.lastRefresh = Date()
            if updated.kind == .m3u {
                // Adopting the header's guide address changes the signature; rewrite the cache under the new one.
                if updated.epgURL?.nilIfEmpty == nil, let discovered = output.discoveredEPG { updated.epgURL = discovered }
                updated.epgHeaderChecked = true
            }
            playlists[index] = updated
            persistPlaylists()
            if updated.signature != signature { resaveCache(id, signature: updated.signature) }
            rebuild()
            refreshGuide(id, force: forceGuide)
        case .failure(let error):
            if IPTVNet.isCancellation(error) { return }
            // A failed refresh keeps the cached channels on screen.
            states[id] = hadData ? .ready : .failed(IPTVNet.networkMessage(error))
        }
    }

    private func resaveCache(_ id: String, signature: String) {
        guard let loaded = data[id] else { return }
        Task.detached(priority: .utility) {
            DiskCache.data.write(IPTVDiskFormat.channelsKey(id), IPTVDiskFormat.encode(
                channels: loaded.live + loaded.vod, signature: signature, savedAt: loaded.fetchedAt, epgURL: nil))
        }
    }

    // MARK: Guide

    private var guideOnlyURLs: [String] {
        playlists.filter { $0.kind == .epg && $0.enabled }.compactMap { ($0.epgURL ?? $0.url).nilIfEmpty }
    }

    /// Loads one playlist's guide again now.
    func reloadGuide(of playlistID: String) { refreshGuide(playlistID, force: true) }

    private func refreshGuide(_ id: String, force: Bool = false) {
        guard let playlist = playlist(id: id), playlist.enabled, let loaded = data[id] else { return }
        let extra = guideOnlyURLs
        Task { await IPTVEPGStore.shared.refresh(playlist: playlist, channels: loaded.live, extraURLs: extra, force: force) }
    }

    /// Reload the guide of every loaded playlist (after a guide-only source was added, changed or removed).
    func refreshGuides(force: Bool = false) {
        for id in data.keys { refreshGuide(id, force: force) }
    }

    // MARK: Lineup

    private func rebuild() {
        buildGeneration += 1
        let generation = buildGeneration
        let lists = scope.compactMap { data[$0.id]?.live }
        guard !lists.isEmpty else {
            lineup = .empty
            guideOrder = []
            isBuilding = false
            return
        }
        let input = IPTVLineup.Input(
            lists: lists, region: AppSettings.shared[.region],
            languages: IPTVGroupRelevance.languageKeys(AppSettings.shared[.audioLanguages]),
            hiddenGroups: Set(hiddenGroups), pinnedGroups: pinnedGroups, selectedCountries: selectedCountries)
        let favorites = favoriteIDs, pins = pinnedChannels, counts = playCounts
        isBuilding = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let built = IPTVLineup.build(input)
            let order = built.guideOrder(favorites: favorites, pins: pins, playCounts: counts)
            await self?.apply(built, order: order, generation: generation)
        }
    }

    private func apply(_ built: IPTVLineup, order: [IPTVChannel], generation: Int) {
        guard buildGeneration == generation else { return }
        orderGeneration += 1
        lineup = built
        guideOrder = order
        isBuilding = false
    }

    private func apply(order: [IPTVChannel], generation: Int) {
        if orderGeneration == generation { guideOrder = order }
    }

    /// Favourites, pins and play counts only move channels around; the lineup itself stands.
    private func reorder() {
        orderGeneration += 1
        let generation = orderGeneration
        let lineup = self.lineup, favorites = favoriteIDs, pins = pinnedChannels, counts = playCounts
        guard !lineup.isEmpty else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let order = lineup.guideOrder(favorites: favorites, pins: pins, playCounts: counts)
            await self?.apply(order: order, generation: generation)
        }
    }

    private var playCounts: [String: Int] {
        Dictionary(stats.map { ($0.id, $0.count) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Favourites, pins, history

    func isFavorite(_ channel: IPTVChannel) -> Bool { favoriteIDs.contains(channel.id) }

    func toggleFavorite(_ channel: IPTVChannel) {
        if favoriteIDs.contains(channel.id) { favorites.removeAll { $0.id == channel.id } }
        else { favorites.append(IPTVFavorite(channel)) }
        persistFavorites()
        reorder()
    }

    /// Move a favourite to a new position in the favourites row.
    func moveFavorite(id: String, to index: Int) {
        guard let from = favorites.firstIndex(where: { $0.id == id }) else { return }
        let item = favorites.remove(at: from)
        favorites.insert(item, at: min(max(0, index), favorites.count))
        persistFavorites()
    }

    private func persistFavorites() {
        favoriteIDs = Set(favorites.map(\.id))
        AppSettings.shared[.iptvFavorites] = favorites
    }

    /// Favourites in saved order, as live channels where their playlist is loaded (so guide data and headers apply)
    /// and from the saved copy otherwise. Limited to the active playlist when one is selected.
    var favoriteChannels: [IPTVChannel] {
        favorites.compactMap { favorite in
            if let live = lineup.channel(id: favorite.id) { return live }
            if let active = activePlaylistID, IPTVChannel.playlistID(of: favorite.id) != active { return nil }
            return favorite.url.isEmpty ? nil : favorite.channel
        }
    }

    func isPinned(_ channel: IPTVChannel) -> Bool { pinnedChannels.contains(channel.id) }

    func togglePin(_ channel: IPTVChannel) {
        if let index = pinnedChannels.firstIndex(of: channel.id) { pinnedChannels.remove(at: index) } else { pinnedChannels.append(channel.id) }
        AppSettings.shared[.iptvPinnedChannels] = pinnedChannels
        reorder()
    }

    /// Count a play. `IPTVPlayback` calls this when it builds a live request.
    func recordPlay(_ channel: IPTVChannel) {
        guard !channel.url.isEmpty else { return }
        let previous = stats.first { $0.id == channel.id }?.count ?? 0
        stats.removeAll { $0.id == channel.id }
        stats.insert(IPTVChannelStat(id: channel.id, name: channel.name, logo: channel.logo, group: channel.group,
                                     url: channel.url, count: previous + 1, lastAt: Date()), at: 0)
        if stats.count > Self.maxStats { stats.removeLast(stats.count - Self.maxStats) }
        AppSettings.shared[.iptvChannelStats] = stats
        if previous + 1 >= Self.mostWatchedMinimum { reorder() }
    }

    func playCount(_ channelID: String) -> Int { stats.first { $0.id == channelID }?.count ?? 0 }

    func clearHistory() {
        stats = []
        AppSettings.shared[.iptvChannelStats] = []
        reorder()
    }

    private func inScope(_ stat: IPTVChannelStat) -> Bool {
        guard !stat.url.isEmpty else { return false }
        guard let active = activePlaylistID else { return true }
        return IPTVChannel.playlistID(of: stat.id) == active
    }

    /// Recently watched channels, newest first.
    func recentChannels(limit: Int = 20) -> [IPTVChannel] {
        stats.filter(inScope).sorted { $0.lastAt > $1.lastAt }.prefix(limit).map { lineup.channel(id: $0.id) ?? $0.channel }
    }

    /// Most played channels.
    func mostWatched(limit: Int = 20) -> [IPTVChannel] {
        stats.filter(inScope).sorted { $0.count != $1.count ? $0.count > $1.count : $0.lastAt > $1.lastAt }
            .prefix(limit).map { lineup.channel(id: $0.id) ?? $0.channel }
    }

    // MARK: Groups and countries

    func isGroupHidden(_ group: String) -> Bool { hiddenGroups.contains(group) }

    /// Hide or show a group everywhere. Hiding a pinned group unpins it.
    func toggleGroupHidden(_ group: String) {
        pinnedGroups.removeAll { $0 == group }
        if let index = hiddenGroups.firstIndex(of: group) { hiddenGroups.remove(at: index) } else { hiddenGroups.append(group) }
        persistGroups()
    }

    /// Pin a group to the top of the group list and the home rails. Pinning a hidden group shows it.
    func toggleGroupPinned(_ group: String) {
        hiddenGroups.removeAll { $0 == group }
        if let index = pinnedGroups.firstIndex(of: group) { pinnedGroups.remove(at: index) } else { pinnedGroups.append(group) }
        persistGroups()
    }

    /// Moves a pinned group up (-1) or down (+1).
    func movePinnedGroup(_ group: String, by offset: Int) {
        guard let from = pinnedGroups.firstIndex(of: group), pinnedGroups.indices.contains(from + offset) else { return }
        pinnedGroups.swapAt(from, from + offset)
        persistGroups()
    }

    /// Hides every group but the pinned ones, for picking a few out of a long list.
    func hideAllGroups() {
        let pinned = Set(pinnedGroups)
        var seen = Set(hiddenGroups)
        hiddenGroups += lineup.groups.map(\.name).filter { !pinned.contains($0) && seen.insert($0).inserted }
        persistGroups()
    }

    func showAllGroups() {
        hiddenGroups = []
        persistGroups()
    }

    func resetGroups() {
        pinnedGroups = []
        hiddenGroups = []
        persistGroups()
    }

    private func persistGroups() {
        AppSettings.shared[.iptvPinnedGroups] = pinnedGroups
        AppSettings.shared[.iptvHiddenGroups] = hiddenGroups
        rebuild()
    }

    /// Select or deselect a country for the home rails (see `lineup.countries`).
    func toggleCountry(_ code: String) {
        if let index = selectedCountries.firstIndex(of: code) { selectedCountries.remove(at: index) } else { selectedCountries.append(code) }
        AppSettings.shared[.iptvCountries] = selectedCountries
        rebuild()
    }

    func clearCountries() {
        guard !selectedCountries.isEmpty else { return }
        selectedCountries = []
        AppSettings.shared[.iptvCountries] = []
        rebuild()
    }
}
