import Foundation

extension LibraryStore {
    // MARK: Record plumbing

    private func newRecord(for item: MediaItem, removed: Bool, temp: Bool, now: String) -> StremioLibraryItem {
        StremioLibraryItem(id: recordID(for: item), type: StremioLibraryIDs.libraryType(for: item.type),
                           name: item.title.trimmingCharacters(in: .whitespaces), poster: item.poster?.absoluteString,
                           background: item.backdrop?.absoluteString, removed: removed, temp: temp, now: now)
    }

    /// Stores a record, marks what has to reach the account and schedules the push.
    /// `delay` is short for explicit actions and long for the steady stream of progress saves.
    private func commit(_ record: StremioLibraryItem, flags: StremioDirtyFlags, delay: TimeInterval) {
        let isNew = mirror.items.updateValue(record, forKey: record.id) == nil
        if StremioLibraryIDs.isCloudEligible(record.id) {
            mirror.dirty[record.id, default: []].formUnion(flags)
            schedulePush(after: delay)
        }
        // A new record can take the place of one the trackers had under another id.
        changed(isNew ? nil : record.id)
    }

    // MARK: Bookmarks

    func add(_ item: MediaItem) {
        let now = StremioDate.string()
        var record = ownRecord(for: item) ?? newRecord(for: item, removed: false, temp: false, now: now)
        guard !record.name.isEmpty else { return }
        record.removed = false
        record.temp = false
        record.mtime = now
        if record.poster == nil { record.poster = item.poster?.absoluteString }
        mirror.declined?[record.id] = nil
        commit(record, flags: [.state, .membership], delay: 1.5)
    }

    /// Removes the bookmark but keeps playback and history, like a title watched without saving it.
    func remove(_ item: MediaItem) {
        let id = recordID(for: item)
        guard shown.items[id]?.removed == false else { return }
        mirror.declined = (mirror.declined ?? [:]).merging([id: Date().timeIntervalSince1970 * 1000]) { $1 }
        // Only on a tracker's list: there is nothing to take off here.
        guard var record = mirror.items[id], !record.removed else { changed(id); return }
        record.removed = true
        record.temp = true
        record.mtime = StremioDate.string()
        commit(record, flags: [.state, .membership], delay: 1.5)
    }

    /// Returns whether the title is in the library afterwards.
    @discardableResult
    func toggle(_ item: MediaItem) -> Bool {
        if isInLibrary(item) { remove(item); return false }
        add(item)
        return true
    }

    // MARK: Episode lists and the watched bitfield

    /// Tells the store a series' episode list (call when a detail page has loaded it). This decodes the account's
    /// watched bitfield against the list, folds in ticks made before the list was known, and enables "up next".
    func registerEpisodes(for item: MediaItem, episodes: [Episode]) {
        guard !episodes.isEmpty else { return }
        let id = recordID(for: item)
        let videos = StremioWatchedBitfield.canonicalOrder(episodes.map { episode in
            var ref = StremioVideoRef(episode)
            ref.id = StremioLibraryIDs.videoID(recordID: id, episode: episode)
            return ref
        })
        let listChanged = mirror.videos[id] != videos
        mirror.videos[id] = videos

        let record = mirror.items[id]
        let before = mirror.watched[id] ?? []
        let server = StremioWatchedBitfield.decode(record?.state.watched, videos: videos)
        var merged = server
        if record?.state.watched == nil { merged.formUnion(before) }
        merged.formUnion(mirror.pendingWatched[id] ?? [])
        merged.subtract(mirror.pendingUnwatched[id] ?? [])
        merged.formIntersection(Set(videos.map(\.id)))
        mirror.pendingWatched[id] = nil
        mirror.pendingUnwatched[id] = nil
        mirror.watched[id] = merged.isEmpty ? nil : merged

        if var record, merged != server, let field = StremioWatchedBitfield.encode(merged, videos: videos) {
            record.state.watched = field
            record.mtime = StremioDate.string()
            commit(record, flags: [.state, .watched], delay: 1.5)
        } else if listChanged || merged != before {
            changed(id)
        }
    }

