import Foundation
import Observation

/// When a line made from the sound is on screen. Pure, so it can be checked without a player; times are seconds of sound.
struct MadeSchedule {
    struct Cue: Identifiable, Equatable {
        var id: Int
        var text: String
        var start: Double
        var end: Double
        /// When it is shown: when it is said, or as soon as it was written if that was later.
        var from: Double
        var until: Double
        var late = false
        /// Still being said: its words may change.
        var draft = false
    }

    private(set) var cues: [Cue] = []
    private(set) var open: Cue?

    static func readTime(_ text: String) -> Double {
        let dense = text.unicodeScalars.contains { (0x3040...0x9fff).contains($0.value) || (0xac00...0xd7af).contains($0.value) }
        return 2.4 + Double(text.count) * (dense ? 0.15 : 0.055)
    }

    /// A finished line. `now`: where the picture is, nil when that isn't known. `patience`: how long after its end it
    /// is still worth showing.
    mutating func add(id: Int, text: String, start: Double, end: Double, now: Double?, patience: Double) {
        var cue = Cue(id: id, text: text, start: start, end: end, from: start, until: end)
        time(&cue)
        if let now, now > start + 0.5, now < end + patience {
            // Written after it began: on screen from now, long enough to read. Several at once go one after the other.
            cue.late = true
            cue.from = now
            if let last = cues.last(where: \.late), last.from > now - 20 {
                cue.from = min(now + 4, max(now, last.from + min(2.4, Self.readTime(last.text) * 0.5)))
            }
            cue.until = cue.from + Self.readTime(text)
        }
        let index = cues.lastIndex { $0.start <= start }.map { $0 + 1 } ?? 0
        cues.insert(cue, at: index)
        if cues.count > 4000 { cues.removeFirst(1000) }
    }

    /// The exact times of a line that was kept while it was being said. They differ by a second or two; anything more
    /// was meant for other words.
    mutating func move(id: Int, start: Double, end: Double) {
        guard let index = cues.lastIndex(where: { $0.id == id }), abs(cues[index].start - start) < 8 else { return }
        cues[index].start = start
        cues[index].end = end
        if !cues[index].late { time(&cues[index]) }
    }

    private func time(_ cue: inout Cue) {
        cue.from = cue.start
        cue.until = max(cue.end + 0.5, cue.start + Self.readTime(cue.text) * 0.7)
    }

    mutating func draft(_ text: String?, start: Double) {
        open = text.map { Cue(id: 0, text: $0, start: start, end: start, from: start, until: .infinity, draft: true) }
    }

    /// The picture was moved: a line that came late is shown when it is said, the second time.
    mutating func rewind() {
        for index in cues.indices where cues[index].late {
            cues[index].late = false
            time(&cues[index])
        }
        open = nil
    }

    func showing(at now: Double) -> Cue? {
        // The newest that has begun, so a line gives way to the next one.
        if let cue = cues.last(where: { $0.from <= now + 0.05 && now < $0.until }), open == nil || now < cue.from + Self.readTime(cue.text) * 0.6 || !cue.late { return cue }
        if let open, open.start <= now + 0.5, now - open.start < 25 { return open }
        return nil
    }

    /// The line before (-1) or after (1) another, for stepping through them.
    func neighbour(of id: Int?, _ direction: Int, now: Double) -> Cue? {
        let at = id.flatMap { id in cues.firstIndex { $0.id == id } } ?? (direction > 0 ? (cues.lastIndex { $0.start <= now } ?? -1) : (cues.firstIndex { $0.start > now } ?? cues.count))
        return cues.indices.contains(at + direction) ? cues[at + direction] : nil
    }
}

/// Subtitles made from the sound, part 3 of 3: for one playback, on when the viewer asks for it. Listens to the same
/// stream a second time, ahead of the picture where the stream allows it, and says which line is due.
///
/// The player always comes first: reading waits while the picture is short of data, and stops for good when the
/// picture breaks off right after the second connection was made (some channels allow only one).
@Observable
@MainActor
final class SublingMade {
    enum Phase: Equatable { case off, starting, loading(Double?), listening, failed(String) }

