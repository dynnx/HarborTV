import Foundation
import Observation

/// Guide data for every playlist: loads XMLTV off the main actor, keeps the trimmed result on disk, and answers
/// "what is on" for a channel. Views that call `now(for:)` re-render when that playlist's guide changes.
@MainActor
@Observable
final class IPTVEPGStore {
    static let shared = IPTVEPGStore()

    /// A guide younger than this is not refetched (upstream's in-memory lifetime).
    nonisolated static let freshFor: TimeInterval = 60 * 60
    /// A guide on disk older than this is ignored (upstream's disk lifetime).
    nonisolated static let diskLifetime: TimeInterval = 12 * 60 * 60
    /// Channels given programmes through Xtream's per-stream short EPG when a panel has no XMLTV.
    nonisolated static let shortEPGChannels = 120

    private(set) var indexes: [String: IPTVEPGIndex] = [:]
    private(set) var loading: Set<String> = []
    private(set) var errors: [String: String] = [:]
    /// Guide channels picked by hand: playlist channel id → XMLTV channel id. They win over the automatic match.
    private(set) var matches: [String: String] = AppSettings.shared[.iptvGuideMatches]

    @ObservationIgnored private var tvgCounts: [String: [String: Int]] = [:]
    @ObservationIgnored private var resolved: [String: [String: String?]] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    private init() {}

    // MARK: Lookups

    func index(for playlistID: String) -> IPTVEPGIndex? { indexes[playlistID] }
    func isLoading(_ playlistID: String) -> Bool { loading.contains(playlistID) }

    /// The channel's programmes and the time shift (seconds) to apply to them.
    private func schedule(for channel: IPTVChannel) -> (programmes: [IPTVProgramme], shift: TimeInterval)? {
        let playlistID = channel.playlistID
        guard let index = indexes[playlistID] else { return nil }
        let key: String?
        if let picked = matches[channel.id] { key = picked } else if let cached = resolved[playlistID]?[channel.id] { key = cached } else {
            key = index.key(for: channel, tvgCounts: tvgCounts[playlistID] ?? [:])
            resolved[playlistID, default: [:]][channel.id] = .some(key)
        }
        guard let key, let programmes = index.byChannel[key] else { return nil }
        // `tvg-shift` moves one channel's guide; the setting moves all of them.
        let hours = (channel.attrs["tvg-shift"].flatMap { Double($0) } ?? 0) + AppSettings.shared[.iptvEPGOffsetHours]
        return (programmes, hours * 3600)
    }

    private func shifted(_ programme: IPTVProgramme, _ shift: TimeInterval) -> IPTVProgramme {
        guard shift != 0 else { return programme }
        var copy = programme
        copy.start = programme.start.addingTimeInterval(shift)
        copy.end = programme.end.addingTimeInterval(shift)
        return copy
    }

    func hasGuide(for channel: IPTVChannel) -> Bool { schedule(for: channel) != nil }

    /// What is on now, what is next, and how far through the current programme is.
    func nowNext(for channel: IPTVChannel, at date: Date = Date()) -> IPTVNowNext {
        guard let (programmes, shift) = schedule(for: channel) else { return .empty }
        let found = IPTVEPGIndex.find(in: programmes, at: date.addingTimeInterval(-shift))
        let current = found.current.map { shifted($0, shift) }
        return IPTVNowNext(current: current, next: found.next.map { shifted($0, shift) }, progress: current?.progress(at: date))
    }

    func now(for channel: IPTVChannel, at date: Date = Date()) -> IPTVProgramme? { nowNext(for: channel, at: date).current }
    func next(for channel: IPTVChannel, at date: Date = Date()) -> IPTVProgramme? { nowNext(for: channel, at: date).next }

    /// Programmes overlapping `from`…`to`, in order, for a guide row.
    func programmes(for channel: IPTVChannel, from: Date, to: Date) -> [IPTVProgramme] {
        guard let (programmes, shift) = schedule(for: channel) else { return [] }
        return IPTVEPGIndex.slice(programmes, from: from.addingTimeInterval(-shift), to: to.addingTimeInterval(-shift)).map { shifted($0, shift) }
    }

    /// Everything the guide holds for the channel (past programmes included, for catch-up lists).
    func allProgrammes(for channel: IPTVChannel) -> [IPTVProgramme] {
        guard let (programmes, shift) = schedule(for: channel) else { return [] }
        return shift == 0 ? programmes : programmes.map { shifted($0, shift) }
    }

    // MARK: Loading

