import SwiftUI
import Observation

/// What the room computes off the per-frame path: the "live now" ranking scans thousands of channels,
/// so it runs when the lineup or the guide changes and every few minutes, never from a view body.
@MainActor
@Observable
final class LiveRoomModel {
    private(set) var liveNow: [IPTVLiveItem] = []
    @ObservationIgnored private var lastRank = Date.distantPast

    /// Upstream re-ranks at most every five minutes while the room stays open.
    static let rankLifetime: TimeInterval = 5 * 60

    func rank(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastRank) > Self.rankLifetime else { return }
        lastRank = Date()
        let items = IPTVStore.shared.liveNow()
        guard !AppSettings.shared[.liveShowNews] else { liveNow = items; return }
        // A favorite is the viewer's own choice, news or not.
        liveNow = items.filter { IPTVStore.shared.isFavorite($0.channel) || !LiveNews.matches($0.channel) }
    }
}

/// The Live TV room: a hero for what is on now, the viewer's own rails, top networks, then a rail per group.
struct LiveRoomView: View {
    @State private var store = IPTVStore.shared
    @State private var guide = IPTVEPGStore.shared
    @State private var model = LiveRoomModel()
    @State private var clock = LiveClock.shared
    @State private var showsMultiview = false

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    static let railCap = 20

    /// Changes whenever the ranking inputs do: the lineup, the loaded guides, favourites.
    private var rankSignature: String {
        "\(store.channels.count)|\(guide.indexes.count)|\(guide.indexes.values.reduce(0) { $0 + $1.programmeCount })|\(store.favorites.count)|\(AppSettings.shared[.liveShowNews])"
    }

    /// News stays out of this page until the viewer asks for it; the guide, search and the group list always have it.
    private var showsNews: Bool { AppSettings.shared[.liveShowNews] }

    private var hasVOD: Bool {
        store.sources.contains { $0.enabled && ($0.xtreamCredentials != nil || !store.vodEntries(of: $0.id).isEmpty) }
    }