    private(set) var phase = Phase.off
    /// The line to show now.
    private(set) var shown: MadeSchedule.Cue?
    /// Lines so far, for the panel.
    private(set) var count = 0

    @ObservationIgnored private unowned let session: PlayerSession
    @ObservationIgnored private let engine = SublingEngine.shared
    /// A finished line, with the two before it: the moment to translate it, before it is due.
    @ObservationIgnored var onLine: ((MadeSchedule.Cue, [String]) -> Void)?

    @ObservationIgnored private var listener: MadeListener?
    @ObservationIgnored private var schedule = MadeSchedule()
    @ObservationIgnored private(set) var language = ""
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var writer: Task<Void, Never>?
    @ObservationIgnored private var heard: [(words: [MadeWord], final: Bool, heard: Double)] = []
    @ObservationIgnored private var opened: MadeSound.Opened?
    @ObservationIgnored private var openedAt = Date.distantPast
    /// What separates the picture's clock from the sound's, when a channel gives every viewer a clock of their own.
    @ObservationIgnored private var shift = 0.0
    @ObservationIgnored private var lostSince: Date?
    @ObservationIgnored private var last: (time: Double, at: Date)?
    /// Where the picture is, in seconds of sound.
    @ObservationIgnored private var now: Double?
    @ObservationIgnored private var seeking: (to: Double, at: Date)?
    @ObservationIgnored private var fileEnded = false
    @ObservationIgnored private var hungrySince: Date?
    @ObservationIgnored private var hungryTimes = 0
    /// A line the viewer stepped to; it stays until they go on watching.
    @ObservationIgnored private var pinned: MadeSchedule.Cue?
    private static var runs = 0
    @ObservationIgnored private var run = 0

    /// How far ahead of the picture the sound is read, in seconds.
    private static let ahead = 75.0
    /// Where the clock of an MPEG stream starts again, in seconds.
    private static let wrap = 8_589_934_592.0 / 90_000

    init(session: PlayerSession) { self.session = session }

    var isOn: Bool {
        switch phase {
        case .off, .failed: return false
        default: return true
        }
    }

    /// What to say while there is no line.
    var message: String? {
        switch phase {
        case .off: return nil
        case .starting: return "Getting ready to listen…"
        case .loading(let progress):
            let percent = progress.map { $0 > 0 ? " \(Int($0 * 100))%" : "" } ?? ""
            return "Getting Apple's speech files for \(name)…\(percent) Only the first time."
        case .listening: return count == 0 ? "Listening for \(name)…" : nil
        case .failed(let message): return message
        }
    }

    private var name: String { Locale(identifier: "en").localizedString(forIdentifier: language) ?? language }

    // MARK: On and off

    /// Whether the second connection is known to take the picture's place.
    private var allowsOneConnection: Bool {
        guard session.isLive, let channel = LivePlaybackCoordinator.channel(for: session.request) else { return false }
        return IPTVStore.shared.accounts[channel.playlistID]?.maxConnections == 1
    }

