import Foundation

// Same file as Harbor for iOS (Harbor/Core/Together/TogetherClient.swift); keep the two in step.
// The relay connection: one WebSocket per room, the hello / joined handshake, the relay clock,
// reconnects with backoff and the outgoing queue. A port of `TogetherClient` in the desktop app
// (src/lib/together/client.ts) without its listen-together half.

/// Everything the room knows that the UI shows. `RoomSnapshot` on desktop.
struct TogetherSnapshot: Equatable {
    enum Connection: Equatable { case disconnected, connecting, joined, error }
    var connection: Connection = .disconnected
    var room: String?
    var participants: [TogetherParticipant] = []
    var syncState: TogetherSyncState?
    var hostClientId: String?
    var started = false
    var relayVersion: Int?
    var lastError: String?
    /// Latest sync phase each participant reported: "ready" | "buffering" (relay v12+).
    var participantStatus: [String: String] = [:]
    /// Seconds each guest last reported being ahead (+) or behind (−) the host (relay v13+).
    var participantOffset: [String: Double] = [:]
    /// The host's connection dropped and the relay is holding its role (relay v12+).
    var hostAway = false
}

enum TogetherEvent {
    case snapshot
    case state(TogetherSyncState)
    case command(from: String, TogetherCommand)
    case chat(from: String, name: String, text: String, at: Double)
    case reaction(from: String, name: String, emoji: String)
    case invite(from: String, name: String, TogetherPlayInvite, at: Double)
    case hostLeaving(from: String, name: String)
    case summon(from: String, name: String, TogetherSummonTarget, at: Double)
    case participantLeft(id: String, name: String)
    case started(Bool)
}

@MainActor
final class TogetherClient {
    private static let pingInterval = 25.0
    private static let livenessTimeout = 40.0
    // While a watch party is playing, a dead connection must be noticed quickly.
    private static let playbackPingInterval = 5.0
    private static let playbackLivenessTimeout = 12.0
    // Ignore a host's sample time that disagrees wildly with when it arrived.
    private static let maxSampleSkewMs = 10_000.0
    private static let reconnectBase = 1.0
    private static let reconnectMax = 30.0
    private static let maxRenameAttempts = 8
    private static let connectTimeout = 10.0
    private static let maxFailStreak = 4
    /// A play, pause or seek queued while offline is dropped once older than this.
    private static let pendingCommandMaxAgeMs = 5_000.0

    var onEvent: ((TogetherEvent) -> Void)?
    private(set) var snapshot = TogetherSnapshot()

    let clientId: String
    private var url: String
    private var name: String
    private var originalName: String
    private var color: String?
    private var renameAttempts = 0
    private var room: String?

    private var connection: TogetherSocket?
    private var generation = 0
    private var pingTimer: Timer?
    private var reconnectTimer: Timer?
    private var watchdog: Timer?
    private var suppressTimer: Timer?
    private var reconnectAttempt = 0
    private var intentional = false
    private var terminal = false
    private var everJoined = false
    private var joinedThisAttempt = false
    private var attemptResolved = false
    private var failStreak = 0

    private var suppressUntil = 0.0
    private var suppressedState: TogetherSyncState?
    private var outQueue: [TogetherJSON] = []
    private var pendingCommand: (command: TogetherCommand, at: Double)?
    private var activePlaybackKey: String?
    private var lastSentInvite: TogetherPlayInvite?
    private var claimedHost = false

    private var relayOffset: Double?
    private var haveRttOffset = false
    private var pingSentAt = 0.0
    private var lastInboundAt = 0.0

    init(url: String, clientId: String, name: String, color: String?) {
        self.url = url
        self.clientId = clientId
        self.name = name
        originalName = name
        self.color = color
    }

    private var isOpen: Bool { connection?.isOpen == true }
    private var now: Double { TogetherWire.nowMs() }
    var isPlaybackActive: Bool { activePlaybackKey != nil }
    /// The name the room knows this client by (a clash with someone else adds " (2)").
    var effectiveName: String { name }

