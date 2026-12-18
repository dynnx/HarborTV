import Foundation

/// Installed manga, book and stream extensions as `key|ext|<id>` in the sealed file: `{"format", "id", "url", "off": true}`.
/// Every app names the formats the same way and leaves its own prefixes off the ids, so one extension has one key everywhere.
/// An address can hold a key, so they only travel sealed. Settings and passwords stay on each device. This file is the same
/// in both apps, and the desktop's `src/lib/tv-link/extension-lines.ts` makes the same keys.
enum CloudExtensions {
    static let family = "key|ext|", seanime = "seanime-manga"
    /// The formats this app runs. The others are kept for the devices that do. A video site first needs a person's yes.
    static let formats: Set<String> = [seanime, "mangayomi", "aidoku", "lnreader", "harbor-ebook", "nuvio", "seanime-stream", "seanime-torrent", "sora"]

    struct Entry: Equatable {
        var format: String, id: String, url: String
        var off = false
        /// A Sora module has no id of its own, so its address tells it apart. Seanime's ids ignore case.
        var key: String { family + CloudAddons.id(format + "\n" + (format == "sora" ? url : format == seanime ? id.lowercased() : id)) }
        var value: LinkValue {
            var value: [String: LinkValue] = ["format": .string(format), "id": .string(id), "url": .string(url)]
            if off { value["off"] = .bool(true) }
            return .object(value)
        }
        fileprivate var canTravel: Bool {
            (1...400).contains(id.utf16.count) && CloudAddons.isAddress(url) && url.lowercased().hasPrefix("http")
        }
    }

    static func entry(_ key: String, _ value: LinkValue) -> Entry? {
        guard let format = value["format"]?.string, let id = value["id"]?.string, let url = value["url"]?.string else { return nil }
        let entry = Entry(format: format, id: id, url: url, off: value["off"]?.bool == true)
        return entry.canTravel && entry.key == key ? entry : nil
    }
    static func values(_ list: [Entry]) -> [String: LinkValue] {
        Dictionary(list.filter(\.canTravel).map { ($0.key, $0.value) }) { a, _ in a }
    }
}

/// What the app's own stores do with them.
@MainActor
protocol CloudExtensionHost {
    /// Changes when someone else's profile opens.
    var owner: String { get }
    /// Nil while extensions are locked away here: nothing is sent, added or removed then.
    var entries: [CloudExtensions.Entry]? { get }
    func install(_ entry: CloudExtensions.Entry) async throws
    func remove(_ entry: CloudExtensions.Entry)
    func setOn(_ entry: CloudExtensions.Entry, _ on: Bool)
}

/// Puts in place what another device added, removed or switched. Missing ones are downloaded from their own address first.
@MainActor
final class CloudExtensionPlacer {
    private let host: CloudExtensionHost
    private var installing: Set<String> = []
    private var waiting: [String: LinkValue] = [:]
    /// One that couldn't be installed is tried again after a while, not on every look.
    private var failed: [String: Date] = [:]

    init(_ host: CloudExtensionHost) { self.host = host }

    var line: LinkLine {
        LinkLine(key: CloudExtensions.family, read: { self.host.entries.map(CloudExtensions.values) }, write: { self.apply($0) }, retry: true)
    }

    private func apply(_ changes: [String: LinkValue]) {
        guard let entries = host.entries else { return }
        let held = Dictionary(entries.map { ($0.key, $0) }) { a, _ in a }
        let owner = host.owner
        for (key, value) in changes {
            if value.isNull {
                waiting[key] = nil
                if let there = held[key] { host.remove(there) }
                continue
            }
            guard let wanted = CloudExtensions.entry(key, value), CloudExtensions.formats.contains(wanted.format) else { continue }
            if let there = held[key] {
                if there.off != wanted.off { host.setOn(there, !wanted.off) }
                continue
            }
            waiting[key] = value
            let tag = owner + key
            guard !installing.contains(tag), failed[tag].map({ Date().timeIntervalSince($0) > 600 }) ?? true else { continue }
            installing.insert(tag)
            Task {
                let failure: Error?
                do { try await host.install(wanted); failure = nil } catch { failure = error }
                installing.remove(tag)
                failed[tag] = failure == nil ? nil : Date()
                // Someone else's profile by now.
                guard host.owner == owner else { return }
                let now = waiting.removeValue(forKey: key)
                guard failure == nil, let there = host.entries?.first(where: { $0.key == key }) else {
                    failed[tag] = Date()
                    return
                }
                // It may have been removed or switched off again meanwhile.
                guard let now else { return host.remove(there) }
                let off = now["off"]?.bool == true
                if there.off != off { host.setOn(there, !off) }
            }
        }
    }
}