    var body: some View {
        Group {
            if !store.hasPlaylists {
                LiveSetupView()
            } else if store.channels.isEmpty {
                VStack(alignment: .leading, spacing: 30) {
                    header.padding(.top, 50)
                    if Studio.on, store.isLoading { studioLoading } else { emptyState }
                    Spacer(minLength: 0)
                }
            } else {
                lineup
            }
        }
        .task { store.start() }
        .task(id: rankSignature) { model.rank(force: true) }
        .onChange(of: clock.now) { _, _ in model.rank() }
        .liveClockActive()
        .fullScreenCover(isPresented: $showsMultiview) {
            LiveMultiviewView()
                .environment(\.theme, theme)
                .background(Color.black.ignoresSafeArea())
        }
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        if Studio.on {
            VStack(alignment: .leading, spacing: 26) {
                StudioPageHeader(title: "Live TV", subtitle: store.channels.isEmpty ? nil : LiveFormat.count(store.channels.count, "channel")) {
                    if store.sources.count > 1 {
                        Menu { playlistChoices } label: { StudioMenuLabel(title: store.activePlaylist?.name ?? "All playlists") }
                            .buttonStyle(.studio(size: .small))
                    }
                }
                .focusSection()
                HStack(spacing: 14) { entries }
                    .padding(.horizontal, Metrics.gutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
            }
        } else {
            HStack(spacing: 16) {
                Text("Live TV").font(.harborTitle).foregroundStyle(theme.ink)
                if store.sources.count > 1 {
                    Menu { playlistChoices } label: {
                        Label(store.activePlaylist?.name ?? "All playlists", systemImage: "chevron.down")
                    }
                    .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                }
                Spacer(minLength: 20)
                entries
            }
            .padding(.horizontal, Metrics.gutter)
            .focusSection()
        }
    }

    @ViewBuilder
    private var playlistChoices: some View {
        Button { store.setActivePlaylist(nil) } label: {
            if store.activePlaylistID == nil { Label("All playlists", systemImage: "checkmark") } else { Text("All playlists") }
        }
        ForEach(store.sources.filter(\.enabled)) { playlist in
            Button { store.setActivePlaylist(playlist.id) } label: {
                if store.activePlaylistID == playlist.id { Label(playlist.name, systemImage: "checkmark") } else { Text(playlist.name) }
            }
        }
    }

    @ViewBuilder
    private var entries: some View {
        if !store.channels.isEmpty {
            entry("Guide", "calendar.day.timeline.left") { navigate(.liveGuide) }
            entry("All channels", "square.grid.3x3") { navigate(.liveChannels()) }
            entry("Multiview", "rectangle.split.2x2") { showsMultiview = true }
        }
        if hasVOD {
            entry("On demand", "film.stack") { navigate(.liveVOD) }
        }
        entry("Recordings", "record.circle") { navigate(.liveRecordings) }
        entry("Sources", "list.bullet.rectangle") { navigate(.liveSources) }
    }

    private func entry(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
    }

    // MARK: States

    private var loadingCaption: String {
        let parsed = store.scope.reduce(0) { total, playlist in
            if case .loading(let channels) = store.state(of: playlist.id) { return total + channels }
            return total
        }
        return parsed > 0 ? "Loading your playlist · \(parsed.formatted()) entries so far" : "Loading your playlist"
    }

    private var studioLoading: some View {
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            Text(loadingCaption).font(.studio(Studio.labelSize)).monospacedDigit().foregroundStyle(theme.inkMuted)
                .padding(.horizontal, Metrics.gutter)
            StudioRowSkeleton(size: LiveChannelCard.standardSize, showsTitles: true)
            StudioRowSkeleton(size: LiveChannelCard.standardSize, showsTitles: true)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if store.isLoading {
            LoadingView(caption: loadingCaption)
        } else if let failure = store.error {
            StatusView(symbol: "antenna.radiowaves.left.and.right.slash", title: "The playlist could not be loaded", message: failure,
                       actionTitle: "Try again") { Task { await store.refreshAll() } }
        } else if store.scope.isEmpty {
            StatusView(symbol: "tv.slash", title: "Every playlist is turned off", message: "Turn a playlist back on in Sources to see its channels.",
                       actionTitle: "Open Sources") { navigate(.liveSources) }
        } else if !store.hiddenGroups.isEmpty {
            StatusView(symbol: "eye.slash", title: "Every group is hidden", message: "All channel groups in this playlist are hidden.",
                       actionTitle: "Show all groups") { store.resetGroups() }
        } else {
            StatusView(symbol: "tv.slash", title: "No live channels found",
                       message: "The playlist loaded but has no live channels. Check the address in Sources, or look in On demand.",
                       actionTitle: "Open Sources") { navigate(.liveSources) }
        }
    }

    // MARK: Lineup

    private var lineup: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                header.padding(.top, 50)
                LiveRemindersRow()
                LiveSuggestionsCard()
                if let top = model.liveNow.first {
                    LiveHeroView(item: top, onGuide: { navigate(.liveGuide) })
                }
                if model.liveNow.count > 1 {
                    let rest = Array(model.liveNow.dropFirst())
                    LiveChannelRail(title: "On now", channels: rest.map(\.channel), scope: .list(id: "on-now", channels: model.liveNow.map(\.channel)))
                }
                personalRails
                ForEach(store.topNetworks.filter { showsNews || !LiveNews.matches(row: $0) }) { row in
                    let channels = row.networks.map(\.channel)
                    CardRow(title: row.title, subtitle: "Top networks", items: row.networks, id: \.id) { network in
                        LiveChannelCard(channel: network.channel, scope: .list(id: "net:\(row.id)", channels: channels), title: network.displayName)
                    }
                }
                groupChips
                if store.countries.count > 1 {
                    countryChips
                }
                if store.selectedCountries.isEmpty {
                    ForEach(store.groups.filter { showsNews || $0.isPinned || !LiveNews.matches($0.name) }) { group in
                        LiveGroupRail(group: group)
                    }
                } else {
                    // Countries picked: the store's rails for those countries replace the per-group rails.
                    ForEach(store.categoryRails.filter { showsNews || !LiveNews.matches($0.title) }) { rail in
                        LiveChannelRail(title: rail.title, subtitle: rail.countryCode.map { IPTVCountry(code: $0).name },
                                        channels: Array(rail.channels.prefix(Self.railCap)),
                                        scope: rail.group.map(LiveChannelScope.group) ?? .list(id: rail.id, channels: rail.channels),
                                        seeAll: rail.group.map { .liveChannels(group: $0) })
                    }
                }
            }
            .padding(.bottom, 100)
        }
    }

    @ViewBuilder
    private var personalRails: some View {
        let favorites = store.favoriteChannels
        if !favorites.isEmpty {
            LiveChannelRail(title: "Favorites", subtitle: LiveFormat.count(favorites.count, "channel"),
                            channels: Array(favorites.prefix(Self.railCap)), scope: .favorites,
                            seeAll: favorites.count > Self.railCap ? .liveChannels(favorites: true) : nil)
        }
        let recent = store.recentChannels(limit: Self.railCap)
        if !recent.isEmpty {
            LiveChannelRail(title: "Recently watched", channels: recent, scope: .recents)
        }
        let most = store.mostWatched(limit: Self.railCap)
        if !most.isEmpty {
            LiveChannelRail(title: "Most watched", channels: most, scope: .mostWatched)
        }
    }

    private var groupChips: some View {
        VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: "Browse by group", subtitle: LiveFormat.count(store.groups.count, "group"))
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    Chip(title: "All channels", symbol: "square.grid.3x3") { navigate(.liveChannels()) }
                    Chip(title: "Show, hide and pin", symbol: "slider.horizontal.3") { navigate(.liveGroups) }
                    if !store.favorites.isEmpty {
                        Chip(title: "Favorites", symbol: "star.fill") { navigate(.liveChannels(favorites: true)) }
                    }
                    ForEach(store.groups) { group in
                        Chip(title: "\(group.displayName)  \(group.count.formatted())", symbol: group.isPinned ? "pin.fill" : nil) {
                            navigate(.liveChannels(group: group.name))
                        }
                        .contextMenu { LiveGroupMenu(group: group.name) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .padding(.vertical, -20)
        }
        .focusSection()
    }

    /// Upstream's country bar: picking countries narrows the rails below to those countries' groups.
    private var countryChips: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                Chip(title: "All countries", symbol: "globe", selected: store.selectedCountries.isEmpty) { store.clearCountries() }
                ForEach(store.countries) { country in
                    Chip(title: "\(country.name)  \(country.count.formatted())", selected: store.selectedCountries.contains(country.code)) {
                        store.toggleCountry(country.code)
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
        .padding(.vertical, -20)
        .focusSection()
    }
}