    // MARK: Identity

    func setURL(_ url: String) { self.url = url }

    func setProfile(name: String, color: String?) {
        self.name = name
        originalName = name
        self.color = color
        renameAttempts = 0
        if room != nil, snapshot.connection == .joined { sendProfile() }
    }

    private func sendProfile() {
        guard let room, isOpen else { return }
        sendNow(["t": "profile", "room": room, "clientId": clientId, "name": name,
                 "avatar": NSNull(), "color": color ?? NSNull()])
    }

    /// The media this client is playing right now, or nil. An invite for media that is already
    /// playing must never pull the viewer out, and while something plays the link is checked more often.
    func setActivePlayback(_ key: String?) {
        let was = activePlaybackKey != nil
        activePlaybackKey = key
        if was != (key != nil), pingTimer != nil { startPing() }
    }

    // MARK: Room lifecycle

    func join(_ room: String) {
        if isOpen, let current = self.room, current != room {
            sendNow(["t": "leave", "room": current, "clientId": clientId])
        }
        cleanup(code: .goingAway)
        outQueue = []
        pendingCommand = nil
        lastSentInvite = nil
        reconnectAttempt = 0
        intentional = false
        self.room = room
        claimedHost = false
        everJoined = false
        failStreak = 0
        terminal = false
        name = originalName
        renameAttempts = 0
        var next = TogetherSnapshot()
        next.connection = .connecting
        next.room = room
        snapshot = next
        emit(.snapshot)
        openSocket()
    }

    func leave() {
        intentional = true
        if isOpen, let room { sendNow(["t": "leave", "room": room, "clientId": clientId]) }
        // 1001 tells the relay this is a quit, not a dropped connection it should wait for.
        cleanup(code: .goingAway)
        reconnectAttempt = 0
        room = nil
        // A state held back by a recent sync belongs to this room, not the next one.
        suppressedState = nil
        suppressTimer?.invalidate()
        suppressTimer = nil
        suppressUntil = 0
        outQueue = []
        pendingCommand = nil
        lastSentInvite = nil
        claimedHost = false
        snapshot = TogetherSnapshot()
        emit(.snapshot)
    }

    func retry() {
        guard room != nil else { return }
        terminal = false
        intentional = false
        failStreak = 0
        reconnectAttempt = 0
        everJoined = false
        update { $0.connection = .connecting; $0.lastError = nil }
        cleanup(code: .normalClosure)
        openSocket()
    }

    /// The app came back to the foreground: a socket that died while suspended is replaced at once.
    func resumeIfNeeded() {
        guard room != nil, !intentional, !terminal else { return }
        if isOpen {
            if lastInboundAt > 0, now - lastInboundAt > Self.playbackLivenessTimeout * 1000 { dropConnection() }
            else { sendPing() }
            return
        }
        guard connection == nil else { return }
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        reconnectAttempt = 0
        openSocket()
    }

    // MARK: Sending

    func suppressOutgoing(for ms: Double) {
        suppressUntil = now + ms
        suppressTimer?.invalidate()
        suppressTimer = nil
        if ms <= 0 { flushSuppressedState(); return }
        if suppressedState != nil {
            suppressTimer = togetherTimer(ms / 1000) { [weak self] in
                self?.suppressTimer = nil
                self?.flushSuppressedState()
            }
        }
    }

    private func flushSuppressedState() {
        guard let state = suppressedState else { return }
        suppressedState = nil
        publishState(state)
    }

    /// `state` uses local clock times; they are converted to relay time for the wire.
    func publishState(_ state: TogetherSyncState) {
        guard let room else { return }
        if now < suppressUntil {
            // Keep the newest state instead of dropping it: a host's anchor must still reach
            // the room once the suppression window ends.
            suppressedState = state
            if suppressTimer == nil {
                suppressTimer = togetherTimer(max(0, suppressUntil - now) / 1000) { [weak self] in
                    self?.suppressTimer = nil
                    self?.flushSuppressedState()
                }
            }
            return
        }
        send(["t": "state", "room": room, "clientId": clientId, "state": toRelayClock(state).json])
        update { $0.syncState = state }
    }

