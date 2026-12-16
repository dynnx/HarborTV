import Foundation
import Observation
import UIKit

/// The file kind recordings are written in. Nothing is converted either way.
enum LiveRecordingFormat: String, Codable, CaseIterable {
    case ts, mkv
    var label: String { self == .ts ? "TS" : "MKV" }
}

extension SettingKey where Value == LiveRecordingFormat {
    static let liveRecordingFormat = SettingKey("live.recordings.format", default: .ts, scope: .global)
}
extension SettingKey where Value == Int {
    /// Minutes recorded before and after a programme, because few start on the minute.
    static let liveRecordingPadBefore = SettingKey("live.recordings.padBefore", default: 1, scope: .global)
    static let liveRecordingPadAfter = SettingKey("live.recordings.padAfter", default: 5, scope: .global)
    /// Most gigabytes recordings may take; 0 is no limit.
    static let liveRecordingLimitGB = SettingKey("live.recordings.limitGB", default: 0, scope: .global)
}
extension SettingKey where Value == [LivePlannedRecording] {
    static let livePlannedRecordings = SettingKey("live.recordings.planned", default: [], scope: .global)
}
extension SettingKey where Value == [LiveShowRule] {
    static let liveRecordingRules = SettingKey("live.recordings.rules", default: [], scope: .global)
}
extension SettingKey where Value == [String] {
    /// Single showings taken out of an "every time" recording, and the ones already recorded.
    static let liveRecordingSkipped = SettingKey("live.recordings.skipped", default: [], scope: .global)
}

/// A recording to make, or being made.
struct LivePlannedRecording: Codable, Hashable, Identifiable, Sendable {
    var show: LiveShow
    /// What the stream's server wants to see, kept because the channel may be recorded before its playlist has loaded.
    var headers: [String: String]
    var padBefore: Int
    var padAfter: Int
    var ruleID: String?

    var id: String { show.id }
    var begin: Date { show.start.addingTimeInterval(-Double(padBefore) * 60) }
    var finish: Date { show.end.addingTimeInterval(Double(padAfter) * 60) }
    /// The show's name, nil when the recording is of a channel for a set time.
    var programme: String? { show.title == show.channel.name ? nil : show.title }
}

/// How long to record, offered when a recording starts by hand.
struct LiveRecordingChoice: Identifiable {
    let title: String
    /// Nil: until the viewer stops it.
    let until: Date?
    var programme: String?
    var id: String { title }

    /// "This show, until 9:00 PM", "This and the next, …", then set lengths.
    @MainActor static func all(for channel: IPTVChannel?, openEnded: Bool, now: Date = Date()) -> [LiveRecordingChoice] {
        var choices: [LiveRecordingChoice] = []
        let after = Double(AppSettings.shared[.liveRecordingPadAfter]) * 60
        if let channel {
            let guide = IPTVEPGStore.shared.nowNext(for: channel, at: now)
            if let current = guide.current {
                choices.append(LiveRecordingChoice(title: "This show, until \(LiveFormat.time(current.end))", until: current.end.addingTimeInterval(after),
                                                   programme: current.title))
                if let next = guide.next, next.start.timeIntervalSince(current.end) < 600 {
                    choices.append(LiveRecordingChoice(title: "This and the next show, until \(LiveFormat.time(next.end))",
                                                       until: next.end.addingTimeInterval(after), programme: "\(current.title) and \(next.title)"))
                }
            }
        }
        if openEnded { choices.append(LiveRecordingChoice(title: "Until I stop it", until: nil)) }
        for (minutes, label) in [(30, "30 minutes"), (60, "1 hour"), (120, "2 hours"), (180, "3 hours")] {
            choices.append(LiveRecordingChoice(title: label, until: now.addingTimeInterval(Double(minutes) * 60)))
        }
        return choices
    }
}

/// One recording running without the player, in an engine of its own that shows and plays nothing.
@MainActor @Observable
final class LiveRecordingJob: Identifiable {
    enum State: Equatable { case starting, recording, reconnecting, suspended }

    let plan: LivePlannedRecording
    private(set) var state = State.starting
    private(set) var elapsed = 0.0
    private(set) var bytes: Int64 = 0
    /// The file being written.
    private(set) var fileName: String?

    @ObservationIgnored var onFinished: ((LiveRecordingJob, _ problem: String?) -> Void)?
    @ObservationIgnored private var engine: (any PlayerEngine)?
    @ObservationIgnored private let baseName: String
    @ObservationIgnored private let startedAt = Date()
    @ObservationIgnored private var part = 0
    @ObservationIgnored private var partStart = Date()
    private var filedBytes: Int64 = 0
    @ObservationIgnored private var lastSize: Int64 = 0
    @ObservationIgnored private var grewAt = Date()
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?

