import Foundation
import Observation

/// The user's debrid API keys and what each service says about the account.
@MainActor
@Observable
final class DebridAccounts {
    static let shared = DebridAccounts()

    enum Status: Equatable, Sendable {
        case notConfigured
        /// A key is saved but has not been checked this session.
        case unchecked
        case checking
        case valid(DebridAccount)
        case invalid(DebridFailure)

        var account: DebridAccount? { if case .valid(let account) = self { return account } else { return nil } }
        var isUsable: Bool { account?.premium ?? false }

        /// "Premium until 3 Mar 2027", "Free account", "The API key was rejected"…
        var summary: String {
            switch self {
            case .notConfigured: return "Not connected"
            case .unchecked: return "Connected"
            case .checking: return "Checking…"
            case .invalid(let failure): return failure.errorDescription ?? "Could not check the account"
            case .valid(let account):
                guard account.premium else { return "Free account: streaming needs premium" }
                guard let until = account.premiumUntil else { return "Premium" }
                return "Premium until \(until.formatted(date: .abbreviated, time: .omitted))"
            }
        }
    }

    private(set) var keys: [DebridService: String] = [:]
    private(set) var statuses: [DebridService: Status] = [:]

    /// Services with a key, in the order they are tried.
    var configured: [DebridService] { DebridService.allCases.filter { keys[$0] != nil } }
    var hasAny: Bool { !keys.isEmpty }

    private var observer: NSObjectProtocol?

    private init() {
        reload()
        observer = NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    private func reload() {
        keys = StreamPreferences.current().debridKeys
        statuses = Dictionary(uniqueKeysWithValues: DebridService.allCases.map { ($0, keys[$0] == nil ? .notConfigured : .unchecked) })
    }

    func key(for service: DebridService) -> String { keys[service] ?? "" }
    func status(for service: DebridService) -> Status { statuses[service] ?? .notConfigured }

    /// Saves (or, with an empty string, removes) a service's key for the active profile.
    func setKey(_ key: String, for service: DebridService) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != self.key(for: service) else { return }
        AppSettings.shared[service.keySetting] = trimmed
        keys[service] = trimmed.isEmpty ? nil : trimmed
        statuses[service] = trimmed.isEmpty ? .notConfigured : .unchecked
        NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
    }

    func removeKey(for service: DebridService) { setKey("", for: service) }

    /// Asks the service about the saved key and records the answer.
    @discardableResult
    func validate(service: DebridService) async -> Status {
        guard let key = keys[service] else {
            statuses[service] = .notConfigured
            return .notConfigured
        }
        statuses[service] = .checking
        let result = await Self.check(service: service, key: key)
        // The key may have been changed or the profile switched while the request ran.
        guard keys[service] == key else { return status(for: service) }
        statuses[service] = result
        return result
    }

    func validateAll() async {
        await withTaskGroup(of: Void.self) { group in
            for service in configured { group.addTask { await self.validate(service: service) } }
        }
    }

    /// Checks a key without saving it, for a "Test" button while the user is still typing.
    nonisolated static func check(service: DebridService, key: String) async -> Status {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .notConfigured }
        do {
            return .valid(try await DebridClient(service: service, apiKey: trimmed).account())
        } catch let failure as DebridFailure {
            return .invalid(failure)
        } catch {
            return .invalid(DebridFailure("network-error"))
        }
    }
}