    func sendCommand(_ command: TogetherCommand) {
        guard let room else { return }
        guard isOpen else {
            // Only the newest request matters; it is sent if the room is back soon.
            pendingCommand = (command, now)
            return
        }
        sendNow(["t": "cmd", "room": room, "clientId": clientId, "command": command.json])
    }

    func sendStatus(_ phase: String, offset: Double? = nil) {
        guard let room, isOpen else { return }
        var msg: TogetherJSON = ["t": "status", "room": room, "clientId": clientId, "phase": phase]
        if let offset { msg["offset"] = offset }
        sendNow(msg)
    }

    /// Reactions are momentary: one that can't go out now is dropped, not queued.
    func sendReaction(_ emoji: String) {
        guard let room, isOpen, TogetherWire.reactions.contains(emoji) else { return }
        sendNow(["t": "react", "room": room, "clientId": clientId, "emoji": emoji])
    }

    func sendChat(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let room, !trimmed.isEmpty else { return }
        send(["t": "chat", "room": room, "clientId": clientId, "text": String(trimmed.prefix(500))])
    }

    func sendInvite(_ invite: TogetherPlayInvite) {
        guard let room, !invite.mediaId.isEmpty else { return }
        lastSentInvite = invite
        send(["t": "invite", "room": room, "clientId": clientId, "invite": invite.json])
    }

    func clearInvite() { lastSentInvite = nil }

    func markReady(_ ready: Bool) {
        guard let room else { return }
        send(["t": "ready", "room": room, "clientId": clientId, "ready": ready])
    }

    func claimHost(fresh: Bool) {
        guard let room else { return }
        claimedHost = true
        send(["t": "claim-host", "room": room, "clientId": clientId, "fresh": fresh])
    }

    func startRoom() {
        guard let room else { return }
        send(["t": "start", "room": room, "clientId": clientId])
    }

    func notifyHostLeaving() {
        guard let room else { return }
        send(["t": "host-leaving", "room": room, "clientId": clientId])
    }

    func sendSummon(_ target: TogetherSummonTarget) {
        guard let room else { return }
        send(["t": "summon", "room": room, "clientId": clientId, "target": target.json])
    }

    func sendPresence(location: TogetherJSON?) {
        guard let room, isOpen else { return }
        var msg: TogetherJSON = ["t": "presence", "room": room, "clientId": clientId, "activeAt": TogetherWire.number(now)]
        if let location { msg["location"] = location }
        sendNow(msg)
    }

    private func send(_ msg: TogetherJSON) {
        if isOpen { sendNow(msg); return }
        let t = msg["t"] as? String ?? ""
        if ["cursor", "draw", "ping", "presence", "leave", "hello", "profile", "claim-host"].contains(t) { return }
        if t == "state" { outQueue.removeAll { ($0["t"] as? String) == "state" } }
        outQueue.append(msg)
    }

    private func sendNow(_ msg: TogetherJSON) {
        guard let connection, JSONSerialization.isValidJSONObject(msg),
              let data = try? JSONSerialization.data(withJSONObject: msg),
              let text = String(data: data, encoding: .utf8) else { return }
        connection.send(text)
    }

    private func flushOutQueue() {
        guard isOpen else { return }
        let queue = outQueue
        outQueue = []
        for msg in queue { sendNow(msg) }
        let pending = pendingCommand
        pendingCommand = nil
        // After a long outage the room has moved on; an old seek would drag everyone back.
        if let pending, let room, now - pending.at <= Self.pendingCommandMaxAgeMs {
            sendNow(["t": "cmd", "room": room, "clientId": clientId, "command": pending.command.json])
        }
    }

