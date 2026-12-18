import SwiftUI

/// Shown in the Live TV room while there are no playlists: what Live TV needs and how to add it.
struct LiveSetupView: View {
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @FocusState private var addFocused: Bool
    @State private var store = IPTVStore.shared

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 60) {
                VStack(alignment: .leading, spacing: 30) {
                    if Studio.on {
                        Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 36)).foregroundStyle(theme.inkMuted)
                            .frame(width: 96, height: 96).background(theme.elevated, in: Circle())
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 64, weight: .light))
                            .foregroundStyle(theme.accent)
                    }
                    if store.suggestions.isEmpty {
                        Text("Bring your own channels").font(.harborTitle).foregroundStyle(theme.ink)
                        Text("Live TV plays the playlists you add. Harbor turns them into a channel lineup with a TV guide, favorites, catch-up and Multiview. It does not come with channels of its own.")
                            .font(.harborBody).foregroundStyle(theme.inkMuted).lineSpacing(4)
                    } else {
                        Text("Want free channels?").font(.harborTitle).foregroundStyle(theme.ink)
                        Text("Pick a list to start watching. They are made by other people, and nothing is added until you say so. You can add more later in Sources.")
                            .font(.harborBody).foregroundStyle(theme.inkMuted).lineSpacing(4)
                        LiveSuggestionsList()
                        Text("Or bring your own").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.top, 20)
                    }
                    VStack(alignment: .leading, spacing: 22) {
                        way(symbol: "tv", title: "M3U link",
                            text: "A web address ending in .m3u or .m3u8 from your TV provider. Add a guide (XMLTV) address too if the playlist does not name one.")
                        way(symbol: "key", title: "Xtream Codes",
                            text: "The server, username and password of your account. Channels, the guide and on-demand titles are found automatically.")
                    }
                    Button {
                        navigate(.livePlaylistForm())
                    } label: {
                        Label("Add playlist", systemImage: "plus")
                    }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .focused($addFocused)
                    .padding(.top, 8)
                }
                .frame(maxWidth: Studio.on ? (StudioMenu.isPinned ? 500 : 800) : 880, alignment: .leading)

                if let panel = LiveSetupHooks.phonePanel {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Or use your phone").font(.harborRowTitle).foregroundStyle(theme.ink)
                        Text("Typing long addresses with a remote is slow. You can send a playlist from your phone instead.")
                            .font(.harborLabel).foregroundStyle(theme.inkMuted)
                        panel()
                    }
                    // The panel brings its own card; its natural height, or it stretches to match the column beside it.
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 70)
            .padding(.bottom, 100)
        }
        .defaultFocus($addFocused, store.suggestions.isEmpty)
    }

    private func way(symbol: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 22) {
            Image(systemName: symbol)
                .font(.system(size: Studio.on ? 26 : 30, weight: Studio.on ? .regular : .medium))
                .foregroundStyle(theme.ink)
                .frame(width: 64, height: 64)
                .background(Studio.on ? theme.elevated : theme.raised, in: RoundedRectangle(cornerRadius: Studio.on ? Studio.cardRadius : 16, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.harborLabel).fontWeight(Studio.on ? .semibold : .bold).foregroundStyle(theme.ink)
                Text(text).font(.harborLabel).foregroundStyle(theme.inkMuted).lineSpacing(3)
            }
        }
    }
}
