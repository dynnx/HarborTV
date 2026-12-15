import Foundation

/// Subling's side of the remote: whether it can run for what is playing, and its switch.
@MainActor
enum RemoteSublingHooks {
    static var isAvailable: (PlayerSession) -> Bool = { _ in false }
    static var isEnabled: (PlayerSession) -> Bool = { _ in false }
    static var setEnabled: (PlayerSession, Bool) -> Void = { _, _ in }
}

/// What is playing, as one value with a revision number that moves on every change a remote should hear about
/// (play, pause, a jump, tracks, the title) but not on every tick of the clock. Feeds the system's Now Playing and the
/// iPhone remote.
@MainActor
final class PlaybackMonitor {
    static let shared = PlaybackMonitor()

    struct Track: Equatable {
        var id: String
        var label: String
        var selected: Bool
        var json: [String: Any] { ["id": id, "label": label, "selected": selected] }
    }

    /// Everything but the clock.
    private struct Facts: Equatable {
        var sessionID: String
        var metaID: String?
        var type: String
        var videoID: String?
        var title: String
        var subtitle: String?
        var artwork: String?
        var isLive: Bool
        var paused: Bool
        var buffering: Bool
        var duration: Double
        var rate: Double
        var volume: Double
        var hasNext: Bool
        var skipLabel: String?
        var error: String?
        var audio: [Track]
        var subtitles: [Track]
        var sublingAvailable: Bool
        var sublingEnabled: Bool
    }

    /// Starts from the clock, so a remote that was following before a relaunch never mistakes old for current.
    private(set) var revision = Int(Date().timeIntervalSince1970) % 1_000_000_000
    private weak var session: PlayerSession?
    private var facts: Facts?
    private var anchor: (position: Double, at: Date)?
    private var ticker: Task<Void, Never>?
    /// Between two requests of one sitting (next episode, another stream) the old facts stay up as "buffering".
    private var handoverEnds: Date?
    /// What `/open` is preparing, and why the last one failed.
    private var opening: (title: String, poster: String?)?
    private var openError: String?
    /// Harbor's own loudness, set from the iPhone. Kept for the next episode, which starts a new engine.
    private var volume: Double?
    private var volumeBeforeMute = 100.0
    private var typing: RemoteTyping.Field?

    private init() {}

    // MARK: Session

