import SwiftUI

/// Manage playlists: add, enable or disable, refresh (with progress and the last refresh time), edit, delete,
/// and refresh the guide.
struct LiveSourcesView: View {
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                RoomTitle(title: "Sources", subtitle: "Playlists and guide data for Live TV.")
                LiveSourcesList()
                    .padding(.horizontal, Metrics.gutter)
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
    }
}

/// The playlist manager itself, shared by the Sources screen and the Live TV settings section.
struct LiveSourcesList: View {
    @State private var store = IPTVStore.shared
    @State private var guide = IPTVEPGStore.shared
    @State private var deleting: IPTVPlaylist?
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 18) {
                Button {
                    navigate(.livePlaylistForm())
                } label: {
                    Label("Add playlist", systemImage: "plus")
                }
                .buttonStyle(HarborButtonStyle(.primary))
                if store.hasPlaylists {
                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        Label("Refresh all", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    Button {
                        store.refreshGuides(force: true)
                    } label: {
                        Label("Refresh guides", systemImage: "calendar.badge.clock")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                }
            }
            .focusSection()

            if store.playlists.isEmpty {
                Text("No playlists yet. Add an M3U link or an Xtream Codes account, or pick free channels below.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted)
            }
            if store.sources.count > 1 {
                scopeRow
            }
            ForEach(store.playlists) { playlist in
                LiveSourceBlock(playlist: playlist, onDelete: { deleting = playlist })
            }
            if !store.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Free channels").font(Studio.on ? .studio(Studio.bodySize, .semibold) : .harborRowTitle).foregroundStyle(theme.ink)
                    Text("Lists made by other people. Nothing is added until you say so.").font(.harborCaption).foregroundStyle(theme.inkMuted)
                    LiveSuggestionsList()
                }
                .padding(.top, 14)
            }
        }
        .alert("Delete \(deleting?.name ?? "playlist")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let id = deleting?.id { store.removePlaylist(id) }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("Its channels, guide, favorites, pins and watch history are removed from this profile.")
        }
    }

    /// Which playlist Live TV shows: all of them merged, or one.
    private var scopeRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            if Studio.on {
                Text("Show in Live TV").font(.studio(Studio.bodySize, .semibold)).foregroundStyle(theme.ink)
            } else {
                Text("SHOW IN LIVE TV").font(.harborTiny).tracking(1.5).foregroundStyle(theme.inkSubtle)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    Chip(title: "All playlists", selected: store.activePlaylistID == nil) { store.setActivePlaylist(nil) }
                    ForEach(store.sources) { playlist in
                        Chip(title: playlist.name, selected: store.activePlaylistID == playlist.id) { store.setActivePlaylist(playlist.id) }
                    }
                }
                .padding(.vertical, 14)
            }
            .scrollClipDisabled()
            .padding(.vertical, -14)
        }
        .focusSection()
    }
}

private struct LiveSourceBlock: View {
    let playlist: IPTVPlaylist
    let onDelete: () -> Void

    @State private var store = IPTVStore.shared
    @State private var guide = IPTVEPGStore.shared
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    private var state: IPTVLoadState { store.state(of: playlist.id) }

    private var kindLabel: String {
        switch playlist.kind {
        case .m3u: return "M3U"
        case .xtream: return "Xtream"
        case .epg: return "Guide only"
        }
    }

