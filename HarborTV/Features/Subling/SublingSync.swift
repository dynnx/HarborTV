import SwiftUI

/// Subling's own sync (words, cards and shared settings, in a secret gist in the viewer's GitHub account), as the
/// browser, Mac and iPhone use it. The work is Subling's `sync.js`; this signs in, starts it and keeps Harbor's
/// language settings the same as the ones that were synced.
@Observable
@MainActor
final class SublingSync {
    static let shared = SublingSync()

    struct Status: Decodable, Equatable {
        var connected: Bool
        var login: String?
        /// Milliseconds since 1970; 0 before the first sync.
        var lastSync: Double
        var lastError: String?
        var words: Int
        var busy: Bool
    }

    struct SignIn: Decodable, Equatable {
        var id: String
        var code: String
        var url: String
        var interval: Double
    }

    private struct Poll: Decodable { var done: Bool?; var interval: Double? }
    private struct Languages: Decodable { var target: String; var native: String }
    /// For answers nobody reads.
    private struct Ignored: Decodable { init(from decoder: Decoder) throws {} }

    private(set) var status: Status?
    private(set) var signIn: SignIn?
    private(set) var working = false
    private(set) var problem: String?

    @ObservationIgnored private let engine = SublingEngine.shared
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// The viewer picked a language here, so it goes out to the other devices instead of being replaced by theirs.
    @ObservationIgnored private var choseLanguages = false

    private var settings: AppSettings { .shared }
    private var isConnected: Bool { SublingStorage.isConnected(profile: settings.activeProfileID) }

    // MARK: In the background

    func install() {
        engine.onSync = { Task { @MainActor in await SublingSync.shared.synced() } }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SublingSync.shared.start() }
        }
        start(after: 4)
    }

    /// Catches up with the other devices. Nothing of Subling is loaded unless it is on and signed in.
    func start(after seconds: Double = 0) {
        Task {
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard settings[.sublingAvailable], isConnected else { return }
            let _: Bool? = try? await engine.call("sync.start", timeout: 180)
        }
    }

    /// The app is going away: sends changes that were still waiting.
    func leave() {
        guard isConnected else { return }
        let app = UIApplication.shared
        var pass = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard pass != .invalid else { return }
            app.endBackgroundTask(pass)
            pass = .invalid
        }
        pass = app.beginBackgroundTask(withName: "Subling sync") { MainActor.assumeIsolated { end() } }
        Task {
            let _: Bool? = try? await engine.call("sync.leave", timeout: 25)
            engine.flush()
            end()
        }
    }

    func profileChanged() {
        waiting?.cancel()
        waiting = nil
        signIn = nil
        status = nil
        problem = nil
        working = false
        choseLanguages = false
        start(after: 2)
    }

    private func synced() async {
        guard settings[.sublingAvailable] else { return }
        await refresh()
        if status?.connected == true { try? await adoptLanguages() }
    }

    // MARK: Languages

    func languagesChosen() { choseLanguages = true }

    /// Signed in, the synced languages count unless the viewer just picked others here; otherwise Harbor's do.
    func agreeOnLanguages() async throws {
        await refresh()
        if status?.connected == true, !choseLanguages { return try await adoptLanguages() }
        let sent = (settings[.sublingTarget], settings[.sublingNative])
        let _: Bool = try await engine.call("configure", ["target": sent.0, "native": sent.1])
        if sent == (settings[.sublingTarget], settings[.sublingNative]) { choseLanguages = false }
    }

    private func adoptLanguages() async throws {
        let synced: Languages = try await engine.call("languages")
        guard !choseLanguages, !synced.target.isEmpty, !synced.native.isEmpty else { return }
        if settings[.sublingTarget] != synced.target { settings[.sublingTarget] = synced.target }
        if settings[.sublingNative] != synced.native { settings[.sublingNative] = synced.native }
    }

    // MARK: From Settings

    func refresh() async {
        if let now: Status = try? await engine.call("sync.status"), now != status { status = now }
    }

    /// Asks GitHub for a code and waits until it is entered on a phone or computer.
    func connect() {
        guard !working, signIn == nil else { return }
        working = true
        problem = nil
        waiting = Task {
            defer { working = false; signIn = nil }
            do {
                try await agreeOnLanguages()
                let started: SignIn = try await engine.call("sync.signin.start")
                signIn = started
                var interval = started.interval
                while true {
                    try await Task.sleep(for: .seconds(interval))
                    // Once the code is entered this also runs the first sync.
                    let answer: Poll = try await engine.call("sync.signin.poll", ["id": started.id], timeout: 180)
                    if answer.done == true { break }
                    interval = answer.interval ?? interval
                }
                await synced()
            } catch is CancellationError {
            } catch {
                problem = error.localizedDescription
                await refresh()
            }
        }
    }

    func cancel() {
        if let signIn { Task { let _: Ignored? = try? await engine.call("sync.signin.cancel", ["id": signIn.id]) } }
        waiting?.cancel()
        signIn = nil
    }

    func syncNow() {
        guard !working else { return }
        working = true
        problem = nil
        Task {
            defer { working = false }
            do { let _: Ignored = try await engine.call("sync.now", timeout: 180) } catch is CancellationError {} catch { problem = error.localizedDescription }
            await refresh()
        }
    }

    func disconnect() {
        problem = nil
        Task {
            let _: Ignored? = try? await engine.call("sync.disconnect")
            await refresh()
        }
    }
}

