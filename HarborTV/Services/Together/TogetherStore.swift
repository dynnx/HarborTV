import Foundation
import Observation
import SwiftUI
import UIKit

// Watch Together for the TV: a port of Harbor for iOS (Harbor/Core/Together/TogetherStore.swift).
// The wire protocol and the relay client are the same files as on iOS; this store adapts them to the
// TV app's settings, routes and player.

/// One chat line. System lines ("Sam left") have an empty `from`.
struct TogetherChatMessage: Identifiable, Equatable {
    let id = UUID()
    var from: String
    var name: String
    var text: String
    var at: Date
    var isSystem = false
}

struct TogetherIncomingInvite: Identifiable, Equatable {
    let id = UUID()
    var from: String
    var name: String
    var invite: TogetherPlayInvite
}

struct TogetherIncomingSummon: Identifiable, Equatable {
    let id = UUID()
    var from: String
    var name: String
    var target: TogetherSummonTarget
}

struct TogetherReaction: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var emoji: String
}

/// What the shared timeline is doing to this player right now, for a line in the player overlay.
enum TogetherSyncNotice: Equatable {
    case waitingForHost
    case hostBuffering
    case countdown(Date)
    case hostAway
    case differentTitle(String?)

    var text: String {
        switch self {
        case .waitingForHost: return "Waiting for the host to start"
        case .hostBuffering: return "The host is buffering"
        case .countdown: return "Starting together…"
        case .hostAway: return "The host lost connection"
        case .differentTitle(let title): return title.map { "The room is watching \($0)" } ?? "The room is watching something else"
        }
    }
}

extension SettingKey where Value == String {
    /// The relay rooms run on (`wss://…`). Empty until the viewer picks one. The same on every profile.
    static let togetherRelayURL = SettingKey("together.relayURL", default: "", scope: .global)
    /// The name other people in the room see.
    static let togetherName = SettingKey("together.name", default: "", scope: .global)
    /// `#rrggbb`, one of `TogetherStore.colors`.
    static let togetherColor = SettingKey("together.color", default: "", scope: .global)
}

extension SettingKey where Value == Bool {
    /// Show incoming chat over the video.
    static let togetherChatInPlayer = SettingKey("together.chatInPlayer", default: true, scope: .global)
}

/// Watch Together: a room on a relay where everyone's player follows the host's timeline, with chat
/// and invites. Speaks the desktop app's protocol, so the TV can join a room hosted from desktop
/// Harbor or from a phone and the other way round.
@MainActor
@Observable
final class TogetherStore {
    static let shared = TogetherStore()

    /// Profile colours. The relay only accepts `#rrggbb`.
    static let colors = ["#e0a33e", "#e8785a", "#e5637f", "#b07ce8", "#5b9cf0", "#3fb6c9", "#45c08f", "#9bc64a"]
    private static let chatLimit = 200
    /// A room nobody used for six hours is forgotten by the relay.
    private static let rejoinMaxAge: TimeInterval = 6 * 3600

    // MARK: Settings

    var relayURL: String {
        didSet {
            guard relayURL != oldValue else { return }
            AppSettings.shared[.togetherRelayURL] = relayURL
            client.setURL(relayURL)
        }
    }
    var nickname: String {
        didSet {
            guard nickname != oldValue else { return }
            AppSettings.shared[.togetherName] = nickname
            client.setProfile(name: effectiveName, color: colorHex)
        }
    }
    var colorHex: String {
        didSet {
            guard colorHex != oldValue else { return }
            AppSettings.shared[.togetherColor] = colorHex
            client.setProfile(name: effectiveName, color: colorHex)
        }
    }
    var chatInPlayer: Bool { didSet { AppSettings.shared[.togetherChatInPlayer] = chatInPlayer } }

    // MARK: Room state

