import SwiftUI
import Observation

/// "Surprise Me": one random, well-rated title the viewer has neither saved nor watched, drawn from the
/// Discovery Queue's pool. A pick stays away for two weeks once shown, so pressing again keeps surprising.
@MainActor
@Observable
final class BrowseSurpriseModel {
    static let minimumRating = 7.0
    static let recentDuration: TimeInterval = 14 * 24 * 60 * 60
    static let recentLimit = 120

    private(set) var current: BrowseQueuePool.Entry?
    private(set) var isLoading = false
    /// Looking for the next pick.
    private(set) var isBusy = false
    /// "Another one" found nothing new; the pick on screen stays.
    private(set) var ranOut = false

    @ObservationIgnored private var deck: [BrowseQueuePool.Entry] = []
    @ObservationIgnored private var shown = Set<String>()
    @ObservationIgnored private var extendPage = 1
    @ObservationIgnored private var started = false

    /// Today's pool is the same for every visit; only the draw changes.
    private static var cache: (day: Int, profile: String, hasKey: Bool, entries: [BrowseQueuePool.Entry])?

    private static func todaysPool() async -> [BrowseQueuePool.Entry] {
        let day = BrowseSeed.daily()
        let profile = AppSettings.shared.activeProfileID
        let hasKey = BrowseTMDB.hasKey
        if let cache, cache.day == day, cache.profile == profile, cache.hasKey == hasKey, !cache.entries.isEmpty { return cache.entries }
        let entries = await BrowseQueuePool.build()
        cache = (day: day, profile: profile, hasKey: hasKey, entries: entries)
        return entries
    }

    // MARK: Recently shown

    private static func recentIDs(now: Date = Date()) -> Set<String> {
        Set(AppSettings.shared[.browseSurpriseRecent].filter { $0.value > now.timeIntervalSince1970 }.keys)
    }

    private static func remember(_ item: MediaItem, now: Date = Date()) {
        var map = AppSettings.shared[.browseSurpriseRecent].filter { $0.value > now.timeIntervalSince1970 }
        map[item.id.lowercased()] = now.addingTimeInterval(recentDuration).timeIntervalSince1970
        if map.count > recentLimit {
            map = Dictionary(uniqueKeysWithValues: map.sorted { $0.value > $1.value }.prefix(recentLimit).map { ($0.key, $0.value) })
        }
        AppSettings.shared[.browseSurpriseRecent] = map
    }

    /// Well-rated picks with a backdrop that were not shown lately. Cinemeta rows may carry no rating at all;
    /// unless `strict`, an unrated pool is better than no surprise.
    private func good(_ entries: [BrowseQueuePool.Entry], strict: Bool) -> [BrowseQueuePool.Entry] {
        let recent = Self.recentIDs()
        let fresh = entries.filter { !recent.contains($0.item.id.lowercased()) && !shown.contains($0.id) }
        let rated = fresh.filter { ($0.item.rating ?? 0) >= Self.minimumRating && $0.item.backdrop != nil }
        if strict || !rated.isEmpty { return rated }
        return fresh.filter { $0.item.rating == nil }
    }

    // MARK: Drawing

    /// Draws the first pick. Calling it again after a failed load starts over; with a pick on screen it does nothing.
    func load() async {
        guard current == nil, !isLoading else { return }
        if started { Self.cache = nil }
        started = true
        isLoading = true
        deck = good(BrowseQueuePool.playable(await Self.todaysPool()), strict: false)
        await advance(animated: false)
        isLoading = false
    }

    func another() {
        guard !isBusy, !isLoading, current != nil else { return }
        Task { await advance(animated: true) }
    }

    private func advance(animated: Bool) async {
        isBusy = true
        defer { isBusy = false }
        if deck.isEmpty { await refill() }
        guard !deck.isEmpty else {
            ranOut = current != nil
            return
        }
        let next = deck.removeFirst()
        shown.insert(next.id)
        Self.remember(next.item)
        ranOut = false
        if animated {
            withAnimation(browseMotion(0.35)) { current = next }
        } else {
            current = next
        }
    }

    /// More of the pool once the deck is dealt; when even that is spent, the two-week memory starts over.
    private func refill() async {
        if BrowseTMDB.hasKey {
            var attempts = 0
            while deck.isEmpty, attempts < 3 {
                attempts += 1
                extendPage += 1
                deck = good(BrowseQueuePool.playable(await BrowseQueuePool.extend(page: extendPage)), strict: true)
            }
        }
        if deck.isEmpty, !Self.recentIDs().isEmpty {
            AppSettings.shared.reset(.browseSurpriseRecent)
            deck = good(BrowseQueuePool.playable(await Self.todaysPool()), strict: false)
        }
    }
}

