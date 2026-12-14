import Foundation
import Security

/// Where a profile's GitHub sign-in is kept: the Keychain, never a file or the preferences.
struct SublingSecrets {
    var read: (String) -> String?
    var write: (String, String?) -> Void

    static let keychain = SublingSecrets(
        read: { account in
            var query = item(account)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var found: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        },
        write: { account, value in
            SecItemDelete(item(account) as CFDictionary)
            guard let value else { return }
            var new = item(account)
            new[kSecValueData as String] = Data(value.utf8)
            new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(new as CFDictionary, nil)
            #if DEBUG
            if status != errSecSuccess { print("[Subling] The sign-in could not be kept: \(status)") }
            #else
            _ = status
            #endif
        })

    private static func item(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "harbor.subling", kSecAttrAccount as String: account]
    }
}

/// Subling's storage for one profile: one file per key. tvOS may clear an app's files while it is not running and
/// keeps only its preferences, so what cannot be fetched again (word lists, cards, settings) is also kept there,
/// compressed. Word lists and translations that were downloaded live in the files alone.
///
/// A word list is two keys: `w:<lang>` (the words) and `wt:<lang>` (when each changed). Sync reads a time without its
/// word as "removed", so the two are always restored and copied together, never one without the other.
final class SublingStorage {
    private let profile: String
    private let directory: URL
    private let secrets: SublingSecrets
    private var memory: [String: String] = [:]
    private var pending: [String: String] = [:]
    private var checkedLists: Set<String> = []
    private let defaults = UserDefaults.standard
    /// The system ends an app whose preferences pass 1 MB, so each copy kept there has a limit, and so have all of them.
    static let backupLimit = 120_000
    static let backupBudget = 400_000

    init(profile: String, directory: URL? = nil, secrets: SublingSecrets = .keychain) {
        self.profile = profile
        self.secrets = secrets
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harbor-subling", isDirectory: true).appendingPathComponent(profile, isDirectory: true)
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    private func name(_ area: String, _ key: String) -> String { "\(area).\(key)" }

    private func file(_ name: String) -> URL {
        let safe = name.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))) ?? name
        return directory.appendingPathComponent(String(safe.prefix(240)))
    }

    private var backupPrefix: String { "harbor.p.\(profile).subling." }
    private func backupKey(_ name: String) -> String { backupPrefix + name }

    // MARK: The sign-in

    private static let secretName = "local.syncConfig"
    private static func account(_ profile: String) -> String { "sync.\(profile)" }

    /// Whether this profile is signed in to GitHub, without starting Subling.
    static func isConnected(profile: String, secrets: SublingSecrets = .keychain) -> Bool {
        guard let text = secrets.read(account(profile)),
              let config = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return false }
        return (config["token"] as? String)?.isEmpty == false
    }

    static func forgetSignIn(profile: String) { SublingSecrets.keychain.write(account(profile), nil) }

    // MARK: Reading and writing

    static func isIrreplaceable(_ name: String) -> Bool {
        name == "sync.settings" || name == "local.deck" || list(of: name) != nil
    }

    /// The language of a word list's key.
    private static func list(of name: String) -> String? {
        for prefix in ["local.w:", "local.wt:"] where name.hasPrefix(prefix) { return String(name.dropFirst(prefix.count)) }
        return nil
    }

    private func stored(_ name: String) -> String? { (try? Data(contentsOf: file(name))).flatMap { String(data: $0, encoding: .utf8) } }

    private func backup(_ name: String) -> String? {
        guard let packed = defaults.data(forKey: backupKey(name)), let data = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Reads both halves of a word list from the same place.
    private func loadList(_ lang: String) {
        guard checkedLists.insert(lang).inserted else { return }
        let names = (words: "local.w:" + lang, times: "local.wt:" + lang)
        guard memory[names.words] == nil, memory[names.times] == nil else { return }
        var words = stored(names.words), times = stored(names.times)
        if words == nil || times == nil, let saved = backup(names.words) {
            words = saved
            times = backup(names.times)
        }
        guard let words else { return }
        memory[names.words] = words
        memory[names.times] = times
    }

    func load(_ area: String, _ key: String) -> String? {
        let name = name(area, key)
        if let hit = memory[name] { return hit }
        if let lang = SublingStorage.list(of: name) {
            loadList(lang)
            return memory[name]
        }
        let value = name == SublingStorage.secretName ? secrets.read(SublingStorage.account(profile))
            : stored(name) ?? (SublingStorage.isIrreplaceable(name) ? backup(name) : nil)
        if let value { memory[name] = value }
        return value
    }

    func save(_ area: String, _ key: String, _ value: String) {
        let name = name(area, key)
        if let lang = SublingStorage.list(of: name) { loadList(lang) }
        memory[name] = value
        if name == SublingStorage.secretName { secrets.write(SublingStorage.account(profile), value) } else { pending[name] = value }
    }

    func remove(_ area: String, _ key: String) {
        let name = name(area, key)
        memory[name] = nil
        pending[name] = nil
        if name == SublingStorage.secretName { secrets.write(SublingStorage.account(profile), nil); return }
        try? FileManager.default.removeItem(at: file(name))
        defaults.removeObject(forKey: backupKey(name))
    }

    func keys(_ area: String) -> [String] {
        flush()
        let prefix = area + "."
        var names = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.compactMap(\.removingPercentEncoding) ?? [])
        names.formUnion(memory.keys)
        // Lists whose files the system cleared are still there as copies.
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(backupPrefix) {
            let name = String(key.dropFirst(backupPrefix.count))
            if SublingStorage.isIrreplaceable(name) { names.insert(name) }
        }
        return names.filter { $0.hasPrefix(prefix) && $0 != SublingStorage.secretName }.map { String($0.dropFirst(prefix.count)) }
    }

    /// Writes what changed since the last call.
    func flush() {
        guard !pending.isEmpty else { return }
        var copies: Set<[String]> = []
        for (name, value) in pending {
            try? Data(value.utf8).write(to: file(name), options: .atomic)
            guard SublingStorage.isIrreplaceable(name) else { continue }
            copies.insert(SublingStorage.list(of: name).map { ["local.w:" + $0, "local.wt:" + $0] } ?? [name])
        }
        pending.removeAll()
        for names in copies.sorted(by: { $0[0] < $1[0] }) { backUp(names) }
    }

    /// Keeps compressed copies of keys that belong together, all of them or none. A set that has grown too big keeps
    /// its last copy, which is older but whole; with sync on it keeps none, as GitHub has the newest one.
    private func backUp(_ names: [String]) {
        if !copied(names), SublingStorage.isConnected(profile: profile, secrets: secrets) {
            for name in names { defaults.removeObject(forKey: backupKey(name)) }
        }
    }

    private func copied(_ names: [String]) -> Bool {
        var packed: [String: Data] = [:]
        for name in names {
            guard let value = memory[name] else { continue }
            guard let data = try? (Data(value.utf8) as NSData).compressed(using: .zlib) as Data, data.count <= SublingStorage.backupLimit else { return false }
            packed[backupKey(name)] = data
        }
        let others = defaults.dictionaryRepresentation().reduce(0) { sum, entry in
            entry.key.hasPrefix("harbor.p.") && entry.key.contains(".subling.") && packed[entry.key] == nil ? sum + ((entry.value as? Data)?.count ?? 0) : sum
        }
        guard others + packed.values.reduce(0, { $0 + $1.count }) <= SublingStorage.backupBudget else { return false }
        for (key, data) in packed { defaults.set(data, forKey: key) }
        return true
    }
}
