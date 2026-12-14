import Foundation
import MediaPlayer
import UIKit

/// When the viewer last used Play/Pause on the Siri Remote inside the player. tvOS may deliver that press twice, as a
/// button press and as a system media command; the player acts on the press and the command is dropped.
@MainActor
enum LocalPlayPause {
    private static var downSince: Date?
    private static var lastUp = Date.distantPast
    private static var lastCommand = Date.distantPast
    /// The command for the press now under way came first and was already carried out.
    private(set) static var isRepeat = false

    static func pressBegan() {
        isRepeat = Date().timeIntervalSince(lastCommand) < 0.4
        downSince = Date()
    }
    static func commandActed() { lastCommand = Date() }
    static func pressEnded() {
        downSince = nil
        lastUp = Date()
    }

    static var isRecent: Bool {
        if let downSince, Date().timeIntervalSince(downSince) < 30 { return true }
        return Date().timeIntervalSince(lastUp) < 0.7
    }
}

/// Publishes the playing video to the system (Now Playing on this Apple TV, and the Lock Screen and Control Center of
/// nearby iPhones) and answers the system's media commands. Driven by `PlaybackMonitor`.
@MainActor
final class VideoNowPlaying {
    static let shared = VideoNowPlaying()

    /// True while the system's Now Playing belongs to video, so music must not write to it.
    static var ownsSystem: Bool { shared.active || PlayerPresenter.shared.current != nil }

    private var active = false
    private var targets: [(MPRemoteCommand, Any)] = []
    private var artwork: (url: URL, image: MPMediaItemArtwork)?
    private var artworkTask: Task<Void, Never>?
    private var artworkLoading: URL?
    private weak var session: PlayerSession?

    private init() {}

    func update(_ session: PlayerSession, hasNext: Bool) {
        self.session = session
        if !active {
            active = true
            install()
        }
        let state = session.state
        let live = session.isLive
        let center = MPRemoteCommandCenter.shared()
        let step = NSNumber(value: max(5, AppSettings.shared[.playerSeekStep]))
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.stopCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = session.isSeekable
        center.skipBackwardCommand.isEnabled = session.isSeekable
        center.skipForwardCommand.preferredIntervals = [step]
        center.skipBackwardCommand.preferredIntervals = [step]
        center.changePlaybackPositionCommand.isEnabled = session.isSeekable
        center.nextTrackCommand.isEnabled = hasNext
        center.previousTrackCommand.isEnabled = false
        center.changeShuffleModeCommand.isEnabled = false
        center.changeRepeatModeCommand.isEnabled = false

        let moving = session.phase == .playing && !state.paused && !state.pausedForCache && !state.eofReached
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: session.request.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: live,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: state.position,
            MPNowPlayingInfoPropertyPlaybackRate: moving ? state.speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let subtitle = session.request.subtitle, !subtitle.isEmpty { info[MPMediaItemPropertyArtist] = subtitle }
        if !live, state.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = state.duration }
        let picture = session.request.item?.poster ?? session.request.episode?.thumbnail ?? session.request.item?.backdrop
        if let artwork, artwork.url == picture { info[MPMediaItemPropertyArtwork] = artwork.image }
        let system = MPNowPlayingInfoCenter.default()
        system.nowPlayingInfo = info
        system.playbackState = moving ? .playing : .paused
        loadArtwork(picture)
    }

    /// Playback ended: removes the title and the commands.
    func clear() {
        guard active else { return }
        active = false
        session = nil
        artworkTask?.cancel()
        artworkLoading = nil
        artwork = nil
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets = []
        let system = MPNowPlayingInfoCenter.default()
        system.nowPlayingInfo = nil
        system.playbackState = .stopped
    }

    private func loadArtwork(_ url: URL?) {
        guard let url, artwork?.url != url, artworkLoading != url else { return }
        artworkLoading = url
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            let image = await ImageLoader.shared.load(url, maxPixel: 1000)
            guard !Task.isCancelled, let self, self.active, self.artworkLoading == url, let image else { return }
            self.artwork = (url, MPMediaItemArtwork(boundsSize: image.size) { _ in image })
            PlaybackMonitor.shared.republishNowPlaying()
        }
    }

    // MARK: Commands

    private func install() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerSession, MPRemoteCommandEvent) -> Bool) {
            let target = command.addTarget { [weak self] event in
                var result = MPRemoteCommandHandlerStatus.noActionableNowPlayingItem
                let run: @MainActor () -> Void = {
                    guard let self, self.active, let session = self.session, !session.stopped else { return }
                    result = action(session, event) ? .success : .commandFailed
                }
                if Thread.isMainThread { MainActor.assumeIsolated { run() } } else { DispatchQueue.main.sync { MainActor.assumeIsolated { run() } } }
                return result
            }
            targets.append((command, target))
        }
        on(center.playCommand) { session, _ in Self.unlessLocal(session) { $0.setPaused(false) } }
        on(center.pauseCommand) { session, _ in Self.unlessLocal(session) { $0.setPaused(true) } }
        on(center.togglePlayPauseCommand) { session, _ in Self.unlessLocal(session) { $0.togglePause() } }
        on(center.stopCommand) { session, _ in session.close(); return true }
        on(center.skipForwardCommand) { session, event in
            session.seek(by: (event as? MPSkipIntervalCommandEvent)?.interval ?? 10)
            return session.isSeekable
        }
        on(center.skipBackwardCommand) { session, event in
            session.seek(by: -((event as? MPSkipIntervalCommandEvent)?.interval ?? 10))
            return session.isSeekable
        }
        on(center.changePlaybackPositionCommand) { session, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent, session.isSeekable else { return false }
            session.seek(to: event.positionTime)
            return true
        }
        on(center.nextTrackCommand) { session, _ in PlaybackMonitor.shared.playNext(session) }
    }

    /// Runs a play or pause command unless it is the Siri Remote press the player already acts on. The command can
    /// arrive just before the press, hence the short wait.
    private static func unlessLocal(_ session: PlayerSession, _ action: @escaping @MainActor (PlayerSession) -> Void) -> Bool {
        guard !LocalPlayPause.isRecent else { return true }
        Task { @MainActor [weak session] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !LocalPlayPause.isRecent, let session, !session.stopped else { return }
            LocalPlayPause.commandActed()
            action(session)
        }
        return true
    }
}