    /// Guide addresses for a playlist: its own (configured, or derived for Xtream-style addresses), then the guide-only sources.
    static func urls(for playlist: IPTVPlaylist, extra: [String]) -> [String] {
        var own: [String] = []
        if let configured = playlist.epgURL?.nilIfEmpty { own = [configured] }
        else if let creds = XtreamCredentials(playlistURL: playlist.url) {
            let client = XtreamClient(creds)
            own = [client.xmltvURL, client.epgFallbackURL]
        }
        var seen = Set<String>()
        return (own + extra).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Load or refresh the guide of `playlist` for its live `channels`. Returns once the guide is current.
    /// Addresses are tried in order until one yields programmes. Safe to call repeatedly: a fresh guide returns at once
    /// and concurrent calls share one download.
    func refresh(playlist: IPTVPlaylist, channels: [IPTVChannel], extraURLs: [String] = [], force: Bool = false) async {
        let id = playlist.id
        if let running = tasks[id] {
            if !force { await running.value; return }
            running.cancel()
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.load(playlist: playlist, channels: channels, urls: Self.urls(for: playlist, extra: extraURLs), force: force)
        }
        tasks[id] = task
        await task.value
        if tasks[id] == task { tasks[id] = nil }
    }

    private func load(playlist: IPTVPlaylist, channels: [IPTVChannel], urls: [String], force: Bool) async {
        let id = playlist.id
        let signature = urls.joined(separator: "|")

        let counts = await Task.detached(priority: .utility) { Self.tvgCounts(channels) }.value
        guard !Task.isCancelled else { return }
        tvgCounts[id] = counts
        resolved[id] = nil

        guard !urls.isEmpty else {
            if indexes[id] != nil { indexes[id] = nil }
            errors[id] = nil
            if playlist.kind == .xtream { await hydrateShortEPG(playlist: playlist, channels: channels, signature: signature) }
            return
        }
        if let current = indexes[id], current.signature != signature { indexes[id] = nil }
        if indexes[id] == nil {
            let restored = await Task.detached(priority: .utility) { () -> IPTVEPGIndex? in
                guard let data = DiskCache.data.read(IPTVDiskFormat.epgKey(id), maxAge: Self.diskLifetime),
                      let index = IPTVDiskFormat.decodeEPG(data), index.signature == signature, !index.isEmpty else { return nil }
                return index
            }.value
            guard !Task.isCancelled else { return }
            if let restored, Date().timeIntervalSince(restored.fetchedAt) < Self.diskLifetime { publish(restored, for: id) }
        }
        if !force, let current = indexes[id], Date().timeIntervalSince(current.fetchedAt) < Self.freshFor { return }

        loading.insert(id)
        errors[id] = nil
        defer { loading.remove(id) }
        let userAgent = playlist.userAgent
        let picked = Set(matches.filter { $0.key.hasPrefix("\(id)::") }.values)
        let result = await Task.detached(priority: .utility) { () -> Result<IPTVEPGIndex, Error> in
            let filter = Self.filter(for: channels, picked: picked)
            var lastError: Error = IPTVError("No EPG URL available for this playlist")
            for url in urls {
                do {
                    let output = try await XMLTVParser.download(url, userAgent: userAgent, filter: filter)
                    if output.programmeCount == 0 { lastError = IPTVError("EPG endpoint returned no programs"); continue }
                    let index = IPTVEPGIndex(programmes: output.programmes, channelMeta: output.channels, fetchedAt: Date(), signature: signature)
                    DiskCache.data.write(IPTVDiskFormat.epgKey(id), IPTVDiskFormat.encode(epg: index))
                    IPTVGuideDirectory.save(output.directory, playlistID: id)
                    return .success(index)
                } catch {
                    if IPTVNet.isCancellation(error) || Task.isCancelled { return .failure(CancellationError()) }
                    lastError = error
                }
            }
            return .failure(lastError)
        }.value

        guard !Task.isCancelled else { return }
        switch result {
        case .success(let index):
            publish(index, for: id)
        case .failure(let error):
            if IPTVNet.isCancellation(error) { return }
            // A stale guide stays on screen; the error is only surfaced when there is nothing to show.
            if indexes[id] == nil {
                errors[id] = error.localizedDescription
                if playlist.kind == .xtream { await hydrateShortEPG(playlist: playlist, channels: channels, signature: signature) }
            }
        }
    }

    private func publish(_ index: IPTVEPGIndex, for playlistID: String) {
        indexes[playlistID] = index
        resolved[playlistID] = nil
    }

    /// Xtream panels without a working XMLTV still answer `get_short_epg` per stream; fill the first channels from that.
    private func hydrateShortEPG(playlist: IPTVPlaylist, channels: [IPTVChannel], signature: String) async {
        guard let creds = playlist.xtreamCredentials else { return }
        let id = playlist.id
        let client = XtreamClient(creds, userAgent: playlist.userAgent)
        let targets = channels.prefix(Self.shortEPGChannels).compactMap { channel -> (String, String)? in
            channel.xtreamStreamID.map { ($0, channel.tvgID ?? channel.id) }
        }
        guard !targets.isEmpty else { return }
        loading.insert(id)
        defer { loading.remove(id) }
        let rows = await Task.detached(priority: .utility) { () -> [String: [IPTVProgramme]] in
            var out: [String: [IPTVProgramme]] = [:]
            // A few at a time: panels count API calls against the account's connection limit.
            var next = 0
            await withTaskGroup(of: (String, [IPTVProgramme]).self) { group in
                func enqueue() {
                    guard next < targets.count else { return }
                    let (streamID, key) = targets[next]
                    next += 1
                    group.addTask { (key, await client.shortEPG(streamID: streamID, channelKey: key)) }
                }
                for _ in 0..<3 { enqueue() }
                for await (key, programmes) in group {
                    if !programmes.isEmpty, out[key] == nil { out[key] = programmes }
                    if !Task.isCancelled { enqueue() }
                }
            }
            return out
        }.value
        guard !Task.isCancelled, !rows.isEmpty else { return }
        let base = indexes[id] ?? IPTVEPGIndex(sanitized: [:], channelMeta: [:], fetchedAt: Date(), signature: signature)
        publish(base.merging(rows, fetchedAt: Date()), for: id)
        errors[id] = nil
    }

    func clear(_ playlistID: String) {
        tasks[playlistID]?.cancel()
        tasks[playlistID] = nil
        indexes[playlistID] = nil
        errors[playlistID] = nil
        loading.remove(playlistID)
        tvgCounts[playlistID] = nil
        resolved[playlistID] = nil
        DiskCache.data.remove(IPTVDiskFormat.epgKey(playlistID))
        IPTVGuideDirectory.remove(playlistID)
    }

    // MARK: Matches by hand

    /// Gives `channel` the listings of one guide channel; nil goes back to the automatic match. Returns whether the
    /// guide has to be loaded again, because the listings of that guide channel were not kept the last time.
    @discardableResult
    func setMatch(_ guideID: String?, for channel: IPTVChannel) -> Bool {
        matches[channel.id] = guideID
        AppSettings.shared[.iptvGuideMatches] = matches
        resolved[channel.playlistID]?[channel.id] = nil
        guard let guideID else { return false }
        return indexes[channel.playlistID]?.byChannel[guideID] == nil
    }

    /// Forgets the matches of one playlist, or all of them.
    func clearMatches(playlistID: String? = nil) {
        let kept = playlistID.map { id in matches.filter { !$0.key.hasPrefix("\(id)::") } } ?? [:]
        guard kept.count != matches.count else { return }
        matches = kept
        AppSettings.shared[.iptvGuideMatches] = kept
        resolved.removeAll()
    }

    /// The guide channel Harbor found for `channel` by itself.
    func automaticMatch(for channel: IPTVChannel) -> String? {
        indexes[channel.playlistID]?.key(for: channel, tvgCounts: tvgCounts[channel.playlistID] ?? [:])
    }

    /// Forget loaded guides without touching the disk copies (profile switch).
    func clearMemory() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        indexes.removeAll()
        errors.removeAll()
        loading.removeAll()
        tvgCounts.removeAll()
        resolved.removeAll()
        matches = AppSettings.shared[.iptvGuideMatches]
    }

