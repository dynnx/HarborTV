import Foundation

/// What pressing Play does (upstream `instantPlay`).
enum PlayMode: String, Codable, CaseIterable, Sendable {
    /// Always show the stream picker.
    case ask
    /// Start the best stream as soon as the results settle; the picker stays one press away.
    case autoBest

    var title: String {
        switch self {
        case .ask: return "Ask every time"
        case .autoBest: return "Play the best source"
        }
    }
    var detail: String {
        switch self {
        case .ask: return "Pick a source from the list each time"
        case .autoBest: return "Starts on its own after a short countdown you can cancel"
        }
    }
}

extension SettingKey where Value == PlayMode {
    static let playMode = SettingKey("play.mode", default: PlayMode.autoBest)
}

extension SettingKey where Value == Bool {
    /// Later episodes of a show prefer the source the last one played from (same release line, else same addon and quality).
    static let playKeepSource = SettingKey("play.keepSource", default: true)
}

extension SettingKey where Value == Int {
    /// Seconds the auto-play card waits before it starts, 0…10.
    static let playAutoCountdownSec = SettingKey("play.autoCountdownSec", default: 3)
}

extension SettingKey where Value == [PlaySourceMemory] {
    /// The source each recently played title used, newest first. Managed by `PlaySourceMemory`.
    static let playSourceMemory = SettingKey("play.sourceMemory", default: [PlaySourceMemory]())
}

/// The source a title last played from (upstream's playback-history entry, reduced to what matching needs).
struct PlaySourceMemory: Codable, Hashable, Sendable {
    var titleID: String
    var bingeGroup: String?
    var infoHash: String?
    /// Manifest id of the addon.
    var addonID: String
    var resolution: StreamResolution
    var source: StreamSourceKind
    var releaseGroup: String?

    private static let limit = 40

    init(titleID: String, stream: RankedStream) {
        self.titleID = titleID
        bingeGroup = stream.bingeGroup?.nilIfEmpty
        infoHash = stream.offer.infoHash?.lowercased().nilIfEmpty
        addonID = stream.addon.id
        resolution = stream.facts.resolution
        source = stream.facts.source
        releaseGroup = stream.facts.releaseGroupNormalized?.nilIfEmpty
    }

    /// Upstream `streamMatchesSource`: the same torrent, else the same binge group, else the same addon at the same quality.
    func matches(_ stream: RankedStream) -> Bool {
        if let infoHash, let other = stream.offer.infoHash?.lowercased(), !other.isEmpty { return infoHash == other }
        if let bingeGroup, let other = stream.bingeGroup, !other.isEmpty { return bingeGroup == other }
        return stream.addon.id == addonID && stream.facts.resolution == resolution && stream.facts.source == source
    }

    /// Upstream `streamMatchesReleaseLineage`: also accepts the same release group at the same quality from the same addon.
    func matchesLineage(_ stream: RankedStream) -> Bool {
        if matches(stream) { return true }
        guard let releaseGroup, stream.facts.releaseGroupNormalized == releaseGroup else { return false }
        return stream.addon.id == addonID && stream.facts.resolution == resolution && stream.facts.source == source
    }

    /// The playable stream that continues this source, instant copies first.
    func pick(in collection: StreamCollection) -> RankedStream? {
        let playable = collection.streams.filter { $0.playability.isPlayable }
        for test in [matches, matchesLineage] {
            let hits = playable.filter(test)
            if let hit = hits.first(where: { $0.isCached }) ?? hits.first { return hit }
        }
        return nil
    }

    // MARK: Store

    static func entry(for item: MediaItem) -> PlaySourceMemory? {
        AppSettings.shared[.playSourceMemory].first { $0.titleID == item.id }
    }

    static func remember(_ stream: RankedStream, for item: MediaItem) {
        var all = AppSettings.shared[.playSourceMemory].filter { $0.titleID != item.id }
        all.insert(PlaySourceMemory(titleID: item.id, stream: stream), at: 0)
        if all.count > limit { all.removeLast(all.count - limit) }
        AppSettings.shared[.playSourceMemory] = all
    }

    /// The remembered source when the user wants later episodes to keep it.
    static func continuing(_ item: MediaItem) -> PlaySourceMemory? {
        AppSettings.shared[.playKeepSource] ? entry(for: item) : nil
    }
}
