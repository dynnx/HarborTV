import SwiftUI

/// A device sign-in in progress: the code in large type, where to type it, and a QR code to get there.
struct SettingsDeviceCodePanel: View {
    let service: String
    let code: String
    let address: String
    let qr: String
    let cancel: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 50) {
            QRCodeView(string: qr, size: 220)
            VStack(alignment: .leading, spacing: 14) {
                Text("On a phone or computer, open").font(.harborLabel).foregroundStyle(theme.inkMuted)
                Text(address.replacingOccurrences(of: "https://", with: "")).font(.harborRowTitle).foregroundStyle(theme.ink)
                Text("and enter this code").font(.harborLabel).foregroundStyle(theme.inkMuted)
                Text(code).font(.system(size: Studio.on ? 72 : 84, weight: Studio.on ? .semibold : .heavy, design: .monospaced))
                    .tracking(Studio.on ? 4 : 8).foregroundStyle(Studio.on ? theme.ink : theme.accent)
                    .minimumScaleFactor(0.5).lineLimit(1)
                HStack(spacing: 16) {
                    ProgressView()
                    Text("Waiting for \(service)…").font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
                }
                Button("Cancel", action: cancel).buttonStyle(HarborButtonStyle(.secondary)).padding(.top, 8)
            }
        }
        .padding(Studio.on ? 36 : 34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface.opacity(Studio.on ? 1 : 0.7), in: RoundedRectangle(cornerRadius: Studio.on ? Studio.groupRadius : 22, style: .continuous))
        .settingsBlock()
    }
}

/// Trakt, Simkl, AniList, MyAnimeList and home media servers.
struct SettingsIntegrationsSection: View {
    private var settings: AppSettings { .shared }

    var body: some View {
        SettingsStack {
            SettingsHeading("Trakt")
            SettingsTraktPanel()

            SettingsHeading("Simkl")
            SettingsSimklPanel()

            SettingsHeading("AniList")
            SettingsAniListPanel()

            SettingsHeading("MyAnimeList")
            SettingsMALPanel()

            SettingsHeading("Letterboxd")
            SettingsLetterboxdRow()

            SettingsHeading("Tracking")
            PickerRow(symbol: "checkmark.circle", title: "Count as watched at",
                      detail: "How far through a title must be before trackers and media servers mark it watched",
                      options: [70, 80, 85, 90, 95], selection: settings.binding(.trackerWatchedPercent)) { "\($0)%" }

            SettingsHeading("Media servers")
            SettingsMediaServersPanel()

            SettingsHeading("Books, comics and audiobooks")
            SettingsLinkRow(symbol: "books.vertical", title: "Your servers", detail: "Komga, Kavita, OPDS and Audiobookshelf",
                            value: settings[.ownServers].isEmpty ? "Add" : "\(settings[.ownServers].count) added") { .ownServers }

            SettingsHeading("Skip intro sources")
            ToggleRow(symbol: "forward.frame", title: "AniSkip", detail: "Anime openings and endings", isOn: settings.binding(.skipUseAniSkip))
            ToggleRow(symbol: "forward.frame", title: "TheIntroDB", isOn: settings.binding(.skipUseTheIntroDB))
            ToggleRow(symbol: "forward.frame", title: "SkipDB", isOn: settings.binding(.skipUseSkipDB))
            ToggleRow(symbol: "forward.frame", title: "IntroDB.app", isOn: settings.binding(.skipUseIntroDBApp))
            SettingsLinkRow(symbol: "key", title: "TheIntroDB key", detail: "Optional", value: SettingsKeyCatalog.theIntroDB.rowValue) {
                SettingsKeyCatalog.theIntroDB.route
            }
        }
    }
}

struct SettingsTraktPanel: View {
    @State private var problem: String?
    @State private var starting = false
    private var settings: AppSettings { .shared }