    /// No new data for this long means the stream has to be opened again.
    private static let stallTimeout: TimeInterval = 20

    nonisolated var id: String { plan.id }
    var hasSaved: Bool { filedBytes > 0 }
    /// What is in the open file and so not yet in the list of recordings.
    var unfiledBytes: Int64 { max(0, bytes - filedBytes) }

    init(plan: LivePlannedRecording, firstPart: Int = 1) {
        self.plan = plan
        part = firstPart - 1
        baseName = LiveRecorder.fileBase(title: [plan.show.channel.name, plan.programme].compactMap { $0 }.joined(separator: " "), date: Date())
    }

    func start() {
        open()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    /// Files what there is and ends.
    func stop() { finish(problem: nil) }

    /// tvOS stops everything an app does once another one is open: close the file, and go on in a new one afterwards.
    func setSuspended(_ suspended: Bool) {
        if suspended, state != .suspended {
            retry?.cancel()
            closeEngine()
            state = .suspended
        } else if !suspended, state == .suspended {
            open()
        }
    }

    private func open() {
        retry?.cancel()
        closeEngine()
        guard let url = IPTVPlayback.url(plan.show.liveChannel.url), let engine = PlayerEngineFactory.make() else {
            finish(problem: "This channel has no playable address.")
            return
        }
        state = part == 0 ? .starting : .reconnecting
        var config = PlayerEngineConfig()
        config.hardwareDecoding = false
        config.stereoDownmix = true
        config.quality = .performance
        config.buffer = .small
        engine.onEvent = { [weak self, weak engine] event in
            MainActor.assumeIsolated {
                guard let self, let engine, self.engine === engine else { return }
                self.handle(event)
            }
        }
        engine.start(config)
        LiveEngineOptions.setRecordingOnly(engine)
        part += 1
        let ext = AppSettings.shared[.liveRecordingFormat].rawValue
        let name = part == 1 ? "\(baseName).\(ext)" : "\(baseName) (part \(part)).\(ext)"
        try? FileManager.default.createDirectory(at: LiveRecorder.directory, withIntermediateDirectories: true)
        fileName = name
        partStart = Date()
        grewAt = Date()
        lastSize = 0
        engine.setStreamRecord(LiveRecorder.directory.appendingPathComponent(name).path)
        self.engine = engine
        engine.load(PlayerLoadOptions(url: url, headers: plan.headers, isLive: true))
    }

    private func closeEngine() {
        guard let engine else { return }
        engine.onEvent = nil
        engine.setStreamRecord(nil)
        engine.shutdown()
        self.engine = nil
        guard let name = fileName else { return }
        fileName = nil
        let saved = LiveRecorder.shared.file(name, title: plan.show.channel.name, programme: plan.programme, startedAt: partStart, part: part,
                                             ruleID: plan.ruleID)
        // An empty part leaves no gap in the numbering.
        if saved == 0 { part -= 1 }
        filedBytes += saved
    }

    private func handle(_ event: PlayerEngineEvent) {
        switch event {
        case .fileLoaded, .playbackRestart:
            state = .recording
        case .ended(let reason, _):
            guard reason == .eof || reason == .error || reason == .unknown, Date().timeIntervalSince(partStart) > 0.5 else { return }
            reopen()
        case .engineFailed:
            reopen()
        case .subtitleAddFailed:
            break
        }
    }

    private func reopen() {
        guard state != .suspended else { return }
        state = .reconnecting
        let delay = [2.5, 6, 15, 30][min(attempts, 3)]
        attempts += 1
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { self?.open() }
        }
    }

    private func tick() {
        ticks += 1
        let now = Date()
        elapsed = now.timeIntervalSince(startedAt)
        if now >= plan.finish {
            finish(problem: nil)
            return
        }
        guard state != .suspended else { return }
        if let fileName {
            let size = LiveRecorder.fileSize(LiveRecorder.directory.appendingPathComponent(fileName))
            if size > lastSize {
                lastSize = size
                grewAt = now
                if now.timeIntervalSince(partStart) > 30 { attempts = 0 }
            } else if state != .reconnecting, now.timeIntervalSince(grewAt) > Self.stallTimeout {
                reopen()
            }
            bytes = filedBytes + size
        }
        if ticks % 5 == 0, let problem = LiveRecorder.shared.storageProblem() { finish(problem: problem) }
    }

    private func finish(problem: String?) {
        ticker?.cancel()
        ticker = nil
        retry?.cancel()
        closeEngine()
        let onFinished = self.onFinished
        self.onFinished = nil
        onFinished?(self, problem)
    }
}

