import SwiftUI

/// A channel in a rail or grid: the logo on a tile with a live progress bar, then number, name and what is on.
/// The guide lookup happens in `body`, so only cards that are actually on screen ask for it.
struct LiveChannelCard: View {
    let channel: IPTVChannel
    var scope: LiveChannelScope = .all
    /// Name override (a network's display name in the "Top networks" rows).
    var title: String? = nil
    var size: CGSize = LiveChannelCard.standardSize
    var onFocus: ((IPTVChannel) -> Void)? = nil

    static let standardSize = CGSize(width: 300, height: 168)

    @State private var store = IPTVStore.shared
    @State private var guide = IPTVEPGStore.shared
    @State private var clock = LiveClock.shared
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @FocusState private var focused: Bool

    var body: some View {
        let now = guide.nowNext(for: channel, at: clock.now)
        VStack(alignment: .leading, spacing: Studio.on ? 20 : 14) {
            Button {
                LivePlaybackCoordinator.play(channel, in: scope)
            } label: {
                ZStack {
                    LiveLogoTile(channel: channel, padding: 30)
                    CardMarks(progress: now.current == nil ? nil : max(0.01, now.progress ?? 0), watched: false,
                              badge: store.isPinned(channel) ? "Pinned" : nil, rating: nil)
                    if store.isFavorite(channel) {
                        VStack {
                            HStack {
                                Spacer()
                                if Studio.on {
                                    Image(systemName: "star.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                                        .frame(width: 34, height: 34).background(Studio.onArt, in: Circle())
                                        .accessibilityLabel("Favorite")
                                } else {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 20, weight: .bold))
                                        .foregroundStyle(theme.accent)
                                        .shadow(color: .black.opacity(0.6), radius: 4)
                                }
                            }
                            Spacer()
                        }
                        .padding(12)
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            .contextMenu { LiveChannelMenu(channel: channel, scope: scope, navigate: navigate) }

            if Studio.on {
                StudioCardText(title: title ?? channel.name, tag: store.number(for: channel),
                               detail: now.current?.title ?? IPTVCountry.stripPrefix(channel.groupName), width: size.width)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        if let number = store.number(for: channel) {
                            Text(number).font(.harborTiny).monospacedDigit().foregroundStyle(theme.inkSubtle)
                        }
                        Text(title ?? channel.name).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                    }
                    Text(now.current?.title ?? IPTVCountry.stripPrefix(channel.groupName))
                        .font(.harborTiny)
                        .foregroundStyle(now.current == nil ? theme.inkSubtle : theme.inkMuted)
                        .lineLimit(1)
                }
                .frame(width: size.width, alignment: .leading)
            }
        }
        .onChange(of: focused) { _, now in if now { onFocus?(channel) } }
    }
}

