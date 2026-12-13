import Foundation
import Observation

/// The viewer's own music: liked songs, recently played and playlists built on this Apple TV.
/// Kept per profile in the Caches folder (tvOS offers no durable storage and the lists outgrow UserDefaults).
@MainActor
@Observable
final class MusicLibraryStore {
    static let shared = MusicLibraryStore()

    static let recentsLimit = 50
    static let likedLimit = 1000
    static let playlistTrackLimit = 1000

    private(set) var liked: [MusicTrack] = []
    private(set) var recents: [MusicTrack] = []
    private(set) var playlists: [MusicUserPlaylist] = []
    private(set) var recentSearches: [String] = []

    private struct Snapshot: Codable {
        var liked: [MusicTrack] = []
        var recents: [MusicTrack] = []
        var playlists: [MusicUserPlaylist] = []
        var recentSearches: [String]? = nil
    }

    @ObservationIgnored private var likedKeys: Set<String> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private init() {
        load()
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.load() }
        }
    }

    private var file: String { AppSettings.shared.profileFile("music-library.json") }

    private func load() {
        saveTask?.cancel()
        let snapshot = DiskCache.data.load(Snapshot.self, file) ?? Snapshot()
        liked = snapshot.liked
        recents = snapshot.recents
        playlists = snapshot.playlists
        recentSearches = snapshot.recentSearches ?? []
        likedKeys = Set(liked.flatMap(Self.keys))
    }

    private func changed() {
        likedKeys = Set(liked.flatMap(Self.keys))
        saveTask?.cancel()
        let snapshot = Snapshot(liked: liked, recents: recents, playlists: playlists, recentSearches: recentSearches)
        let file = self.file
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
            await Task.detached(priority: .utility) { DiskCache.data.save(file, snapshot) }.value
        }
    }

    /// A liked song stays liked whichever source lists it: match by source identity or by title and lead artist.
    private static func keys(_ track: MusicTrack) -> [String] { [track.sourceKey, track.songKey] }

    private static func same(_ a: MusicTrack, _ b: MusicTrack) -> Bool { a.sourceKey == b.sourceKey || a.songKey == b.songKey }

    // MARK: Likes

    func isLiked(_ track: MusicTrack) -> Bool { likedKeys.contains(track.sourceKey) || likedKeys.contains(track.songKey) }

    func toggleLike(_ track: MusicTrack) {
        if isLiked(track) {
            liked.removeAll { Self.same($0, track) }
        } else {
            liked.insert(track, at: 0)
            if liked.count > Self.likedLimit { liked.removeLast(liked.count - Self.likedLimit) }
        }
        changed()
    }

    // MARK: Recents

    func recordPlay(_ track: MusicTrack) {
        recents.removeAll { Self.same($0, track) }
        recents.insert(track, at: 0)
        if recents.count > Self.recentsLimit { recents.removeLast(recents.count - Self.recentsLimit) }
        changed()
    }

    func removeRecent(_ track: MusicTrack) {
        recents.removeAll { Self.same($0, track) }
        changed()
    }

    func clearRecents() {
        recents = []
        changed()
    }

    func recordSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        recentSearches.insert(trimmed, at: 0)
        if recentSearches.count > 8 { recentSearches.removeLast(recentSearches.count - 8) }
        changed()
    }

    // MARK: Playlists

    func playlist(_ id: String) -> MusicUserPlaylist? { playlists.first { $0.id == id } }

    @discardableResult
    func createPlaylist(named name: String, tracks: [MusicTrack] = []) -> MusicUserPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let playlist = MusicUserPlaylist(id: UUID().uuidString.lowercased(), name: trimmed.isEmpty ? "New playlist" : trimmed,
                                         createdAt: now, updatedAt: now, tracks: Array(tracks.prefix(Self.playlistTrackLimit)))
        playlists.insert(playlist, at: 0)
        changed()
        return playlist
    }

    func renamePlaylist(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update(id) { $0.name = trimmed }
    }

    func deletePlaylist(_ id: String) {
        playlists.removeAll { $0.id == id }
        changed()
    }

    /// Adds tracks the playlist does not already hold.
    func add(_ tracks: [MusicTrack], toPlaylist id: String) {
        update(id) { playlist in
            for track in tracks where !playlist.tracks.contains(where: { $0.sourceKey == track.sourceKey }) {
                if playlist.tracks.count >= Self.playlistTrackLimit { break }
                playlist.tracks.append(track)
            }
        }
    }

    func remove(_ track: MusicTrack, fromPlaylist id: String) {
        update(id) { $0.tracks.removeAll { $0.sourceKey == track.sourceKey } }
    }

    func move(_ track: MusicTrack, inPlaylist id: String, by offset: Int) {
        update(id) { playlist in
            guard let index = playlist.tracks.firstIndex(where: { $0.sourceKey == track.sourceKey }) else { return }
            let target = min(max(index + offset, 0), playlist.tracks.count - 1)
            if target != index { playlist.tracks.insert(playlist.tracks.remove(at: index), at: target) }
        }
    }

    private func update(_ id: String, _ change: (inout MusicUserPlaylist) -> Void) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&playlists[index])
        playlists[index].updatedAt = Date()
        changed()
    }
}