    /// Converts the app's local sample and start times to relay time for the wire.
    private func toRelayClock(_ state: TogetherSyncState) -> TogetherSyncState {
        guard state.sampledAt != nil || state.playAt != nil else { return state }
        var out = state
        guard let relayOffset else {
            out.sampledAt = nil
            out.playAt = nil
            return out
        }
        if let sampled = out.sampledAt { out.sampledAt = (sampled + relayOffset).rounded() }
        if let playAt = out.playAt { out.playAt = (playAt + relayOffset).rounded() }
        return out
    }

    // MARK: Socket

    private func openSocket() {
        guard let room else { return }
        attemptResolved = false
        joinedThisAttempt = false
        guard let endpoint = TogetherRelayURL.roomEndpoint(url, room: room) else {
            failAttempt()
            return
        }
        generation += 1
        let id = generation
        let socket = TogetherSocket(url: endpoint)
        connection = socket
        socket.onOpen = { [weak self] in self?.socketOpened(id) }
        socket.onText = { [weak self] text in self?.socketReceived(id, text) }
        socket.onClose = { [weak self] in self?.socketClosed(id) }
        armWatchdog()
        socket.start()
    }

    private func socketOpened(_ id: Int) {
        guard id == generation, let room, connection != nil else { return }
        reconnectAttempt = 0
        lastInboundAt = now
        // The relay reserves its larger avatar payload allowance for the first frame.
        sendNow(["t": "hello", "room": room, "clientId": clientId, "name": name,
                 "avatar": NSNull(), "color": color ?? NSNull()])
        sendPing()
        flushOutQueue()
        if claimedHost { sendNow(["t": "claim-host", "room": room, "clientId": clientId, "fresh": false]) }
        if let invite = lastSentInvite {
            sendNow(["t": "invite", "room": room, "clientId": clientId, "invite": invite.json])
        }
        startPing()
    }

    private func socketReceived(_ id: Int, _ text: String) {
        guard id == generation else { return }
        lastInboundAt = now
        guard let data = text.data(using: .utf8),
              let msg = (try? JSONSerialization.jsonObject(with: data)) as? TogetherJSON else { return }
        handleServer(msg)
    }

    private func socketClosed(_ id: Int) {
        guard id == generation, connection != nil else { return }
        connection?.invalidate()
        connection = nil
        stopPing()
        resetClockState()
        clearWatchdog()
        if intentional || terminal { return }
        // Joining resolves the handshake, but a later disconnect is a new failure.
        if joinedThisAttempt {
            joinedThisAttempt = false
            attemptResolved = false
        }
        failAttempt()
    }

    /// Closes a connection that stopped answering and goes through the normal failure path.
    private func dropConnection() {
        guard let socket = connection else { return }
        let id = generation
        socket.close(code: .normalClosure)
        socketClosed(id)
    }

    // MARK: Incoming

