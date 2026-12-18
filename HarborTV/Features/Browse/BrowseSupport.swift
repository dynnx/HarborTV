import Foundation
import SwiftUI

/// Deterministic daily randomness. These mirror upstream's feed helpers bit for bit so a rail that rotates
/// "once a day" lands on the same picks as the desktop app on the same date.
enum BrowseSeed {
    /// yyyymmdd in local time.
    static func daily(_ now: Date = Date()) -> Int {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: now)
        return (c.year ?? 2000) * 10000 + (c.month ?? 1) * 100 + (c.day ?? 1)
    }

    /// Days since the Unix epoch (UTC).
    static func dayIndex(_ now: Date = Date()) -> Int { Int((now.timeIntervalSince1970 / 86_400).rounded(.down)) }

    static func dayOfYear(_ now: Date = Date()) -> Int { Calendar.current.ordinality(of: .day, in: .year, for: now) ?? 1 }

    static func mulberry32(_ seed: UInt32) -> () -> Double {
        var s = seed
        return {
            s = s &+ 0x6d2b_79f5
            var t = s
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4_294_967_296
        }
    }

    static func mix(_ base: Int, _ salt: Int) -> UInt32 {
        UInt32(truncatingIfNeeded: base) &* 2_654_435_761 &+ UInt32(truncatingIfNeeded: salt)
    }

    static func mix(_ base: UInt32, _ salt: Int) -> UInt32 { base &* 2_654_435_761 &+ UInt32(truncatingIfNeeded: salt) }

    /// FNV-1a over UTF-16 code units.
    static func hash(_ text: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for unit in text.utf16 {
            h ^= UInt32(unit)
            h = h &* 16_777_619
        }
        return h
    }

    static func random(_ base: Int, _ salt: String) -> () -> Double { mulberry32(mix(base, Int(hash(salt)))) }

    /// Upstream's LCG step runs in JavaScript doubles (the product overflows 2^53), so it is reproduced in doubles.
    private static func lcg(_ s: Int) -> Int {
        let product = Double(s) * 1_103_515_245 + 12345
        let wrapped = product.truncatingRemainder(dividingBy: 4_294_967_296)
        return Int(wrapped) & 0x7fff_ffff
    }

    static func shuffled<T>(_ items: [T], seed: Int) -> [T] {
        var copy = items
        guard copy.count > 1 else { return copy }
        var s = seed
        for i in stride(from: copy.count - 1, to: 0, by: -1) {
            s = lcg(s)
            copy.swapAt(i, s % (i + 1))
        }
        return copy
    }

    static func pick<T>(_ items: [T], _ count: Int, seed: Int) -> [T] { Array(shuffled(items, seed: seed).prefix(count)) }

    /// Fisher–Yates driven by a mulberry stream.
    static func shuffled<T>(_ items: [T], using random: () -> Double) -> [T] {
        var copy = items
        guard copy.count > 1 else { return copy }
        for i in stride(from: copy.count - 1, to: 0, by: -1) {
            copy.swapAt(i, Int(random() * Double(i + 1)))
        }
        return copy
    }

    static func rotated<T>(_ items: [T], by amount: Int) -> [T] {
        guard !items.isEmpty else { return items }
        let k = ((amount % items.count) + items.count) % items.count
        return Array(items[k...] + items[..<k])
    }
}

enum BrowseDates {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func iso(_ date: Date) -> String { formatter.string(from: date) }
    static func iso(daysAgo days: Int) -> String { iso(Date().addingTimeInterval(-Double(days) * 86_400)) }
    static var currentYear: Int { Calendar.current.component(.year, from: Date()) }
}

/// Titles the viewer has already played or saved, matched by id and by normalised title
/// (library records use IMDb ids while TMDB rows may still carry "tmdb:" ids).
struct BrowseSeenSet {
    var ids: Set<String> = []
    var titles: Set<String> = []

    static func titleKey(_ title: String) -> String {
        let folded = title.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let scalars = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }

