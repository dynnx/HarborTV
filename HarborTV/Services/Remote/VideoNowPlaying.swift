import AVFoundation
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
    /// tvOS 27's Now Playing session (the `.media` route).
    private var modern: AnyObject?
    /// The silent AVPlayer's Now Playing session (the `.player` route).
    private var playerSession: VideoNowPlayingSession?

    private init() {}

    /// The video the system's buttons act on.
    var current: PlayerSession? {
        guard active, let session, !session.stopped else { return nil }
        return session
    }

    /// How the video reaches the system's Now Playing.
    private enum Route: String {
        /// A silent AVPlayer in an `MPNowPlayingSession` follows mpv; the session carries Harbor's title and buttons.
        case player
        /// tvOS 27's NowPlaying framework.
        case media
        /// `MPNowPlayingInfoCenter.default()` alone. Enough on a real Apple TV once the audio session isn't mixable
        /// (see `PlayerAudioSession.reclaimIfMixing`).
        case legacy
    }

    /// Debug builds take `HARBOR_NOWPLAYING_ROUTE=player|media|legacy`, for trying them side by side on a real TV.
    private var route: Route {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["HARBOR_NOWPLAYING_ROUTE"], let route = Route(rawValue: raw) {
            if route == .media, #unavailable(tvOS 27.0) { return .legacy }
            return route
        }
        #endif
        return .legacy
    }

    private var infoCenter: MPNowPlayingInfoCenter { playerSession?.infoCenter ?? .default() }
    private var commandCenter: MPRemoteCommandCenter { playerSession?.commandCenter ?? .shared() }

    func update(_ session: PlayerSession, hasNext: Bool) {
        self.session = session
        if #available(tvOS 27.0, *), route == .media {
            active = true
            let modern = (self.modern as? VideoMediaSession) ?? VideoMediaSession()
            self.modern = modern
            modern.update(session, hasNext: hasNext)
            #if DEBUG
            if session.phase == .playing, !session.state.paused { selfTestIfAsked() }
            #endif
            return
        }
        if !active {
            active = true
            if route == .player { playerSession = VideoNowPlayingSession() }
            install()
            #if DEBUG
            print("[NowPlaying] route: \(route.rawValue)")
            #endif
        }
        let state = session.state
        let live = session.isLive
        let center = commandCenter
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
            MPNowPlayingInfoPropertyMediaType: (session.request.parts.isEmpty ? MPNowPlayingInfoMediaType.video : .audio).rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: live,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: state.position,
            MPNowPlayingInfoPropertyPlaybackRate: moving ? state.speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let subtitle = session.request.subtitle, !subtitle.isEmpty { info[MPMediaItemPropertyArtist] = subtitle }
        if !live, state.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = state.duration }
        let picture = session.request.artwork ?? session.request.item?.poster ?? session.request.episode?.thumbnail ?? session.request.item?.backdrop
        if let artwork, artwork.url == picture { info[MPMediaItemPropertyArtwork] = artwork.image }
        let system = infoCenter
        system.nowPlayingInfo = info
        system.playbackState = moving ? .playing : .paused
        playerSession?.follow(moving: moving)
        #if DEBUG
        if moving { selfTestIfAsked() }
        print("[NowPlaying] \(session.request.title) moving=\(moving) at=\(Int(state.position)) audio=\(AVAudioSession.sharedInstance().category.rawValue) other=\(AVAudioSession.sharedInstance().isOtherAudioPlaying)")
        #endif
        loadArtwork(picture)
    }

    #if DEBUG
    /// `HARBOR_NOWPLAYING_SELFTEST=1`: some seconds into playback, sends pause and then play through the system's media
    /// service, the route a nearby iPhone's lock screen uses, so the console shows whether they reach the player.
    private var selfTested = false
    private var watching = false
    /// `HARBOR_NOWPLAYING_WATCH=1`: every 5 s, asks the system which app it thinks is playing.
    private func watchIfAsked() {
        guard !watching, ProcessInfo.processInfo.environment["HARBOR_NOWPLAYING_WATCH"] == "1" else { return }
        watching = true
        typealias GetPID = @convention(c) (DispatchQueue, @escaping @convention(block) (Int32) -> Void) -> Void
        typealias GetBool = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
        guard let lib = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
              let pidSym = dlsym(lib, "MRMediaRemoteGetNowPlayingApplicationPID"),
              let playSym = dlsym(lib, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") else { print("[NowPlaying] watch: no MediaRemote"); return }
        let getPID = unsafeBitCast(pidSym, to: GetPID.self)
        let getPlaying = unsafeBitCast(playSym, to: GetBool.self)
        let me = getpid()
        Task { @MainActor in
            while true {
                getPID(.main) { pid in
                    getPlaying(.main) { playing in
                        let av = self.playerSession.map { "active=\($0.session.isActive) \($0.debugState)" } ?? "none"
                        print("[NowPlaying] watch: system now-playing pid=\(pid) (harbor=\(me)) playing=\(playing) av=\(av)")
                    }
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func selfTestIfAsked() {
        watchIfAsked()
        guard !selfTested, ProcessInfo.processInfo.environment["HARBOR_NOWPLAYING_SELFTEST"] == "1" else { return }
        selfTested = true
        typealias Send = @convention(c) (Int32, CFDictionary?) -> Bool
        guard let lib = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
              let symbol = dlsym(lib, "MRMediaRemoteSendCommand") else { print("[NowPlaying] selftest: no MediaRemote"); return }
        let send = unsafeBitCast(symbol, to: Send.self)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            print("[NowPlaying] selftest: sending pause, accepted=\(send(1, nil))")
            try? await Task.sleep(for: .seconds(4))
            print("[NowPlaying] selftest: paused now? \(self.session?.state.paused == true)")
            print("[NowPlaying] selftest: sending play, accepted=\(send(0, nil))")
            try? await Task.sleep(for: .seconds(4))
            print("[NowPlaying] selftest: playing now? \(self.session?.state.paused == false)")
        }
    }
    #endif

    /// Playback ended: removes the title and the commands.
    func clear() {
        guard active else { return }
        active = false
        session = nil
        if #available(tvOS 27.0, *), let modern = modern as? VideoMediaSession {
            modern.end()
            self.modern = nil
            return
        }
        artworkTask?.cancel()
        artworkLoading = nil
        artwork = nil
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets = []
        let system = infoCenter
        system.nowPlayingInfo = nil
        system.playbackState = .stopped
        playerSession?.stop()
        playerSession = nil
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
        let center = commandCenter
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerSession, MPRemoteCommandEvent) -> Bool) {
            let target = command.addTarget { [weak self] event in
                #if DEBUG
                print("[NowPlaying] command arrived: \(type(of: event.command)) \(event.command)")
                #endif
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

    /// Play (`false`), pause (`true`) or toggle (`nil`) from the system, skipping the Siri Remote's own press.
    static func playPause(_ session: PlayerSession, to paused: Bool?) {
        _ = unlessLocal(session) { session in
            if let paused { session.setPaused(paused) } else { session.togglePause() }
        }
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