    func start(_ language: String) {
        stop()
        self.language = language
        guard !allowsOneConnection else {
            phase = .failed("This channel's account allows one connection at a time, and the picture needs it.")
            return
        }
        Self.runs += 1
        run = Self.runs
        phase = .starting
        Task { [run] in
            #if DEBUG
            let fake = FakeEars.make(language)
            #else
            let fake: MadeEars? = nil
            #endif
            if fake == nil, let problem = MadeSound.isSupported ? await AppleEars.problem(language) : "This build can't read sound." {
                if self.run == run { phase = .failed(problem) }
                return
            }
            guard self.run == run, let ears = fake ?? AppleEars.make(language, live: session.isLive) else { return }
            listen(with: ears)
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                self?.tick()
            }
        }
    }

    func stop() {
        run = 0
        listener?.stop()
        listener = nil
        ticker?.cancel()
        writer?.cancel()
        writer = nil
        heard = []
        schedule = MadeSchedule()
        opened = nil
        shift = 0
        lostSince = nil
        last = nil
        now = nil
        seeking = nil
        fileEnded = false
        hungrySince = nil
        hungryTimes = 0
        pinned = nil
        count = 0
        if shown != nil { shown = nil }
        if phase != .off { phase = .off }
    }

    private func fail(_ message: String) {
        stop()
        phase = .failed(message)
        #if DEBUG
        print("[Made] failed: \(message)")
        #endif
    }

    private func listen(with ears: MadeEars) {
        let request = session.request
        var source = MadeSound.Source(url: request.audioURL ?? request.url, headers: request.headers, live: session.isLive)
        let track = session.state.audioTracks.first { $0.id == session.state.audioID } ?? session.state.audioTracks.first(where: \.isSelected)
        if request.audioURL == nil { source.track = track?.ffIndex }
        source.language = track?.lang
        if !session.isLive { source.start = time() }
        let listener = MadeListener(language: language, ears: ears)
        listener.onEvent = { [weak self] event in MainActor.assumeIsolated { self?.handle(event) } }
        self.listener = listener
        listener.allow(Self.ahead / 2)
        listener.start(source)
        Task { [run, language, engine, settle = session.isLive ? 1.2 : 0.0] in
            let _: Bool? = try? await engine.call("made.start", ["id": run, "lang": language, "settle": settle])
        }
    }

    // MARK: From the listener

    private func handle(_ event: MadeListener.Event) {
        switch event {
        case .loading(let progress): phase = .loading(progress)
        case .opened(let opened):
            self.opened = opened
            openedAt = Date()
            phase = .listening
            #if DEBUG
            print("[Made] listening: \(opened.format) starts at \(opened.startTime), the picture at \(time())")
            #endif
        case .words(let words, let final, let heard):
            // With time to spare only finished words are used: they are right more often, and have exact times.
            if !final, let listener, let now, listener.clock.end - now > 12 { return }
            if let waiting = self.heard.last, !waiting.final { self.heard.removeLast() }
            self.heard.append((words, final, heard))
            write()
        case .broken(let at):
            Task { [run, engine] in let _: Bool? = try? await engine.call("made.break", ["id": run, "at": at]) }
        case .ended: fileEnded = true
        case .failed(let message):
            // A channel's connection can break off at any time; after a while of listening it is worth another try.
            if session.isLive, opened?.format == "hls", Date().timeIntervalSince(openedAt) > 30 { return start(language) }
            fail("Subling stopped listening. \(message.hasSuffix(".") ? message : message + ".")")
        }
    }

    private struct Written: Decodable {
        struct Line: Decodable { var id: Int; var text: String; var start: Double; var end: Double }
        struct Open: Decodable { var text: String; var start: Double }
        var done: [Line]
        var moved: [Line]
        var open: Open?
    }

    /// Words → lines, one update after the other (Subling's made-lines.js).
    private func write() {
        guard writer == nil else { return }
        // Live words first come without exact times (made-lines.js tells what it kept by its place then).
        writer = Task { [weak self, engine, run, loose = session.isLive] in
            while let self, self.run == run, !self.heard.isEmpty {
                let next = self.heard.removeFirst()
                let words = next.words.map { [$0.text, $0.start, $0.end] as [Any] }
                let answer: Written? = try? await engine.call("made.text", ["id": run, "words": words, "final": next.final, "heard": next.heard, "loose": loose])
                guard self.run == run, !Task.isCancelled else { return }
                if let answer { self.take(answer) }
            }
            self?.writer = nil
        }
    }

    private func take(_ written: Written) {
        for line in written.moved { schedule.move(id: line.id, start: line.start, end: line.end) }
        for line in written.done {
            let before = schedule.cues.suffix(2).map(\.text)
            schedule.add(id: line.id, text: line.text, start: line.start, end: line.end, now: now, patience: session.isLive ? 30 : 3)
            count += 1
            if let cue = schedule.cues.last(where: { $0.id == line.id }) { onLine?(cue, before) }
            #if DEBUG
            let clock = listener?.clock
            print("[Made] \(String(format: "%.2f–%.2f", clock?.video(line.start) ?? 0, clock?.video(line.end) ?? 0)) picture \(String(format: "%.2f", time())) | \(line.text)")
            #endif
        }
        schedule.draft(written.open?.text, start: written.open?.start ?? 0)
        show()
    }

    // MARK: Following the picture

    /// The picture's place on the stream's own clock.
    private func time() -> Double {
        // Two files played together are both counted from their own beginning.
        let base = session.request.audioURL != nil ? opened?.startTime ?? 0 : session.state.startTime ?? opened?.startTime ?? 0
        return session.state.position + base + shift
    }

    /// The same moment as the player counts it.
    func position(of sound: Double) -> Double? {
        guard let listener else { return nil }
        return listener.clock.video(sound) - (time() - session.state.position)
    }

    private func tick() {
        guard isOn, let listener else { return }
        let state = session.state, clock = listener.clock
        if session.phase != .playing {
            // The picture broke off. Just after the second connection, or on a channel that isn't made of small files,
            // that connection is the likely reason.
            if session.isLive, opened != nil, Date().timeIntervalSince(openedAt) < 20 || opened?.format != "hls" { giveWay() }
            return
        }
        guard opened != nil else { return }
        // The clocks differed for a while (an advert of its own for each viewer) and agree again.
        // A clock that started again counts on from 2^33 ticks for who was there before, and from 0 for who came later.
        let plain = self.time() - shift
        if session.isLive, shift != 0 || lostSince != nil, let exact = [0, -Self.wrap, Self.wrap].first(where: { clock.sound(plain + $0, beyond: 5) != nil }), exact != shift {
            shift = exact
            last = nil
            now = nil
        }
        let time = time(), date = Date()
        let passed = last.map { state.paused || state.pausedForCache || state.seeking ? 0 : date.timeIntervalSince($0.at) * state.speed } ?? 0
        // Standing still is not a jump: the picture waits for data after a seek.
        let jumped = last.map { time != $0.time && abs(time - $0.time - passed) > 1.5 } ?? false
        if last == nil || state.paused || state.pausedForCache || abs(time - (last?.time ?? 0)) > 0.001 { last = (time, date) }
        if jumped, !session.isLive { schedule.rewind() }
        // Live, the clock can start again at an advert, so the nearest place counts; in a film, the last one read.
        now = clock.sound(time, near: session.isLive ? now.map { $0 + min(passed, 1) } : nil, beyond: session.isLive ? 30 : 0.3)
        follow(clock, time, state)
        guardPicture(state)
        show()
    }

    /// Reads on as the picture goes on.
    private func follow(_ clock: MadeClock, _ time: Double, _ state: PlayerEngineState) {
        guard let listener else { return }
        if session.isLive {
            listener.allow((now ?? max(0, clock.end - 10)) + Self.ahead)
            if now != nil || clock.end == 0 { lostSince = nil; return }
            // No such moment in the sound. The two clocks may simply differ: both ends are at the live edge, so the
            // picture is as far behind the end of the sound as it has data waiting.
            if let since = lostSince {
                if Date().timeIntervalSince(since) > 6, let edge = clock.edge {
                    shift += edge - state.cacheDuration - time
                    #if DEBUG
                    print("[Made] the picture's clock differs by \(shift)")
                    #endif
                    lostSince = nil
                }
            } else { lostSince = Date() }
            return
        }
        if let target = seeking {
            // Until the first sound from there has arrived.
            if clock.sound(target.to + 0.4) == nil, Date().timeIntervalSince(target.at) < 20 { return }
            seeking = nil
        }
        guard !isHolding else { return }
        let until = clock.readUntil(from: time)
        if let edge = clock.edge, abs(until - edge) < 1 {
            if !fileEnded { listener.allow(clock.end + max(0, Self.ahead - (until - time))) }
        } else if until - time < 20, state.duration <= 0 || until < time - state.position + state.duration - 3, clock.end > 0 {
            // Somewhere that was not read yet, or the end of a part that was read before.
            seeking = (until, Date())
            fileEnded = false
            heard = heard.filter(\.final)
            listener.seek(until)
            listener.allow(clock.end + Self.ahead / 2)
        }
    }

    private var isHolding: Bool { hungrySince != nil }

    /// The picture is short of data: the sound waits, and if that happens right after connecting or again and again, it stops.
    private func guardPicture(_ state: PlayerEngineState) {
        guard state.pausedForCache, !state.paused else {
            if hungrySince != nil, session.isLive || state.cacheDuration > 8 { hungrySince = nil }
            return
        }
        if hungrySince == nil {
            // A seek always waits for data for a moment.
            guard !state.seeking else { return }
            hungrySince = Date()
            hungryTimes += 1
            if !session.isLive, let listener { listener.allow(0) }
        }
        guard let since = hungrySince, Date().timeIntervalSince(since) > 2 else { return }
        let fresh = Date().timeIntervalSince(openedAt) < 20
        if session.isLive ? fresh || opened?.format != "hls" : hungryTimes > 3 { giveWay() }
    }

    private func giveWay() {
        fail(session.isLive ? "The picture stopped, so Subling stopped listening. This channel may allow only one connection at a time."
            : "The picture kept stopping, so Subling stopped listening. The connection is too slow to read the sound ahead.")
    }

    private func show() {
        let next = pinned ?? now.flatMap { schedule.showing(at: $0) }
        guard next != shown else { return }
        shown = next
        #if DEBUG
        print("[Made] \(String(format: "%.2f", time())) shows \(next.map { ($0.draft ? "(draft) " : $0.late ? "(late) " : "") + $0.text } ?? "nothing")")
        #endif
    }

    // MARK: Moving between lines

    /// To the line before (-1) or after (1) the one on screen, and stay there. A film moves along, a channel can't.
    func step(_ direction: Int) {
        guard let next = schedule.neighbour(of: shown?.id, direction, now: now ?? 0) else { return }
        pinned = next
        if !session.isLive, let position = position(of: next.start) { session.seek(to: max(0, position)) }
        show()
    }

    /// The viewer goes on watching.
    func release() {
        pinned = nil
        show()
    }
}