/// The channel logo centred on a quiet tile, or the channel's name when it has no logo.
struct LiveLogoTile: View {
    let channel: IPTVChannel
    var padding: CGFloat = 24
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            if Studio.on {
                theme.elevated
            } else {
                LinearGradient(colors: [theme.elevated, theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            RemoteImage(url: channel.logoURL, maxPixel: 420, contentMode: .fit) {
                if Studio.on {
                    // Small tiles stand beside the name, so two letters are enough there.
                    Text(padding < 18 ? initials : channel.name)
                        .font(.studio(Studio.labelSize, .medium))
                        .foregroundStyle(theme.inkMuted)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.6)
                } else {
                    Text(channel.name)
                        .font(.harborLabel)
                        .fontWeight(.bold)
                        .foregroundStyle(theme.inkMuted)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(padding)
        }
    }

    private var initials: String {
        IPTVCountry.stripPrefix(channel.name).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(2)
            .compactMap(\.first).map(String.init).joined().uppercased()
    }
}

/// The long-press menu of a channel: favourite, pin, hide its group, catch-up and details.
struct LiveChannelMenu: View {
    let channel: IPTVChannel
    var scope: LiveChannelScope = .all
    /// Passed in: a context menu is presented outside the room's environment.
    let navigate: NavigateAction

    var body: some View {
        let store = IPTVStore.shared
        Button {
            store.toggleFavorite(channel)
        } label: {
            Label(store.isFavorite(channel) ? "Remove from favorites" : "Add to favorites",
                  systemImage: store.isFavorite(channel) ? "star.slash" : "star")
        }
        Button {
            store.togglePin(channel)
        } label: {
            Label(store.isPinned(channel) ? "Unpin channel" : "Pin to the front", systemImage: store.isPinned(channel) ? "pin.slash" : "pin")
        }
        if case .favorites = scope, let place = store.favorites.firstIndex(where: { $0.id == channel.id }) {
            if place > 0 {
                Button { store.moveFavorite(id: channel.id, to: place - 1) } label: { Label("Move earlier", systemImage: "arrow.left") }
            }
            if place < store.favorites.count - 1 {
                Button { store.moveFavorite(id: channel.id, to: place + 1) } label: { Label("Move later", systemImage: "arrow.right") }
            }
        }
        if let next = IPTVEPGStore.shared.next(for: channel) {
            let reminded = LiveReminders.shared.has(next, on: channel)
            Button { LiveReminders.shared.toggle(next, on: channel) } label: {
                Label(reminded ? "Remove reminder for \(next.title)" : "Remind me of \(next.title)", systemImage: reminded ? "bell.slash" : "bell")
            }
        }
        Button { LiveMultiviewLineup.addTelling(channel) } label: { Label("Add to Multiview", systemImage: "rectangle.split.2x2") }
        Button { navigate(.liveGuideMatch(channel)) } label: { Label("Fix the guide", systemImage: "calendar.badge.exclamationmark") }
        if IPTVCatchup.isAvailable(for: channel) {
            Button {
                navigate(.liveChannel(channel, scope: scope, section: .earlier))
            } label: {
                Label("Catch-up", systemImage: "clock.arrow.circlepath")
            }
        }
        Button {
            navigate(.liveChannel(channel, scope: scope))
        } label: {
            Label("Details", systemImage: "info.circle")
        }
        if channel.group != nil {
            Button(role: .destructive) {
                store.toggleGroupHidden(channel.groupName)
            } label: {
                Label("Hide \(IPTVCountry.stripPrefix(channel.groupName))", systemImage: "eye.slash")
            }
        }
    }
}

extension Route {
    static func liveChannel(_ channel: IPTVChannel, scope: LiveChannelScope = .all, section: LiveChannelDetailView.Section = .upcoming) -> Route {
        Route(id: "live-channel:\(channel.id):\(section.rawValue)") { LiveChannelDetailView(channel: channel, scope: scope, initialSection: section) }
    }
    static var liveGuide: Route { Route(id: "live-guide") { LiveGuideView() } }
    static var liveSources: Route { Route(id: "live-sources") { LiveSourcesView() } }
    static var liveVOD: Route { Route(id: "live-vod") { LiveVODView() } }
    static func liveChannels(group: String? = nil, favorites: Bool = false) -> Route {
        Route(id: "live-channels:\(favorites ? "fav" : group ?? "")") { LiveChannelsView(group: group, favoritesOnly: favorites) }
    }
    static func livePlaylistForm(editing playlist: IPTVPlaylist? = nil) -> Route {
        Route(id: "live-playlist-form:\(playlist?.id ?? "new")") { LivePlaylistFormView(editing: playlist) }
    }
}

/// A rail of channel cards with an optional "See all" card.
struct LiveChannelRail: View {
    let title: String
    var subtitle: String? = nil
    let channels: [IPTVChannel]
    var scope: LiveChannelScope = .all
    var seeAll: Route? = nil
    var onFocus: ((IPTVChannel) -> Void)? = nil

    @Environment(\.navigate) private var navigate

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
            RowHeader(title: title, subtitle: subtitle)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Metrics.cardSpacing) {
                    ForEach(channels) { channel in
                        LiveChannelCard(channel: channel, scope: scope, onFocus: onFocus)
                    }
                    if let seeAll {
                        SeeAllCard(size: LiveChannelCard.standardSize) { navigate(seeAll) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 34)
            }
            .scrollClipDisabled()
            .padding(.vertical, -34)
        }
        .focusSection()
    }
}
