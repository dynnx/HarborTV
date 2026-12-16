import Foundation
import Observation

/// Records the live channel that is playing, by pointing mpv's `stream-record` at a file.
///
/// mpv writes the packets its demuxer reads (no re-encode) into a container picked from the file
/// extension, and overwrites the file whenever a demuxer starts recording to it. A reconnect opens a new
/// demuxer, so each one gets its own file ("part 2", "part 3"…) instead of wiping what was recorded.
///
/// A recording started here follows the player. One with an end ("This show") goes on without it when the viewer
/// leaves the channel, see `LiveRecordingScheduler`. tvOS gives an app no permanent storage: the files live in
/// Caches, which the system may empty when the Apple TV runs low on space. The list of recordings is kept
/// in UserDefaults and entries whose file has gone are dropped on the next `refresh()`.
@Observable
@MainActor
final class LiveRecorder {
    static let shared = LiveRecorder()

    struct Recording: Identifiable, Hashable, Codable {
        var fileName: String
        /// The channel's name.
        var title: String
        /// The programme that was on when recording started, when the guide knew it.
        var programme: String?
        var startedAt: Date
        /// Seconds; 0 when unknown (a recording cut short by the app being closed).
        var duration: Double
        var bytes: Int64
        /// What the viewer called it.
        var name: String?
        /// Never deleted to make room.
        var kept: Bool?
        /// 2 and up for what follows an interruption.
        var part: Int?
        /// The "every time" recording that made it.
        var ruleID: String?

        var id: String { fileName }
        var displayTitle: String { name ?? programme ?? title }
        var url: URL { LiveRecorder.directory.appendingPathComponent(fileName) }
    }

    // MARK: State

    /// Finished recordings, newest first.
    private(set) var recordings: [Recording] = []
    private(set) var isRecording = false
    /// Seconds since the current recording started.
    private(set) var elapsed = 0.0
    /// When the current recording ends by itself; nil when the viewer stops it.
    private(set) var until: Date?
    /// The channel being recorded through the player.
    private(set) var channel: IPTVChannel?
    /// Bytes of the current recording so far.
    private(set) var currentBytes: Int64 = 0
    var currentTitle: String { programme ?? title }
    var currentURL: URL? { segment.map { Self.directory.appendingPathComponent($0.fileName) } }

    // MARK: Internals

    private struct Segment {
        var fileName: String
        var startedAt: Date
    }

    @ObservationIgnored private weak var session: PlayerSession?
    /// Whatever the player has open, recorded or not.
    @ObservationIgnored private weak var openSession: PlayerSession?
    @ObservationIgnored private var ruleID: String?
    @ObservationIgnored private var sessionStart = Date()
    @ObservationIgnored private var title = "Recording"
    @ObservationIgnored private var programme: String?
    @ObservationIgnored private var baseName = ""
    @ObservationIgnored private var part = 1
    private var segment: Segment?
    @ObservationIgnored private var savedParts = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var ticks = 0

    /// MPEG-TS survives being cut off at any point, which is how every live recording ends; MKV holds more kinds of sound
    /// and picture.
    private static var fileExtension: String { AppSettings.shared[.liveRecordingFormat].rawValue }
    private static let indexKey = "live.recordings.index"
    /// Refuse to start below this much free space, and stop when it gets this low (the iOS app's numbers).
    private static let minimumFreeToStart: Int64 = 300 << 20
    private static let minimumFreeToContinue: Int64 = 120 << 20
    /// Parts smaller than this hold nothing worth keeping.
    private static let minimumUsefulBytes: Int64 = 64 << 10

