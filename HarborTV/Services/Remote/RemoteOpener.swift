import Foundation

/// Starts a title an iPhone asked for, with this Apple TV's own addons, profile and automatic source choice.
@MainActor
final class RemoteOpener {
    static let shared = RemoteOpener()
    private var task: Task<Void, Never>?
    private var generation = 0

    private init() {}

    func open(type: MediaType, id: String, title: String, poster: String?, videoID: String?, position: Double?) {
        task?.cancel()
        generation += 1
        let run = generation
        PlaybackMonitor.shared.setOpening(title: title, poster: poster)
        RemoteOverlay.shared.showOpening(title: title, poster: poster.flatMap(URL.init(string:)))
        task = Task { [weak self] in
            let outcome = await Self.prepare(type: type, id: id, title: title, poster: poster, videoID: videoID, position: position)
            guard let self, self.generation == run, !Task.isCancelled else { return }
            RemoteOverlay.shared.hideOpening()
            switch outcome {
            case .success(let request):
                PlaybackMonitor.shared.finishOpening(error: nil)
                // The viewer may have been sent back to "Who's watching?" while the stream was being found.
                guard AppGates.isPastGates else { return }
                MangaReaderWindow.shared.close()
                PlayerPresenter.shared.play(request)
            case .failure(let reason):
                PlaybackMonitor.shared.finishOpening(error: reason.message)
                RemoteOverlay.shared.show(notice: reason.message)
            }
        }
    }

    /// Gives up on the title being looked for.
    func cancel() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        generation += 1
        RemoteOverlay.shared.hideOpening()
        PlaybackMonitor.shared.finishOpening(error: nil)
    }

    /// Tunes to this TV's own channel of that name; the iPhone never sends a stream address. Returns what went wrong.
    func openChannel(name: String, guideID: String?) -> String? {
        guard AppGates.visibleRooms.contains(.live) else { return "Live TV is off on the Apple TV." }
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let wanted = plain(name)
        let named = IPTVStore.shared.channels.filter { plain($0.name) == wanted }
        guard let channel = named.first(where: { guideID != nil && $0.tvgID == guideID }) ?? named.first else {
            return "“\(name)” isn't in Live TV on the Apple TV. Add the same playlist there first."
        }
        cancel()
        MangaReaderWindow.shared.close()
        return LivePlaybackCoordinator.play(channel) ? nil : "“\(name)” couldn't be opened on the Apple TV."
    }

    /// Opens a manga chapter in the reader.
    func open(_ manga: RemoteManga.Item) {
        task?.cancel()
        generation += 1
        let run = generation, profile = AppSettings.shared.activeProfileID
        PlaybackMonitor.shared.setOpening(title: manga.title, poster: PlaybackMonitor.publicArtwork(manga.cover))
        RemoteOverlay.shared.showOpening(title: manga.title, poster: manga.cover)
        task = Task { [weak self] in
            let outcome = await RemoteManga.session(for: manga)
            guard let self, self.generation == run, !Task.isCancelled else { return }
            RemoteOverlay.shared.hideOpening()
            switch outcome {
            case .success(let session):
                PlaybackMonitor.shared.finishOpening(error: nil)
                guard AppGates.isPastGates, AppSettings.shared.activeProfileID == profile else { return }
                _ = PlaybackMonitor.shared.perform("stop", value: nil, id: nil)
                MangaReaderWindow.shared.close()
                MangaReaderWindow.shared.open(session)
            case .failure(let reason):
                PlaybackMonitor.shared.finishOpening(error: reason.message)
                RemoteOverlay.shared.show(notice: reason.message)
            }
        }
    }

    struct Reason: Error { var message: String }

    private static func prepare(type: MediaType, id: String, title: String, poster: String?, videoID: String?,
                                position: Double?) async -> Result<PlaybackRequest, Reason> {
        let profile = AppSettings.shared.activeProfileID
        var item = MediaItem(id: id, type: type, title: title, poster: poster.flatMap(URL.init(string:)))
        var episodes: [Episode] = []
        var known = false
        if item.isAnimeID {
            if let detail = try? await AnimeService.detail(for: item) {
                item = detail.item
                item.id = "kitsu:\(detail.kitsuID)"
                item.kitsuID = detail.kitsuID
                item.type = detail.isMovie ? .movie : .anime
                episodes = detail.isMovie ? [] : detail.episodes
                known = true
            }
        } else {
            if let detail = try? await MetadataService.detail(for: item) {
                item = detail.item
                known = true
            }
            if item.type.isEpisodic { episodes = await PlayEngine.episodes(for: item) }
        }
        // A kid profile only gets titles whose rating could be looked up and fits.
        guard known || !ParentalGate.isActive, ParentalGate.allows(item) else {
            return .failure(Reason(message: "“\(title)” is not available for this profile."))
        }

        var episode: Episode?
        if item.type.isEpisodic {
            if let videoID {
                episode = episodes.first { $0.id == videoID } ?? match(videoID, in: episodes) ?? named(videoID)
            } else if item.type == .anime {
                episode = AnimeLibraryBridge.pick(item: item, episodes: episodes)?.episode
            } else {
                episode = PlayEngine.startEpisode(for: item, in: episodes)
            }
            guard episode != nil else { return .failure(Reason(message: "No episodes were found for “\(title)”.")) }
        }
        guard !Task.isCancelled else { return .failure(Reason(message: "Cancelled")) }
        guard let request = await PlayEngine.autoRequest(item: item, episode: episode, episodes: episodes, preferServer: true, startAt: position) else {
            return .failure(Reason(message: "No source for “\(title)” could be started automatically."))
        }
        guard AppSettings.shared.activeProfileID == profile else { return .failure(Reason(message: "The profile changed.")) }
        return .success(request)
    }

    /// Season and episode at the end of a video id: "tt123:2:5", or "kitsu:1:5" for anime, which has no season.
    private static func numbers(_ id: String) -> (season: Int, number: Int)? {
        let parts = id.split(separator: ":").map(String.init)
        guard parts.count >= 3, let number = Int(parts[parts.count - 1]) else { return nil }
        if ["kitsu", "mal", "anilist", "anidb"].contains(parts[0]), parts.count == 3 { return (1, number) }
        return Int(parts[parts.count - 2]).map { ($0, number) }
    }

    /// The same episode under another id scheme. Anime ids name one entry each, so those have to match exactly.
    private static func match(_ id: String, in episodes: [Episode]) -> Episode? {
        guard !id.hasPrefix("kitsu:"), !id.hasPrefix("mal:"), let (season, number) = numbers(id) else { return nil }
        return episodes.first { $0.season == season && $0.number == number }
    }

    /// An episode the metadata does not list but the iPhone knows by its id.
    private static func named(_ id: String) -> Episode? {
        numbers(id).map { Episode(id: id, title: "Episode \($0.number)", season: $0.season, number: $0.number) }
    }
}
