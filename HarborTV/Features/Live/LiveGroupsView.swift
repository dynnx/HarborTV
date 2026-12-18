import SwiftUI

extension Route {
    static var liveGroups: Route { Route(id: "live-groups") { LiveGroupsView() } }
    static var liveFavoriteOrder: Route { Route(id: "live-favorite-order") { LiveFavoriteOrderView() } }
}

/// Every group of the playlists: show or hide it, pin it to the top and put the pinned ones in order.
struct LiveGroupsView: View {
    @State private var store = IPTVStore.shared
    @State private var query = ""
    @Environment(\.theme) private var theme

    private var groups: [IPTVGroup] {
        // By name, so a group stays where it is when it is hidden or shown.
        let all = store.groups.filter(\.isPinned) + (store.groups.filter { !$0.isPinned } + store.lineup.hiddenGroups)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(needle) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                RoomTitle(title: "Groups", subtitle: "Select a group to show or hide it. Pinned groups come first in Live TV.")
                HStack(spacing: 18) {
                    TextField("Search groups", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(maxWidth: 700)
                    Button("Show all") { store.showAllGroups() }.buttonStyle(HarborButtonStyle(.secondary, compact: true)).disabled(store.hiddenGroups.isEmpty)
                    Button("Hide all but pinned") { store.hideAllGroups() }.buttonStyle(HarborButtonStyle(.secondary, compact: true)).disabled(store.groups.isEmpty)
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(groups) { row($0) }
                    if groups.isEmpty {
                        Text(query.isEmpty ? "No groups yet. Add a playlist first." : "No group matches.").font(.harborLabel).foregroundStyle(theme.inkMuted)
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .task { store.start() }
    }

    private func row(_ group: IPTVGroup) -> some View {
        let hidden = store.isGroupHidden(group.name)
        let place = store.pinnedGroups.firstIndex(of: group.name)
        return HStack(spacing: 14) {
            Button {
                store.toggleGroupHidden(group.name)
            } label: {
                ListRowLabel(symbol: hidden ? "eye.slash" : (place == nil ? "eye" : "pin.fill"), title: group.name,
                             detail: LiveFormat.count(group.count, "channel"), value: Studio.on ? nil : (hidden ? "Hidden" : "Shown"), isOn: !hidden)
            }
            .buttonStyle(ListRowButtonStyle())
            .accessibilityValue(hidden ? "Hidden" : "Shown")
            if let place, store.pinnedGroups.count > 1 {
                mover("chevron.up", "Move up", enabled: place > 0) { store.movePinnedGroup(group.name, by: -1) }
                mover("chevron.down", "Move down", enabled: place < store.pinnedGroups.count - 1) { store.movePinnedGroup(group.name, by: 1) }
            }
            Button(place == nil ? "Pin" : "Unpin") { store.toggleGroupPinned(group.name) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
        }
    }
}

/// An arrow that stays focusable at the end of the list, so the viewer does not lose their place.
@MainActor @ViewBuilder private func mover(_ symbol: String, _ name: String, enabled: Bool, action: @escaping () -> Void) -> some View {
    if Studio.on {
        StudioIconButton(symbol: symbol, label: name, size: 56) { if enabled { action() } }
            .opacity(enabled ? 1 : 0.4)
    } else {
        Button { if enabled { action() } } label: { Image(systemName: symbol) }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            .opacity(enabled ? 1 : 0.4)
            .accessibilityLabel(name)
    }
}

/// Puts the favorite channels in order.
struct LiveFavoriteOrderView: View {
    @State private var store = IPTVStore.shared
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                RoomTitle(title: "Order of favorites", subtitle: "The Favorites row follows this order.")
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(store.favorites.enumerated()), id: \.element.id) { index, favorite in
                        HStack(spacing: 14) {
                            Button { LivePlaybackCoordinator.play(store.channel(id: favorite.id) ?? favorite.channel, in: .favorites) } label: {
                                ListRowLabel(title: favorite.name, detail: favorite.group.map(IPTVCountry.stripPrefix), value: "\(index + 1)")
                            }
                            .buttonStyle(ListRowButtonStyle())
                            mover("chevron.up", "Move up", enabled: index > 0) { store.moveFavorite(id: favorite.id, to: index - 1) }
                            mover("chevron.down", "Move down", enabled: index < store.favorites.count - 1) { store.moveFavorite(id: favorite.id, to: index + 1) }
                            mover("arrow.up.to.line", "Move to the front", enabled: index > 0) { store.moveFavorite(id: favorite.id, to: 0) }
                        }
                    }
                    if store.favorites.isEmpty {
                        Text("No favorites yet. Hold a channel and choose Add to favorites.").font(.harborLabel).foregroundStyle(theme.inkMuted)
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .task { store.start() }
    }
}