    /// Caches/Recordings: the only place besides tmp a tvOS app may write, and the system may purge it.
    nonisolated static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.indexKey),
           let saved = try? JSONDecoder().decode([Recording].self, from: data) {
            recordings = saved
        }
        refresh()
    }

    /// Connects the player's Record button to the recorder. Called once at launch.
    static func install() {
        PlayerRecordingHooks.elapsed = { session in
            let recorder = LiveRecorder.shared
            return recorder.isRecording(session) ? recorder.elapsed : nil
        }
        PlayerRecordingHooks.toggle = { LiveRecorder.shared.toggle($0) }
        PlayerRecordingHooks.willOpen = { LiveRecorder.shared.sessionWillOpen($0) }
        PlayerRecordingHooks.closed = { LiveRecorder.shared.sessionClosed($0) }
    }

    // MARK: Queries

    func isRecording(_ session: PlayerSession) -> Bool { isRecording && self.session === session }

    var totalBytes: Int64 { recordings.reduce(0) { $0 + $1.bytes } }

    /// Bytes free on the volume the recordings are on. (The "important usage" figure does not exist on tvOS.)
    static var freeSpace: Int64? {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map { Int64($0) }
    }

    // MARK: Start / stop

    /// The Record button: starts or stops, and tells the viewer what happened.
    func toggle(_ session: PlayerSession) {
        if isRecording(session) {
            session.show(notice: stop() ? "Recording saved" : "Nothing was recorded")
            return
        }
        if let problem = obstacle(session) {
            session.show(notice: problem)
            return
        }
        let channel = LivePlaybackCoordinator.channel(for: session.request)
        LiveChoiceDialog.show(title: "Record \(session.request.title)", message: "Harbor has to stay open. A recording with an end goes on when you leave the channel.",
                              choices: LiveRecordingChoice.all(for: channel, openEnded: true).map { choice in
            (choice.title, { [weak self, weak session] in
                guard let self, let session else { return }
                if let problem = self.start(session, until: choice.until, programme: choice.programme) {
                    session.show(notice: problem)
                } else {
                    session.show(notice: choice.until.map { "Recording until \(LiveFormat.time($0))" } ?? "Recording started")
                }
            })
        })
    }

    /// Records a planned show through the player when its channel is what is playing.
    func record(_ plan: LivePlannedRecording) -> Bool {
        guard let session = openSession, session.isLive, session.phase == .playing,
              LivePlaybackCoordinator.channel(for: session.request)?.id == plan.show.channel.id else { return false }
        if isRecording(session) {
            // Already being recorded by hand: make sure it lasts long enough.
            if let until, until < plan.finish { self.until = plan.finish }
            return true
        }
        guard start(session, until: plan.finish, programme: plan.programme, ruleID: plan.ruleID) == nil else { return false }
        session.show(notice: "Recording \(plan.show.title)")
        return true
    }

    private func obstacle(_ session: PlayerSession) -> String? {
        guard session.isLive else { return "Only live channels can be recorded." }
        guard session.engine != nil, session.phase == .playing else { return "Wait for the channel to start, then try again." }
        return storageProblem(toStart: true)
    }

    /// Starts recording what `session` is playing. Returns why it could not, or nil when it started.
    func start(_ session: PlayerSession, until: Date? = nil, programme chosen: String? = nil, ruleID: String? = nil) -> String? {
        if isRecording { stop() }
        guard session.isLive else { return "Only live channels can be recorded." }
        guard let engine = session.engine, session.phase == .playing else {
            return "Wait for the channel to start, then try again."
        }
        if let problem = storageProblem(toStart: true) { return problem }
        // The system may have emptied Caches, folder included.
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)

        self.session = session
        sessionStart = Date()
        title = session.request.title.nilIfEmpty ?? "Recording"
        channel = LivePlaybackCoordinator.channel(for: session.request)
        programme = chosen ?? channel.flatMap { IPTVEPGStore.shared.now(for: $0)?.title.nilIfEmpty }
        self.until = until
        self.ruleID = ruleID
        currentBytes = 0
        baseName = Self.fileBase(title: [title, programme].compactMap { $0 }.joined(separator: " "), date: sessionStart)
        part = 1
        savedParts = 0
        elapsed = 0
        ticks = 0
        isRecording = true
        beginSegment(on: engine)
        startTicker()
        return nil
    }

    /// Stops and files the recording. Returns whether anything was kept. Safe to call when nothing is recording.
    @discardableResult
    func stop() -> Bool {
        guard isRecording else { return false }
        session?.engine?.setStreamRecord(nil)
        return finish()
    }

    /// The player is closing or moving to another channel; shutting its engine down closes the file.
    private func sessionClosed(_ session: PlayerSession) {
        if openSession === session { openSession = nil }
        guard isRecording(session) else { return }
        let rest = until, channel = self.channel, programme = self.programme, part = self.part
        finish()
        // "This show" means the whole show, also when the viewer goes elsewhere.
        guard let rest, let channel, rest.timeIntervalSinceNow > 20 else { return }
        if let problem = LiveRecordingScheduler.shared.recordNow(channel, programme: programme, until: rest, part: part + 1) {
            InAppBanners.shared.show(InAppBanner(id: "live-recording-handover", symbol: "exclamationmark.triangle.fill", title: "Recording stopped", message: problem))
        } else {
            InAppBanners.shared.show(InAppBanner(id: "live-recording-handover", symbol: "record.circle.fill", title: "Still recording \(programme ?? channel.name)",
                                                 message: "Until \(LiveFormat.time(rest)), as long as Harbor is open."))
        }
    }

    @discardableResult
    private func finish() -> Bool {
        ticker?.cancel()
        ticker = nil
        closeSegment()
        isRecording = false
        session = nil
        channel = nil
        until = nil
        elapsed = 0
        return savedParts > 0
    }

    // MARK: Segments

    private func beginSegment(on engine: any PlayerEngine) {
        let ext = Self.fileExtension
        let name = part == 1 ? "\(baseName).\(ext)" : "\(baseName) (part \(part)).\(ext)"
        segment = Segment(fileName: name, startedAt: Date())
        engine.setStreamRecord(Self.directory.appendingPathComponent(name).path)
    }

    /// Files the current part as a recording, or deletes it when it holds nothing.
    private func closeSegment() {
        guard let segment else { return }
        self.segment = nil
        if file(segment.fileName, title: title, programme: programme, startedAt: segment.startedAt, part: part, ruleID: ruleID) > 0 { savedParts += 1 }
    }

    /// Puts a finished file in the list, or deletes it when it holds nothing. Returns the bytes kept.
    @discardableResult
    func file(_ fileName: String, title: String, programme: String?, startedAt: Date, part: Int, ruleID: String?) -> Int64 {
        let url = Self.directory.appendingPathComponent(fileName)
        let bytes = Self.fileSize(url)
        guard bytes >= Self.minimumUsefulBytes else {
            try? FileManager.default.removeItem(at: url)
            return 0
        }
        recordings.removeAll { $0.fileName == fileName }
        recordings.insert(Recording(fileName: fileName, title: title, programme: programme, startedAt: startedAt,
                                    duration: Date().timeIntervalSince(startedAt), bytes: bytes, part: part > 1 ? part : nil, ruleID: ruleID), at: 0)
        saveIndex()
        return bytes
    }

    // MARK: Storage

    /// Everything recordings take, the ones being made included.
    private var usedBytes: Int64 { totalBytes + (isRecording ? currentBytes : 0) + LiveRecordingScheduler.shared.jobs.reduce(0) { $0 + $1.unfiledBytes } }

    /// Why nothing more can be recorded, after making room within the viewer's limit: the oldest recordings go first,
    /// never the ones marked to keep.
    func storageProblem(toStart: Bool = false) -> String? {
        if let free = Self.freeSpace, free < (toStart ? Self.minimumFreeToStart : Self.minimumFreeToContinue) {
            return toStart ? "Not enough free storage to record." : "Storage is almost full."
        }
        let limit = Int64(AppSettings.shared[.liveRecordingLimitGB]) * 1_000_000_000
        guard limit > 0 else { return nil }
        while usedBytes >= limit {
            guard let oldest = recordings.filter({ $0.kept != true && $0.url != playing }).min(by: { $0.startedAt < $1.startedAt }) else {
                return "Recordings have reached your limit of \(AppSettings.shared[.liveRecordingLimitGB]) GB."
            }
            delete(oldest)
        }
        return nil
    }

    /// The recording open in the player.
    private var playing: URL? { PlayerPresenter.shared.current?.url }

    /// The stream is being reopened (a reconnect, a retry, coming back from the background): continue in a
    /// new file, named before the new demuxer exists, so mpv cannot overwrite this one.
    private func sessionWillOpen(_ session: PlayerSession) {
        openSession = session
        guard isRecording(session), let segment, let engine = session.engine else { return }
        // Nothing written yet: reusing the same file loses nothing.
        guard Self.fileSize(Self.directory.appendingPathComponent(segment.fileName)) > 0 else { return }
        closeSegment()
        part += 1
        beginSegment(on: engine)
    }

    // MARK: Following the player

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard isRecording else { return }
        guard let session, session.engine != nil else {
            finish()
            return
        }
        ticks += 1
        elapsed = Date().timeIntervalSince(sessionStart)
        if let segment { currentBytes = Self.fileSize(Self.directory.appendingPathComponent(segment.fileName)) }
        if let until, Date() >= until {
            let saved = stop()
            session.show(notice: saved ? "Recording finished" : "Nothing was recorded")
            return
        }

        if case .failed = session.phase {
            stop()
            session.show(notice: "Recording stopped: the channel went offline.")
            return
        }
        // mpv could not open the file, or the container cannot hold this stream.
        if let segment, session.phase == .playing, !session.state.paused,
           Date().timeIntervalSince(segment.startedAt) > 12,
           Self.fileSize(Self.directory.appendingPathComponent(segment.fileName)) == 0 {
            stop()
            session.show(notice: "This channel can't be recorded.")
            return
        }
        if ticks % 5 == 0, let problem = storageProblem() {
            stop()
            session.show(notice: "Recording stopped. \(problem)")
        }
    }

    // MARK: Library

    func delete(_ recording: Recording) {
        try? FileManager.default.removeItem(at: recording.url)
        recordings.removeAll { $0.id == recording.id }
        saveIndex()
    }

    /// Deletes every finished recording that is not marked to keep.
    func deleteAll() {
        for recording in recordings where recording.kept != true { try? FileManager.default.removeItem(at: recording.url) }
        recordings.removeAll { $0.kept != true }
        saveIndex()
    }

    /// An empty name brings the programme's back.
    func rename(_ recording: Recording, to name: String) {
        guard let index = recordings.firstIndex(where: { $0.id == recording.id }) else { return }
        recordings[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        saveIndex()
    }

    func toggleKept(_ recording: Recording) {
        guard let index = recordings.firstIndex(where: { $0.id == recording.id }) else { return }
        recordings[index].kept = recordings[index].kept == true ? nil : true
        saveIndex()
    }

    /// Re-reads the folder: drops entries whose file is gone (deleted, or purged by the system), adopts
    /// files with no entry (left behind when the app was closed mid-recording) and refreshes sizes.
    func refresh() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey]
        let files = (try? fm.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: keys)) ?? []
        let active = LiveRecordingScheduler.shared.activeFiles.union([segment?.fileName].compactMap { $0 })
        var onDisk: [String: (bytes: Int64, created: Date)] = [:]
        for file in files where !active.contains(file.lastPathComponent) {
            let values = try? file.resourceValues(forKeys: Set(keys))
            onDisk[file.lastPathComponent] = (Int64(values?.fileSize ?? 0), values?.creationDate ?? Date())
        }
        var updated: [Recording] = []
        for var recording in recordings {
            guard let file = onDisk.removeValue(forKey: recording.fileName) else { continue }
            recording.bytes = file.bytes
            updated.append(recording)
        }
        for (name, file) in onDisk {
            guard file.bytes >= Self.minimumUsefulBytes else {
                try? fm.removeItem(at: Self.directory.appendingPathComponent(name))
                continue
            }
            updated.append(Recording(fileName: name, title: Self.title(fromFileName: name), programme: nil,
                                     startedAt: file.created, duration: 0, bytes: file.bytes))
        }
        updated.sort { $0.startedAt > $1.startedAt }
        if updated != recordings {
            recordings = updated
            saveIndex()
        }
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder().encode(recordings) else { return }
        UserDefaults.standard.set(data, forKey: Self.indexKey)
    }

    // MARK: Helpers

    static func fileSize(_ url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// "BBC One 2026-12-12 21.05.33": safe on every file system and still readable.
    static func fileBase(title: String, date: Date) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t").union(.controlCharacters)
        var name = title.components(separatedBy: illegal).joined(separator: " ")
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        if name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = "Recording" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(String(name.prefix(80)).trimmingCharacters(in: .whitespaces)) \(formatter.string(from: date))"
    }

    /// Undoes `fileBase` well enough to title a file that lost its index entry.
    private static func title(fromFileName name: String) -> String {
        var base = (name as NSString).deletingPathExtension
        if let range = base.range(of: #" \d{4}-\d{2}-\d{2} \d{2}\.\d{2}\.\d{2}.*$"#, options: .regularExpression) {
            base.removeSubrange(range)
        }
        return base.isEmpty ? "Recording" : base
    }
}
