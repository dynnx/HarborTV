import Foundation
import UIKit

/// The one seam between Watch Together and the player. The player announces each session it starts
/// (`TogetherPlayerLink.attach(self)` in `PlayerSession.start()`); everything else is read from the
/// session's own state. Only a weak reference is kept, and a stopped session is ignored, so there is
/// nothing to undo when the player closes.
@MainActor
enum TogetherPlayerLink {
    private(set) static weak var session: PlayerSession?

    static func attach(_ session: PlayerSession) { self.session = session }

    /// The session the room can drive: a film or an episode of a known title that is still open.
    static var active: PlayerSession? {
        guard let session, !session.stopped, session.request.kind == .video, session.request.item != nil else { return nil }
        return session
    }
}

/// What a `PlaybackRequest` is to the room: a media id, an episode and the artwork for invites.
struct TogetherMedia: Equatable {
    var metaId: String
    /// Other ids the same title goes by (IMDb, TMDB, Kitsu, MAL), so a room on "tt…" matches a player on "tmdb:…".
    var aliases: Set<String>
    var type: String            // "movie" | "series"
    var name: String
    var poster: String?
    var background: String?
    var season: Int?
    var episode: Int?
    var episodeTitle: String?

    init?(_ request: PlaybackRequest) {
        guard request.kind == .video, let item = request.item else { return nil }
        metaId = item.id
        var ids: Set<String> = [item.id]
        if let imdb = item.imdbID, !imdb.isEmpty { ids.insert(imdb) }
        if let tmdb = item.tmdbID { ids.insert("tmdb:\(tmdb)") }
        if let kitsu = item.kitsuID { ids.insert("kitsu:\(kitsu)") }
        if let mal = item.malID { ids.insert("mal:\(mal)") }
        aliases = ids
        type = request.episode != nil || item.type.isEpisodic ? "series" : "movie"
        name = item.title
        poster = item.poster?.absoluteString
        background = item.backdrop?.absoluteString
        season = request.episode?.season
        episode = request.episode?.number
        episodeTitle = request.episode?.title
    }
}

/// Keeps the local player on the room's shared timeline. A port of Harbor for iOS
/// (Harbor/Core/Together/TogetherPlayerSync.swift), itself a port of the desktop hooks
/// `use-room-sync.ts` (guest) and `use-room-host-sync.ts` (host). The decisions are the same as on
/// iOS; only the player access (`PlayerSession` and its engine state) differs.
///
/// The host owns the timeline: it publishes an anchor whenever its playback changes plus a
/// heartbeat, and applies the play / pause / seek requests guests send. Guests follow the anchor:
/// small gaps are closed by nudging the speed up to 5 %, large ones by a jump.
///
/// Nothing here is called by the player's buttons. Instead this watches the player four times a
/// second. Whatever it did itself is remembered (`imposedPaused`, `ownSeekTarget`), so a change it
/// did not make is the viewer's and is sent to the room, and a change it did make is never sent back.
@MainActor
final class TogetherPlayerSync {
    private static let tickInterval = 0.25
    /// A paused guest snaps to the host's paused frame when further off than this.
    private static let pauseSnapS = 0.1
    /// A resuming guest seeks first only when further off than this; nudging handles the rest.
    private static let resumeSeekS = 1.0
    /// After a corrective seek the playback clock needs time to settle before the next decision.
    private static let seekSettleMs = 1500.0
    private static let catchUpJumpS = 10.0
    /// A change older than this (a state replayed on join) is not announced.
    private static let activityFreshMs = 5000.0
    private static let bufferingReportMs = 1000.0
    private static let readyBufferS = 2.0
    private static let offsetSteadyMs = 1500.0
    private static let heartbeatMs = 1000.0
    /// Rapid seeks settle for this long before the host publishes once.
    private static let hostSeekSettleMs = 300.0
    private static let seekApplyDebounce = 0.12
    private static let seekCoalesceMs = 250.0
    /// Countdown before a synchronized start, long enough for every viewer to receive it.
    private static let startCountdownMs = 1500.0
    private static let causeMaxAgeMs = 3000.0
    private static let presenceInterval = 6000.0

    private unowned let store: TogetherStore
    private var client: TogetherClient { store.client }
    private var timer: Timer?

    // The player session being synced.
    private weak var vm: PlayerSession?
    private var media: TogetherMedia?
    private var mediaKey: String?
    private var readySent = false
    private var inviteSentKey: String?
    private var lastPresenceAt = 0.0
    /// Where the last seek made here was aimed and when; a jump that lands there is not the viewer's.
    private var ownSeekTarget: Double?
    private var ownSeekAt = 0.0
    /// The position at the previous look, to tell a jump from playback.
    private var watched: (position: Double, at: Double)?
    /// The speed last given to the engine (base rate times the nudge factor).
    private var appliedRate: Double?
    /// The pause state the room last put the player in; a different one is the user's doing.
    private var imposedPaused: Bool?
    private var wasReady = false
    private var wasInactive = false