/// One group's rail. Built only when it scrolls into view; its channels are read then, capped, with "See all".
private struct LiveGroupRail: View {
    let group: IPTVGroup
    @State private var store = IPTVStore.shared

    var body: some View {
        let channels = Array(store.channels(inGroup: group.name).prefix(LiveRoomView.railCap))
        if !channels.isEmpty {
            LiveChannelRail(title: group.displayName,
                            subtitle: group.isPinned ? "Pinned · \(LiveFormat.count(group.count, "channel"))" : LiveFormat.count(group.count, "channel"),
                            channels: channels, scope: .group(group.name),
                            seeAll: group.count > LiveRoomView.railCap ? .liveChannels(group: group.name) : nil)
        }
    }
}

/// Long-press menu of a group chip.
struct LiveGroupMenu: View {
    let group: String

    var body: some View {
        let store = IPTVStore.shared
        let pinned = store.pinnedGroups.contains(group)
        Button {
            store.toggleGroupPinned(group)
        } label: {
            Label(pinned ? "Unpin group" : "Pin group to the top", systemImage: pinned ? "pin.slash" : "pin")
        }
        Button(role: .destructive) {
            store.toggleGroupHidden(group)
        } label: {
            Label("Hide group", systemImage: "eye.slash")
        }
    }
}

/// The room's hero: the top-ranked channel with its current programme, progress and a Watch button.
struct LiveHeroView: View {
    let item: IPTVLiveItem
    let onGuide: () -> Void