    /// How many channels of the playlist share this channel's tvg-id (1 means the guide match is unambiguous).
    func tvgCount(for channel: IPTVChannel) -> Int {
        channel.tvgID.flatMap { tvgCounts[channel.playlistID]?[$0] } ?? 0
    }

    func clearAll() {
        for id in Set(indexes.keys).union(tasks.keys) { clear(id) }
    }

    // MARK: Helpers

    nonisolated static func tvgCounts(_ channels: [IPTVChannel]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for channel in channels { if let id = channel.tvgID { counts[id, default: 0] += 1 } }
        return counts
    }

    /// Keep only what these channels can show: their tvg-ids and names, in a window sized by their deepest archive.
    nonisolated static func filter(for channels: [IPTVChannel], picked: Set<String> = [], now: Date = Date()) -> XMLTVParser.Filter {
        var ids = picked, names = Set<String>()
        var archiveDays = 0.0
        for channel in channels {
            if let id = channel.tvgID { ids.insert(id) }
            let key = IPTVEPGIndex.nameKey(channel.name)
            if key.count >= 3 { names.insert(key) }
            if !channel.attrs.isEmpty, let days = IPTVCatchup.archiveDays(channel) { archiveDays = max(archiveDays, days) }
        }
        let (start, end) = XMLTVParser.Filter.window(around: now, archiveDays: archiveDays)
        return XMLTVParser.Filter(windowStart: start, windowEnd: end, tvgIDs: ids, nameKeys: names)
    }
}
