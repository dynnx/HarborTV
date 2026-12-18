import SwiftUI

/// Add or edit a playlist: an M3U address, an Xtream Codes account, or a guide-only XMLTV source.
/// Saving hands the definition to `IPTVStore`, which starts loading at once; progress shows in Sources and in the room.
struct LivePlaylistFormView: View {
    var editing: IPTVPlaylist? = nil

    @State private var kind: IPTVPlaylist.Kind = .m3u
    @State private var name = ""
    @State private var address = ""
    @State private var guideAddress = ""
    @State private var userAgent = ""
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var loaded = false

    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?

    private enum Field: Hashable { case name, address, guide, agent, server, username, password }

    private static let kinds: [(kind: IPTVPlaylist.Kind, title: String, symbol: String, blurb: String)] = [
        (.m3u, "M3U link", "tv", "A direct .m3u or .m3u8 address from your provider."),
        (.xtream, "Xtream Codes", "key", "Sign in with a server, username and password. The guide is found automatically."),
        (.epg, "Guide data only", "calendar.badge.clock", "An XMLTV address that adds listings to channels you already have."),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if headIsAbove { head }
                HStack(alignment: .top, spacing: 60) {
                    form.frame(maxWidth: 980, alignment: .leading)
                    if editing == nil, let panel = LiveSetupHooks.phonePanel {
                        panel().frame(maxWidth: Studio.on ? 700 : 560)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .onAppear(perform: load)
    }

    /// Beside a menu that stays open the fields are too narrow for the three tabs.
    private var headIsAbove: Bool { Studio.on && StudioMenu.isPinned }

    @ViewBuilder
    private var head: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(editing == nil ? "Add a playlist" : "Edit playlist").font(.harborTitle).foregroundStyle(theme.ink)
            Text(Self.kinds.first { $0.kind == kind }?.blurb ?? "").font(.harborBody).foregroundStyle(theme.inkMuted)
        }
        if editing == nil, Studio.on {
            StudioSegments(options: Self.kinds.map { ($0.kind, $0.title) },
                           selection: Binding(get: { kind }, set: { kind = $0; problem = nil }))
        } else if editing == nil {
            HStack(spacing: 16) {
                ForEach(Self.kinds, id: \.kind) { entry in
                    Chip(title: entry.title, symbol: entry.symbol, selected: kind == entry.kind) {
                        kind = entry.kind
                        problem = nil
                    }
                }
            }
            .focusSection()
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 30) {
            if !headIsAbove { head }
            VStack(alignment: .leading, spacing: 22) {
                field("Name", text: $name, prompt: "My provider", field: .name)
                switch kind {
                case .m3u:
                    field("Playlist address", text: $address, prompt: "https://example.com/playlist.m3u", field: .address, url: true)
                    field("Guide address (optional)", text: $guideAddress, prompt: "https://example.com/guide.xml", field: .guide, url: true)
                    field("User-Agent (optional)", text: $userAgent, prompt: "Only if your provider requires one", field: .agent)
                case .xtream:
                    field("Server", text: $server, prompt: "http://example.com:8080", field: .server, url: true)
                    field("Username", text: $username, prompt: "", field: .username)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Password").font(.harborCaption).foregroundStyle(theme.inkMuted)
                        SecureField("", text: $password)
                            .focused($focus, equals: .password)
                    }
                    field("User-Agent (optional)", text: $userAgent, prompt: "Only if your provider requires one", field: .agent)
                case .epg:
                    field("XMLTV address", text: $guideAddress, prompt: "https://example.com/guide.xml", field: .guide, url: true)
                }
            }
            .focusSection()
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.harborLabel).foregroundStyle(theme.danger)
            }
            HStack(spacing: 18) {
                Button(editing == nil ? "Add playlist" : "Save changes", action: save)
                    .buttonStyle(HarborButtonStyle(.primary))
                    .disabled(!isComplete)
                Button("Cancel") { dismiss() }.buttonStyle(HarborButtonStyle(.ghost))
            }
            .focusSection()
            Text("Harbor does not provide channels. Addresses and sign-in details stay on this Apple TV.")
                .font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
        }
    }

    private func field(_ label: String, text: Binding<String>, prompt: String, field: Field, url: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.harborCaption).foregroundStyle(theme.inkMuted)
            TextField(prompt, text: text)
                .keyboardType(url ? .URL : .default)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: field)
        }
    }

    // MARK: Values

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let editing else {
            focus = .name
            return
        }
        kind = editing.kind
        name = editing.name
        userAgent = editing.userAgent ?? ""
        switch editing.kind {
        case .m3u:
            address = editing.url
            guideAddress = editing.epgURL ?? ""
        case .xtream:
            server = editing.xtream?.server ?? ""
            username = editing.xtream?.username ?? ""
            password = editing.xtream?.password ?? ""
        case .epg:
            guideAddress = editing.epgURL ?? ""
        }
    }

    private func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Upstream's completeness rule: every required field of the chosen kind is filled.
    private var isComplete: Bool {
        switch kind {
        case .m3u: return !trimmed(address).isEmpty
        case .xtream: return !trimmed(server).isEmpty && !trimmed(username).isEmpty && !password.isEmpty
        case .epg: return !trimmed(guideAddress).isEmpty
        }
    }

    private static func isWebAddress(_ value: String) -> Bool {
        guard let url = IPTVPlayback.url(value), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && !(url.host ?? "").isEmpty
    }

    /// Xtream panels are usually typed without a scheme; plain http is what they serve.
    private static func normalizedServer(_ value: String) -> String {
        let lower = value.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") ? value : "http://\(value)"
    }

    private func validate() -> String? {
        switch kind {
        case .m3u:
            if !Self.isWebAddress(trimmed(address)) { return "The playlist address must start with http:// or https://." }
            if !trimmed(guideAddress).isEmpty, !Self.isWebAddress(trimmed(guideAddress)) { return "The guide address must start with http:// or https://." }
        case .xtream:
            if !Self.isWebAddress(Self.normalizedServer(trimmed(server))) { return "That server address does not look right. Example: http://example.com:8080" }
        case .epg:
            if !Self.isWebAddress(trimmed(guideAddress)) { return "The XMLTV address must start with http:// or https://." }
        }
        return nil
    }

    private func save() {
        guard isComplete else { return }
        if let issue = validate() {
            problem = issue
            return
        }
        let store = IPTVStore.shared
        let title = trimmed(name).isEmpty ? "My playlist" : trimmed(name)
        let agent = trimmed(userAgent).nilIfEmpty
        if var playlist = editing {
            playlist.name = title
            playlist.userAgent = agent
            switch kind {
            case .m3u:
                playlist.url = trimmed(address)
                playlist.epgURL = trimmed(guideAddress).nilIfEmpty
            case .xtream:
                playlist.setXtream(server: Self.normalizedServer(trimmed(server)), username: trimmed(username), password: password)
            case .epg:
                playlist.epgURL = trimmed(guideAddress)
            }
            store.updatePlaylist(playlist)
        } else {
            switch kind {
            case .m3u:
                store.addPlaylist(.m3u(name: title, url: trimmed(address), epgURL: trimmed(guideAddress).nilIfEmpty, userAgent: agent))
            case .xtream:
                store.addPlaylist(.xtream(name: title, server: Self.normalizedServer(trimmed(server)), username: trimmed(username),
                                          password: password, userAgent: agent))
            case .epg:
                store.addPlaylist(.epgOnly(name: title, epgURL: trimmed(guideAddress)))
            }
        }
        dismiss()
    }
}
