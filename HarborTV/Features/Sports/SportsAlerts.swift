import Foundation
import Observation

/// One game or event to be told about.
struct SportsReminder: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var place: String
    var start: Date
    /// Events without a published time are announced once, on the morning of the day.
    var allDay = false
    var toldAhead: Bool?
}

extension SettingKey where Value == [SportsReminder] {
    static let sportsReminders = SettingKey("sports.tvReminders", default: [])
}
extension SettingKey where Value == [String] {
    /// Twitch channels to be told about when they go live (logins).
    static let sportsLiveAlerts = SettingKey("sports.liveAlerts", default: [])
}

/// Kick-off reminders and "this channel went live", shown as banners while Harbor is open: tvOS has no notifications.
@MainActor @Observable
final class SportsAlerts {
    static let shared = SportsAlerts()

    private(set) var reminders: [SportsReminder] = []
    private(set) var channels: [String] = []
    /// Channels on air at the last look, so each stream is announced once. Nil before the first look.
    @ObservationIgnored private var onAir: Set<String>?
    @ObservationIgnored private var lastLook = Date.distantPast
    @ObservationIgnored private var ticker: Task<Void, Never>?

    private init() {
        reload()
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    private func reload() {
        reminders = AppSettings.shared[.sportsReminders]
        channels = AppSettings.shared[.sportsLiveAlerts]
        onAir = nil
        lastLook = .distantPast
    }
    private func save() { AppSettings.shared[.sportsReminders] = reminders }

    /// Called once at launch.
    func install() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                await self?.tick()
            }
        }
    }

    // MARK: Games

    func isSet(_ id: String) -> Bool { reminders.contains { $0.id == id } }

    func toggle(_ game: SportsGame) {
        guard let start = game.start else { return }
        let day = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: start) ?? start
        toggle(SportsReminder(id: game.uid, title: game.title,
                              place: [game.leagueDef?.name, SportsFormat.broadcasts(game, limit: 2)].compactMap { $0 }.joined(separator: " · "),
                              start: game.timeSet ? start : day, allDay: !game.timeSet))
    }

    func toggle(_ event: SportsSkatingEvent) {
        let morning = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: event.startDate()) ?? event.startDate()
        toggle(SportsReminder(id: event.id, title: "\(event.fullName) \(event.flag)", place: event.city, start: morning, allDay: true))
    }

    private func toggle(_ reminder: SportsReminder) {
        if isSet(reminder.id) {
            reminders.removeAll { $0.id == reminder.id }
            InAppBanners.shared.dismiss(id: "sports:\(reminder.id)")
        } else { reminders.append(reminder) }
        save()
    }

    // MARK: Twitch channels

    func follows(_ channel: SportsTwitchChannel) -> Bool { channels.contains(channel.login) }
    func toggle(_ channel: SportsTwitchChannel) {
        if follows(channel) { channels.removeAll { $0 == channel.login } } else {
            channels.append(channel.login)
            // A channel already on air is not news.
            onAir?.insert(channel.login)
        }
        AppSettings.shared[.sportsLiveAlerts] = channels
    }

    // MARK: Time passing

    private func tick() async {
        guard AppGates.isPastGates, AppGates.roomAllowed(.sports) else { return }
        remind()
        guard !channels.isEmpty, Date().timeIntervalSince(lastLook) > 180 else { return }
        lastLook = Date()
        let wanted = SportsTwitch.channels.filter { channels.contains($0.login) }
        guard let live = await SportsTwitch.live(wanted) else { return }
        if let before = onAir {
            for channel in wanted where live.contains(channel.login) && !before.contains(channel.login) {
                InAppBanners.shared.show(InAppBanner(id: "sports-live:\(channel.login)", symbol: "dot.radiowaves.left.and.right", title: "\(channel.name) is live",
                                                     message: "On Twitch now. Open it from Esports in Sports."))
            }
        }
        onAir = live
    }

    private func remind() {
        guard !reminders.isEmpty else { return }
        let now = Date(), count = reminders.count
        var changed = false
        // A kick-off that moved on the scoreboard moves its reminder.
        let board = SportsBoardStore.shared
        let starts = Dictionary((board.today + board.upcoming).compactMap { g in g.timeSet ? g.start.map { (g.uid, $0) } : nil }, uniquingKeysWith: { a, _ in a })
        for index in reminders.indices {
            if let moved = starts[reminders[index].id], moved != reminders[index].start {
                reminders[index].start = moved; reminders[index].allDay = false; reminders[index].toldAhead = nil; changed = true
            }
            let reminder = reminders[index], wait = reminder.start.timeIntervalSince(now)
            if !reminder.allDay, reminder.toldAhead != true, wait > 30, wait <= 600 {
                reminders[index].toldAhead = true; changed = true
                show(reminder, "Starts in \(Int((wait / 60).rounded(.up))) min")
            } else if wait <= 30, wait > -3 * 3600 || (reminder.allDay && Calendar.current.isDate(reminder.start, inSameDayAs: now)) {
                show(reminder, reminder.allDay ? "Today" : wait > -120 ? "Starting now" : "On since \(reminder.start.formatted(date: .omitted, time: .shortened))")
            }
        }
        reminders.removeAll { $0.start.timeIntervalSince(now) <= 30 }
        if changed || reminders.count != count { save() }
    }

    private func show(_ reminder: SportsReminder, _ when: String) {
        let channel = SportsHomeStore.shared.watchable.first { $0.game.uid == reminder.id }
        InAppBanners.shared.show(InAppBanner(id: "sports:\(reminder.id)", symbol: "bell.fill", title: reminder.title,
                                             message: [when, reminder.place].filter { !$0.isEmpty }.joined(separator: " · "),
                                             actionTitle: channel == nil ? nil : "Watch",
                                             action: channel.map { c in { SportsWatchHooks.playChannel(c.match.channel, c.game) } }))
    }
}
