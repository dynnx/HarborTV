import Foundation
import Observation

/// A programme the viewer asked about: which channel, what and when. The channel is kept whole, so it can be opened
/// before its playlist has loaded.
struct LiveShow: Codable, Hashable, Identifiable, Sendable {
    var channel: IPTVFavorite
    var title: String
    var start: Date
    var end: Date

    init(channel: IPTVChannel, programme: IPTVProgramme) {
        self.channel = IPTVFavorite(channel)
        title = programme.title
        start = programme.start
        end = programme.end
    }

    init(channel: IPTVFavorite, title: String, start: Date, end: Date) {
        self.channel = channel
        self.title = title
        self.start = start
        self.end = end
    }

    var id: String { Self.key(channel.id, start) }
    static func key(_ channelID: String, _ start: Date) -> String { "\(channelID)|\(Int(start.timeIntervalSince1970))" }

    /// The channel as the playlist has it now, or the saved copy.
    @MainActor var liveChannel: IPTVChannel { IPTVStore.shared.channel(id: channel.id) ?? channel.channel }
    func isOn(at date: Date) -> Bool { start <= date && date < end }
}

/// "Every time this is on this channel."
struct LiveShowRule: Codable, Hashable, Identifiable, Sendable {
    var channel: IPTVFavorite
    var title: String

    init(channel: IPTVChannel, title: String) {
        self.channel = IPTVFavorite(channel)
        self.title = title
    }

    var id: String { Self.key(channel.id, title) }
    static func key(_ channelID: String, _ title: String) -> String { "\(channelID)|\(fold(title))" }

    static func fold(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// The showings the guide knows of from now on.
    @MainActor func showings(now: Date = Date()) -> [LiveShow] {
        let channel = IPTVStore.shared.channel(id: self.channel.id) ?? self.channel.channel
        let wanted = Self.fold(title)
        return IPTVEPGStore.shared.programmes(for: channel, from: now, to: now.addingTimeInterval(48 * 3600))
            .filter { $0.end > now && Self.fold($0.title) == wanted }
            .map { LiveShow(channel: channel, programme: $0) }
    }
}

extension LiveShow {
    /// Guides get corrected: the same show within a few hours of the old time, when the old time no longer holds it.
    @MainActor func movedInGuide(now: Date = Date()) -> LiveShow? {
        guard start > now else { return nil }
        let wanted = LiveShowRule.fold(title)
        let near = IPTVEPGStore.shared.programmes(for: liveChannel, from: start.addingTimeInterval(-3 * 3600), to: start.addingTimeInterval(3 * 3600))
            .filter { LiveShowRule.fold($0.title) == wanted }
        guard !near.isEmpty, !near.contains(where: { $0.start == start && $0.end == end }),
              let best = near.min(by: { abs($0.start.timeIntervalSince(start)) < abs($1.start.timeIntervalSince(start)) }) else { return nil }
        var copy = self
        copy.start = best.start
        copy.end = best.end
        return copy
    }
}

struct LiveReminder: Codable, Hashable, Identifiable, Sendable {
    var show: LiveShow
    /// Already said "starts in a few minutes" and "on now".
    var toldAhead: Bool?
    var toldStart: Bool?
    /// Added by a rule, so taking the rule away takes it along.
    var ruleID: String?
    var id: String { show.id }
}

extension SettingKey where Value == [LiveReminder] {
    static let liveReminders = SettingKey("live.reminders", default: [])
}
extension SettingKey where Value == [LiveShowRule] {
    static let liveReminderRules = SettingKey("live.reminders.rules", default: [])
}
extension SettingKey where Value == Int {
    /// Minutes before the start a reminder appears; 0 only when it starts.
    static let liveReminderLead = SettingKey("live.reminders.lead", default: 5)
}
extension SettingKey where Value == [String] {
    /// Single showings taken out of an "every time" reminder.
    static let liveReminderSkipped = SettingKey("live.reminders.skipped", default: [])
}

/// Programme reminders. tvOS shows no notifications of other apps, so they appear as banners while Harbor is open.
@MainActor @Observable
final class LiveReminders {
    static let shared = LiveReminders()

    private(set) var reminders: [LiveReminder] = []
    private(set) var rules: [LiveShowRule] = []
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var lastGuideLook = Date.distantPast

