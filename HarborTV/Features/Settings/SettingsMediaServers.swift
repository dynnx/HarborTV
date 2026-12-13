import SwiftUI

/// Plex, Jellyfin and Emby connections: list, test, tune, remove, and add.
struct SettingsMediaServersPanel: View {
    @Environment(\.theme) private var theme
    @State private var tests: [String: SettingsCheckOutcome] = [:]
    @State private var testing: Set<String> = []
    @State private var problem: String?
    @State private var linking = false
    @State private var adding: String?

    var body: some View {
        let store = MediaServerStore.shared
        ForEach(store.connections) { connection in
            Menu {
                Button { test(connection) } label: { Label("Test connection", systemImage: "antenna.radiowaves.left.and.right") }
                Button { toggle(connection, \.enabled) } label: {
                    Label(connection.enabled ? "Turn off" : "Turn on", systemImage: connection.enabled ? "pause.circle" : "play.circle")
                }
                Button { toggle(connection, \.writeProgress) } label: {
                    Label(connection.writeProgress ? "Stop reporting progress" : "Report progress to the server", systemImage: "arrow.up.circle")
                }
                Button { toggle(connection, \.includeContinueWatching) } label: {
                    Label(connection.includeContinueWatching ? "Leave out of Continue Watching" : "Include in Continue Watching", systemImage: "play.square.stack")
                }
                Menu("Quality: \(connection.preferredQuality.label)") {
                    ForEach(MediaServerQuality.allCases, id: \.self) { quality in
                        Button(quality.label) {
                            var changed = connection
                            changed.preferredQuality = quality
                            store.update(changed)
                        }
                    }
                }
                Button(role: .destructive) {
                    tests[connection.id] = nil
                    store.remove(id: connection.id)
                } label: { Label("Remove", systemImage: "trash") }
            } label: {
                ListRowLabel(symbol: "server.rack", title: connection.name, detail: detail(connection),
                             value: testing.contains(connection.id) ? "Testing…" : (connection.enabled ? connection.provider.displayName : "Off"),
                             showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle())
            if let outcome = tests[connection.id] { SettingsOutcomeLine(outcome: outcome) }
        }

        plexFlow(store)

        SettingsLinkRow(symbol: "plus.circle", title: "Add a Jellyfin server", detail: "Server address, user name and password") {
            SettingsMediaServerForm.route(.jellyfin)
        }
        SettingsLinkRow(symbol: "plus.circle", title: "Add an Emby server", detail: "Server address, user name and password") {
            SettingsMediaServerForm.route(.emby)
        }
        if let problem { SettingsOutcomeLine(outcome: .failed(problem)) }
        SettingsNote("Titles found on your servers show up as sources on their pages and in My Library. Servers on your home network must be reachable from this Apple TV.")
    }

    @ViewBuilder
    private func plexFlow(_ store: MediaServerStore) -> some View {
        switch store.plexLink {
        case .waiting(let code):
            SettingsDeviceCodePanel(service: "Plex", code: code.code, address: code.linkURL, qr: "https://\(code.linkURL)") {
                store.cancelPlexLink()
            }
        case .choosing(let candidates):
            SettingsNote(candidates.isEmpty ? "The Plex account has no servers this Apple TV can reach." : "Choose the Plex server to add.")
            ForEach(candidates) { candidate in
                SettingsActionRow(symbol: "server.rack", title: candidate.name,
                                  detail: [candidate.owned ? "Your server" : "Shared with you", candidate.available ? nil : "Offline"].compactMap { $0 }.joined(separator: " · "),
                                  busy: adding == candidate.id) { add(candidate) }
            }
            SettingsActionRow(symbol: "xmark.circle", title: "Done with Plex") { store.cancelPlexLink() }
        default:
            SettingsActionRow(symbol: "link", title: "Link Plex", detail: "Sign in with a code at plex.tv/link", busy: linking) { linkPlex() }
            if case .expired = store.plexLink { SettingsOutcomeLine(outcome: .failed("The Plex code expired. Start again.")) }
            if case .failed(let message) = store.plexLink { SettingsOutcomeLine(outcome: .failed(message)) }
        }
    }

    private func detail(_ connection: MediaServerConnection) -> String {
        [connection.userName?.nilIfEmpty, URLComponents(string: connection.origin)?.host ?? connection.origin]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func toggle(_ connection: MediaServerConnection, _ path: WritableKeyPath<MediaServerConnection, Bool>) {
        var changed = connection
        changed[keyPath: path].toggle()
        MediaServerStore.shared.update(changed)
    }

    private func test(_ connection: MediaServerConnection) {
        testing.insert(connection.id)
        tests[connection.id] = nil
        Task {
            do {
                let libraries = try await MediaServerStore.shared.libraries(of: connection)
                tests[connection.id] = .ok("\(connection.name) answered: \(libraries.count) \(libraries.count == 1 ? "library" : "libraries").")
            } catch {
                tests[connection.id] = .failed("\(connection.name): \(error.localizedDescription)")
            }
            testing.remove(connection.id)
        }
    }

    private func linkPlex() {
        problem = nil
        linking = true
        Task {
            do { try await MediaServerStore.shared.beginPlexLink() } catch { problem = error.localizedDescription }
            linking = false
        }
    }

    private func add(_ candidate: PlexServerCandidate) {
        problem = nil
        adding = candidate.id
        Task {
            do {
                try await MediaServerStore.shared.addPlexServer(candidate)
                MediaServerStore.shared.cancelPlexLink()
            } catch {
                problem = "\(candidate.name): \(error.localizedDescription)"
            }
            adding = nil
        }
    }
}

/// Sign-in form for a Jellyfin or Emby server.
struct SettingsMediaServerForm: View {
    let provider: MediaServerProvider
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var connecting = false
    @State private var problem: String?

    static func route(_ provider: MediaServerProvider) -> Route {
        Route(id: "settings-media-server:\(provider.rawValue)") { SettingsMediaServerForm(provider: provider) }
    }

    var body: some View {
        SettingsPage(title: "Add \(provider.displayName)",
                     subtitle: "Sign in the way you do in the \(provider.displayName) app. Harbor keeps an access token, not the password.",
                     width: 900) {
            SettingsField(label: "Server address", placeholder: "192.168.1.20:\(provider.defaultPort)", text: $address, contentType: .URL, keyboard: .URL)
            SettingsField(label: "User name", placeholder: "User name", text: $username, contentType: .username)
            SettingsField(label: "Password", placeholder: "Password", text: $password, secure: true, contentType: .password)
            Button(connecting ? "Connecting…" : "Connect") { connect() }
                .buttonStyle(HarborButtonStyle(.primary))
                .disabled(connecting || address.trimmingCharacters(in: .whitespaces).isEmpty || username.trimmingCharacters(in: .whitespaces).isEmpty)
                .padding(.top, 16)
            if let problem { SettingsOutcomeLine(outcome: .failed(problem)) }
            SettingsNote("The scheme and port can be left out: Harbor tries https and http, and port \(provider.defaultPort).")
        }
    }

    private func connect() {
        problem = nil
        connecting = true
        let address = address, username = username, password = password
        Task {
            do {
                try await MediaServerStore.shared.addServer(provider: provider, address: address, username: username, password: password)
                connecting = false
                dismiss()
            } catch {
                connecting = false
                problem = error.localizedDescription
            }
        }
    }
}