    /// Updates the watched set of a series and, when its video list is known, the bitfield of `record`.
    /// Returns true when the bitfield changed.
    private func setVideoWatched(_ video: String, _ watched: Bool, in record: inout StremioLibraryItem) -> Bool {
        let id = record.id
        var set = mirror.watched[id] ?? []
        if watched { set.insert(video) } else { set.remove(video) }
        mirror.watched[id] = set.isEmpty ? nil : set
        noteCleared(video, !watched)
        guard let videos = mirror.videos[id], videos.contains(where: { $0.id == video }) else {
            if watched {
                mirror.pendingWatched[id, default: []].insert(video)
                mirror.pendingUnwatched[id]?.remove(video)
            } else {
                mirror.pendingUnwatched[id, default: []].insert(video)
                mirror.pendingWatched[id]?.remove(video)
            }
            return false
        }
        guard let field = StremioWatchedBitfield.encode(set, videos: videos), field != record.state.watched else { return false }
        record.state.watched = field
        return true
    }

    /// Remembers when a title or an episode was set to not watched, so that a tracker's older play doesn't tick it again.
    private func noteCleared(_ id: String, _ cleared: Bool) {
        if cleared { mirror.unticked = (mirror.unticked ?? [:]).merging([id: Date().timeIntervalSince1970 * 1000]) { $1 } } else { mirror.unticked?[id] = nil }
    }

    /// Marks a movie (or a whole title, `episode` nil) or one episode watched or unwatched.
    func markWatched(item: MediaItem, episode: Episode?, watched: Bool) {
        // An anime episode ticked by hand goes to the connected anime lists right away (they never lower progress).
        if watched, episode != nil, let target = AnimeListTarget(item: item, episode: episode) {
            let settings = AppSettings.shared
            let toAniList = AniListService.shared.isConnected && settings[.aniListSyncEnabled]
            let toMAL = MALService.shared.isConnected && settings[.malSyncEnabled]
            if toAniList || toMAL {
                Task {
                    if toAniList { await AniListService.shared.markWatched(target) }
                    if toMAL { await MALService.shared.markWatched(target) }
                }
            }
        }
        let now = StremioDate.string()
        // Recording watched state does not create a bookmark: a new record is a temp one.
        var record = ownRecord(for: item) ?? newRecord(for: item, removed: false, temp: true, now: now)
        guard !record.name.isEmpty else { return }
        if record.removed { record.temp = true }
        var flags: StremioDirtyFlags = [.state]

        if let episode {
            let video = StremioLibraryIDs.videoID(recordID: record.id, episode: episode)
            if setVideoWatched(video, watched, in: &record) { flags.insert(.watched) }
            if watched {
                // Move the checkpoint to this episode when it is at or past the current one, so "up next" follows it.
                let order = mirror.videos[record.id]?.map(\.id) ?? []
                let currentIndex = record.state.videoID.flatMap { order.firstIndex(of: $0) }
                let newIndex = order.firstIndex(of: video)
                let advances = record.state.videoID == nil || record.state.videoID == video
                    || (currentIndex != nil && newIndex != nil && newIndex! >= currentIndex!)
                if advances {
                    if record.state.videoID != video {
                        record.state.videoID = video
                        record.state.timeOffset = 0
                        record.state.timeWatched = 0
                        record.state.duration = 0
                    }
                    record.state.flaggedWatched = 1
                    record.state.lastWatched = now
                    mirror.dismissed[record.id] = nil
                }
            } else if record.state.videoID == video {
                record.state.flaggedWatched = 0
                record.state.timeOffset = 0
                mirror.resume[video] = nil
            }
            if !watched { mirror.resume[video] = nil }
        } else {
            noteCleared(record.id, !watched)
            record.state.flaggedWatched = watched ? 1 : 0
            record.state.timesWatched = watched ? max(1, record.state.timesWatched) : 0
            record.state.lastWatched = now
            if !watched {
                record.state.timeOffset = 0
                mirror.resume[record.id] = nil
            }
            if item.type.isEpisodic, let videos = mirror.videos[record.id] {
                let all = Set(videos.filter { $0.isReleased }.map(\.id))
                mirror.watched[record.id] = watched ? all : nil
                if let field = StremioWatchedBitfield.encode(watched ? all : [], videos: videos), field != record.state.watched {
                    record.state.watched = field
                    flags.insert(.watched)
                }
            }
        }
        record.mtime = now
        commit(record, flags: flags, delay: 1.5)
    }

