import Foundation
import Observation

/// Records the live channel that is playing, by pointing mpv's `stream-record` at a file.
///
/// mpv writes the packets its demuxer reads (no re-encode) into a container picked from the file
/// extension, and overwrites the file whenever a demuxer starts recording to it. A reconnect opens a new
/// demuxer, so each one gets its own file ("part 2", "part 3"…) instead of wiping what was recorded.
///
/// Recording runs only while the player is open. tvOS gives an app no permanent storage: the files live in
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

        var id: String { fileName }
        var url: URL { LiveRecorder.directory.appendingPathComponent(fileName) }
    }

    // MARK: State

    /// Finished recordings, newest first.
    private(set) var recordings: [Recording] = []
    private(set) var isRecording = false
    /// Seconds since the current recording started.
    private(set) var elapsed = 0.0

    // MARK: Internals

    private struct Segment {
        var fileName: String
        var startedAt: Date
    }

    @ObservationIgnored private weak var session: PlayerSession?
    @ObservationIgnored private var sessionStart = Date()
    @ObservationIgnored private var title = "Recording"
    @ObservationIgnored private var programme: String?
    @ObservationIgnored private var baseName = ""
    @ObservationIgnored private var part = 1
    @ObservationIgnored private var segment: Segment?
    @ObservationIgnored private var savedParts = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var ticks = 0

    /// MPEG-TS survives being cut off at any point, which is how every live recording ends.
    private static let fileExtension = "ts"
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
        } else if let problem = start(session) {
            session.show(notice: problem)
        } else {
            session.show(notice: "Recording started")
        }
    }

    /// Starts recording what `session` is playing. Returns why it could not, or nil when it started.
    func start(_ session: PlayerSession) -> String? {
        if isRecording { stop() }
        guard session.isLive else { return "Only live channels can be recorded." }
        guard let engine = session.engine, session.phase == .playing else {
            return "Wait for the channel to start, then try again."
        }
        if let free = Self.freeSpace, free < Self.minimumFreeToStart {
            return "Not enough free storage to record."
        }
        // The system may have emptied Caches, folder included.
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)

        self.session = session
        sessionStart = Date()
        title = session.request.title.nilIfEmpty ?? "Recording"
        programme = LivePlaybackCoordinator.channel(for: session.request)
            .flatMap { IPTVEPGStore.shared.now(for: $0)?.title.nilIfEmpty }
        baseName = Self.fileBase(title: title, date: sessionStart)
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
        guard isRecording(session) else { return }
        finish()
    }

    @discardableResult
    private func finish() -> Bool {
        ticker?.cancel()
        ticker = nil
        closeSegment()
        isRecording = false
        session = nil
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
        let url = Self.directory.appendingPathComponent(segment.fileName)
        let bytes = Self.fileSize(url)
        guard bytes >= Self.minimumUsefulBytes else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        savedParts += 1
        recordings.insert(Recording(fileName: segment.fileName, title: title, programme: programme,
                                    startedAt: segment.startedAt, duration: Date().timeIntervalSince(segment.startedAt),
                                    bytes: bytes), at: 0)
        saveIndex()
    }

    /// The stream is being reopened (a reconnect, a retry, coming back from the background): continue in a
    /// new file, named before the new demuxer exists, so mpv cannot overwrite this one.
    private func sessionWillOpen(_ session: PlayerSession) {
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
        if ticks % 5 == 0, let free = Self.freeSpace, free < Self.minimumFreeToContinue {
            stop()
            session.show(notice: "Recording stopped: storage is almost full.")
        }
    }

    // MARK: Library

    func delete(_ recording: Recording) {
        try? FileManager.default.removeItem(at: recording.url)
        recordings.removeAll { $0.id == recording.id }
        saveIndex()
    }

    func deleteAll() {
        for recording in recordings { try? FileManager.default.removeItem(at: recording.url) }
        recordings.removeAll()
        saveIndex()
    }

    /// Re-reads the folder: drops entries whose file is gone (deleted, or purged by the system), adopts
    /// files with no entry (left behind when the app was closed mid-recording) and refreshes sizes.
    func refresh() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey]
        let files = (try? fm.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: keys)) ?? []
        let active = segment?.fileName
        var onDisk: [String: (bytes: Int64, created: Date)] = [:]
        for file in files where file.lastPathComponent != active {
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

    private static func fileSize(_ url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// "BBC One 2026-12-12 21.05.33": safe on every file system and still readable.
    private static func fileBase(title: String, date: Date) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t").union(.controlCharacters)
        var name = title.components(separatedBy: illegal).joined(separator: " ")
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        if name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = "Recording" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(String(name.prefix(60))) \(formatter.string(from: date))"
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
