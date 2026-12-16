import Foundation

/// Choices that belong to the evening and not to one video: they move along to the next episode, another stream or
/// another channel, and end when the player closes.
struct PlayerCarry {
    var savedAt = Date()
    var itemID: String?
    var episodeID: String?
    var sleepOption: PlayerSleepOption
    var sleepDeadline: Date?
    var showStats: Bool
    var muted: Bool
    var audioDelay: Double
    var speed: Double
    var secondSubtitle: PlayerSecondSubtitle?
    var autoAdvances: Int
}

extension PlayerSession {
    private static var carry: PlayerCarry?

    func saveCarry(_ reason: StopReason) {
        guard reason == .replacing else {
            PlayerSession.carry = nil
            return
        }
        PlayerSession.carry = PlayerCarry(
            itemID: request.item?.id, episodeID: request.episode?.id, sleepOption: sleepOption, sleepDeadline: sleepDeadline,
            showStats: showStats, muted: muted, audioDelay: audioDelay, speed: speed, secondSubtitle: secondSubtitleChoice,
            autoAdvances: autoAdvances)
    }

    /// From `init`.
    func takeCarry() {
        guard let carry = PlayerSession.carry else { return }
        PlayerSession.carry = nil
        guard Date().timeIntervalSince(carry.savedAt) < 120 else { return }
        showStats = carry.showStats
        muted = carry.muted
        sleepOption = carry.sleepOption
        sleepDeadline = carry.sleepDeadline
        if carry.sleepOption == .endOfNextItem, carry.episodeID != request.episode?.id { sleepOption = .endOfItem }
        guard let id = carry.itemID, id == request.item?.id else { return }
        autoAdvances = carry.autoAdvances
        if request.kind == .video { speed = carry.speed }
        secondSubtitleChoice = carry.secondSubtitle
        // A late sound track belongs to the file: only the same episode keeps the correction.
        if carry.episodeID == request.episode?.id { audioDelay = carry.audioDelay }
    }

    // MARK: Still watching?

    /// True when enough episodes have followed each other without anybody touching the remote.
    var asksStillWatching: Bool {
        let limit = AppSettings.shared[.playerStillWatchingAfter]
        return limit > 0 && autoAdvances + 1 >= limit
    }

    func viewerIsHere() {
        if autoAdvances != 0 { autoAdvances = 0 }
    }

    func advanceAutomatically(to next: PlaybackRequest) {
        autoAdvances += 1
        replace(with: next)
    }
}