    private init() {
        reload()
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    private func reload() {
        reminders = AppSettings.shared[.liveReminders]
        rules = AppSettings.shared[.liveReminderRules]
        lastGuideLook = .distantPast
    }

    private func save() { AppSettings.shared[.liveReminders] = reminders }

    /// Called once at launch.
    func install() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.tick()
            }
        }
    }

    // MARK: Reading

    /// On now first, then by start.
    var current: [LiveReminder] { reminders.sorted { $0.show.start < $1.show.start } }

    func has(_ programme: IPTVProgramme, on channel: IPTVChannel) -> Bool { has(LiveShow.key(channel.id, programme.start)) }
    func has(_ showID: String) -> Bool { reminders.contains { $0.id == showID } }
    func hasRule(_ title: String, on channel: IPTVChannel) -> Bool {
        let key = LiveShowRule.key(channel.id, title)
        return rules.contains { $0.id == key }
    }

    // MARK: Changing

    func toggle(_ programme: IPTVProgramme, on channel: IPTVChannel) {
        let show = LiveShow(channel: channel, programme: programme)
        if has(show.id) { remove(show.id) } else { add(show) }
    }

    private func add(_ show: LiveShow, ruleID: String? = nil) {
        guard show.end > Date(), !has(show.id) else { return }
        AppSettings.shared[.liveReminderSkipped].removeAll { $0 == show.id }
        reminders.append(LiveReminder(show: show, ruleID: ruleID))
        save()
    }

    func remove(_ id: String) {
        guard let index = reminders.firstIndex(where: { $0.id == id }) else { return }
        let removed = reminders.remove(at: index)
        // Otherwise the rule that made it would bring it back.
        if removed.ruleID != nil { AppSettings.shared[.liveReminderSkipped] = Array((AppSettings.shared[.liveReminderSkipped] + [id]).suffix(200)) }
        save()
        InAppBanners.shared.dismiss(id: "live-reminder:\(id)")
    }

    func toggleRule(_ title: String, on channel: IPTVChannel) {
        let rule = LiveShowRule(channel: channel, title: title)
        if hasRule(title, on: channel) { removeRule(rule.id) } else {
            rules.append(rule)
            AppSettings.shared[.liveReminderRules] = rules
            lookInGuide()
        }
    }

    func removeRule(_ id: String) {
        rules.removeAll { $0.id == id }
        AppSettings.shared[.liveReminderRules] = rules
        reminders.removeAll { $0.ruleID == id }
        save()
    }

    /// Everything about channels of a playlist that was removed.
    func forget(playlistID: String) {
        let prefix = "\(playlistID)::"
        if rules.contains(where: { $0.channel.id.hasPrefix(prefix) }) {
            rules.removeAll { $0.channel.id.hasPrefix(prefix) }
            AppSettings.shared[.liveReminderRules] = rules
        }
        if reminders.contains(where: { $0.show.channel.id.hasPrefix(prefix) }) {
            reminders.removeAll { $0.show.channel.id.hasPrefix(prefix) }
            save()
        }
    }

    // MARK: Time passing

    private func tick() {
        guard AppGates.isPastGates, AppGates.roomAllowed(.live), !(reminders.isEmpty && rules.isEmpty) else { return }
        let now = Date()
        if now.timeIntervalSince(lastGuideLook) > 120 {
            lastGuideLook = now
            // "Every time" needs the guide, also when nobody opened Live TV.
            if !rules.isEmpty { IPTVStore.shared.start() }
            lookInGuide()
        }
        if reminders.contains(where: { $0.show.end <= now }) {
            reminders.removeAll { $0.show.end <= now }
            save()
        }
        let lead = AppSettings.shared[.liveReminderLead]
        for index in reminders.indices {
            let show = reminders[index].show
            if show.isOn(at: now) {
                guard reminders[index].toldStart != true else { continue }
                reminders[index].toldStart = true
                reminders[index].toldAhead = true
                save()
                announce(show, now: now)
            } else if lead > 0, reminders[index].toldAhead != true, show.start.timeIntervalSince(now) <= Double(lead) * 60 {
                reminders[index].toldAhead = true
                save()
                announce(show, now: now)
            }
        }
    }

    private func lookInGuide() {
        let skipped = Set(AppSettings.shared[.liveReminderSkipped])
        for rule in rules {
            for show in rule.showings() where !skipped.contains(show.id) { add(show, ruleID: rule.id) }
        }
        var changed = false
        for index in reminders.indices {
            guard let moved = reminders[index].show.movedInGuide(), !has(moved.id) || moved.id == reminders[index].id else { continue }
            reminders[index].show = moved
            reminders[index].toldAhead = nil
            changed = true
        }
        if changed { save() }
    }

    private func announce(_ show: LiveShow, now: Date) {
        // Nothing to say to somebody already watching it.
        if let request = PlayerPresenter.shared.current, LivePlaybackCoordinator.channel(for: request)?.id == show.channel.id { return }
        InAppBanners.shared.show(InAppBanner(id: "live-reminder:\(show.id)", symbol: "bell.fill", title: show.title,
                                             message: "\(Self.when(show, now: now)) on \(show.channel.name)", actionTitle: "Watch",
                                             action: { LivePlaybackCoordinator.open(show.liveChannel) }))
    }

    /// "Starts in 5 minutes", "Starting now", "On since 8:00 PM".
    static func when(_ show: LiveShow, now: Date) -> String {
        let seconds = show.start.timeIntervalSince(now)
        if seconds > 30 {
            let minutes = Int((seconds / 60).rounded(.up))
            if minutes <= 60 { return "Starts in \(LiveFormat.count(minutes, "minute"))" }
            return "\(LiveFormat.day(show.start, now: now)) at \(LiveFormat.time(show.start))"
        }
        return seconds > -90 ? "Starting now" : "On since \(LiveFormat.time(show.start))"
    }
}
