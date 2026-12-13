import Foundation

/// The stream Play starts without asking: upstream's primary pick, restricted to what this device can play.
func bestStream(in collection: StreamCollection) -> RankedStream? {
    collection.best
}

/// The stream that continues the previous episode's release: the same `bingeGroup`, so quality, audio and
/// subtitles stay the same across a binge. Cached copies come first; nil when the group has no playable stream.
func matching(bingeGroup: String?, in collection: StreamCollection) -> RankedStream? {
    guard let bingeGroup, !bingeGroup.isEmpty else { return nil }
    let candidates = collection.streams.filter { $0.bingeGroup == bingeGroup && $0.playability.isPlayable }
    return candidates.first { $0.isCached } ?? candidates.first
}

extension StreamCollection {
    /// What to auto-play for the next episode: the previous stream's binge group when it is still offered, else the best pick.
    func autoPick(continuing bingeGroup: String?) -> RankedStream? {
        matching(bingeGroup: bingeGroup, in: self) ?? bestStream(in: self)
    }
}