    private func handleServer(_ msg: TogetherJSON) {
        guard let t = msg["t"] as? String else { return }
        switch t {
        case "joined":
            let participants = ((msg["participants"] as? [Any]) ?? []).compactMap(TogetherParticipant.init(json:))
            if handleNameCollision(participants) { return }
            renameAttempts = 0
            everJoined = true
            joinedThisAttempt = true
            attemptResolved = true
            failStreak = 0
            clearWatchdog()
            let srvAt = TogetherWire.double(msg["srvAt"])
            if let srvAt, relayOffset == nil { relayOffset = srvAt - now }
            var state = TogetherSyncState(json: msg["state"])
            if state != nil { localizeStateClock(&state!, srvAt: srvAt, observedAt: TogetherWire.double(msg["observedAt"])) }
            let host = msg["hostClientId"] as? String
            update {
                $0.connection = .joined
                $0.room = self.room
                $0.participants = participants
                $0.syncState = state
                $0.hostClientId = host
                $0.started = (msg["started"] as? Bool) ?? false
                $0.relayVersion = TogetherWire.double(msg["relayVersion"]).map { Int($0) }
                $0.participantStatus = (msg["statuses"] as? [String: String]) ?? [:]
                $0.participantOffset = ((msg["offsets"] as? TogetherJSON) ?? [:]).compactMapValues { TogetherWire.double($0) }
                $0.hostAway = (msg["hostAway"] as? Bool) == true
                $0.lastError = nil
            }
            reconcileHostClaim(host)
            if let state {
                emit(.state(state))
                // A room that is already watching something: offer it, as an invite would.
                if let mediaId = state.mediaId, !state.updatedBy.isEmpty, state.updatedBy != clientId,
                   let author = participants.first(where: { $0.id == state.updatedBy }),
                   activePlaybackKey != TogetherWire.playbackKey(mediaId, state.episode) {
                    var invite = TogetherPlayInvite(mediaId: mediaId, mediaType: state.episode == nil ? "movie" : "series",
                                                    mediaTitle: state.mediaTitle ?? "Watch Together",
                                                    posterUrl: state.posterUrl, episode: state.episode)
                    invite.proto = state.hasSource ? TogetherWire.proto : nil
                    invite.guestPick = state.guestPick
                    emit(.invite(from: state.updatedBy, name: author.name, invite, at: state.updatedAt))
                }
            }
        case "host":
            let host = msg["hostClientId"] as? String
            update { $0.hostClientId = host; $0.hostAway = false }
            reconcileHostClaim(host)
        case "started":
            let started = (msg["started"] as? Bool) ?? false
            update { $0.started = started }
            emit(.started(started))
        case "participant-joined":
            guard let incoming = TogetherParticipant(json: msg["participant"]) else { return }
            let next = snapshot.participants.filter { $0.id != incoming.id } + [incoming]
            if incoming.id != clientId, incoming.name == name, clientId > incoming.id, handleNameCollision(next) { return }
            // A (re)joining connection has reported nothing yet; a stale "buffering" from a
            // crashed connection must not keep the room waiting.
            update {
                $0.participants = next
                $0.participantStatus[incoming.id] = nil
                $0.participantOffset[incoming.id] = nil
                if incoming.id == $0.hostClientId { $0.hostAway = false }
            }
            if incoming.id != clientId, let room, isOpen {
                sendProfile()
                if let invite = lastSentInvite, snapshot.hostClientId == clientId {
                    sendNow(["t": "invite", "room": room, "clientId": clientId, "invite": invite.json])
                }
            }
        case "participant-left":
            guard let id = msg["clientId"] as? String else { return }
            let left = snapshot.participants.first { $0.id == id }
            emit(.participantLeft(id: id, name: (msg["name"] as? String) ?? left?.name ?? "Someone"))
            update {
                $0.participants.removeAll { $0.id == id }
                $0.participantStatus[id] = nil
                $0.participantOffset[id] = nil
            }
        case "participant-status":
            guard let id = msg["clientId"] as? String, let phase = msg["phase"] as? String,
                  phase == "ready" || phase == "buffering" else { return }
            update {
                $0.participantStatus[id] = phase
                $0.participantOffset[id] = TogetherWire.double(msg["offset"])
            }
        case "participant-away":
            guard let id = msg["clientId"] as? String else { return }
            update {
                if let i = $0.participants.firstIndex(where: { $0.id == id }) {
                    $0.participants[i].away = true
                    $0.participants[i].ready = false
                }
                if id == $0.hostClientId { $0.hostAway = true }
            }
        case "host-away":
            if (msg["clientId"] as? String) == snapshot.hostClientId { update { $0.hostAway = true } }
        case "participant-ready":
            guard let id = msg["clientId"] as? String, let ready = msg["ready"] as? Bool else { return }
            update { if let i = $0.participants.firstIndex(where: { $0.id == id }) { $0.participants[i].ready = ready } }
        case "participant-profile":
            guard let p = msg["participant"] as? TogetherJSON, let id = p["id"] as? String else { return }
            update {
                guard let i = $0.participants.firstIndex(where: { $0.id == id }) else { return }
                if let name = p["name"] as? String { $0.participants[i].name = name }
                $0.participants[i].avatar = p["avatar"] as? String
                $0.participants[i].color = p["color"] as? String
            }
        case "state":
            guard var state = TogetherSyncState(json: msg["state"]) else { return }
            localizeStateClock(&state, srvAt: TogetherWire.double(msg["srvAt"]), observedAt: TogetherWire.double(msg["observedAt"]))
            update { $0.syncState = state }
            emit(.state(state))
        case "cmd":
            guard let from = msg["from"] as? String, let command = TogetherCommand(json: msg["command"]) else { return }
            emit(.command(from: from, command))
        case "chat":
            guard let from = msg["from"] as? String, let text = msg["text"] as? String else { return }
            emit(.chat(from: from, name: (msg["name"] as? String) ?? "Guest", text: text,
                       at: TogetherWire.double(msg["at"]) ?? now))
        case "reaction":
            guard let from = msg["from"] as? String, from != clientId, let emoji = msg["emoji"] as? String,
                  TogetherWire.reactions.contains(emoji) else { return }
            emit(.reaction(from: from, name: (msg["name"] as? String) ?? "Guest", emoji: emoji))
        case "invite":
            guard let from = msg["from"] as? String, from != clientId,
                  let invite = TogetherPlayInvite(json: msg["invite"]) else { return }
            // Hosts re-send their invite on reconnect and whenever someone joins; a viewer
            // already playing that media must stay in the player.
            if activePlaybackKey == invite.key { return }
            emit(.invite(from: from, name: (msg["name"] as? String) ?? "Host", invite,
                         at: TogetherWire.double(msg["at"]) ?? now))
        case "host-leaving":
            guard let from = msg["from"] as? String else { return }
            emit(.hostLeaving(from: from, name: (msg["name"] as? String) ?? "Host"))
        case "summon":
            guard let from = msg["from"] as? String, let target = TogetherSummonTarget(json: msg["target"]) else { return }
            emit(.summon(from: from, name: (msg["name"] as? String) ?? "Someone", target,
                         at: TogetherWire.double(msg["at"]) ?? now))
        case "error":
            update { $0.connection = .error; $0.lastError = (msg["message"] as? String) ?? "The relay reported an error." }
        case "pong":
            recordPong(TogetherWire.double(msg["srvAt"]))
        default:
            // cursor, draw, presence and the listen-together messages are not shown on the TV.
            break
        }
    }

