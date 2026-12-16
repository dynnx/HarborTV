import Foundation
import Observation

/// A named list the viewer made. Titles are stored whole, so a list draws without any lookup.
struct CustomList: Codable, Hashable, Identifiable {
    var id: String = UUID().uuidString.lowercased()
    var name: String
    /// Most recently added first.
    var items: [MediaItem] = []
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    func contains(_ item: MediaItem) -> Bool { items.contains { CustomList.same($0, item) } }

    /// The same title under any of its ids (a TMDB row may carry "tmdb:603" where the detail page has "tt0133093").
    static func same(_ a: MediaItem, _ b: MediaItem) -> Bool {
        if a.id == b.id { return true }
        if let x = a.imdbID, let y = b.imdbID { return x == y }
        if let x = a.tmdbID, let y = b.tmdbID { return x == y && (a.type == .movie) == (b.type == .movie) }
        return false
    }
}

/// The active profile's custom lists, kept per profile in UserDefaults (with a copy in the data cache);
/// lists are small, so every change is written at once.
@MainActor
@Observable
final class CustomListsStore {
    static let shared = CustomListsStore()
    static let defaultName = "New list"

    /// Most recently created first.
    private(set) var lists: [CustomList] = []
    @ObservationIgnored private var file = ""

    private init() {
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        reload()
    }

    /// UserDefaults survives tvOS clearing the Caches folder (the data cache does not), so it is the source of truth;
    /// the data-cache file is kept as a second copy and as the place lists made before this change are read from.
    private var defaultsKey: String { "customLists.\(file)" }

    private func reload() {
        file = AppSettings.shared.profileFile("custom-lists.json")
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let stored = try? JSONDecoder().decode([CustomList].self, from: data) {
            lists = stored
        } else {
            lists = DiskCache.data.load([CustomList].self, file) ?? []
            if !lists.isEmpty { save() }
        }
    }

    private func save() {
        guard !file.isEmpty else { return }
        DiskCache.data.save(file, lists)
        // tvOS allows an app well under 1 MB of defaults: synopses are dropped when the lists grow large.
        var data = try? JSONEncoder().encode(lists)
        if let size = data?.count, size > 350_000 {
            let slim = lists.map { list -> CustomList in
                var copy = list
                copy.items = list.items.map { var item = $0; item.overview = nil; return item }
                return copy
            }
            data = try? JSONEncoder().encode(slim)
        }
        if let data, data.count < 700_000 { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }

    private func update(_ listID: String, _ change: (inout CustomList) -> Void) {
        guard let index = lists.firstIndex(where: { $0.id == listID }) else { return }
        change(&lists[index])
        lists[index].updatedAt = Date()
        save()
    }

    // MARK: Queries

    func list(_ id: String) -> CustomList? { lists.first { $0.id == id } }
    func contains(_ item: MediaItem, in listID: String) -> Bool { list(listID)?.contains(item) ?? false }
    func lists(containing item: MediaItem) -> [CustomList] { lists.filter { $0.contains(item) } }

    /// A name that is not taken yet ("Favourites", "Favourites 2" …). Blank input becomes "New list".
    func availableName(_ raw: String, excluding listID: String? = nil) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? Self.defaultName : trimmed
        let taken = Set(lists.filter { $0.id != listID }.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    // MARK: Lists

    @discardableResult
    func create(name: String, adding item: MediaItem? = nil) -> CustomList {
        var list = CustomList(name: availableName(name))
        if let item { list.items.append(Self.stored(item)) }
        lists.insert(list, at: 0)
        save()
        return list
    }

    /// A blank name keeps the current one.
    func rename(_ listID: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let final = availableName(trimmed, excluding: listID)
        update(listID) { $0.name = final }
    }

    func delete(_ listID: String) {
        guard lists.contains(where: { $0.id == listID }) else { return }
        lists.removeAll { $0.id == listID }
        save()
    }

    /// A list as a linked iPhone has it, or nil when it was deleted there.
    func adopt(_ listID: String, _ change: CustomList?) {
        guard change != list(listID) else { return }
        if let index = lists.firstIndex(where: { $0.id == listID }) {
            if let change { lists[index] = change } else { lists.remove(at: index) }
        } else if let change { lists.insert(change, at: 0) }
        save()
    }

    // MARK: Titles

    /// A Top 10 position belongs to the row the card came from, not to the title.
    private static func stored(_ item: MediaItem) -> MediaItem {
        var copy = item
        copy.rank = nil
        return copy
    }

    func add(_ item: MediaItem, to listID: String) {
        update(listID) { list in
            guard !list.contains(item) else { return }
            list.items.insert(Self.stored(item), at: 0)
        }
    }

    func remove(_ item: MediaItem, from listID: String) {
        update(listID) { list in list.items.removeAll { CustomList.same($0, item) } }
    }

    /// Adds the title when it is missing and removes it otherwise. True when it ended up in the list.
    @discardableResult
    func toggle(_ item: MediaItem, in listID: String) -> Bool {
        if contains(item, in: listID) {
            remove(item, from: listID)
            return false
        }
        add(item, to: listID)
        return true
    }
}
