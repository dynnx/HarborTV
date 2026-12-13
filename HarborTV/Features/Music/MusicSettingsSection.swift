import SwiftUI

/// Music sources: what is on, and the sign-in for Jellyfin and Subsonic servers. Self-contained, so the Settings room
/// can embed it (`MusicSettingsSection()`), and the Music room shows it as its own screen.
struct MusicSettingsSection: View {
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Always on")
            ListRowLabel(symbol: "globe", title: "Open catalog",
                         detail: "Charts, new releases, albums and artists from Deezer, iTunes, ListenBrainz and MusicBrainz. It lists music; the audio comes from the sources below.",
                         value: "On")
                .padding(.horizontal, 28).padding(.vertical, 18)
                .foregroundStyle(theme.ink)
                .background(theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            heading("Streaming")
            ToggleRow(symbol: "cloud", title: "SoundCloud",
                      detail: "Free, no account. Plays the uploads their owners allow; some major-label songs are previews only and are skipped.",
                      isOn: Binding(get: { settings[.musicSoundCloudEnabled] }, set: { on in
                          settings[.musicSoundCloudEnabled] = on
                          NotificationCenter.default.post(name: .harborMusicSourcesChanged, object: nil)
                      }))

            heading("Your servers")
            MusicServerForm(kind: .jellyfin)
            MusicServerForm(kind: .subsonic)

            heading("Playback")
            let playable = MusicSources.playable
            if playable.count > 1 {
                PickerRow(symbol: "arrow.triangle.branch", title: "Play catalog songs from",
                          detail: "Chart and search results from the open catalog are matched to this source first.",
                          options: playable.map(\.id), selection: settings.binding(.musicPreferredSource)) { MusicSources.name($0) }
            } else {
                Text(playable.isEmpty ? "No playable source is on. Turn on SoundCloud or connect a server to hear music."
                                      : "Catalog songs play from \(playable[0].name). Connect a server to play from your own library.")
                    .font(.harborCaption).foregroundStyle(theme.inkSubtle)
            }
            Text("Lyrics come from LRCLIB. YouTube Music, Spotify, Plex and local folders from Harbor on the desktop are not available on Apple TV.")
                .font(.harborCaption).foregroundStyle(theme.inkSubtle).padding(.top, 12)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text.uppercased()).font(.harborTiny).tracking(2).foregroundStyle(theme.inkSubtle).padding(.top, 22)
    }
}

/// Connect, or show and disconnect, one music server.
private struct MusicServerForm: View {
    enum Kind { case jellyfin, subsonic }
    let kind: Kind

    @State private var editing = false
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var working = false
    @State private var failure: String?
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    private var title: String { kind == .jellyfin ? "Jellyfin" : "Subsonic or Navidrome" }
    private var symbol: String { kind == .jellyfin ? "server.rack" : "externaldrive.connected.to.line.below" }

    private var account: String? {
        switch kind {
        case .jellyfin: return settings[.musicJellyfin].map { "\($0.userName) on \($0.serverName.isEmpty ? $0.origin : $0.serverName)" }
        case .subsonic: return settings[.musicSubsonic].map { "\($0.username) on \($0.baseURL)" }
        }
    }

    var body: some View {
        if let account {
            Menu {
                Button(role: .destructive) { disconnect() } label: { Label("Disconnect", systemImage: "xmark.circle") }
            } label: {
                ListRowLabel(symbol: symbol, title: title, detail: account, value: "Connected", showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
        } else if editing {
            VStack(alignment: .leading, spacing: 16) {
                Label(title, systemImage: symbol).font(.harborLabel).foregroundStyle(theme.ink)
                TextField(kind == .jellyfin ? "Server address, for example http://192.168.1.20:8096" : "Server address, for example music.example.com", text: $address)
                    .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Username", text: $username).autocorrectionDisabled().textInputAutocapitalization(.never)
                SecureField("Password", text: $password)
                if let failure { Text(failure).font(.harborCaption).foregroundStyle(theme.danger) }
                HStack(spacing: 20) {
                    Button { Task { await connect() } } label: {
                        if working { ProgressView() } else { Text("Connect") }
                    }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .disabled(working || address.trimmingCharacters(in: .whitespaces).isEmpty || username.isEmpty)
                    Button("Cancel") { editing = false; failure = nil }.buttonStyle(HarborButtonStyle(.ghost))
                }
            }
            .padding(28)
            .background(theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .focusSection()
        } else {
            Button { editing = true } label: {
                ListRowLabel(symbol: symbol, title: title,
                             detail: kind == .jellyfin ? "Play the music library of your Jellyfin server."
                                                       : "Navidrome, Airsonic, Gonic and other Subsonic-compatible servers.",
                             value: "Connect", showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
        }
    }

    private func connect() async {
        working = true
        failure = nil
        defer { working = false }
        do {
            switch kind {
            case .jellyfin: try await MusicJellyfinSource.connect(address: address, username: username, password: password)
            case .subsonic: try await MusicSubsonicSource.connect(address: address, username: username, password: password)
            }
            password = ""
            editing = false
        } catch {
            failure = error.localizedDescription
        }
    }

    private func disconnect() {
        switch kind {
        case .jellyfin: MusicJellyfinSource.disconnect()
        case .subsonic: MusicSubsonicSource.disconnect()
        }
        if settings[.musicPreferredSource] == (kind == .jellyfin ? "jellyfin" : "subsonic") { settings.reset(.musicPreferredSource) }
    }
}

/// The Music room's own "Sources" screen.
struct MusicSourcesScreen: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                RoomTitle(title: "Music sources", subtitle: "Where Harbor finds and plays music")
                    .padding(.horizontal, -Metrics.gutter)
                MusicSettingsSection()
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 50)
            .padding(.bottom, 80)
            .frame(maxWidth: 1300, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .musicChrome()
    }
}