    mutating func insert(id: String, title: String) {
        ids.insert(id)
        let key = Self.titleKey(title)
        if !key.isEmpty { titles.insert(key) }
    }

    func contains(_ item: MediaItem) -> Bool {
        if ids.contains(item.id) { return true }
        if let imdb = item.imdbID, ids.contains(imdb) { return true }
        if let tmdb = item.tmdbID, ids.contains("tmdb:\(tmdb)") { return true }
        return titles.contains(Self.titleKey(item.title))
    }

    var isEmpty: Bool { ids.isEmpty }

    /// Everything with watch history.
    @MainActor static func watched() -> BrowseSeenSet {
        var set = BrowseSeenSet()
        for entry in LibraryStore.shared.history { set.insert(id: entry.item.id, title: entry.item.title) }
        for entry in LibraryStore.shared.continueWatching { set.insert(id: entry.item.id, title: entry.item.title) }
        return set
    }

    /// Watch history plus the watchlist: what the Discovery Queue must never offer again.
    @MainActor static func libraryAndWatched() -> BrowseSeenSet {
        var set = watched()
        for item in LibraryStore.shared.watchlist { set.insert(id: item.id, title: item.title) }
        return set
    }
}

/// Small static tables upstream keeps as JSON in its source tree (curated lists, the studio/network index,
/// the black-and-white index). A TV app cannot bundle them into UserDefaults, so they are read from the
/// public repository once and kept in the HTTP disk cache.
enum BrowseRemoteData {
    static let base = "https://raw.githubusercontent.com/HarborCommunity/Harbor/beta-branch/src/"
    static let ttl: TimeInterval = 30 * 24 * 60 * 60

    static func fetch<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        try await HTTP.json(T.self, base + path, ttl: ttl, timeout: 30)
    }
}

extension TMDBDiscoverQuery {
    /// Upstream writes its rails as raw TMDB parameters; they are kept verbatim so thresholds cannot drift.
    static func raw(_ parameters: [String: String], page: Int = 1) -> TMDBDiscoverQuery {
        var query = TMDBDiscoverQuery()
        query.extra = parameters
        query.page = page
        return query
    }
}

enum BrowseTMDB {
    static var hasKey: Bool { TMDBClient.shared.hasKey }

    static func discover(_ kind: TMDBKind, _ parameters: [String: String], page: Int = 1) async throws -> [MediaItem] {
        try await TMDBClient.shared.discover(kind, .raw(parameters, page: page)).items
    }

    /// A failed request reads as an empty list, for pools assembled from many queries.
    static func discoverOrEmpty(_ kind: TMDBKind, _ parameters: [String: String], page: Int = 1) async -> [MediaItem] {
        (try? await discover(kind, parameters, page: page)) ?? []
    }

    /// Round-robin merge that keeps each list's order and drops repeats.
    static func interleave(_ lists: [[MediaItem]], limit: Int = .max, where keep: (MediaItem) -> Bool = { _ in true }) -> [MediaItem] {
        var seen = Set<String>()
        var out: [MediaItem] = []
        let longest = lists.map(\.count).max() ?? 0
        for index in 0..<longest {
            for list in lists where index < list.count {
                let item = list[index]
                guard keep(item), seen.insert(item.id).inserted else { continue }
                out.append(item)
                if out.count >= limit { return out }
            }
        }
        return out
    }

