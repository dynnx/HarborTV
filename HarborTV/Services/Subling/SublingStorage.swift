import Foundation

/// Subling's storage for one profile: one file per key. tvOS may clear an app's files while it is not running and
/// keeps only its preferences, so what cannot be fetched again (word lists, cards, settings) is also kept there,
/// compressed. Word lists and translations that were downloaded live in the files alone.
final class SublingStorage {
    private let profile: String
    private let directory: URL
    private var memory: [String: String] = [:]
    private var pending: [String: String] = [:]
    private let defaults = UserDefaults.standard
    /// The system ends an app whose preferences pass 1 MB, so each copy kept there has a limit.
    static let backupLimit = 120_000

    init(profile: String, directory: URL? = nil) {
        self.profile = profile
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("harbor-subling", isDirectory: true).appendingPathComponent(profile, isDirectory: true)
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    private func name(_ area: String, _ key: String) -> String { "\(area).\(key)" }

    private func file(_ name: String) -> URL {
        let safe = name.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))) ?? name
        return directory.appendingPathComponent(String(safe.prefix(240)))
    }

    private func backupKey(_ name: String) -> String { "harbor.p.\(profile).subling.\(name)" }

    static func isIrreplaceable(_ name: String) -> Bool {
        name == "sync.settings" || name == "local.deck" || name.hasPrefix("local.w:") || name.hasPrefix("local.wt:")
    }

    func load(_ area: String, _ key: String) -> String? {
        let name = name(area, key)
        if let hit = memory[name] { return hit }
        var value = (try? Data(contentsOf: file(name))).flatMap { String(data: $0, encoding: .utf8) }
        if value == nil, SublingStorage.isIrreplaceable(name), let packed = defaults.data(forKey: backupKey(name)),
           let data = try? (packed as NSData).decompressed(using: .zlib) as Data {
            value = String(data: data, encoding: .utf8)
        }
        if let value { memory[name] = value }
        return value
    }

    func save(_ area: String, _ key: String, _ value: String) {
        let name = name(area, key)
        memory[name] = value
        pending[name] = value
    }

    func remove(_ area: String, _ key: String) {
        let name = name(area, key)
        memory[name] = nil
        pending[name] = nil
        try? FileManager.default.removeItem(at: file(name))
        defaults.removeObject(forKey: backupKey(name))
    }

    func keys(_ area: String) -> [String] {
        flush()
        let prefix = area + "."
        var names = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.compactMap(\.removingPercentEncoding) ?? [])
        names.formUnion(memory.keys)
        return names.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    /// Writes what changed since the last call.
    func flush() {
        for (name, value) in pending {
            let data = Data(value.utf8)
            try? data.write(to: file(name), options: .atomic)
            guard SublingStorage.isIrreplaceable(name) else { continue }
            if let packed = try? (data as NSData).compressed(using: .zlib) as Data, packed.count <= SublingStorage.backupLimit {
                defaults.set(packed, forKey: backupKey(name))
            }
        }
        pending.removeAll()
    }
}