    private func reconcileHostClaim(_ host: String?) {
        guard let host else { return }
        claimedHost = host == clientId
    }

    /// Two people with the same name: the later one becomes "Name (2)" and rejoins.
    private func handleNameCollision(_ participants: [TogetherParticipant]) -> Bool {
        guard renameAttempts < Self.maxRenameAttempts else { return false }
        let taken = Set(participants.filter { $0.id != clientId }.map(\.name))
        guard taken.contains(name) else { return false }
        var n = 2
        while taken.contains("\(originalName) (\(n))") { n += 1 }
        name = "\(originalName) (\(n))"
        renameAttempts += 1
        if isOpen, let room { sendNow(["t": "leave", "room": room, "clientId": clientId]) }
        cleanup(code: .goingAway)
        if room != nil {
            reconnectTimer = togetherTimer(0.06) { [weak self] in
                self?.reconnectTimer = nil
                self?.openSocket()
            }
        }
        return true
    }

    // MARK: Clock

    private func sendPing() {
        guard isOpen, let room else { return }
        pingSentAt = now
        sendNow(["t": "ping", "room": room, "clientId": clientId])
    }

    private func startPing() {
        stopPing()
        let playing = activePlaybackKey != nil
        let liveness = (playing ? Self.playbackLivenessTimeout : Self.livenessTimeout) * 1000
        pingTimer = togetherTimer(playing ? Self.playbackPingInterval : Self.pingInterval, repeats: true) { [weak self] in
            guard let self else { return }
            if self.lastInboundAt > 0, self.now - self.lastInboundAt > liveness {
                self.dropConnection()
                return
            }
            self.sendPing()
        }
    }