/// Settings, Subling, Sync: sign in with a code, or what the last sync did.
struct SublingSyncPanel: View {
    let sync: SublingSync
    @Environment(\.theme) private var theme

    var body: some View {
        let status = sync.status.flatMap { $0.connected ? $0 : nil }
        if let status {
            SettingsInfoRow(symbol: "checkmark.seal.fill", title: status.login.map { "@\($0)" } ?? "GitHub",
                            detail: "\(status.words.formatted()) words · \(last(status))", value: status.lastError == nil ? "Connected" : "Sync problem")
        }
        // One row for both, so it keeps the focus when signing in turns it into the other.
        SettingsActionRow(symbol: status == nil ? "link" : "arrow.triangle.2.circlepath", title: status == nil ? "Sign in with GitHub" : "Sync now",
                          detail: status == nil ? "Use the account Subling has on your other devices. You confirm with a code on your phone." : nil,
                          busy: sync.working) { status == nil ? sync.connect() : sync.syncNow() }
            .fullScreenCover(isPresented: Binding { sync.signIn != nil } set: { if !$0 { sync.cancel() } }) { codeScreen }
        if status == nil {
            if let problem = sync.problem { SettingsOutcomeLine(outcome: .failed(problem)) }
            SettingsNote("Until then, words and cards are kept on this Apple TV, for this profile.")
        } else {
            SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "Disconnect GitHub", detail: "Your words stay here and on GitHub") { sync.disconnect() }
            if let problem = sync.problem ?? status?.lastError { SettingsOutcomeLine(outcome: .failed(problem)) }
        }
    }

    /// On its own screen: in the list, the focus would leave for a row far from the code.
    private var codeScreen: some View {
        ZStack {
            theme.canvas.ignoresSafeArea()
            if let signIn = sync.signIn {
                VStack(alignment: .leading, spacing: 34) {
                    Text("Sync Subling with GitHub").font(.harborTitle).foregroundStyle(theme.ink)
                    SettingsDeviceCodePanel(service: "GitHub", code: signIn.code, address: signIn.url, qr: signIn.url) { sync.cancel() }
                    SettingsNote("Sign in there with the account your other devices use. Subling can only read and write your gists.")
                }
                .frame(maxWidth: 1300)
            }
        }
    }

    private func last(_ status: Status) -> String {
        guard status.lastSync > 0 else { return "not synced yet" }
        let date = Date(timeIntervalSince1970: status.lastSync / 1000)
        return Date.now.timeIntervalSince(date) < 60 ? "synced just now" : "synced " + date.formatted(.relative(presentation: .named))
    }

    private typealias Status = SublingSync.Status
}
