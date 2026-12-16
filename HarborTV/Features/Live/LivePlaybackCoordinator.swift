import Foundation

/// Opens channels in the player and answers the player's live seams: channel up/down inside the list the
/// viewer started from, and the channel list (with what is on) for the in-player panel.
///
/// Call `LivePlaybackCoordinator.install()` once at launch. Plays are counted by `IPTVPlayback.request(for:)`,
/// which feeds "Recently watched" and "Most watched".
@MainActor
enum LivePlaybackCoordinator {
    /// Channels handed to the in-player list; a window around the current channel when the list is longer.
    static let panelLimit = 400

    private static var scope: LiveChannelScope = .all
    private static var list: [IPTVChannel] = []
    /// Request id → channel id, for the requests this coordinator created.
    private static var tuned: [UUID: String] = [:]
    private static var tunedOrder: [UUID] = []
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        PlayerLiveHooks.nextChannel = { request in await step(from: request, offset: 1) }
        PlayerLiveHooks.previousChannel = { request in await step(from: request, offset: -1) }
        PlayerLiveHooks.channelList = { request in await channelList(for: request) }
        LiveRecorder.install()
        LiveRecordingScheduler.shared.install()
        LiveReminders.shared.install()
        SportsAlerts.shared.install()
    }

    // MARK: Opening

    /// Play `channel`; channel up/down then walks `scope`.
    @discardableResult
    static func play(_ channel: IPTVChannel, in scope: LiveChannelScope = .all) -> Bool {
        guard let request = request(for: channel, in: scope) else { return false }
        PlayerPresenter.shared.play(request)
        return true
    }

    /// Opens a channel from anywhere, also while something else plays.
    static func open(_ channel: IPTVChannel) {
        guard PlayerPresenter.shared.current != nil else { play(channel); return }
        if let request = request(for: channel, in: .all) { PlayerPresenter.shared.replace(with: request) }
    }

    /// The live request for `channel`, remembered so the hooks can find their way back to it.
    static func request(for channel: IPTVChannel, in scope: LiveChannelScope) -> PlaybackRequest? {
        guard let request = IPTVPlayback.request(for: channel) else { return nil }
        self.scope = scope
        list = scope.channels
        if !list.contains(where: { $0.id == channel.id }) {
            self.scope = .all
            list = LiveChannelScope.all.channels
        }
        remember(request, channel: channel)
        return request
    }

    /// Replay a programme that already aired, on a channel with catch-up.
    @discardableResult
    static func playCatchup(_ programme: IPTVProgramme, on channel: IPTVChannel) -> Bool {
        guard let request = IPTVPlayback.catchupRequest(channel: channel, programme: programme) else { return false }
        PlayerPresenter.shared.play(request)
        return true
    }

    private static func remember(_ request: PlaybackRequest, channel: IPTVChannel) {
        tuned[request.id] = channel.id
        tunedOrder.append(request.id)
        if tunedOrder.count > 64 {
            for id in tunedOrder.prefix(tunedOrder.count - 64) { tuned[id] = nil }
            tunedOrder.removeFirst(tunedOrder.count - 64)
        }
    }

    // MARK: Hooks

    /// The channel a request plays: one of ours by id, otherwise (a channel opened by another feature) by address.
    static func channel(for request: PlaybackRequest) -> IPTVChannel? {
        let store = IPTVStore.shared
        if let id = tuned[request.id] {
            return list.first { $0.id == id } ?? store.channel(id: id)
        }
        let address = request.url.absoluteString
        if let hit = list.first(where: { $0.url == address || IPTVPlayback.url($0.url) == request.url }) { return hit }
        return store.channels.first { $0.url == address }
    }

    private static func activeList(containing channel: IPTVChannel) -> [IPTVChannel] {
        if list.contains(where: { $0.id == channel.id }) { return list }
        // Opened from outside Live TV, or the list changed underneath: fall back to the guide order.
        scope = .all
        list = LiveChannelScope.all.channels
        return list
    }

    private static func step(from request: PlaybackRequest, offset: Int) -> PlaybackRequest? {
        guard request.kind == .live, let current = channel(for: request) else { return nil }
        let channels = activeList(containing: current)
        guard let target = IPTVPlayback.neighbour(of: current, offset: offset, in: channels),
              let next = IPTVPlayback.request(for: target) else { return nil }
        remember(next, channel: target)
        return next
    }

    private static func channelList(for request: PlaybackRequest) -> [PlayerLiveChannel] {
        guard request.kind == .live, let current = channel(for: request) else { return [] }
        let channels = activeList(containing: current)
        let index = channels.firstIndex { $0.id == current.id } ?? 0
        var window = channels[...]
        if channels.count > panelLimit {
            let start = max(0, min(channels.count - panelLimit, index - panelLimit / 2))
            window = channels[start..<(start + panelLimit)]
        }
        let store = IPTVStore.shared
        let guide = IPTVEPGStore.shared
        let now = Date()
        let scope = self.scope
        return window.map { channel in
            PlayerLiveChannel(
                id: channel.id,
                name: channel.name,
                number: store.number(for: channel).flatMap { Int($0) },
                logo: channel.logoURL,
                nowPlaying: guide.now(for: channel, at: now)?.title,
                isCurrent: channel.id == current.id,
                resolve: {
                    try await MainActor.run {
                        guard let next = LivePlaybackCoordinator.request(for: channel, in: scope) else {
                            throw IPTVError("That channel has no playable address.")
                        }
                        return next
                    }
                })
        }
    }
}