    private func stopPing() {
        pingTimer?.invalidate()
        pingTimer = nil
    }

    /// Relay time minus local time, from the midpoint of a ping round trip, then smoothed.
    private func recordPong(_ srvAt: Double?) {
        guard let srvAt, pingSentAt != 0 else { return }
        let rtt = now - pingSentAt
        guard rtt >= 0, rtt <= 10_000 else { return }
        let sample = srvAt - (pingSentAt + rtt / 2)
        if !haveRttOffset {
            relayOffset = sample
            haveRttOffset = true
        } else {
            relayOffset = (relayOffset ?? sample) * 0.7 + sample * 0.3
        }
        pingSentAt = 0
    }

    /// Rewrites a received state's relay times as local times.
    private func localizeStateClock(_ state: inout TogetherSyncState, srvAt: Double?, observedAt: Double?) {
        guard let srvAt else {
            state.sampledAt = nil
            state.playAt = nil
            return
        }
        if relayOffset == nil { relayOffset = srvAt - now }
        let offset = relayOffset ?? 0
        state.updatedAt = (observedAt.map { min(srvAt, $0) } ?? srvAt) - offset
        if let sampled = state.sampledAt {
            let local = sampled - offset
            // The host sampled before the relay received it; a later or far earlier sample means
            // one of the clocks is unreliable, so use the relay's time.
            state.sampledAt = (local > state.updatedAt + 1000 || state.updatedAt - local > Self.maxSampleSkewMs) ? nil : local
        }
        if let playAt = state.playAt { state.playAt = playAt - offset }
    }

    private func resetClockState() {
        pingSentAt = 0
        relayOffset = nil
        haveRttOffset = false
    }

    // MARK: Reconnect

    private func scheduleReconnect() {
        guard !intentional, !terminal, reconnectTimer == nil else { return }
        let exp = min(Self.reconnectBase * pow(2, Double(reconnectAttempt)), Self.reconnectMax)
        let delay = exp + Double.random(in: 0..<0.3) * exp
        reconnectAttempt += 1
        reconnectTimer = togetherTimer(delay) { [weak self] in
            self?.reconnectTimer = nil
            self?.openSocket()
        }
    }

    private func failAttempt() {
        guard !attemptResolved else { return }
        attemptResolved = true
        clearWatchdog()
        failStreak += 1
        let limit = everJoined ? Self.maxFailStreak * 3 : Self.maxFailStreak
        if failStreak >= limit {
            goTerminal()
            return
        }
        update { $0.connection = .connecting }
        scheduleReconnect()
    }

    private func armWatchdog() {
        clearWatchdog()
        watchdog = togetherTimer(Self.connectTimeout) { [weak self] in
            guard let self else { return }
            self.watchdog = nil
            if self.joinedThisAttempt || self.attemptResolved { return }
            self.dropConnection()
        }
    }

    private func clearWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private func goTerminal() {
        terminal = true
        cleanup(code: .normalClosure)
        update { $0.connection = .error; $0.lastError = "Could not reach the watch together relay." }
        let base = TogetherRelayURL.httpBase(url)
        Task { [weak self] in
            let message = await TogetherClient.diagnose(httpBase: base)
            guard let self, self.terminal else { return }
            self.update { $0.connection = .error; $0.lastError = message }
        }
    }

    private func cleanup(code: URLSessionWebSocketTask.CloseCode) {
        stopPing()
        clearWatchdog()
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        generation += 1
        if let socket = connection {
            connection = nil
            socket.close(code: code)
        }
        resetClockState()
    }

    private func update(_ change: (inout TogetherSnapshot) -> Void) {
        var next = snapshot
        change(&next)
        guard next != snapshot else { return }
        snapshot = next
        emit(.snapshot)
    }

    private func emit(_ event: TogetherEvent) { onEvent?(event) }

    // MARK: Health

    struct Health: Equatable {
        var ok: Bool
        var version: Int?
        var message: String
    }