    private(set) var snapshot = TogetherSnapshot()
    private(set) var chat: [TogetherChatMessage] = []
    private(set) var unreadCount = 0
    /// The newest line from someone else, for a few seconds; the player overlay shows it as a bubble.
    private(set) var latestMessage: TogetherChatMessage?
    private(set) var reactions: [TogetherReaction] = []
    var incomingInvite: TogetherIncomingInvite?
    var incomingSummon: TogetherIncomingSummon?
    /// An invite link that waits for the viewer to confirm joining (it carries its own relay).
    var pendingLink: TogetherInviteLink?
    /// A short line about what just happened ("Sam paused"), cleared after a few seconds.
    private(set) var activity: String?
    var syncNotice: TogetherSyncNotice?
    /// True while a player the room can drive is open (see `TogetherPlayerLink`).
    private(set) var isSyncingPlayer = false

    @ObservationIgnored let clientId: String
    @ObservationIgnored private(set) var client: TogetherClient
    @ObservationIgnored private var sync: TogetherPlayerSync!
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var chatViewers = 0
    @ObservationIgnored private var overlays = 0
    @ObservationIgnored private var latestTask: Task<Void, Never>?
    @ObservationIgnored private var activityTask: Task<Void, Never>?
    @ObservationIgnored private var summonTask: Task<Void, Never>?
    @ObservationIgnored private(set) var lastInviteKey: String?
    /// The media id of the last invite, so a player opened from it is recognised under that id.
    @ObservationIgnored private(set) var lastInviteMediaId: String?