    // Guest.
    private var anchor: TogetherAnchor?
    private var lastState: TogetherSyncState?
    private var lastAppliedStateAt = 0.0
    private var stallSample: (position: Double, at: Double, playing: Bool)?
    private var lastSeekAt = 0.0
    private var localHoldUntil = 0.0
    private var factor = 1.0
    private var baseRate = 1.0
    private var catchUp = false
    private var scheduledPlay: Timer?
    private var initialSyncDone = false
    private var lobbyHeld = false
    private var seenFirstState = false
    private var lastCauseId: Double?
    private var hostOnlyWarnedAt = 0.0
    private var statusSent: String?
    private var offsetSent = 0.0
    private var offsetCandidate: (value: Double, since: Double)?
    private var bufferingSince: Double?
    private var seekSeq = TogetherWire.nowMs()
    private var seekPending: Double?
    private var seekTimer: Timer?
    private var seekLastSentAt = 0.0

    // Host.
    private var hasStarted = false
    private var lastPublished: TogetherAnchor?
    private var lastPublishedAt = 0.0
    private var seekSettle: (since: Double, probe: TogetherAnchor)?
    private var pendingPlayAt: Double?
    private var playTimer: Timer?
    private var pendingCause: (by: String, action: String, at: Double)?
    private var causeId = TogetherWire.nowMs()
    private var currentCause: TogetherCause?
    private var commandSeekSeq: [String: Double] = [:]
    private var commandSeek: (position: Double, from: String)?
    private var commandSeekTimer: Timer?
    private var lastStartSentAt = 0.0

    init(store: TogetherStore) { self.store = store }

    private var now: Double { TogetherWire.nowMs() }
    private var snapshot: TogetherSnapshot { store.snapshot }
    private var isHost: Bool { store.isHost }
    private var joined: Bool { snapshot.connection == .joined }

    // MARK: Lifecycle

