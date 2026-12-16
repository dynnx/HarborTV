import Foundation

extension SettingKey where Value == Int {
    /// Seconds a playing video may stand still before another source takes over at the same spot. 0 never switches.
    static let playerStallSwitchWait = SettingKey("player.stallSwitchWait", default: 15)
}

/// Switching to another source when the one that is playing dries up (the iPhone's and the desktop's stall switch).
/// Streams that never start are `playerStallWait`'s business.
extension PlayerSession {
    static let maxStallSources = 4
    private static var stallRecord: (key: String, tried: Set<String>, switches: Int)?

    private var stallKey: String { "\(request.item?.id ?? "")|\(request.episode?.id ?? "")" }

    /// Heartbeat while the picture stands still.
    func switchAfterStallIfNeeded(since: Date, now: Date) {
        let wait = AppSettings.shared[.playerStallSwitchWait]
        guard wait > 0, !isLive, request.kind == .video, request.item != nil, !stallSwitching, !stallGaveUp, !failingOver,
              now.timeIntervalSince(since) >= Double(wait) else { return }
        stallSwitching = true
        Task { [weak self] in
            await self?.switchAfterStall()
            self?.stallSwitching = false
        }
    }

    private func switchAfterStall() async {
        var record = PlayerSession.stallRecord.flatMap { $0.key == stallKey ? $0 : nil } ?? (key: stallKey, tried: [], switches: 0)
        guard record.switches < PlayerSession.maxStallSources else { return giveUpOnStall() }
        show(notice: "This source stopped sending. Looking for another one.")
        let choices = await loadAlternatives()
        if let current = choices.first(where: \.isCurrent) { record.tried.insert(current.id) }
        for choice in choices where !choice.isCurrent && !record.tried.contains(choice.id) {
            // It came back while we were looking.
            guard !stopped, state.pausedForCache else { return }
            record.tried.insert(choice.id)
            PlayerSession.stallRecord = record
            guard var next = try? await choice.resolve() else { continue }
            guard !stopped, state.pausedForCache else { return }
            record.switches += 1
            PlayerSession.stallRecord = record
            next.startAt = lastGoodPosition >= 5 ? lastGoodPosition : request.startAt
            replace(with: next)
            return
        }
        giveUpOnStall()
    }

    /// Nothing to switch to: keep waiting. The stream is opened again after a while, as always.
    private func giveUpOnStall() {
        guard !stopped, state.pausedForCache else { return }
        stallGaveUp = true
        show(notice: "No other source was found. Still waiting for this one.")
    }
}