    static func unique(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    /// Runs the loaders a few at a time and returns their results in input order.
    static func gather(_ loaders: [() async -> [MediaItem]], width: Int = 5) async -> [[MediaItem]] {
        var results = Array(repeating: [MediaItem](), count: loaders.count)
        await withTaskGroup(of: (Int, [MediaItem]).self) { group in
            var next = 0
            func start() {
                guard next < loaders.count else { return }
                let index = next
                let loader = loaders[index]
                next += 1
                group.addTask { (index, await loader()) }
            }
            for _ in 0..<min(width, loaders.count) { start() }
            for await (index, items) in group {
                results[index] = items
                start()
            }
        }
        return results
    }
}

/// Explains that a section needs a TMDB key and offers the way to add one.
struct BrowseKeyNotice: View {
    var title = "Add a TMDB key for the full catalog"
    var message = "Harbor is showing Cinemeta's catalog. A free TMDB key unlocks trending rows, mood rails, streaming services, studios and collections."
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        HStack(spacing: 24) {
            Image(systemName: "key.horizontal").font(.system(size: 26)).foregroundStyle(theme.inkMuted)
                .frame(width: 72, height: 72).background(theme.raised, in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(theme.ink)
                Text(message).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(2)
            }
            Spacer(minLength: 20)
            Button("Open settings") { navigate(.settings("keys")) }.buttonStyle(.studio(.secondary))
        }
        .padding(28)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: Studio.groupRadius, style: .continuous))
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var classic: some View {
        HStack(spacing: 28) {
            Image(systemName: "key.horizontal.fill").font(.system(size: 40)).foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.harborLabel).foregroundStyle(theme.ink)
                Text(message).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
            }
            Spacer(minLength: 20)
            Button("Open settings") { navigate(.settings("keys")) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
        }
        .padding(28)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// A full-screen "this needs a key" state for pages that have no keyless source at all.
struct BrowseKeyRequiredView: View {
    let title: String
    let message: String
    @Environment(\.navigate) private var navigate

    var body: some View {
        StatusView(symbol: "key.horizontal", title: title, message: message, actionTitle: "Add a TMDB key") {
            navigate(.settings("keys"))
        }
    }
}

/// Studio's one curve (nothing with reduced motion), or the classic ease.
func browseMotion(_ duration: Double) -> Animation? { Studio.on ? .studio(min(duration, 0.26)) : .easeInOut(duration: duration) }

extension View {
    /// Clips a header to its height. Studio's artwork keeps its bleed to the screen's edges.
    @ViewBuilder
    func browseHeaderClip() -> some View {
        if Studio.on { mask { Rectangle().padding(.horizontal, -Metrics.roomInset) } } else { clipped() }
    }
}

/// Studio: a drill-down page before its content is known.
struct BrowsePageSkeleton: View {
    /// The square cover beside the title.
    var cover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 56) {
            HStack(spacing: 48) {
                if cover { StudioSkeleton(radius: Studio.groupRadius).frame(width: 300, height: 300) }
                VStack(alignment: .leading, spacing: 20) {
                    StudioSkeleton(radius: 6).frame(width: 140, height: 20)
                    StudioSkeleton(radius: 10).frame(width: 560, height: 48)
                    StudioSkeleton(radius: 6).frame(width: 860, height: 22)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.gutter)
            StudioRowSkeleton(showsTitles: true)
            Spacer(minLength: 0)
        }
        .padding(.top, cover ? 60 : 250)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Studio: a grid of 16:9 tiles loading.
struct BrowseTileSkeletons: View {
    var size = CGSize(width: 400, height: 225)
    var showsTitles = false

    var body: some View {
        let columns = [GridItem(.adaptive(minimum: size.width, maximum: size.width), spacing: Metrics.cardSpacing, alignment: .top)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 44) {
            ForEach(0..<12, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 20) {
                    StudioSkeleton().frame(width: size.width, height: size.height)
                    if showsTitles { StudioSkeleton(radius: 6).frame(width: size.width * 0.6, height: 20) }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter)
    }
}

extension View {
    /// Reloads when sources (keys, addons) change.
    func browseReload(on names: [Notification.Name] = [.harborSourcesChanged, .harborProfileChanged], _ action: @escaping () -> Void) -> some View {
        modifier(BrowseReloadModifier(names: names, action: action))
    }
}

private struct BrowseReloadModifier: ViewModifier {
    let names: [Notification.Name]
    let action: () -> Void

    func body(content: Content) -> some View {
        names.reduce(AnyView(content)) { view, name in
            AnyView(view.onReceive(NotificationCenter.default.publisher(for: name)) { _ in action() })
        }
    }
}