    var body: some View {
        let trakt = TraktService.shared
        if trakt.isConnected {
            SettingsInfoRow(symbol: "checkmark.seal.fill", title: trakt.profile?.name?.nilIfEmpty ?? trakt.username ?? "Trakt",
                            detail: trakt.username.map { "@\($0)" + (trakt.profile?.isVIP == true ? " · VIP" : "") }, value: "Connected")
            ToggleRow(symbol: "dot.radiowaves.up.forward", title: "Scrobble to Trakt",
                      detail: "Send what you play so Trakt tracks progress and history", isOn: settings.binding(.traktScrobbleEnabled))
            TrackerImportRows(service: "Trakt", problem: TrackerLibrary.shared.traktProblem, isOn: settings.binding(.traktImportEnabled))
            SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "Disconnect Trakt") { trakt.signOut() }
        } else if case .waiting(let code) = trakt.signInState {
            SettingsDeviceCodePanel(service: "Trakt", code: code.userCode, address: code.verificationURL, qr: code.verificationURL) {
                trakt.cancelSignIn()
            }
        } else {
            SettingsActionRow(symbol: "link", title: "Connect Trakt",
                              detail: "Watchlist, history, recommendations and scrobbling. You confirm with a code on your phone.",
                              busy: starting) { connect() }
            if let message = problem ?? stateMessage(trakt.signInState) { SettingsOutcomeLine(outcome: .failed(message)) }
        }
    }

    private func stateMessage(_ state: TraktSignInState) -> String? {
        switch state {
        case .expired: return "The code expired before it was entered. Start again."
        case .denied: return "Trakt says the request was declined."
        case .failed(let message): return message
        case .idle, .waiting: return nil
        }
    }

    private func connect() {
        problem = nil
        starting = true
        Task {
            do { try await TraktService.shared.beginSignIn() } catch { problem = error.localizedDescription }
            starting = false
        }
    }
}

/// Bringing what a tracker knows into the library: the switch, "Sync now" and how it went.
private struct TrackerImportRows: View {
    let service: String
    let problem: String?
    let isOn: Binding<Bool>

    var body: some View {
        let library = TrackerLibrary.shared
        ToggleRow(symbol: "arrow.down.circle", title: "Bring in from \(service)",
                  detail: "Shows your watchlist, what you watched and where you stopped. It stays in Harbor and isn't sent to your other accounts.", isOn: isOn)
            .onChange(of: isOn.wrappedValue) { _, on in if on { Task { await library.sync(everything: true) } } else { LibraryStore.shared.applyTrackers() } }
        if isOn.wrappedValue {
            SettingsActionRow(symbol: "arrow.triangle.2.circlepath", title: "Sync now",
                              detail: library.lastSync.map { "Last synced " + $0.formatted(date: .omitted, time: .shortened) },
                              busy: library.isSyncing) { Task { await library.sync(everything: true) } }
            if let problem { SettingsOutcomeLine(outcome: .failed(problem)) }
        }
    }
}

struct SettingsSimklPanel: View {
    @State private var problem: String?
    @State private var starting = false
    private var settings: AppSettings { .shared }

    var body: some View {
        let simkl = SimklService.shared
        if simkl.isConnected {
            SettingsInfoRow(symbol: "checkmark.seal.fill", title: simkl.profile?.name.nilIfEmpty ?? "Simkl",
                            detail: simkl.profile?.accountType?.nilIfEmpty.map { $0.uppercased() }, value: "Connected")
            ToggleRow(symbol: "dot.radiowaves.up.forward", title: "Scrobble to Simkl",
                      detail: "Send what you play so Simkl tracks progress and history", isOn: settings.binding(.simklScrobbleEnabled))
            TrackerImportRows(service: "Simkl", problem: TrackerLibrary.shared.simklProblem, isOn: settings.binding(.simklImportEnabled))
            SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "Disconnect Simkl") { simkl.signOut() }
        } else if case .waiting(let pin) = simkl.signInState {
            SettingsDeviceCodePanel(service: "Simkl", code: pin.userCode, address: pin.verificationURL, qr: pin.deepLinkURL) {
                simkl.cancelSignIn()
            }
        } else {
            SettingsActionRow(symbol: "link", title: "Connect Simkl",
                              detail: "Movies, shows and anime tracking. You confirm with a PIN on your phone.", busy: starting) { connect() }
            if let message = problem ?? stateMessage(simkl.signInState) { SettingsOutcomeLine(outcome: .failed(message)) }
        }
    }

    private func stateMessage(_ state: SimklSignInState) -> String? {
        switch state {
        case .expired: return "The PIN expired before it was entered. Start again."
        case .failed(let message): return message
        case .idle, .waiting: return nil
        }
    }

    private func connect() {
        problem = nil
        starting = true
        Task {
            do { try await SimklService.shared.beginSignIn() } catch { problem = error.localizedDescription }
            starting = false
        }
    }
}