    func attach(_ session: PlayerSession) {
        self.session = session
        handoverEnds = nil
        opening = nil
        openError = nil
        sample()
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                self.sample()
                tick += 1
                if tick % 4 == 0, self.session?.phase == .playing { PlayerAudioSession.reclaimIfMixing() }
                if self.session == nil, self.handoverEnds == nil {
                    self.ticker = nil
                    return
                }
            }
        }
    }

    func sessionStopped(_ stopped: PlayerSession, replacing: Bool) {
        guard session === stopped else { return }
        session = nil
        if replacing { handoverEnds = Date().addingTimeInterval(4) }
        sample()
    }

    func setOpening(title: String, poster: String?) {
        opening = (title, poster)
        openError = nil
        revision += 1
    }

    func finishOpening(error: String?) {
        guard opening != nil || error != nil else { return }
        opening = nil
        openError = error
        revision += 1
        guard let error else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if self?.openError == error { self?.clearOpenError() }
        }
    }

    func clearOpenError() {
        guard openError != nil else { return }
        openError = nil
        revision += 1
    }

    /// Reads the player and moves the revision when something changed.
    func sample() {
        let field = RemoteTyping.field
        if field != typing {
            typing = field
            revision += 1
        }
        guard let session, !session.stopped else {
            if let ends = handoverEnds, Date() < ends, var kept = facts {
                kept.buffering = true
                set(kept)
                return
            }
            handoverEnds = nil
            session = nil
            guard facts != nil else { return }
            facts = nil
            anchor = nil
            revision += 1
            VideoNowPlaying.shared.clear()
            return
        }
        if let volume, session.state.volume != volume, session.state.duration > 0 || session.isLive { session.engine?.setVolume(volume) }
        let next = Self.facts(of: session)
        let now = Date()
        let position = session.state.position
        var jumped = false
        if let anchor, let facts {
            let moving = !facts.paused && !facts.buffering
            let expected = anchor.position + (moving ? now.timeIntervalSince(anchor.at) * facts.rate : 0)
            jumped = abs(position - expected) > 1.5
        }
        let changed = next != facts
        if changed || jumped || anchor == nil {
            anchor = (position, now)
            facts = next
            revision += 1
            VideoNowPlaying.shared.update(session, hasNext: next.hasNext)
        }
    }

    private func set(_ next: Facts) {
        guard next != facts else { return }
        facts = next
        revision += 1
    }

    func republishNowPlaying() {
        guard let session, !session.stopped, let facts else { return }
        VideoNowPlaying.shared.update(session, hasNext: facts.hasNext)
    }

    private static func facts(of session: PlayerSession) -> Facts {
        let request = session.request
        let state = session.state
        var error: String?
        if case .failed(let failure) = session.phase { error = failure.title }
        let buffering = error == nil && (session.phase == .opening || session.isReconnecting || state.pausedForCache)
        return Facts(
            sessionID: request.id.uuidString, metaID: request.item?.id,
            type: session.isLive ? "tv" : request.kind == .trailer ? "trailer" : request.item?.type.stremioType ?? "video",
            videoID: request.streamID, title: request.title, subtitle: request.subtitle, artwork: publicArtwork(request),
            isLive: session.isLive, paused: state.paused, buffering: buffering,
            duration: session.isLive ? 0 : (state.duration * 10).rounded() / 10, rate: state.speed,
            volume: state.volume.rounded(), hasNext: hasNext(session),
            skipLabel: session.activeSkip?.playerLabel, error: error,
            audio: labelled(state.audioTracks.map { ($0, $0.id == state.audioID || $0.isSelected) }),
            subtitles: subtitles(of: session),
            sublingAvailable: RemoteSublingHooks.isAvailable(session), sublingEnabled: RemoteSublingHooks.isEnabled(session))
    }

    static func hasNext(_ session: PlayerSession) -> Bool {
        if session.nextRequest != nil { return true }
        guard let episode = session.request.episode else { return false }
        return PlayEngine.nextEpisode(after: episode, in: session.request.episodes) != nil
    }

    // MARK: Tracks

    private static func labelled(_ tracks: [(PlayerTrack, Bool)]) -> [Track] {
        tracks.map { track, selected in
            let parts = [PlayerTrackSelection.label(track), PlayerTrackSelection.detail(track)]
            return Track(id: String(track.id), label: clean(parts.compactMap { $0 }.joined(separator: " · ")), selected: selected)
        }
    }

    /// The tracks in the file, then the ones that can be downloaded ("x3" is the fourth offer).
    private static func subtitles(of session: PlayerSession) -> [Track] {
        let state = session.state
        var out = labelled(state.subtitleTracks.map { ($0, $0.id == state.subtitleID) })
        let loaded = Set(state.subtitleTracks.compactMap(\.externalFilename))
        for (index, offer) in session.subtitleOffers.enumerated().prefix(40) where !loaded.contains(offer.url) {
            let language = PlayerLanguage.name(offer.lang)
            let title = PlayerSession.title(of: offer)
            out.append(Track(id: "x\(index)", label: clean(title == language ? title : "\(language) · \(title)"),
                             selected: session.loadingSubtitleURL == offer.url))
        }
        return out
    }

    /// Track titles come from files and addons. One that carries an address is cut off there.
    private static func clean(_ label: String) -> String {
        let cut = label.range(of: "://").map { String(label[..<$0.lowerBound]) } ?? label
        return String(cut.prefix(120))
    }

    // MARK: Artwork

    private static let publicImageHosts: Set<String> = [
        "image.tmdb.org", "images.metahub.space", "episodes.metahub.space", "live.metahub.space", "cdn.myanimelist.net",
        "s4.anilist.co", "media.kitsu.app", "media.kitsu.io", "artworks.thetvdb.com", "assets.fanart.tv", "i.ytimg.com",
    ]

    /// `url` without its query, if it is on a well-known public image host. Rated posters and media servers put a key
    /// in the address, so nothing else passes.
    static func publicArtwork(_ url: URL?) -> String? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.user == nil, parts.password == nil,
              parts.port == nil, let host = parts.host?.lowercased(), publicImageHosts.contains(host) else { return nil }
        parts.scheme = "https"
        parts.query = nil
        parts.fragment = nil
        return parts.string
    }

    private static func publicArtwork(_ request: PlaybackRequest) -> String? {
        publicArtwork(request.item?.poster) ?? publicArtwork(request.item?.backdrop) ?? publicArtwork(request.episode?.thumbnail)
            ?? request.item?.imdbID.map { "https://images.metahub.space/poster/medium/\($0)/img" }
    }

    // MARK: Remote

    func stateJSON() -> [String: Any] {
        sample()
        var out: [String: Any] = ["rev": revision, "player": NSNull()]
        out["keys"] = RemoteKeys.isAvailable
        // What this TV takes beyond the commands every Harbor TV has.
        out["can"] = ["hold", "cancel", "show", "channel"]
        out["pages"] = AppGates.isPastGates ? AppGates.visibleRooms.map(\.rawValue) : []
        if let typing { out["typing"] = typing.json }
        if let opening { out["opening"] = ["title": opening.title, "poster": opening.poster ?? NSNull()] as [String: Any] }
        if let openError { out["openError"] = openError }
        guard let facts else { return out }
        let position = session?.state.position ?? anchor?.position ?? 0
        out["player"] = [
            "sessionId": facts.sessionID, "metaId": facts.metaID ?? NSNull(), "type": facts.type, "videoId": facts.videoID ?? NSNull(),
            "title": facts.title, "subtitle": facts.subtitle ?? NSNull(), "artwork": facts.artwork ?? NSNull(),
            "isLive": facts.isLive, "paused": facts.paused, "buffering": facts.buffering,
            "position": (position * 1000).rounded() / 1000, "duration": facts.duration, "rate": facts.rate, "volume": facts.volume,
            "at": Int((Date().timeIntervalSince1970 * 1000).rounded()),
            "hasNext": facts.hasNext, "skipLabel": facts.skipLabel ?? NSNull(), "error": facts.error ?? NSNull(),
            "audio": facts.audio.map(\.json), "subtitles": facts.subtitles.map(\.json),
            "subling": ["available": facts.sublingAvailable, "enabled": facts.sublingEnabled],
        ] as [String: Any]
        return out
    }

    enum CommandOutcome { case done, nothingPlaying, invalid(String) }

    func perform(_ command: String, value: Double?, id: String?) -> CommandOutcome {
        guard let session, !session.stopped else { return .nothingPlaying }
        switch command {
        case "play": session.setPaused(false)
        case "pause": session.setPaused(true)
        case "toggle": session.togglePause()
        case "stop": session.close()
        case "next":
            guard playNext(session) else { return .invalid("There is no next episode.") }
        case "skipSegment":
            guard session.activeSkip != nil else { return .invalid("There is nothing to skip right now.") }
            session.skipActiveSegment()
        case "seek", "skip":
            guard let value else { return .invalid("A value is needed.") }
            guard session.isSeekable else { return .invalid("This cannot be moved.") }
            if command == "seek" { session.seek(to: value) } else { session.seek(by: value) }
        case "rate":
            guard let value, (0.25...4).contains(value) else { return .invalid("A rate from 0.25 to 4 is needed.") }
            guard !session.isLive else { return .invalid("Live TV plays at normal speed.") }
            session.setSpeed(value)
        case "volume":
            // The TV's own volume is out of an app's reach; this is how loud Harbor plays.
            guard let value, [-1, 0, 1].contains(value) else { return .invalid("Volume goes up, down or to mute.") }
            let now = volume ?? session.state.volume
            if value == 0 {
                volume = now > 0 ? 0 : volumeBeforeMute
                if now > 0 { volumeBeforeMute = now }
            } else {
                volume = min(100, max(0, now + value * 5))
            }
            session.engine?.setVolume(volume ?? 100)
            session.show(notice: volume == 0 ? "Muted" : "Volume \(Int(volume ?? 100))%")
        case "audio":
            guard let id, let track = session.state.audioTracks.first(where: { String($0.id) == id }) else { return .invalid("Unknown audio track.") }
            session.selectAudio(track)
        case "subtitle":
            guard let id, !id.isEmpty else { session.selectSubtitle(nil); break }
            if id.hasPrefix("x"), let index = Int(id.dropFirst()), session.subtitleOffers.indices.contains(index) {
                session.selectSubtitle(offer: session.subtitleOffers[index])
            } else if let track = session.state.subtitleTracks.first(where: { String($0.id) == id }) {
                session.selectSubtitle(track)
            } else {
                return .invalid("Unknown subtitle track.")
            }
        case "subling":
            guard let value else { return .invalid("A value is needed.") }
            guard RemoteSublingHooks.isAvailable(session) else { return .invalid("Subling is not available here.") }
            RemoteSublingHooks.setEnabled(session, value != 0)
        default:
            return .invalid("Unknown command.")
        }
        return .done
    }

    /// Plays the next episode, looking for its stream first when that has not happened yet.
    @discardableResult
    func playNext(_ session: PlayerSession) -> Bool {
        guard Self.hasNext(session) else { return false }
        if session.nextRequest != nil {
            session.playNextNow()
            return true
        }
        session.show(notice: "Finding the next episode…")
        session.resolveNext()
        Task { [weak session] in
            await session?.nextTask?.value
            guard let session, !session.stopped else { return }
            if session.nextRequest != nil { session.playNextNow() } else { session.show(notice: "No stream was found for the next episode.") }
        }
        return true
    }
}