    @State private var store = IPTVStore.shared
    @State private var guide = IPTVEPGStore.shared
    @State private var clock = LiveClock.shared
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        let channel = item.channel
        // Re-read at the clock's time so the hero rolls over to the next programme on its own.
        let now = guide.nowNext(for: channel, at: clock.now)
        if Studio.on {
            studio(channel, current: now.current, next: now.next)
        } else {
            classic(channel, current: now.current, next: now.next)
        }
    }

    private func studio(_ channel: IPTVChannel, current: IPTVProgramme?, next: IPTVProgramme?) -> some View {
        HStack(alignment: .center, spacing: 70) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Circle().fill(theme.danger).frame(width: 10, height: 10)
                    Text("Live now").foregroundStyle(theme.ink.opacity(0.88)).fixedSize()
                    Text("/").foregroundStyle(theme.ink.opacity(0.35))
                    Text([channel.name, store.number(for: channel).map { "Channel \($0)" }].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(theme.inkMuted)
                }
                .font(.studio(Studio.metaSize, .medium))
                .lineLimit(1)
                Text(current?.title ?? channel.name)
                    .font(.studioTitle(Studio.heroSize))
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                if let current {
                    if let summary = current.summary, !summary.isEmpty {
                        Text(summary).font(.studio(Studio.bodySize)).foregroundStyle(theme.inkMuted).lineLimit(2).lineSpacing(4)
                    }
                    HStack(spacing: 18) {
                        Text(LiveFormat.span(current))
                        StudioProgress(fraction: current.progress(at: clock.now), height: 6).frame(width: 260)
                        Text(LiveFormat.minutesLeft(current, now: clock.now))
                    }
                    .font(.studio(Studio.metaSize)).monospacedDigit().foregroundStyle(theme.inkMuted)
                } else {
                    Text(IPTVCountry.stripPrefix(channel.groupName)).font(.studio(Studio.bodySize)).foregroundStyle(theme.inkMuted)
                }
                if let next {
                    Text("Next · \(LiveFormat.time(next.start)) · \(next.title)").font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(1)
                }
                HStack(spacing: 20) {
                    Button { LivePlaybackCoordinator.play(channel, in: .all) } label: { Label("Watch", systemImage: "play.fill") }
                        .buttonStyle(.studio(.primary, size: .large))
                    Button(action: onGuide) { Text("TV guide") }
                        .buttonStyle(.studio(size: .large))
                    Button { navigate(.liveChannel(channel)) } label: { Text("Details") }
                        .buttonStyle(.studio(size: .large))
                }
                .padding(.top, 14)
            }
            .frame(maxWidth: 960, alignment: .leading)
            Spacer(minLength: 0)
            artwork(programme: current)
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.vertical, 10)
        .focusSection()
    }

    private func classic(_ channel: IPTVChannel, current: IPTVProgramme?, next: IPTVProgramme?) -> some View {
        HStack(alignment: .center, spacing: 60) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Circle().fill(theme.danger).frame(width: 12, height: 12)
                    Text("LIVE NOW").font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                    if let number = store.number(for: channel) {
                        Text("CH \(number)").font(.harborTiny).tracking(1.5).foregroundStyle(theme.inkSubtle)
                    }
                    Text(channel.name).font(.harborTiny).tracking(1.5).foregroundStyle(theme.inkMuted).lineLimit(1)
                }
                Text(current?.title ?? channel.name)
                    .font(.system(size: 60, weight: .heavy))
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                if let current {
                    HStack(spacing: 18) {
                        Text(LiveFormat.span(current)).font(.harborLabel).foregroundStyle(theme.inkMuted)
                        ProgressView(value: current.progress(at: clock.now)).tint(theme.accent).frame(width: 300)
                        Text(LiveFormat.minutesLeft(current, now: clock.now)).font(.harborLabel).foregroundStyle(theme.inkMuted)
                    }
                    if let summary = current.summary, !summary.isEmpty {
                        Text(summary).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(2).lineSpacing(4)
                    }
                } else {
                    Text(IPTVCountry.stripPrefix(channel.groupName)).font(.harborLabel).foregroundStyle(theme.inkMuted)
                }
                if let next {
                    Text("Next · \(LiveFormat.time(next.start)) · \(next.title)").font(.harborCaption).foregroundStyle(theme.inkSubtle).lineLimit(1)
                }
                HStack(spacing: 18) {
                    Button {
                        LivePlaybackCoordinator.play(channel, in: .all)
                    } label: {
                        Label("Watch", systemImage: "play.fill")
                    }
                    .buttonStyle(HarborButtonStyle(.primary))
                    Button(action: onGuide) { Label("TV guide", systemImage: "calendar.day.timeline.left") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                    Button {
                        navigate(.liveChannel(channel))
                    } label: {
                        Label("Details", systemImage: "info.circle")
                    }
                    .buttonStyle(HarborButtonStyle(.ghost))
                }
                .padding(.top, 10)
            }
            .frame(maxWidth: 1040, alignment: .leading)
            Spacer(minLength: 0)
            artwork(programme: current)
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.vertical, 10)
        .focusSection()
    }

    private func artwork(programme: IPTVProgramme?) -> some View {
        let studio = Studio.on
        return ZStack(alignment: .bottomLeading) {
            if let art = programme?.iconURL {
                RemoteImage(url: art, maxPixel: 1100) { LiveLogoTile(channel: item.channel, padding: 70) }
                LiveLogoTile(channel: item.channel, padding: 12)
                    .frame(width: 130, height: 74)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(16)
            } else {
                LiveLogoTile(channel: item.channel, padding: 70)
            }
        }
        .frame(width: studio ? 640 : 560, height: studio ? 360 : 315)
        .clipShape(RoundedRectangle(cornerRadius: studio ? Studio.groupRadius : theme.cardRadius + 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius + 6, style: .continuous).strokeBorder(studio ? .clear : theme.edgeSoft, lineWidth: 1))
    }
}
