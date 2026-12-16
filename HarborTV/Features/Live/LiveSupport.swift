import SwiftUI
import Observation

/// Seams the app may fill for the Live TV setup screen.
enum LiveSetupHooks {
    /// A panel that explains how to add a playlist from a phone (QR code, address). Shown beside the setup
    /// panel and in the "Add playlist" form when set.
    static var phonePanel: (() -> AnyView)?
}

/// The list a channel was opened from. Channel up/down in the player stays inside it.
enum LiveChannelScope: Hashable {
    /// The whole lineup in guide order (pins, favourites, most watched, networks, the rest).
    case all
    case favorites
    case recents
    case mostWatched
    case group(String)
    /// An explicit list (search results, a network row, the guide's current filter).
    case list(id: String, channels: [IPTVChannel])

    static func == (a: LiveChannelScope, b: LiveChannelScope) -> Bool {
        switch (a, b) {
        case (.all, .all), (.favorites, .favorites), (.recents, .recents), (.mostWatched, .mostWatched): return true
        case (.group(let x), .group(let y)): return x == y
        case (.list(let x, _), .list(let y, _)): return x == y
        default: return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .all: hasher.combine(0)
        case .favorites: hasher.combine(1)
        case .recents: hasher.combine(2)
        case .mostWatched: hasher.combine(3)
        case .group(let name): hasher.combine(4); hasher.combine(name)
        case .list(let id, _): hasher.combine(5); hasher.combine(id)
        }
    }

    @MainActor
    var channels: [IPTVChannel] {
        let store = IPTVStore.shared
        switch self {
        case .all: return store.guideOrder.isEmpty ? store.channels : store.guideOrder
        case .favorites: return store.favoriteChannels
        case .recents: return store.recentChannels(limit: 30)
        case .mostWatched: return store.mostWatched(limit: 30)
        case .group(let name): return store.channels(inGroup: name)
        case .list(_, let channels): return channels
        }
    }
}

/// A shared clock for "on now" titles and progress bars. Views that read `now` redraw every half minute,
/// which is upstream's guide tick; nothing ticks while no view is reading it.
@MainActor
@Observable
final class LiveClock {
    static let shared = LiveClock()
    private(set) var now = Date()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var users = 0

    private init() {}

    func retain() {
        users += 1
        guard timer == nil else { return }
        now = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    func release() {
        users = max(0, users - 1)
        if users == 0 {
            timer?.invalidate()
            timer = nil
        }
    }
}

extension View {
    /// Keeps `LiveClock` ticking while this view is on screen.
    func liveClockActive() -> some View {
        onAppear { LiveClock.shared.retain() }.onDisappear { LiveClock.shared.release() }
    }
}

enum LiveFormat {
    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    private static let weekday: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d")
        return f
    }()
    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    static func time(_ date: Date) -> String { time.string(from: date) }

    /// "8:00 PM – 9:30 PM"
    static func span(_ programme: IPTVProgramme) -> String { "\(time(programme.start)) – \(time(programme.end))" }

    /// "Today", "Tomorrow", "Yesterday" or "Sat 14".
    static func day(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        return weekday.string(from: date)
    }

    /// "Today 8:00 PM – 9:30 PM" with the day left out when it is today.
    static func when(_ programme: IPTVProgramme, now: Date = Date()) -> String {
        Calendar.current.isDate(programme.start, inSameDayAs: now) ? span(programme) : "\(day(programme.start, now: now)) · \(span(programme))"
    }

    static func minutesLeft(_ programme: IPTVProgramme, now: Date) -> String {
        let minutes = max(1, Int((programme.end.timeIntervalSince(now) / 60).rounded(.up)))
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min left" : "\(minutes) min left"
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        abs(date.timeIntervalSince(now)) < 60 ? "just now" : relative.localizedString(for: date, relativeTo: now)
    }

    static func count(_ value: Int, _ noun: String) -> String {
        "\(value.formatted()) \(noun)\(value == 1 ? "" : "s")"
    }
}

/// Tells news channels apart, to keep them off the Live TV page unless the viewer wants them there.
@MainActor
enum LiveNews {
    private static let pattern = IPTVRegex(#"\b(news\w*|cnn|hln|msnbc|ms now|cnbc|bloomberg|oan|c-?span\d?|al\s?jazeera|fox\s?business|euronews|nachrichten|noticias|tagesschau24|n-?tv|cnews|bfm\s?tv|lci)\b|globonews"#, caseInsensitive: true)

    /// The page asks about the same few group names every time it draws.
    private static var known: [String: Bool] = [:]

    static func matches(_ text: String) -> Bool {
        if let hit = known[text] { return hit }
        let verdict = pattern.matches(text)
        if known.count > 5000 { known = [:] }
        known[text] = verdict
        return verdict
    }
    static func matches(_ channel: IPTVChannel) -> Bool { matches(channel.name) || channel.group.map { matches($0) } == true }
    static func matches(row: IPTVNetworkRow) -> Bool { row.id.contains("news") || matches(row.title) }
}

extension SettingKey where Value == Bool {
    static let liveShowNews = SettingKey("live.page.news", default: false)
}

extension SettingKey where Value == Int {
    /// Tiles in Multiview: 2, 3 or 4.
    static let liveMultiviewLayout = SettingKey("live.multiview.layout", default: 2)
}

extension SettingKey where Value == [String] {
    /// Channel ids last shown in Multiview, by tile.
    static let liveMultiviewChannels = SettingKey("live.multiview.channels", default: [])
}

extension SettingKey where Value == String {
    /// Guide filter last used: "" (all), "fav" or "g:<group>".
    static let liveGuideFilter = SettingKey("live.guide.filter", default: "")
}