    /// `GET /health` on the relay: `{ ok, version }`.
    nonisolated static func health(relay: String) async -> Health {
        guard let url = URL(string: TogetherRelayURL.httpBase(relay) + "/health") else {
            return Health(ok: false, version: nil, message: "That does not look like a relay address.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 429 { return Health(ok: false, version: nil, message: "The relay is over its daily limit right now.") }
            guard (200..<300).contains(status),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? TogetherJSON,
                  (json["ok"] as? Bool) == true else {
                return Health(ok: false, version: nil, message: "The address answered (HTTP \(status)) but it is not a Watch Together relay.")
            }
            let version = TogetherWire.double(json["version"]).map { Int($0) }
            if let version, version < TogetherWire.requiredRelayVersion {
                return Health(ok: true, version: version,
                              message: "Running version \(version). Redeploy it from Pier on your computer to pick up the latest fixes.")
            }
            return Health(ok: true, version: version, message: version.map { "Connected. Relay version \($0)." } ?? "Connected.")
        } catch {
            return Health(ok: false, version: nil, message: "The relay is unreachable. Check the address or your connection.")
        }
    }

    nonisolated static func diagnose(httpBase: String) async -> String {
        guard let url = URL(string: httpBase + "/health") else {
            return "The relay address is not valid. Check it in Settings."
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 429 {
                return "The watch together relay is over its daily limit right now. Try again later, or point it at another relay in Settings."
            }
            if (200..<300).contains(status) {
                return "The relay is reachable but refused the room, most likely over its daily limit. Try again later, or switch relays in Settings."
            }
            return "The relay returned an error (HTTP \(status)). Check the relay URL in Settings."
        } catch {
            return "The watch together relay is unreachable. Check the relay URL in Settings or your connection."
        }
    }
}

// MARK: - Socket

/// One `URLSessionWebSocketTask`. Callbacks arrive on the main queue.
final class TogetherSocket: NSObject, URLSessionWebSocketDelegate {
    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    var onClose: (() -> Void)?
    private(set) var isOpen = false
    private var closed = false
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private let url: URL

    init(url: URL) {
        self.url = url
        super.init()
    }

    func start() {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        let task = session.webSocketTask(with: url)
        // `joined` carries every participant's avatar (up to 600 KB each as a data URL).
        task.maximumMessageSize = 16 * 1024 * 1024
        self.session = session
        self.task = task
        task.resume()
        receive()
    }

    private func receive() {
        task?.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, !self.closed else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text): self.onText?(text)
                    case .data(let data): if let text = String(data: data, encoding: .utf8) { self.onText?(text) }
                    @unknown default: break
                    }
                    self.receive()
                case .failure:
                    self.finish()
                }
            }
        }
    }

    func send(_ text: String) {
        guard isOpen, !closed else { return }
        task?.send(.string(text)) { _ in }
    }

    /// Closes without reporting back: the owner already knows.
    func close(code: URLSessionWebSocketTask.CloseCode) {
        guard !closed else { return }
        closed = true
        isOpen = false
        task?.cancel(with: code, reason: nil)
        invalidate()
    }

    func invalidate() {
        closed = true
        isOpen = false
        onOpen = nil
        onText = nil
        onClose = nil
        session?.finishTasksAndInvalidate()
        session = nil
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        isOpen = false
        let callback = onClose
        task?.cancel(with: .normalClosure, reason: nil)
        callback?()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard !closed else { return }
        isOpen = true
        onOpen?()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish()
    }
}

/// A main-run-loop timer that keeps firing while the user scrolls.
@MainActor
func togetherTimer(_ interval: TimeInterval, repeats: Bool = false, _ block: @escaping @MainActor () -> Void) -> Timer {
    let timer = Timer(timeInterval: max(0.001, interval), repeats: repeats) { _ in
        MainActor.assumeIsolated { block() }
    }
    RunLoop.main.add(timer, forMode: .common)
    return timer
}