    // MARK: Progress

    /// Records playback progress (seconds). Call it periodically while playing, on pause, and with `isFinal` when playback stops.
    /// `episodes`, when the player has them, lets a finished finale clear its resume point and keeps "up next" working.
    func saveProgress(item: MediaItem, episode: Episode?, position: Double, duration: Double,
                      isFinal: Bool = false, episodes: [Episode] = []) {
        guard position >= Self.minimumResumeSeconds, duration >= Self.stubDurationSeconds else { return }
        if !episodes.isEmpty, mirror.videos[recordID(for: item)] == nil { registerEpisodes(for: item, episodes: episodes) }

        let now = StremioDate.string()
        let base = ownRecord(for: item)
        let isAnime = item.type == .anime || item.isAnimeID
        let baseName = base?.name.trimmingCharacters(in: .whitespaces) ?? ""
        let itemName = item.title.trimmingCharacters(in: .whitespaces)
        let name = isAnime ? (baseName.isEmpty ? itemName : baseName) : (itemName.isEmpty ? baseName : itemName)
        guard !name.isEmpty else { return }

        var record = base ?? newRecord(for: item, removed: true, temp: true, now: now)
        let previous = base?.state ?? StremioLibraryState()
        let offset = Int64(position * 1000), length = Int64(duration * 1000)
        let ratio = position / max(1, duration)
        let threshold = watchedThreshold(isAnime: isAnime)
        let isSeries = item.type.isEpisodic || episode != nil
        let video = StremioLibraryIDs.videoID(recordID: record.id, episode: episode)

        let videoChanged = previous.videoID != nil && previous.videoID != video
        // A movie that suddenly got much shorter is a different (broken or sample) file, not a completed viewing.
        let durationShrunk = episode == nil && previous.duration > 0 && Double(length) < Double(previous.duration) * 0.7
        let nowFlagged = ratio >= threshold && !durationShrunk
        let meaningfulResume = !durationShrunk && offset >= 45_000 && ratio < threshold
        let previousFlag = videoChanged || meaningfulResume ? 0 : previous.flaggedWatched
        let finaleDone = isFinal && nowFlagged && isSeries && episode.map { Self.isFinale($0, among: episodes) } == true

        var state = previous
        state.lastWatched = now
        state.timeWatched = offset
        state.timeOffset = finaleDone ? 0 : offset
        state.overallTimeWatched = previous.overallTimeWatched + (videoChanged ? previous.timeWatched : 0)
        state.timesWatched = nowFlagged && previousFlag == 0 ? previous.timesWatched + 1 : previous.timesWatched
        state.flaggedWatched = nowFlagged ? 1 : previousFlag
        state.duration = length
        state.videoID = video
        record.state = state
        record.name = name
        if let poster = item.poster?.absoluteString { record.poster = poster }
        if record.background == nil { record.background = item.backdrop?.absoluteString }

        // Progress alone never bookmarks: an unbookmarked title stays a removed temp record.
        if record.temp, state.timesWatched == 0 { record.removed = true }
        if record.removed { record.temp = true }
        record.mtime = now

        var flags: StremioDirtyFlags = [.state]
        if nowFlagged, episode != nil, setVideoWatched(video, true, in: &record) { flags.insert(.watched) }
        mirror.resume[video] = finaleDone ? nil : StremioResumePoint(position: position, duration: duration, at: Date().timeIntervalSince1970)
        trimResume()
        mirror.dismissed[record.id] = nil
        commit(record, flags: flags, delay: isFinal ? 1.5 : 30)
    }