    var body: some View {
        let studio = Studio.on
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(playlist.name).font(studio ? .studio(28, .semibold) : .harborRowTitle)
                    .foregroundStyle(playlist.enabled ? theme.ink : (studio ? theme.inkMuted : theme.inkSubtle)).lineLimit(1)
                if studio {
                    Text(playlist.enabled ? kindLabel : "\(kindLabel) · Off").font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
                } else {
                    Text(kindLabel.uppercased()).font(.harborTiny).tracking(1.2).foregroundStyle(theme.inkMuted)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(theme.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    if !playlist.enabled {
                        Text("Off").font(.harborCaption).foregroundStyle(theme.inkSubtle)
                    }
                }
                Spacer()
                status
            }
            Text(playlist.displayURL).font(.harborCaption).foregroundStyle(studio ? theme.inkMuted : theme.inkSubtle).lineLimit(1)
            Text(facts.joined(separator: "  ·  ")).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
            if let failure = state.error {
                Label(failure, systemImage: "exclamationmark.triangle.fill").font(.harborCaption).foregroundStyle(theme.danger).lineLimit(3)
            }
            if playlist.kind != .epg, let failure = guide.errors[playlist.id] {
                Label("Guide: \(failure)", systemImage: "calendar.badge.exclamationmark").font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
            }
            HStack(spacing: 14) {
                Button(playlist.enabled ? "Turn off" : "Turn on") {
                    store.setEnabled(!playlist.enabled, playlistID: playlist.id)
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                if playlist.kind != .epg {
                    Button {
                        Task { await store.refresh(playlist.id) }
                    } label: {
                        Label(state.isLoading ? "Refreshing" : "Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    .disabled(state.isLoading || !playlist.enabled)
                }
                Button {
                    navigate(.livePlaylistForm(editing: playlist))
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                if store.playlists.count > 1, let place = store.playlists.firstIndex(where: { $0.id == playlist.id }) {
                    arrow("chevron.up", "Move up", enabled: place > 0) { store.movePlaylist(playlist.id, by: -1) }
                    arrow("chevron.down", "Move down", enabled: place < store.playlists.count - 1) { store.movePlaylist(playlist.id, by: 1) }
                }
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(HarborButtonStyle(.destructive, compact: true))
            }
            .padding(.top, studio ? 10 : 4)
        }
        .padding(studio ? 32 : 28)
        .background(theme.surface.opacity(studio ? 1 : 0.7), in: RoundedRectangle(cornerRadius: studio ? Studio.groupRadius : 20, style: .continuous))
        .focusSection()
    }

    @ViewBuilder
    private func arrow(_ symbol: String, _ name: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        if Studio.on {
            StudioIconButton(symbol: symbol, label: name, size: 50) { if enabled { action() } }
                .opacity(enabled ? 1 : 0.4)
        } else {
            Button { if enabled { action() } } label: { Image(systemName: symbol) }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .opacity(enabled ? 1 : 0.4)
                .accessibilityLabel(name)
        }
    }

    @ViewBuilder
    private var status: some View {
        switch state {
        case .loading(let channels):
            HStack(spacing: 14) {
                ProgressView()
                Text(channels > 0 ? "Loading · \(channels.formatted()) entries" : "Connecting")
                    .font(.harborCaption).monospacedDigit().foregroundStyle(theme.inkMuted)
            }
        case .failed:
            Label("Failed", systemImage: "xmark.octagon.fill").font(.harborCaption).foregroundStyle(theme.danger)
        case .ready:
            Label("Ready", systemImage: Studio.on ? "checkmark" : "checkmark.circle.fill").font(.harborCaption)
                .foregroundStyle(Studio.on ? theme.inkMuted : theme.accent)
        case .idle:
            if playlist.kind == .epg, guide.isLoading(playlist.id) {
                ProgressView()
            }
        }
    }

    private var facts: [String] {
        var parts: [String] = []
        if playlist.kind != .epg {
            let live = store.liveChannels(of: playlist.id).count
            if live > 0 { parts.append(LiveFormat.count(live, "channel")) }
            let vod = store.vodEntries(of: playlist.id).count
            if vod > 0 { parts.append("\(vod.formatted()) on demand") }
            if let refreshed = playlist.lastRefresh {
                parts.append("Refreshed \(LiveFormat.ago(refreshed))")
            } else if !state.isLoading {
                parts.append("Not refreshed yet")
            }
            if guide.isLoading(playlist.id) {
                parts.append("Guide loading")
            } else if let index = guide.index(for: playlist.id), !index.isEmpty {
                parts.append("Guide: \(index.programmeCount.formatted()) programmes, updated \(LiveFormat.ago(index.fetchedAt))")
            } else {
                parts.append("No guide")
            }
        } else {
            parts.append("Listings offered to every playlist")
        }
        if let account = store.accounts[playlist.id] {
            if let status = account.status, !status.isEmpty { parts.append("Account \(status.lowercased())") }
            if account.isTrial { parts.append("Trial") }
            if let expires = account.expires { parts.append("Expires \(expires.formatted(date: .abbreviated, time: .omitted))") }
            if let max = account.maxConnections, max > 0 {
                parts.append("\(account.activeConnections ?? 0) of \(max) connections in use")
            }
        }
        if let agent = playlist.userAgent, !agent.isEmpty { parts.append("Custom User-Agent") }
        return parts
    }
}
