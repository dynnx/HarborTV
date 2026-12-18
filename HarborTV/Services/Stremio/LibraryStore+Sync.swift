import Foundation

extension LibraryStore {
    /// How long an unchanged `datastoreMeta` signature is trusted before the records are fetched again anyway.
    static let forcedRefetchInterval: TimeInterval = 300

    // MARK: Pull

    /// Pulls the account's library. Cheap when nothing changed: only `datastoreMeta` is asked.
    func refresh(force: Bool = false) async {
        guard let authKey = StremioAccount.shared.authKey, !isPulling else { return }
        let token = generation
        isPulling = true
        isSyncing = true
        defer {
            isPulling = false
            isSyncing = isPushing
        }
        do {
            let meta = try await StremioAPI.datastoreMeta(authKey: authKey)
            guard token == generation else { return }
            let signature = meta.map { "\($0.id):\($0.modified)" }.sorted().joined(separator: "|")
            if !force, signature == lastSignature, Date().timeIntervalSince(lastPull) < Self.forcedRefetchInterval { return }
            let remote = meta.isEmpty ? [] : try await StremioAPI.datastoreGet(authKey: authKey, ids: meta.map(\.id), all: true)
            guard token == generation, StremioAccount.shared.authKey == authKey else { return }
            merge(remote)
            lastSignature = signature
            lastPull = Date()
            lastSyncError = nil
        } catch {
            if token == generation { lastSyncError = error.localizedDescription }
        }
    }

    private func merge(_ remote: [StremioLibraryItem]) {
        var didChange = false
        let remoteIDs = Set(remote.map(\.id))
        for record in remote {
            // A local change that has not been pushed yet is newer than anything the account holds for this record.
            if mirror.dirty[record.id] != nil { continue }
            if mirror.items[record.id] != record {
                mirror.items[record.id] = record
                didChange = true
                if record.state.watched != nil, let videos = mirror.videos[record.id] {
                    var watched = StremioWatchedBitfield.decode(record.state.watched, videos: videos)
                    watched.formUnion(mirror.pendingWatched[record.id] ?? [])
                    watched.subtract(mirror.pendingUnwatched[record.id] ?? [])
                    mirror.watched[record.id] = watched.isEmpty ? nil : watched
                }
            }
            if adoptResume(from: record) { didChange = true }
        }
        if mirror.adoptLocal {
            mirror.adoptLocal = false
            for id in mirror.items.keys where !remoteIDs.contains(id) && StremioLibraryIDs.isCloudEligible(id) {
                mirror.dirty[id] = .all
            }
            didChange = true
        }
        if didChange { changed() }
        if !mirror.dirty.isEmpty { schedulePush(after: 1.5) }
    }

    /// Shows what Trakt and Simkl know now, after they were asked. Nothing is pushed or saved for it.
    func applyTrackers() { changed() }

    /// The account's position replaces the device's when it was written later (another device played further).
    private func adoptResume(from record: StremioLibraryItem) -> Bool {
        let state = record.state
        guard state.timeOffset > 0 else { return false }
        let key = state.videoID ?? record.id
        let at = (state.lastWatchedDate ?? record.modified ?? .distantPast).timeIntervalSince1970
        if let local = mirror.resume[key], local.at >= at { return false }
        mirror.resume[key] = StremioResumePoint(position: Double(state.timeOffset) / 1000, duration: Double(state.duration) / 1000, at: at)
        return true
    }

    // MARK: Push

    /// Schedules a push no later than `delay` seconds from now; an earlier pending push is kept.
    func schedulePush(after delay: TimeInterval) {
        guard StremioAccount.shared.isSignedIn else { return }
        let deadline = Date().addingTimeInterval(delay)
        if pushTask != nil, pushDeadline <= deadline { return }
        pushTask?.cancel()
        pushDeadline = deadline
        pushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.pushTask = nil
            self.pushDeadline = .distantFuture
            await self.push()
        }
    }

    /// Writes pending changes to the account and the disk cache now (call when the player closes).
    func flush() async {
        pushTask?.cancel()
        pushTask = nil
        pushDeadline = .distantFuture
        await push()
        saveNow()
    }

    private func push() async {
        guard let authKey = StremioAccount.shared.authKey else { return }
        if isPushing { schedulePush(after: 2); return }
        let ids = mirror.dirty.keys.filter { StremioLibraryIDs.isCloudEligible($0) && mirror.items[$0] != nil }
        for id in mirror.dirty.keys where !ids.contains(id) { mirror.dirty[id] = nil }
        guard !ids.isEmpty else { return }
        let token = generation
        let flags = mirror.dirty
        isPushing = true
        isSyncing = true
        defer {
            isPushing = false
            isSyncing = isPulling
        }

        // A progress save must not undo a bookmark change or episode ticks made on another device meanwhile:
        // membership and the bitfield come from the live record unless they were changed here.
        // If the account cannot be read, the local snapshot is sent as it is.
        let live = (try? await StremioAPI.datastoreGet(authKey: authKey, ids: Array(ids), all: false)) ?? []
        guard token == generation, StremioAccount.shared.authKey == authKey else { return }
        let liveByID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var sent: [String: StremioLibraryItem] = [:]
        var adopted = false
        for id in ids {
            guard var record = mirror.items[id] else { continue }
            let changedHere = flags[id] ?? .all
            if let remote = liveByID[id] {
                if !changedHere.contains(.membership) {
                    record.removed = remote.removed
                    record.temp = remote.removed ? true : remote.temp
                }
                if !changedHere.contains(.watched) { record.state.watched = remote.state.watched }
                if record.ctime == nil { record.ctime = remote.ctime }
                if mirror.items[id] != record { adopted = true }
                mirror.items[id] = record
            }
            sent[id] = record
        }
        if adopted { changed() }
        do {
            try await StremioAPI.datastorePut(authKey: authKey, changes: Array(sent.values))
            guard token == generation else { return }
            var again = false
            for (id, record) in sent {
                // Changed again while the request was in flight: keep it dirty for the next push.
                if mirror.items[id] == record, mirror.dirty[id] == flags[id] { mirror.dirty[id] = nil } else { again = true }
            }
            lastSignature = nil
            lastSyncError = nil
            scheduleSave()
            if again { schedulePush(after: 2) }
        } catch {
            guard token == generation else { return }
            lastSyncError = error.localizedDescription
            scheduleSave()
            schedulePush(after: 60)
        }
    }
}