    /// A room was entered: start watching the player.
    func roomChanged() {
        detach()
        inviteSentKey = nil
        guard timer == nil else { return }
        timer = togetherTimer(Self.tickInterval, repeats: true) { [weak self] in self?.tick() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        detach()
        inviteSentKey = nil
    }

    func snapshotChanged(from previous: TogetherSnapshot) {
        guard store.isInRoom else { return }
        if (previous.hostClientId == store.clientId) != (snapshot.hostClientId == store.clientId) {
            // The role changed: forget what the other role was doing.
            resetHost()
            resetGuest(restoreRate: true)
            // A guest promoted in the middle of a film carries on as host from where it is.
            if isHost, snapshot.started, vm != nil { hasStarted = true }
        }
        if previous.connection == .joined, snapshot.connection != .joined {
            setFactor(1)
            cancelScheduledPlay()
            readySent = false
        }
        tick()
    }

    private func detach() {
        if let vm { restoreRate(vm) }
        appliedRate = nil
        factor = 1
        resetGuest(restoreRate: false)
        resetHost()
        vm = nil
        media = nil
        mediaKey = nil
        readySent = false
        wasReady = false
        imposedPaused = nil
        ownSeekTarget = nil
        watched = nil
        hasStarted = false
        setNotice(nil)
        store.setSyncingPlayer(false)
        client.setActivePlayback(nil)
    }

    private func resetGuest(restoreRate: Bool) {
        if restoreRate { setFactor(1) }
        anchor = nil
        lastState = nil
        lastAppliedStateAt = 0
        stallSample = nil
        lastSeekAt = 0
        localHoldUntil = 0
        catchUp = false
        cancelScheduledPlay()
        initialSyncDone = false
        lobbyHeld = false
        seenFirstState = false
        lastCauseId = nil
        if statusSent == "buffering" || offsetSent != 0 { client.sendStatus("ready") }
        statusSent = nil
        offsetSent = 0
        offsetCandidate = nil
        bufferingSince = nil
        seekTimer?.invalidate()
        seekTimer = nil
        seekPending = nil
        setNotice(nil)
    }

    private func resetHost() {
        lastPublished = nil
        currentCause = nil
        seekSettle = nil
        pendingCause = nil
        let wasCountingDown = pendingPlayAt != nil
        playTimer?.invalidate()
        playTimer = nil
        pendingPlayAt = nil
        // A countdown cut short still starts this player.
        if wasCountingDown, let vm, vm.state.paused { play(vm) }
        commandSeekTimer?.invalidate()
        commandSeekTimer = nil
        commandSeek = nil
        commandSeekSeq = [:]
    }

    // MARK: Player access

    private func currentPlayer() -> PlayerSession? { TogetherPlayerLink.active }

    /// The request as the room knows it. When the room (or the invite that led here) names this
    /// title by another of its ids, that id is used so both sides agree on the playback key.
    private func currentMedia(_ player: PlayerSession) -> TogetherMedia? {
        guard var media = TogetherMedia(player.request) else { return nil }
        let known = [snapshot.syncState?.mediaId, store.lastInviteMediaId].compactMap { $0 }
        if let match = known.first(where: { media.aliases.contains($0) }) { media.metaId = match }
        return media
    }

    private func episode(of media: TogetherMedia) -> TogetherEpisode? {
        guard let season = media.season, let episode = media.episode else { return nil }
        return TogetherEpisode(season: season, episode: episode, name: media.episodeTitle)
    }

    private func key(of media: TogetherMedia) -> String { TogetherWire.playbackKey(media.metaId, episode(of: media)) }

    /// First frame shown and the engine still there.
    private func isReady(_ vm: PlayerSession) -> Bool { vm.phase == .playing && vm.engine != nil && !vm.stopped }

    private func isPlaying(_ vm: PlayerSession) -> Bool { isReady(vm) && !vm.state.paused && !vm.state.eofReached }

    private func isBoosting(_ vm: PlayerSession) -> Bool { vm.boostSpeed != nil }

    private func buffered(_ vm: PlayerSession) -> Double { max(0, vm.state.cacheDuration) }

    private func nearEnd(_ vm: PlayerSession) -> Bool {
        vm.state.duration > 0 && vm.state.position + buffered(vm) >= vm.state.duration - 0.5
    }

    private func play(_ vm: PlayerSession) {
        imposedPaused = false
        vm.setPaused(false)
    }

    private func pause(_ vm: PlayerSession) {
        imposedPaused = true
        vm.setPaused(true)
    }

    private func seek(_ vm: PlayerSession, to seconds: Double) {
        let target = min(max(0, seconds), max(0, vm.state.duration - 1))
        ownSeekTarget = target
        ownSeekAt = now
        watched = nil
        vm.seek(to: target)
    }

    /// True once when the position moved in a way playback cannot explain and this class did not ask for.
    private func viewerSeeked(_ vm: PlayerSession, now: Double) -> Bool {
        let position = vm.state.position
        defer { watched = (position, now) }
        guard let last = watched else { return false }
        let elapsed = max(0, (now - last.at) / 1000)
        let delta = position - last.position
        // Playback covers at most the elapsed time at the current speed; allow a second of slack.
        guard delta < -1 || delta > elapsed * max(1, vm.state.speed) * 1.5 + 1 else { return false }
        if let target = ownSeekTarget, now - ownSeekAt < 30_000, abs(position - target) < 2.5 {
            ownSeekTarget = nil
            return false
        }
        // A seek made here that has only just been issued may still be on its way.
        if now - ownSeekAt < 400 { return false }
        return true
    }

    /// Hands the engine back at the speed the player shows.
    private func restoreRate(_ vm: PlayerSession) {
        if appliedRate != nil, vm.boostSpeed == nil, !vm.stopped { vm.engine?.setSpeed(vm.speed) }
        appliedRate = nil
    }

    /// Gives the engine `baseRate * factor`, and keeps the speed the player shows on the room's base rate.
    private func applyRate(_ vm: PlayerSession) {
        guard !isBoosting(vm) else { return }
        if abs(vm.speed - baseRate) > 0.01 {
            vm.setSpeed(baseRate)
            appliedRate = baseRate
        }
        let wanted = baseRate * factor
        if abs((appliedRate ?? vm.speed) - wanted) > 0.004 {
            vm.engine?.setSpeed(wanted)
            appliedRate = wanted
        }
    }

    private func setNotice(_ notice: TogetherSyncNotice?) {
        if store.syncNotice != notice { store.syncNotice = notice }
    }

    private func setFactor(_ value: Double) {
        guard abs(value - factor) >= 0.002 else { return }
        factor = value
        // Only a guest that is following the room's rate changes the engine speed.
        guard let vm, anchor != nil || appliedRate != nil else { return }
        if isHost { restoreRate(vm) } else { applyRate(vm) }
    }

    private func isDifferentMedia(_ state: TogetherSyncState, _ media: TogetherMedia) -> Bool {
        guard let id = state.mediaId else { return false }
        if id != media.metaId, !media.aliases.contains(id) { return true }
        let mine = episode(of: media)
        if (state.episode == nil) != (mine == nil) { return true }
        if let theirs = state.episode, let mine, theirs.season != mine.season || theirs.episode != mine.episode { return true }
        return false
    }

    // MARK: Tick

    private func tick() {
        guard store.isInRoom else { return }
        let player = currentPlayer()
        let newMedia = player.flatMap(currentMedia)
        let newKey = newMedia.map(key(of:))
        if player !== vm || newKey != mediaKey { attach(newMedia == nil ? nil : player, media: newMedia, key: newKey) }
        guard joined else { return }
        sendPresenceIfDue()
        guard let vm, let media else { return }
        if !readySent, isReady(vm), vm.state.duration > 0 {
            readySent = true
            client.markReady(true)
        }
        inviteIfHosting(media)
        // Away from the foreground the player pauses itself and the link is about to drop. That
        // pause is not a request to the room, but a host tells the room where it stopped so nobody
        // runs on without it.
        if UIApplication.shared.applicationState != .active {
            if !wasInactive, isHost, hasStarted, let current = liveAnchor(vm, now: now) {
                publish(current, vm, now: now, cause: currentCause)
            }
            wasInactive = true
            return
        }
        if !isReady(vm) {
            wasReady = false
            return
        }
        if !wasReady || wasInactive {
            // A fresh load (first frame, source switch, reconnect) or a return from the
            // background: whatever state the player is in now is not a request from the user.
            wasReady = true
            wasInactive = false
            imposedPaused = nil
            ownSeekTarget = nil
            watched = nil
            appliedRate = nil
            initialSyncDone = false
            lobbyHeld = false
        }
        if isHost { hostTick(vm, media) } else { guestTick(vm, media) }
    }

    private func attach(_ player: PlayerSession?, media newMedia: TogetherMedia?, key: String?) {
        let hadPlayer = vm != nil
        let last = lastPublished
        let wasHosting = isHost && hasStarted
        detach()
        // The host closed the player: stop the room's timeline where it was instead of letting
        // guests run on from the last anchor.
        if hadPlayer, player == nil, wasHosting, joined, let last, var state = snapshot.syncState,
           state.updatedBy == store.clientId {
            state.positionSeconds = TogetherTimeline.expectedPosition(last, now: now)
            state.playing = false
            state.buffering = false
            state.sampledAt = now
            state.playAt = nil
            state.cause = nil
            state.updatedAt = now
            client.publishState(state)
            client.clearInvite()
        }
        vm = player
        media = newMedia
        mediaKey = key
        store.setSyncingPlayer(player != nil)
        client.setActivePlayback(key)
        if joined { client.markReady(false) }
        lastPresenceAt = 0
        if key != nil, store.incomingInvite?.invite.key == key { store.incomingInvite = nil }
    }

    /// Starting a title nobody invited this client to makes it the host and invites the room.
    private func inviteIfHosting(_ media: TogetherMedia) {
        guard let mediaKey, inviteSentKey != mediaKey else { return }
        let foreignHost = snapshot.hostClientId != nil && snapshot.hostClientId != store.clientId
        guard !foreignHost, store.lastInviteKey != mediaKey else { return }
        inviteSentKey = mediaKey
        client.claimHost(fresh: true)
        // No `proto`: this host publishes no source descriptor, so guests pick their own stream
        // straight away instead of waiting for one.
        client.sendInvite(TogetherPlayInvite(mediaId: media.metaId, mediaType: media.type == "series" ? "series" : "movie",
                                             mediaTitle: media.name, posterUrl: media.poster,
                                             backgroundUrl: media.background, episode: episode(of: media)))
        hasStarted = false
    }

    private func sendPresenceIfDue() {
        guard now - lastPresenceAt >= Self.presenceInterval, UIApplication.shared.applicationState == .active else { return }
        lastPresenceAt = now
        guard let media else {
            client.sendPresence(location: ["kind": "home"])
            return
        }
        var meta: TogetherJSON = ["id": TogetherWire.roomId(media.metaId, series: media.type == "series"), "type": media.type == "series" ? "series" : "movie", "name": media.name]
        if let poster = media.poster { meta["poster"] = poster }
        if let background = media.background { meta["background"] = background }
        var location: TogetherJSON = ["kind": "player", "meta": meta]
        if let episode = episode(of: media) { location["episode"] = episode.json }
        client.sendPresence(location: location)
    }

    // MARK: Guest

    func received(_ state: TogetherSyncState) {
        guard state.updatedBy != store.clientId, !isHost, let vm, let media else { return }
        if isDifferentMedia(state, media) {
            setFactor(1)
            anchor = nil
            setNotice(.differentTitle(state.mediaTitle))
            return
        }
        guard state.mediaId != nil else { return }
        // Before the start the lobby owns the guest's player.
        guard snapshot.started else { return }
        guard state.updatedAt >= lastAppliedStateAt else { return }
        lastAppliedStateAt = state.updatedAt
        let now = self.now

        // The cause on the first state a viewer sees is old news from before it arrived.
        let first = !seenFirstState
        if first || (state.cause != nil && state.cause?.id != lastCauseId) {
            seenFirstState = true
            lastCauseId = state.cause?.id
            if let cause = state.cause, !first, cause.by != store.clientId,
               now - (state.sampledAt ?? state.updatedAt) < Self.activityFreshMs {
                announce(by: cause.by, action: cause.action, position: state.positionSeconds)
            }
        }

        // Hosts that predate buffering reports repeat a frozen "playing" position while they
        // wait for data; treat that as stopped.
        var stalled = false
        if state.buffering == nil {
            let sample = (position: state.positionSeconds, at: now, playing: state.playing)
            if let firstSample = stallSample, firstSample.playing, sample.playing {
                stalled = sample.at - firstSample.at >= TogetherTimeline.stallMinMs
                    && abs(sample.position - firstSample.position) < TogetherTimeline.stallMaxMoveS
            }
            if stallSample == nil || stallSample?.playing != sample.playing
                || abs(sample.position - (stallSample?.position ?? 0)) >= TogetherTimeline.stallMaxMoveS {
                stallSample = sample
            }
        } else {
            stallSample = nil
        }

        let next = TogetherTimeline.anchor(from: state, stalled: stalled)
        anchor = next
        lastState = state
        baseRate = next.rate
        guard isReady(vm), initialSyncDone else { return }
        if next.playing, let playAt = state.playAt, playAt > now + 50 {
            schedulePlay(next, vm)
            return
        }
        cancelScheduledPlay()
        guard now >= localHoldUntil else { return }
        follow(vm, now: now)
    }

    private func guestTick(_ vm: PlayerSession, _ media: TogetherMedia) {
        guard isReady(vm), vm.state.duration > 0 else { return }
        let now = self.now
        let seed = snapshot.syncState

        guard snapshot.started else {
            // The lobby: wait on the host's frame. Pressing play here plays without sync until
            // the host starts the room.
            if !lobbyHeld, let seed, seed.updatedBy == snapshot.hostClientId, !isDifferentMedia(seed, media), seed.mediaId != nil {
                lobbyHeld = true
                if !seed.playing, abs(vm.state.position - seed.positionSeconds) > 1.5 { seek(vm, to: seed.positionSeconds) }
                if isPlaying(vm) { pause(vm) }
                imposedPaused = nil
                setNotice(.waitingForHost)
            }
            return
        }

        if !initialSyncDone {
            guard let seed, seed.mediaId != nil else { return }
            if isDifferentMedia(seed, media) {
                setNotice(.differentTitle(seed.mediaTitle))
                return
            }
            initialSyncDone = true
            let first = TogetherTimeline.anchor(from: seed)
            anchor = anchor ?? first
            lastState = lastState ?? seed
            lastAppliedStateAt = max(lastAppliedStateAt, seed.updatedAt)
            baseRate = (anchor ?? first).rate
            setNotice(nil)
            applyRate(vm)
            let start = anchor ?? first
            if start.playing, let playAt = (lastState ?? seed).playAt, playAt > now + 50 {
                schedulePlay(start, vm)
                return
            }
            seek(vm, to: TogetherTimeline.seekTarget(start, now: now, duration: vm.state.duration))
            lastSeekAt = now
            if start.playing { play(vm) } else { pause(vm) }
            return
        }

        guard anchor != nil, let state = lastState else { return }
        if scheduledPlay == nil { noticeLocalActions(vm, state: state, now: now) }
        if now >= localHoldUntil, scheduledPlay == nil { follow(vm, now: now) }
        reportStatus(vm, now: now)
    }

    /// The user pressed play / pause or moved the scrubber: ask the host to do the same.
    private func noticeLocalActions(_ vm: PlayerSession, state: TogetherSyncState, now: Double) {
        guard !vm.state.eofReached else { return }
        if viewerSeeked(vm, now: now) {
            if state.hostOnly {
                warnHostOnly(now)
            } else {
                pushSeek(vm.state.position)
                // Give the host time to answer before the old anchor pulls this player back.
                lastSeekAt = now
                localHoldUntil = now + Self.seekSettleMs
                catchUp = false
            }
        }
        if let imposed = imposedPaused, vm.state.paused != imposed {
            if state.hostOnly {
                warnHostOnly(now)
            } else {
                flushSeek()
                client.sendCommand(vm.state.paused ? .pause : .play)
                imposedPaused = vm.state.paused
                localHoldUntil = max(localHoldUntil, now + 800)
            }
        }
    }

    private func warnHostOnly(_ now: Double) {
        guard now - hostOnlyWarnedAt > 4000 else { return }
        hostOnlyWarnedAt = now
        store.note("Only the host controls playback")
    }

    /// Puts the player where the anchor says it should be.
    private func follow(_ vm: PlayerSession, now: Double) {
        guard let anchor, let state = lastState else { return }
        // With the host gone the last anchor goes stale; never chase it.
        if snapshot.hostAway {
            setFactor(1)
            setNotice(.hostAway)
            if state.waitOnDrop, isPlaying(vm) { pause(vm) }
            return
        }
        // Current hosts say so (buffering, not playing); older ones keep "playing" but stall.
        let hostBuffering = state.buffering == true || (state.playing && !anchor.playing)
        setNotice(hostBuffering ? .hostBuffering : nil)
        applyRate(vm)

        let live = vm.state.position
        let playing = isPlaying(vm)
        if catchUp {
            let drift = abs(live - TogetherTimeline.seekTarget(anchor, now: now, duration: vm.state.duration))
            if drift < Self.catchUpJumpS, !playing || (buffered(vm) < 2 && !nearEnd(vm)) {
                if anchor.playing, !playing { play(vm) }
                if !anchor.playing, playing { pause(vm) }
                return
            }
            catchUp = false
        }

        if !anchor.playing {
            // Everyone stops on the frame where the host stopped; the jump happens while paused.
            setFactor(1)
            if playing || imposedPaused != true { pause(vm) }
            let target = TogetherTimeline.expectedPosition(anchor, now: now, duration: vm.state.duration)
            if abs(live - target) > Self.pauseSnapS, now - lastSeekAt > 500 {
                seek(vm, to: target)
                lastSeekAt = now
            }
            return
        }
        if !playing {
            guard !vm.state.eofReached else { return }
            if abs(TogetherTimeline.expectedPosition(anchor, now: now, duration: vm.state.duration) - live) > Self.resumeSeekS {
                seek(vm, to: TogetherTimeline.seekTarget(anchor, now: now, duration: vm.state.duration))
                lastSeekAt = now
            }
            play(vm)
            return
        }
        imposedPaused = false
        correct(vm, anchor, now: now)
    }

    /// Nudge the speed for small gaps; jump for large ones.
    private func correct(_ vm: PlayerSession, _ anchor: TogetherAnchor, now: Double) {
        if vm.state.pausedForCache || vm.state.seeking || isBoosting(vm) || now - lastSeekAt < Self.seekSettleMs {
            setFactor(1)
            return
        }
        let gap = TogetherTimeline.expectedPosition(anchor, now: now, duration: vm.state.duration) - vm.state.position
        switch TogetherTimeline.correction(gap: gap, nudging: factor != 1) {
        case .nudge(let value):
            setFactor(value)
        case .none:
            setFactor(1)
        case .seek:
            setFactor(1)
            seek(vm, to: TogetherTimeline.seekTarget(anchor, now: now, duration: vm.state.duration))
            lastSeekAt = now
            catchUp = true
        }
    }

    /// Hold at the anchor's position and start exactly at its scheduled instant.
    private func schedulePlay(_ anchor: TogetherAnchor, _ vm: PlayerSession) {
        cancelScheduledPlay()
        setFactor(1)
        if isPlaying(vm) || imposedPaused != true { pause(vm) }
        if abs(vm.state.position - anchor.positionSeconds) > Self.pauseSnapS {
            seek(vm, to: anchor.positionSeconds)
            lastSeekAt = now
        }
        setNotice(.countdown(Date(timeIntervalSince1970: anchor.startedAt / 1000)))
        scheduledPlay = togetherTimer(max(0, anchor.startedAt - now) / 1000) { [weak self] in
            guard let self else { return }
            self.scheduledPlay = nil
            self.setNotice(nil)
            if let vm = self.vm { self.play(vm) }
        }
    }

    private func cancelScheduledPlay() {
        scheduledPlay?.invalidate()
        scheduledPlay = nil
        if case .countdown = store.syncNotice { setNotice(nil) }
    }

    /// Reports buffering (relay v12+) and a noticeable distance from the host (v13+).
    private func reportStatus(_ vm: PlayerSession, now: Double) {
        let version = snapshot.relayVersion ?? 0
        guard version >= TogetherWire.statusVersion else { return }
        let offsetSupported = version >= TogetherWire.socialVersion
        var offsetToSend: Double?
        if offsetSupported {
            var value: Double?
            if let anchor, scheduledPlay == nil, !vm.state.pausedForCache, now - lastSeekAt >= Self.seekSettleMs {
                value = TogetherTimeline.reportedOffset(
                    vm.state.position - TogetherTimeline.expectedPosition(anchor, now: now, duration: vm.state.duration))
            }
            if value == nil || value == offsetSent {
                offsetCandidate = nil
            } else if let value, offsetCandidate?.value != value {
                offsetCandidate = (value, now)
            } else if let candidate = offsetCandidate, now - candidate.since >= Self.offsetSteadyMs {
                offsetToSend = candidate.value
            }
        }
        var next = statusSent
        if vm.state.pausedForCache, isPlaying(vm) {
            if bufferingSince == nil { bufferingSince = now }
            if now - (bufferingSince ?? now) >= Self.bufferingReportMs { next = "buffering" }
        } else {
            bufferingSince = nil
            if statusSent == "buffering", buffered(vm) >= Self.readyBufferS || nearEnd(vm) { next = "ready" }
        }
        if let offsetToSend {
            offsetSent = offsetToSend
            offsetCandidate = nil
        }
        if (next != nil && next != statusSent) || offsetToSend != nil {
            statusSent = next ?? "ready"
            client.sendStatus(statusSent ?? "ready", offset: offsetSupported ? offsetSent : nil)
        }
    }

    // Seek requests are coalesced (`seek-coalesce.ts`): at most one every 250 ms, newest wins.
    private func pushSeek(_ position: Double) {
        if seekTimer == nil, now - seekLastSentAt >= Self.seekCoalesceMs {
            fireSeek(position)
            armSeekTimer(Self.seekCoalesceMs)
            return
        }
        seekPending = position
        if seekTimer == nil { armSeekTimer(max(0, Self.seekCoalesceMs - (now - seekLastSentAt))) }
    }

    private func armSeekTimer(_ ms: Double) {
        seekTimer = togetherTimer(ms / 1000) { [weak self] in
            guard let self else { return }
            self.seekTimer = nil
            guard let position = self.seekPending else { return }
            self.seekPending = nil
            self.fireSeek(position)
            self.armSeekTimer(Self.seekCoalesceMs)
        }
    }

    private func fireSeek(_ position: Double) {
        seekSeq += 1
        seekLastSentAt = now
        client.sendCommand(.seek(position: position, seq: seekSeq, at: seekLastSentAt))
    }

    private func flushSeek() {
        seekTimer?.invalidate()
        seekTimer = nil
        guard let position = seekPending else { return }
        seekPending = nil
        fireSeek(position)
    }

    // MARK: Host

    private func hostTick(_ vm: PlayerSession, _ media: TogetherMedia) {
        guard isReady(vm), vm.state.duration > 0 else { return }
        let now = self.now
        if !hasStarted {
            let stored = snapshot.syncState
            if snapshot.started, let stored, stored.updatedBy == store.clientId, !isDifferentMedia(stored, media),
               stored.mediaId != nil {
                // Back in a room this client was already hosting: carry on from where it left
                // the room, not from the saved resume point.
                hasStarted = true
                if abs(stored.positionSeconds - vm.state.position) > 1.5, now - stored.updatedAt < 120_000 {
                    seek(vm, to: stored.positionSeconds)
                }
            } else {
                // The TV has no lobby screen: the room starts as soon as the host's video is
                // ready. With company the start is counted down so everyone begins on the same frame.
                hasStarted = true
                client.suppressOutgoing(for: 0)
                if snapshot.participants.count > 1 {
                    scheduleSyncedPlay(vm, position: max(0, vm.state.position), delayMs: Self.startCountdownMs)
                } else if let current = liveAnchor(vm, now: now) {
                    publish(current, vm, now: now, cause: nil)
                }
                client.startRoom()
                lastStartSentAt = now
            }
            return
        }
        if !snapshot.started, now - lastStartSentAt > 2000 {
            lastStartSentAt = now
            client.startRoom()
        }
        // During a synchronized-start countdown the published anchor already says where playback
        // will be; the paused player must not overwrite it.
        if let pendingPlayAt, now < pendingPlayAt { return }
        guard let current = liveAnchor(vm, now: now) else { return }
        switch TogetherTimeline.change(last: lastPublished, current: current, now: now) {
        case .state:
            seekSettle = nil
            // A seek shows up as "buffering at a new position", then as playing again.
            if let last = lastPublished,
               abs(current.positionSeconds - TogetherTimeline.expectedPosition(last, now: now)) > TogetherTimeline.anchorJumpS {
                publish(current, vm, now: now, cause: takeCause(["seek"], fallback: "seek", now: now))
            } else if let last = lastPublished, last.buffering == current.buffering, last.playing != current.playing {
                publish(current, vm, now: now,
                        cause: takeCause(["play", "pause"], fallback: current.playing ? "play" : "pause", now: now))
            } else {
                publish(current, vm, now: now, cause: currentCause)
            }
        case .position:
            if let settle = seekSettle,
               abs(current.positionSeconds - TogetherTimeline.expectedPosition(settle.probe, now: now)) <= 0.5 {
                seekSettle = (settle.since, current)
            } else {
                seekSettle = (now, current)
            }
            if let settle = seekSettle, now - settle.since >= Self.hostSeekSettleMs {
                seekSettle = nil
                publish(current, vm, now: now, cause: takeCause(["seek"], fallback: "seek", now: now))
            }
        case .none:
            seekSettle = nil
            if now - lastPublishedAt >= Self.heartbeatMs { publish(current, vm, now: now, cause: currentCause) }
        }
    }

    private func liveAnchor(_ vm: PlayerSession, now: Double) -> TogetherAnchor? {
        guard isReady(vm), vm.state.duration > 0, vm.state.position > 0 else { return nil }
        // mpv keeps "playing" while it waits for data; the timeline is stopped.
        let playing = isPlaying(vm)
        let buffering = playing && (vm.state.pausedForCache || vm.state.seeking)
        return TogetherAnchor(positionSeconds: vm.state.position, startedAt: now, rate: hostRate(vm),
                              playing: playing && !buffering, buffering: buffering)
    }

    /// The speed the host is really playing at (hold-to-speed included).
    private func hostRate(_ vm: PlayerSession) -> Double { TogetherTimeline.safeRate(vm.boostSpeed ?? vm.speed) }

    /// Who asked for the change the next published anchor shows: a guest whose command was
    /// applied, or (`fallback`) the host itself.
    private func takeCause(_ actions: [String], fallback: String?, now: Double) -> TogetherCause? {
        var by = store.clientId
        var action = fallback
        if let pending = pendingCause, now - pending.at <= Self.causeMaxAgeMs, actions.contains(pending.action) {
            by = pending.by
            action = pending.action
            pendingCause = nil
        } else if let pending = pendingCause, now - pending.at > Self.causeMaxAgeMs {
            pendingCause = nil
        }
        guard let action else { return nil }
        causeId += 1
        return TogetherCause(by: by, action: action, id: causeId)
    }

    private func publish(_ anchor: TogetherAnchor, _ vm: PlayerSession, now: Double, playAt: Double? = nil,
                         cause: TogetherCause?) {
        guard let media else { return }
        currentCause = cause
        lastPublished = anchor
        lastPublishedAt = now
        var state = TogetherSyncState(mediaId: media.metaId, mediaTitle: media.name, episode: episode(of: media),
                                      posterUrl: media.poster, positionSeconds: anchor.positionSeconds,
                                      playing: anchor.playing, updatedAt: now, updatedBy: store.clientId)
        state.buffering = anchor.buffering
        state.speed = anchor.rate
        state.sampledAt = now
        state.playAt = playAt
        // The latest cause rides along with heartbeats, so a late look at the room still shows who paused.
        state.cause = cause
        client.publishState(state)
    }

    private func scheduleSyncedPlay(_ vm: PlayerSession, position: Double, delayMs: Double) {
        playTimer?.invalidate()
        let now = self.now
        let playAt = now + delayMs
        pendingPlayAt = playAt
        seekSettle = nil
        pause(vm)
        setNotice(.countdown(Date(timeIntervalSince1970: playAt / 1000)))
        publish(TogetherAnchor(positionSeconds: position, startedAt: playAt, rate: hostRate(vm),
                               playing: true),
                vm, now: now, playAt: playAt, cause: nil)
        playTimer = togetherTimer(delayMs / 1000) { [weak self] in
            guard let self else { return }
            self.playTimer = nil
            self.pendingPlayAt = nil
            self.setNotice(nil)
            if let vm = self.vm { self.play(vm) }
        }
    }

    private func cancelHostCountdown() {
        playTimer?.invalidate()
        playTimer = nil
        if pendingPlayAt != nil { setNotice(nil) }
        pendingPlayAt = nil
    }

    /// Guest requests (play, pause, seek) arrive as commands; the host applies them.
    func received(_ command: TogetherCommand, from: String) {
        guard isHost, let vm, isReady(vm) else { return }
        switch command {
        case .play:
            applyCommandSeek()
            cancelHostCountdown()
            play(vm)
            applied(from, "play", nil)
        case .pause:
            applyCommandSeek()
            cancelHostCountdown()
            pause(vm)
            applied(from, "pause", nil)
        case .seek(let position, let seq, _):
            if let seq {
                if let last = commandSeekSeq[from], seq <= last { return }
                commandSeekSeq[from] = seq
            }
            commandSeek = (position, from)
            commandSeekTimer?.invalidate()
            commandSeekTimer = togetherTimer(Self.seekApplyDebounce) { [weak self] in
                self?.commandSeekTimer = nil
                self?.applyCommandSeek()
            }
        }
    }

    private func applyCommandSeek() {
        commandSeekTimer?.invalidate()
        commandSeekTimer = nil
        guard let pending = commandSeek else { return }
        commandSeek = nil
        guard isHost, let vm, vm.state.duration > 0 else { return }
        seek(vm, to: max(0, min(pending.position, vm.state.duration - 1)))
        applied(pending.from, "seek", pending.position)
    }

    private func applied(_ from: String, _ action: String, _ position: Double?) {
        pendingCause = (from, action, now)
        announce(by: from, action: action, position: position)
    }

    // MARK: Activity

    private func announce(by: String, action: String, position: Double?) {
        let name = store.name(of: by) ?? "Someone"
        switch action {
        case "play": store.note("\(name) pressed play")
        case "pause": store.note("\(name) paused")
        case "seek": store.note(position.map { "\(name) jumped to \(Self.clock($0))" } ?? "\(name) jumped")
        default: break
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
