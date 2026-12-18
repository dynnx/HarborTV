import Foundation
import Observation

/// A profile's Stremio sign-in. An empty `authKey` means signed out, so the setting never has to be optional.
struct StremioSession: Codable, Hashable {
    var authKey: String
    var user: StremioUser

    static let signedOut = StremioSession(authKey: "", user: StremioUser(id: "", email: ""))
    var isValid: Bool { !authKey.isEmpty }
}

extension SettingKey where Value == StremioSession {
    /// Per profile, like upstream's `harbor.auth.<profile>`.
    static let stremioSession = SettingKey("stremio.session", default: StremioSession.signedOut)
}

extension Notification.Name {
    /// Posted right after a profile's Stremio session is written (sign in, sign out, key refresh).
    /// `AddonStore` and `LibraryStore` listen to this one; UI can rely on `.harborSourcesChanged`.
    static let stremioSessionChanged = Notification.Name("harbor.stremio.sessionChanged")
}

/// The active profile's Stremio account.
@MainActor
@Observable
final class StremioAccount {
    static let shared = StremioAccount()

    private(set) var isWorking = false

    private init() {}

    /// Read straight from settings so a profile switch is reflected without any reload step.
    var session: StremioSession? {
        let stored = AppSettings.shared[.stremioSession]
        return stored.isValid ? stored : nil
    }
    var isSignedIn: Bool { session != nil }
    var authKey: String? { session?.authKey }
    var user: StremioUser? { session?.user }
    var email: String? { session?.user.email.nilIfEmpty }
    var avatarURL: URL? { session?.user.avatarURL }

    func signIn(email: String, password: String) async throws {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !password.isEmpty else {
            throw StremioAPI.Failure(message: "Enter your Stremio email and password.")
        }
        isWorking = true
        defer { isWorking = false }
        let profile = AppSettings.shared.activeProfileID
        let result = try await StremioAPI.login(email: trimmed, password: password)
        guard AppSettings.shared.activeProfileID == profile else {
            throw StremioAPI.Failure(message: "The active profile changed while signing in. Try again.")
        }
        store(StremioSession(authKey: result.authKey, user: result.user))
    }

    /// Signs in with an auth key obtained elsewhere (the account is fetched to validate it).
    func signIn(authKey: String) async throws {
        let key = authKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw StremioAPI.Failure(message: "The auth key is empty.") }
        isWorking = true
        defer { isWorking = false }
        let profile = AppSettings.shared.activeProfileID
        let user = try await StremioAPI.getUser(authKey: key)
        guard AppSettings.shared.activeProfileID == profile else {
            throw StremioAPI.Failure(message: "The active profile changed while signing in. Try again.")
        }
        store(StremioSession(authKey: key, user: user))
    }

    func signOut() {
        guard let current = session else { return }
        store(.signedOut)
        Task.detached { try? await StremioAPI.logout(authKey: current.authKey) }
    }

    /// Re-reads the account (name, avatar). A rejected key signs the profile out.
    func refreshUser() async {
        guard let current = session else { return }
        let profile = AppSettings.shared.activeProfileID
        do {
            let user = try await StremioAPI.getUser(authKey: current.authKey)
            guard AppSettings.shared.activeProfileID == profile, session?.authKey == current.authKey, user != current.user else { return }
            AppSettings.shared[.stremioSession] = StremioSession(authKey: current.authKey, user: user)
        } catch let failure as StremioAPI.Failure {
            // Only an explicit answer from the API invalidates the session; a network error must not sign anyone out.
            let text = failure.message.lowercased()
            if text.contains("session") || text.contains("auth"), AppSettings.shared.activeProfileID == profile, session?.authKey == current.authKey {
                store(.signedOut)
            }
        } catch {}
    }

    // MARK: Sealed sync (`key|stremio`)

    var sharedSession: LinkValue? {
        guard let session else { return nil }
        return .object(email.map { ["authKey": .string(session.authKey), "email": .string($0)] } ?? ["authKey": .string(session.authKey)])
    }
    /// A sign-in from another device. The account is read again to check the key and fill in the name.
    func adoptShared(_ value: LinkValue) {
        guard let key = value["authKey"]?.token, key != authKey else { return }
        store(StremioSession(authKey: key, user: StremioUser(id: "", email: value["email"]?.text(200) ?? "")))
        Task { await refreshUser() }
    }

    private func store(_ session: StremioSession) {
        AppSettings.shared[.stremioSession] = session
        NotificationCenter.default.post(name: .stremioSessionChanged, object: nil)
        NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
    }
}