/// Recordings planned from the guide, single shows and every showing, and the ones running now. Harbor has to be open:
/// tvOS gives an app no time of its own once the viewer leaves it or the Apple TV sleeps.
@MainActor @Observable
final class LiveRecordingScheduler {
    static let shared = LiveRecordingScheduler()

    private(set) var planned: [LivePlannedRecording] = AppSettings.shared[.livePlannedRecordings]
    private(set) var rules: [LiveShowRule] = AppSettings.shared[.liveRecordingRules]
    private(set) var jobs: [LiveRecordingJob] = []

    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var lastGuideLook = Date.distantPast
    @ObservationIgnored private var saidBusy: Set<String> = []

    /// Recordings without the player at once; each is a stream of its own.
    static var maxJobs: Int { ProcessInfo.processInfo.physicalMemory < 2_600_000_000 ? 1 : 2 }
    /// The screen saver, and with it sleep, is held off from this long before a recording.
    private static let wakeBefore: TimeInterval = 15 * 60

    private init() {}

    /// Called once at launch.
    func install() {
        guard ticker == nil else { return }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.jobs.forEach { $0.setSuspended(true) } }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.jobs.forEach { $0.setSuspended(false) } }
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                self?.tick()
            }
        }
    }

    // MARK: Reading

    /// Planned and not running yet, soonest first.
    var upcoming: [LivePlannedRecording] {
        let running = Set(jobs.map(\.id))
        return planned.filter { !running.contains($0.id) }.sorted { $0.begin < $1.begin }
    }

    func has(_ programme: IPTVProgramme, on channel: IPTVChannel) -> Bool { has(LiveShow.key(channel.id, programme.start)) }
    func has(_ showID: String) -> Bool { planned.contains { $0.id == showID } || jobs.contains { $0.id == showID } }
    func hasRule(_ title: String, on channel: IPTVChannel) -> Bool {
        let key = LiveShowRule.key(channel.id, title)
        return rules.contains { $0.id == key }
    }
    func job(for channel: IPTVChannel) -> LiveRecordingJob? { jobs.first { $0.plan.show.channel.id == channel.id } }
    var activeFiles: Set<String> { Set(jobs.compactMap(\.fileName)) }

    // MARK: Changing

    private func savePlanned() { AppSettings.shared[.livePlannedRecordings] = planned }

    private func skip(_ id: String) {
        AppSettings.shared[.liveRecordingSkipped] = Array((AppSettings.shared[.liveRecordingSkipped].filter { $0 != id } + [id]).suffix(400))
    }

    func toggle(_ programme: IPTVProgramme, on channel: IPTVChannel) {
        let show = LiveShow(channel: channel, programme: programme)
        if has(show.id) { remove(show.id) } else {
            AppSettings.shared[.liveRecordingSkipped].removeAll { $0 == show.id }
            plan(show, channel: channel)
            tick()
        }
    }

    private func plan(_ show: LiveShow, channel: IPTVChannel, ruleID: String? = nil) {
        guard show.end > Date(), !has(show.id) else { return }
        planned.append(LivePlannedRecording(show: show, headers: IPTVPlayback.headers(for: channel), padBefore: AppSettings.shared[.liveRecordingPadBefore],
                                            padAfter: AppSettings.shared[.liveRecordingPadAfter], ruleID: ruleID))
        savePlanned()
    }

    /// Takes one out of the plan, or stops it and keeps what was recorded.
    func remove(_ id: String) {
        if let plan = planned.first(where: { $0.id == id }), plan.ruleID != nil { skip(id) }
        planned.removeAll { $0.id == id }
        savePlanned()
        jobs.first { $0.id == id }?.stop()
    }

    func toggleRule(_ title: String, on channel: IPTVChannel) {
        let rule = LiveShowRule(channel: channel, title: title)
        if hasRule(title, on: channel) { removeRule(rule.id) } else {
            rules.append(rule)
            AppSettings.shared[.liveRecordingRules] = rules
            lookInGuide()
            tick()
        }
    }

    /// Ends "every time". A showing being recorded right now is finished.
    func removeRule(_ id: String) {
        rules.removeAll { $0.id == id }
        AppSettings.shared[.liveRecordingRules] = rules
        let running = Set(jobs.map(\.id))
        planned.removeAll { $0.ruleID == id && !running.contains($0.id) }
        savePlanned()
    }

    func forget(playlistID: String) {
        let prefix = "\(playlistID)::"
        for rule in rules where rule.channel.id.hasPrefix(prefix) { removeRule(rule.id) }
        for plan in planned where plan.show.channel.id.hasPrefix(prefix) { remove(plan.id) }
    }

    /// Records a channel now without opening it. Returns why not, or nil.
    @discardableResult
    func recordNow(_ channel: IPTVChannel, programme: String?, until: Date, part: Int = 1) -> String? {
        if job(for: channel) != nil { return "\(channel.name) is already being recorded." }
        guard jobs.count < Self.maxJobs else { return Self.busy }
        if let problem = LiveRecorder.shared.storageProblem(toStart: true) { return problem }
        let show = LiveShow(channel: IPTVFavorite(channel), title: programme ?? channel.name, start: Date(), end: until)
        start(LivePlannedRecording(show: show, headers: IPTVPlayback.headers(for: channel), padBefore: 0, padAfter: 0), firstPart: part)
        return nil
    }

    private static var busy: String {
        maxJobs == 1 ? "Another recording is already running." : "\(maxJobs) recordings are already running, the most Harbor makes at once."
    }

    // MARK: Time passing

    private func tick() {
        let now = Date()
        let soon = planned.contains { $0.begin.timeIntervalSince(now) < Self.wakeBefore && $0.finish > now }
        ScreenAwake.hold("live-recording", while: !jobs.isEmpty || soon)
        guard AppGates.isPastGates else { return }
        if !(rules.isEmpty && planned.isEmpty), now.timeIntervalSince(lastGuideLook) > 120 {
            lastGuideLook = now
            if !rules.isEmpty { IPTVStore.shared.start() }
            lookInGuide()
        }
        for plan in planned where plan.begin <= now && !jobs.contains(where: { $0.id == plan.id }) { begin(plan, now: now) }
    }

    private func begin(_ plan: LivePlannedRecording, now: Date) {
        func drop() {
            planned.removeAll { $0.id == plan.id }
            savePlanned()
        }
        guard plan.finish.timeIntervalSince(now) > 15 else {
            drop()
            say("Not recorded: \(plan.show.title)", "Harbor was closed or the Apple TV was asleep.", symbol: "record.circle", id: plan.id)
            return
        }
        // The viewer is watching it: record that stream rather than opening a second one.
        if LiveRecorder.shared.record(plan) {
            if plan.ruleID != nil { skip(plan.id) }
            drop()
            return
        }
        if let problem = LiveRecorder.shared.storageProblem(toStart: true) {
            if plan.ruleID != nil { skip(plan.id) }
            drop()
            say("Not recorded: \(plan.show.title)", problem, symbol: "externaldrive.badge.exclamationmark", id: plan.id)
            return
        }
        guard jobs.count < Self.maxJobs else {
            if saidBusy.insert(plan.id).inserted { say("Waiting to record \(plan.show.title)", Self.busy, symbol: "record.circle", id: plan.id) }
            return
        }
        start(plan)
        say("Recording \(plan.show.title)", "\(plan.show.channel.name), until \(LiveFormat.time(plan.finish))", symbol: "record.circle.fill", id: plan.id)
    }

    private func start(_ plan: LivePlannedRecording, firstPart: Int = 1) {
        let job = LiveRecordingJob(plan: plan, firstPart: firstPart)
        job.onFinished = { [weak self] job, problem in self?.finished(job, problem: problem) }
        jobs.append(job)
        job.start()
        ScreenAwake.hold("live-recording", while: true)
    }

    private func finished(_ job: LiveRecordingJob, problem: String?) {
        jobs.removeAll { $0 === job }
        if job.plan.ruleID != nil { skip(job.id) }
        planned.removeAll { $0.id == job.id }
        savePlanned()
        // The engine closes its file a moment later.
        Task {
            try? await Task.sleep(for: .seconds(2))
            LiveRecorder.shared.refresh()
        }
        if let problem {
            say(job.hasSaved ? "Recording stopped" : "Not recorded: \(job.plan.show.title)", problem, symbol: "exclamationmark.triangle.fill", id: job.id)
        } else if job.hasSaved {
            say("Recording finished", job.plan.show.title, symbol: "checkmark.circle.fill", id: job.id)
        } else {
            say("Not recorded: \(job.plan.show.title)", "The channel sent no picture.", symbol: "exclamationmark.triangle.fill", id: job.id)
        }
    }

    private func lookInGuide() {
        let skipped = Set(AppSettings.shared[.liveRecordingSkipped])
        for rule in rules {
            for show in rule.showings() where !skipped.contains(show.id) { plan(show, channel: show.liveChannel, ruleID: rule.id) }
        }
        var changed = false
        for index in planned.indices {
            guard let moved = planned[index].show.movedInGuide(), !has(moved.id) || moved.id == planned[index].id else { continue }
            planned[index].show = moved
            changed = true
        }
        if changed { savePlanned() }
    }

    private func say(_ title: String, _ message: String, symbol: String, id: String) {
        InAppBanners.shared.show(InAppBanner(id: "live-recording:\(id):\(title)", symbol: symbol, title: title, message: message))
    }
}