#if DEBUG
/// For the simulator, which has no speech recognition: says what is in the JSON file or address in HARBOR_FAKE_EARS,
/// `[{"t": stream time, "end": …, "final": true, "words": [["Hola", start, end], …]}, …]`, when that part of the
/// sound has really been read.
final class FakeEars: MadeEars {
    private struct Heard { var from: Double; var end: Double; var words: [MadeWord]; var final: Bool }
    var onEvent: ((MadeEarsEvent) -> Void)?
    private var script: [Heard] = []
    private let address: URL

    static func make(_ language: String) -> MadeEars? {
        ProcessInfo.processInfo.environment["HARBOR_FAKE_EARS"].flatMap(URL.init(string:)).map(FakeEars.init)
    }
    private init(_ address: URL) { self.address = address }

    func start() {
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: address),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { onEvent?(.failed("No script.")); return }
            script = list.map { item in
                let words = (item["words"] as? [[Any]] ?? []).compactMap { w -> MadeWord? in
                    guard w.count == 3, let text = w[0] as? String, let start = (w[1] as? NSNumber)?.doubleValue, let end = (w[2] as? NSNumber)?.doubleValue else { return nil }
                    return MadeWord(text: text, start: start, end: end)
                }
                return Heard(from: (item["t"] as? NSNumber)?.doubleValue ?? 0, end: (item["end"] as? NSNumber)?.doubleValue ?? 0, words: words, final: item["final"] as? Bool ?? true)
            }
            onEvent?(.loading(0.5))
            try? await Task.sleep(for: .seconds(1))
            onEvent?(.ready)
        }
    }

    private var pushed = 0.0
    /// Where the stretch being read began, and what should come next.
    private var from = 0.0
    private var next: Double?

    func push(_ sound: Data, at stream: Double?) {
        defer { pushed += Double(sound.count / 2) / MadeSound.rate }
        guard let stream else { return }
        let end = stream + Double(sound.count / 2) / MadeSound.rate, shift = pushed - stream
        if next.map({ abs(stream - $0) > 0.5 }) ?? true { from = stream }
        next = end
        for item in script where item.end > stream && item.end <= end {
            onEvent?(.words(item.words.filter { $0.start >= from }.map { MadeWord(text: $0.text, start: $0.start + shift, end: $0.end + shift) }, final: item.final, from: item.from + shift, to: item.end + shift))
        }
    }
    func stop() { onEvent = nil }
}
#endif