    private init() {
        let d = UserDefaults.standard
        // Same key as the desktop app's localStorage entry and the iOS app.
        if let saved = d.string(forKey: "harbor.together.clientId") {
            clientId = saved
        } else {
            clientId = UUID().uuidString.lowercased()
            d.set(clientId, forKey: "harbor.together.clientId")
        }
        let settings = AppSettings.shared
        let relay = settings[.togetherRelayURL]
        relayURL = relay
        var name = settings[.togetherName]
        if name.isEmpty {
            // A named profile is a better default than "Guest 4821"; the first profile is just "Me".
            let profile = settings.activeProfile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            name = profile.isEmpty || profile == "Me" ? "Guest \(Int.random(in: 1000...9999))" : String(profile.prefix(32))
            settings[.togetherName] = name
        }
        nickname = name
        var color = settings[.togetherColor]
        if !Self.colors.contains(color) {
            color = Self.colors.randomElement() ?? Self.colors[0]
            settings[.togetherColor] = color
        }
        colorHex = color
        chatInPlayer = settings[.togetherChatInPlayer]
        client = TogetherClient(url: relay, clientId: clientId, name: name, color: color)
        sync = TogetherPlayerSync(store: self)
        client.onEvent = { [weak self] event in self?.handle(event) }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.client.resumeIfNeeded() }
        }
    }

    // MARK: Derived

    var connection: TogetherSnapshot.Connection { snapshot.connection }
    var room: String? { snapshot.room }
    var participants: [TogetherParticipant] { snapshot.participants }
    /// In a room, connected or on the way back to it.
    var isInRoom: Bool { snapshot.room != nil }
    var isJoined: Bool { snapshot.connection == .joined }
    var isHost: Bool { snapshot.hostClientId == clientId }
    var hasRelay: Bool { !relayURL.trimmingCharacters(in: .whitespaces).isEmpty }
    var hostName: String? { snapshot.hostClientId.flatMap(name(of:)) }
    var relayOutdated: Bool { isJoined && (snapshot.relayVersion ?? 0) < TogetherWire.requiredRelayVersion }
    /// The title the room is on, if any.
    var sharedState: TogetherSyncState? { snapshot.syncState?.mediaId == nil ? nil : snapshot.syncState }
    private var effectiveName: String {
        let trimmed = String(nickname.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        return trimmed.isEmpty ? "Guest" : trimmed
    }

    /// The invite link for the current room, in the format desktop Harbor shares.
    var inviteLink: TogetherInviteLink? {
        guard let room, hasRelay else { return nil }
        return TogetherInviteLink(relayURL: TogetherRelayURL.socketBase(relayURL), room: room)
    }

    func name(of clientId: String) -> String? {
        clientId == self.clientId ? client.effectiveName : snapshot.participants.first { $0.id == clientId }?.name
    }

    func color(of participant: TogetherParticipant) -> Color {
        Self.color(hex: participant.color, name: participant.name)
    }

    func color(ofSender id: String, name: String) -> Color {
        if id == clientId { return Self.color(hex: colorHex, name: name) }
        return Self.color(hex: snapshot.participants.first { $0.id == id }?.color, name: name)
    }

    /// The colour someone picked, else one derived from their name (same hue rule as desktop's `nameColor`).
    static func color(hex: String?, name: String) -> Color {
        if let hex, hex.count == 7, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) {
            return Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                         blue: Double(value & 0xFF) / 255, opacity: 1)
        }
        var hue = 0
        for unit in name.utf16 { hue = (hue * 31 + Int(unit)) % 360 }
        return Color(hue: Double(hue) / 360, saturation: 0.5, brightness: 0.88)
    }

    /// A room left less than six hours ago without pressing Leave (the app was closed).
    var rejoinCode: String? {
        guard !isInRoom, hasRelay, let code = defaults.string(forKey: "together.lastRoom"),
              Date().timeIntervalSince1970 - defaults.double(forKey: "together.lastRoomAt") < Self.rejoinMaxAge else { return nil }
        return code
    }

    // MARK: Rooms

    /// Opens a new room and returns its code, or nil when no relay is set.
    @discardableResult
    func createRoom() -> String? {
        guard hasRelay else { return nil }
        let code = TogetherWire.generateRoomCode()
        enter(code)
        return code
    }

    /// Joins by six-character code. Returns false when the code is incomplete or no relay is set.
    @discardableResult
    func join(code: String) -> Bool {
        let room = TogetherWire.normalizeRoomCode(code)
        guard room.count == TogetherWire.roomLength, hasRelay else { return false }
        enter(room)
        return true
    }

    /// Adopts the invite's relay and joins its room.
    func join(link: TogetherInviteLink) {
        relayURL = link.relayURL
        pendingLink = nil
        enter(link.room)
    }

    private func enter(_ room: String) {
        chat = []
        unreadCount = 0
        incomingInvite = nil
        incomingSummon = nil
        lastInviteKey = nil
        lastInviteMediaId = nil
        client.setProfile(name: effectiveName, color: colorHex)
        client.join(room)
        sync.roomChanged()
    }

    func leave() {
        if isHost, isJoined, snapshot.participants.count > 1 { client.notifyHostLeaving() }
        sync.stop()
        client.leave()
        chat = []
        unreadCount = 0
        incomingInvite = nil
        incomingSummon = nil
        lastInviteKey = nil
        lastInviteMediaId = nil
        syncNotice = nil
        activity = nil
        isSyncingPlayer = false
        defaults.removeObject(forKey: "together.lastRoom")
    }

    func retry() { client.retry() }

    // MARK: Links

    /// For `DeepLinks.handlers`: true when the URL was a `harbor://together` invite. The invite then
    /// waits in `pendingLink` for the Watch Together screen to confirm it.
    @discardableResult
    func handleDeepLink(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "harbor", url.host == "together" else { return false }
        if let link = TogetherInviteLink.parse(url.absoluteString) { pendingLink = link }
        return true
    }

    enum Pasted: Equatable { case invite(TogetherInviteLink), relay(String), code(String) }

    /// Understands what was typed: an invite link, a relay address or a room code.
    func interpret(_ text: String) -> Pasted? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let link = TogetherInviteLink.parse(trimmed) { return .invite(link) }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("wss://") || lower.hasPrefix("ws://") || lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            guard let comps = URLComponents(string: trimmed), !(comps.host ?? "").isEmpty, comps.queryItems == nil else { return nil }
            return .relay(TogetherRelayURL.socketBase(trimmed))
        }
        if lower.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)+(/\S*)?$"#, options: .regularExpression) != nil {
            return .relay(TogetherRelayURL.socketBase(trimmed))
        }
        let code = TogetherWire.normalizeRoomCode(trimmed)
        return code.count == TogetherWire.roomLength && trimmed.count <= 8 ? .code(code) : nil
    }

    // MARK: Chat, reactions, summons

    func sendChat(_ text: String) {
        guard isInRoom else { return }
        client.sendChat(text)
    }

    func react(_ emoji: String) {
        client.sendReaction(emoji)
        show(reaction: TogetherReaction(name: client.effectiveName, emoji: emoji))
    }

    /// "Come look at this": asks everyone else to open a title.
    func summon(_ item: MediaItem) {
        guard isInRoom else { return }
        client.sendSummon(TogetherSummonTarget(mediaId: item.id, mediaType: item.type.stremioType, mediaTitle: item.title,
                                               posterUrl: item.poster?.absoluteString, backgroundUrl: item.backdrop?.absoluteString))
        note("Asked everyone to open \(item.title)")
    }

    /// Call from chat UIs so unread counting knows the conversation is on screen.
    func chatAppeared() {
        chatViewers += 1
        unreadCount = 0
    }

    func chatDisappeared() { chatViewers = max(0, chatViewers - 1) }

    /// The player overlay is on screen: activity lines are drawn there instead of as player notices.
    func overlayAppeared() { overlays += 1 }
    func overlayDisappeared() { overlays = max(0, overlays - 1) }

    // MARK: Invites

    /// The title an invite points at, as far as the invite describes it.
    static func item(for invite: TogetherPlayInvite) -> MediaItem {
        MediaItem(id: invite.mediaId, type: MediaType(stremio: invite.mediaType), title: invite.mediaTitle,
                  poster: invite.posterUrl.flatMap(URL.init(string:)), backdrop: invite.backgroundUrl.flatMap(URL.init(string:)),
                  logo: invite.logoUrl.flatMap(URL.init(string:)), releaseInfo: invite.releaseInfo)
    }

    /// The episode an invite points at, with the id stream addons expect.
    static func episode(for invite: TogetherPlayInvite) -> Episode? {
        guard let episode = invite.episode else { return nil }
        let id = episode.extra["kitsuStreamId"] ?? "\(invite.mediaId):\(episode.season):\(episode.episode)"
        return Episode(id: id, title: episode.name ?? "Episode \(episode.episode)", season: episode.season, number: episode.episode)
    }

    /// Accepting an invite: the stream picker for that title or episode. The caller navigates to it.
    func accept(_ incoming: TogetherIncomingInvite) -> Route {
        incomingInvite = nil
        lastInviteKey = incoming.invite.key
        lastInviteMediaId = incoming.invite.mediaId
        return .streams(Self.item(for: incoming.invite), episode: Self.episode(for: incoming.invite))
    }

    /// The title page of an invite, for looking before joining.
    func detailRoute(for invite: TogetherPlayInvite) -> Route { .detail(Self.item(for: invite)) }

    /// An invite built from what the room is watching now, for "Join in".
    func inviteForSharedTitle() -> TogetherIncomingInvite? {
        guard let state = sharedState, let mediaId = state.mediaId, state.updatedBy != clientId else { return nil }
        var invite = TogetherPlayInvite(mediaId: mediaId, mediaType: state.episode == nil ? "movie" : "series",
                                        mediaTitle: state.mediaTitle ?? "", posterUrl: state.posterUrl, episode: state.episode)
        invite.guestPick = state.guestPick
        return TogetherIncomingInvite(from: state.updatedBy, name: hostName ?? "Host", invite: invite)
    }

    /// Accepting a summon: the title page, or nil when it points at something the TV has no screen for.
    func accept(_ incoming: TogetherIncomingSummon) -> Route? {
        incomingSummon = nil
        summonTask?.cancel()
        let target = incoming.target
        guard target.view == nil, target.addonId == nil, let id = target.mediaId, let type = target.mediaType else { return nil }
        return .detail(MediaItem(id: id, type: MediaType(stremio: type), title: target.mediaTitle ?? "",
                                 poster: target.posterUrl.flatMap(URL.init(string:)),
                                 backdrop: target.backgroundUrl.flatMap(URL.init(string:))))
    }

    // MARK: Events

    private func handle(_ event: TogetherEvent) {
        switch event {
        case .snapshot:
            let previous = snapshot
            snapshot = client.snapshot
            if snapshot.connection == .joined, let room = snapshot.room {
                defaults.set(room, forKey: "together.lastRoom")
                defaults.set(Date().timeIntervalSince1970, forKey: "together.lastRoomAt")
            }
            if previous.room != nil, snapshot.room == nil { sync.stop() }
            sync.snapshotChanged(from: previous)
        case .state(let state):
            sync.received(state)
        case .command(let from, let command):
            sync.received(command, from: from)
        case .chat(let from, let name, let text, let at):
            let message = TogetherChatMessage(from: from, name: name, text: text, at: Date(timeIntervalSince1970: at / 1000))
            append(message)
            if from != clientId {
                if chatViewers == 0 { unreadCount += 1 }
                latestMessage = message
                latestTask?.cancel()
                latestTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    guard !Task.isCancelled else { return }
                    self?.latestMessage = nil
                }
                // Without the overlay the player's own notice line carries the message.
                if chatInPlayer, overlays == 0 { TogetherPlayerLink.active?.show(notice: "\(name): \(String(text.prefix(80)))") }
            }
        case .reaction(_, let name, let emoji):
            show(reaction: TogetherReaction(name: name, emoji: emoji))
        case .invite(let from, let name, let invite, _):
            lastInviteKey = invite.key
            lastInviteMediaId = invite.mediaId
            incomingSummon = nil
            incomingInvite = TogetherIncomingInvite(from: from, name: name, invite: invite)
        case .summon(let from, let name, let target, _):
            guard from != clientId else { return }
            incomingInvite = nil
            let summon = TogetherIncomingSummon(from: from, name: name, target: target)
            incomingSummon = summon
            summonTask?.cancel()
            summonTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(14))
                guard !Task.isCancelled, self?.incomingSummon?.id == summon.id else { return }
                self?.incomingSummon = nil
            }
        case .hostLeaving(_, let name):
            append(TogetherChatMessage(from: "", name: "", text: "\(name) (host) is leaving", at: Date(), isSystem: true))
            note("\(name) is leaving the room")
        case .participantLeft(let id, let name):
            guard id != clientId else { return }
            append(TogetherChatMessage(from: "", name: "", text: "\(name) left", at: Date(), isSystem: true))
        case .started:
            break
        }
    }

    private func append(_ message: TogetherChatMessage) {
        chat.append(message)
        if chat.count > Self.chatLimit { chat.removeFirst(chat.count - Self.chatLimit) }
    }

    private func show(reaction: TogetherReaction) {
        reactions.append(reaction)
        if reactions.count > 12 { reactions.removeFirst(reactions.count - 12) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            self?.reactions.removeAll { $0.id == reaction.id }
        }
    }

    /// Shows a short activity line ("Sam paused") for a few seconds.
    func note(_ text: String) {
        activity = text
        activityTask?.cancel()
        activityTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self?.activity = nil
        }
        // Without the overlay the player's own notice line carries it, with the head count.
        if overlays == 0, let session = TogetherPlayerLink.active {
            let count = snapshot.participants.count
            session.show(notice: count > 1 ? "\(text) · \(count) watching" : text)
        }
    }

    /// Set by the player sync as it picks up and lets go of a player.
    func setSyncingPlayer(_ syncing: Bool) {
        if isSyncingPlayer != syncing { isSyncingPlayer = syncing }
    }
}
