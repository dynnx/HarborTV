import Foundation

/// Reads a stream's sound and has it turned into words: `MadeSound` and `MadeEars` together, with the clock that says
/// where in the video each word belongs. Events arrive on the main thread, in order.
final class MadeListener: @unchecked Sendable {
    enum Event {
        case loading(Double?)
        /// The sound is being read.
        case opened(MadeSound.Opened)
        case words([MadeWord], final: Bool, heard: Double)
        /// No line may go across this moment of the sound.
        case broken(at: Double)
        /// The file was read to its end.
        case ended
        case failed(String)
    }

    var onEvent: ((Event) -> Void)?

    private let language: String
    private let ears: MadeEars
    private let lock = NSLock()
    private var sharedClock = MadeClock()
    private var sound: MadeSound?
    private var stopped = false
    private var started = false
    private var allowed = 0.0

    // Main thread: drafts.
    private var stamps: MadeStamps
    private var draft: (text: String, from: Double, to: Double)?
    private var draftTask: Task<Void, Never>?

    init(language: String, ears: MadeEars) {
        self.language = language
        self.ears = ears
        stamps = MadeStamps(language)
    }

    var clock: MadeClock { lock.withLock { sharedClock } }

    func start(_ source: MadeSound.Source) {
        ears.onEvent = { [weak self] event in
            DispatchQueue.main.async { self?.heard(event, source) }
        }
        ears.start()
    }

    func stop() {
        stopped = true
        onEvent = nil
        draftTask?.cancel()
        sound?.stop()
        ears.stop()
    }

    /// Read on until there are `seconds` of sound on the clock.
    func allow(_ seconds: Double) {
        allowed = seconds
        sound?.allow(seconds)
    }

    /// Go on from another moment of the film.
    func seek(_ time: Double) { sound?.seek(time) }

    private func heard(_ event: MadeEarsEvent, _ source: MadeSound.Source) {
        guard !stopped else { return }
        switch event {
        case .loading(let progress): onEvent?(.loading(progress))
        case .failed(let message): onEvent?(.failed(message))
        // Only now: a live channel's sound would be old by the time the speech files are there.
        case .ready: if !started { started = true; read(source) }
        case .words(let words, let final, let from, let to):
            draftTask?.cancel()
            if final {
                draft = nil
                stamps.clear()
                onEvent?(.words(words, final: true, heard: to))
            } else {
                draft = (words.map(\.text).joined(), from, to)
                // Drafts come a word at a time in a burst: the last of it is used. And once more if nothing follows,
                // because a pause is what ends a line.
                draftTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(60))
                    self?.tellDraft(heard: to)
                    for _ in 0..<4 {
                        try? await Task.sleep(for: .milliseconds(700))
                        guard !Task.isCancelled, let self else { return }
                        self.tellDraft(heard: self.clock.end)
                    }
                }
            }
        }
    }

    private func tellDraft(heard: Double) {
        guard !Task.isCancelled, !stopped, let draft else { return }
        onEvent?(.words(stamps.stamp(draft.text, from: draft.from, now: draft.to), final: false, heard: max(draft.to, heard)))
    }

    private func read(_ source: MadeSound.Source) {
        let sound = MadeSound(source, onOpen: { [weak self] opened in
            DispatchQueue.main.async { self?.tell(.opened(opened)) }
        }, onSound: { [weak self] data, time in
            guard let self else { return }
            let jumped: Double? = self.lock.withLock {
                let (at, edge) = (self.sharedClock.end, self.sharedClock.edge)
                self.sharedClock.add(Double(data.count / 2) / MadeSound.rate, at: time)
                guard let time, let edge, abs(time - edge) > 0.5 else { return nil }
                return at
            }
            self.ears.push(data, at: time)
            if let jumped { DispatchQueue.main.async { self.tell(.broken(at: jumped)) } }
        }, onEnd: { [weak self] problem in
            DispatchQueue.main.async { self?.tell(problem.map { .failed($0) } ?? .ended) }
        })
        self.sound = sound
        sound.allow(allowed)
        sound.start()
    }

    private func tell(_ event: Event) { if !stopped { onEvent?(event) } }
}