    private static func isFinale(_ episode: Episode, among episodes: [Episode]) -> Bool {
        let regular = episodes.filter { $0.season >= 1 }
        guard regular.contains(where: { $0.season == episode.season && $0.number == episode.number }) else { return false }
        func key(_ e: Episode) -> Int { e.season * 100_000 + e.number }
        return key(episode) >= (regular.map(key).max() ?? 0)
    }

    func trimResume() {
        guard mirror.resume.count > Self.resumeLimit else { return }
        let oldest = mirror.resume.sorted { $0.value.at < $1.value.at }.prefix(mirror.resume.count - Self.resumeLimit)
        for (key, _) in oldest { mirror.resume[key] = nil }
    }

    // MARK: From a linked iPhone

    /// Where a title was left on another device. `next`: the video is up next and hasn't been started.
    func adoptProgress(_ item: MediaItem, video: String, position: Double, duration: Double, next: Bool) {
        let now = StremioDate.string()
        var record = ownRecord(for: item) ?? newRecord(for: item, removed: true, temp: true, now: now)
        guard !record.name.isEmpty else { return }
        if record.state.videoID != video { record.state.timeWatched = 0 }
        record.state.videoID = video
        record.state.timeOffset = next ? 0 : Int64(position * 1000)
        record.state.duration = next ? 0 : Int64(duration * 1000)
        record.state.flaggedWatched = 0
        record.state.lastWatched = now
        if record.removed { record.temp = true }
        record.mtime = now
        mirror.resume[video] = next ? nil : StremioResumePoint(position: position, duration: duration, at: Date().timeIntervalSince1970)
        trimResume()
        mirror.dismissed[record.id] = nil
        commit(record, flags: [.state], delay: 1.5)
    }

    // MARK: Continue Watching and history

    /// Hides a title from Continue Watching until it is played again; the saved position is cleared, as upstream does.
    func dismissFromContinueWatching(_ entry: ContinueWatchingEntry) {
        dismissFromContinueWatching(item: entry.item)
    }

    func dismissFromContinueWatching(item: MediaItem) {
        guard let seen = record(for: item) else { return }
        mirror.dismissed[seen.id] = Date().timeIntervalSince1970 * 1000
        mirror.resume[seen.state.videoID ?? seen.id] = nil
        guard var record = mirror.items[seen.id], record.state.timeOffset > 0 else { changed(seen.id); return }
        mirror.resume[record.state.videoID ?? record.id] = nil
        record.state.timeOffset = 0
        record.mtime = StremioDate.string()
        commit(record, flags: [.state], delay: 1.5)
    }

    /// Clears a title's playback and watched state together (Stremio stores history on the title). Bookmark membership is kept.
    func clearHistory(for item: MediaItem) {
        guard let id = record(for: item)?.id else { return }
        let prefix = id + ":"
        for key in mirror.resume.keys where key == id || key.hasPrefix(prefix) { mirror.resume[key] = nil }
        mirror.watched[id] = nil
        mirror.pendingWatched[id] = nil
        mirror.pendingUnwatched[id] = nil
        mirror.dismissed[id] = nil
        noteCleared(id, true)
        guard var record = mirror.items[id] else { changed(id); return }
        var state = record.state
        state.timeOffset = 0
        state.timeWatched = 0
        state.overallTimeWatched = 0
        state.flaggedWatched = 0
        state.timesWatched = 0
        state.watched = nil
        state.lastWatched = nil
        state.videoID = nil
        record.state = state
        record.mtime = StremioDate.string()
        commit(record, flags: [.state, .watched], delay: 1.5)
    }
}