extension SettingKey where Value == [String: Double] {
    /// Ids "Surprise Me" showed and the time each may be picked again.
    static let browseSurpriseRecent = SettingKey("browse.surpriseRecent", default: [:])
}

/// The reveal: the pick full screen with its backdrop, title and facts, and Play, Details and "Another one".
/// Pushed as a route, so Back closes it and the buttons can navigate on.
struct BrowseSurpriseView: View {
    private enum Action: Hashable { case play, details, another }

    @State private var model = BrowseSurpriseModel()
    @State private var revealed = false
    @FocusState private var focus: Action?
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    init() {}

    var body: some View {
        ZStack {
            if let entry = model.current {
                card(entry)
            } else if model.isLoading {
                LoadingView(caption: "Rolling the dice")
            } else {
                StatusView(symbol: "dice", title: "Nothing to surprise you with",
                           message: BrowseTMDB.hasKey
                               ? "Harbor couldn't find a fresh pick right now. Check the connection and try again."
                               : "Harbor couldn't find a fresh pick in Cinemeta's catalog. A TMDB key gives Surprise Me far more to draw from.",
                           actionTitle: "Try again") { Task { await load() } }
            }
        }
        .ignoresSafeArea()
        .task { await load() }
    }

    private func load() async {
        guard model.current == nil else { return }
        await model.load()
        guard model.current != nil else { return }
        focus = .play
        withAnimation(Studio.on ? .studio(0.4) : .spring(response: 0.6, dampingFraction: 0.82)) { revealed = true }
    }

    private func card(_ entry: BrowseQueuePool.Entry) -> some View {
        ZStack(alignment: .bottomLeading) {
            HeroBackdrop(url: entry.item.backdrop ?? entry.item.poster, height: 1080)
            VStack(alignment: .leading, spacing: 34) {
                HeroInfo(item: entry.item, eyebrow: "Surprise pick · \(entry.tag)", overviewLines: 4)
                    .id(entry.id)
                    .transition(.opacity)
                HStack(spacing: 16) {
                    Button { BrowsePlayAction.play(entry.item, navigate: navigate) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused($focus, equals: .play)
                    Button { navigate(.detail(entry.item)) } label: { Label("Details", systemImage: "info.circle") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .focused($focus, equals: .details)
                    Button { model.another() } label: {
                        HStack(spacing: 12) {
                            if model.isBusy { ProgressView() } else { Image(systemName: Studio.on ? "dice" : "dice.fill") }
                            Text("Another one")
                        }
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .focused($focus, equals: .another)
                }
                .focusSection()
                if model.ranOut {
                    Text("That was every fresh pick for now.").font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
                }
            }
            .padding(.horizontal, Metrics.gutter + (Studio.on ? Metrics.roomInset : 0))
            .padding(.bottom, 90)
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed || (Studio.on && Studio.reduceMotion) ? 0 : (Studio.on ? 14 : 40))
        }
        .defaultFocus($focus, .play)
    }
}

/// Studio's flat band: a quiet icon over a name and one line.
struct BrowseStudioBand: View {
    let symbol: String
    let title: String
    let message: String
    let width: CGFloat
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol).font(.system(size: 28, weight: .regular)).foregroundStyle(theme.ink)
                    .frame(width: 72, height: 72).background(theme.raised, in: Circle())
                Spacer(minLength: 0)
                Text(title).font(.studio(30, .semibold)).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.8)
                Text(message).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(2).multilineTextAlignment(.leading)
            }
            .padding(30)
            .frame(width: width, height: 280, alignment: .leading)
            .background(theme.surface)
        }
        .buttonStyle(StudioCardStyle(scale: 1.04))
        .accessibilityLabel("\(title), \(message)")
    }
}

/// The entry to Surprise Me, beside the Discovery Queue.
struct BrowseSurpriseBand: View {
    var width: CGFloat = 500
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            BrowseStudioBand(symbol: "dice", title: "Surprise Me", message: "A random, well-rated pick you haven't seen.", width: width, action: action)
        } else {
            classic
        }
    }

    private var classic: some View {
        Button(action: action) {
            HStack(spacing: 24) {
                Image(systemName: "dice.fill").font(.system(size: 56, weight: .semibold)).foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 8) {
                    Text("FEELING LUCKY").font(.harborTiny).tracking(2.5).foregroundStyle(theme.inkSubtle)
                    Text("Surprise Me").font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.8)
                    Text("A random, well-rated pick you haven't seen.").font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(30)
            .frame(width: width, height: 280)
            .background(LinearGradient(colors: [theme.raised, theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .buttonStyle(CardButtonStyle())
    }
}
