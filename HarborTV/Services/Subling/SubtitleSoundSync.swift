import Foundation
import Observation
import UIKit

/// Moves subtitles so they fit what is being said. It listens to a minute or two of the sound (on this device, the way
/// Subling's made subtitles do), notes when each subtitle line comes up, and finds the shift that fits best.
@MainActor @Observable
final class SubtitleSoundSync {
    /// A subtitle line and when it was on screen, with the delay that was set then.
    struct Line { var text: String; var from: Double; var to: Double }
    enum Phase: Equatable { case off, preparing, listening(Double) }

    private(set) var phase: Phase = .off
    var isOn: Bool { phase != .off }
    var detail: String {
        switch phase {
        case .off: "Listens for a minute while you watch"
        case .preparing: "Getting ready"
        case .listening(let part): "Keep watching, \(Int(part * 100))%"
        }
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var listener: MadeListener?
    @ObservationIgnored private var base = 0.0
    @ObservationIgnored private var begin = 0.0
    @ObservationIgnored private var words: [MadeWord] = []
    @ObservationIgnored private var heard = 0.0
    @ObservationIgnored private var failure: String?

    func stop() {
        task?.cancel(); task = nil
        listener?.stop(); listener = nil
        phase = .off
    }

    /// `sample`: the line on screen now and the player's position. `done`: the shift to add (nil: none), and what to tell.
    func start(_ source: MadeSound.Source, language: String?, sample: @escaping () async -> (text: String, position: Double)?,
               done: @escaping (Double?, String) -> Void) {
        stop()
        words = []; heard = 0; base = 0; failure = nil
        phase = .preparing
        task = Task { [weak self] in
            let result = await self?.run(source, Self.short(language) ?? "en", sample)
            guard !Task.isCancelled else { return }
            self?.stop()
            if let result { done(result.shift, result.message) }
        }
    }

    private func run(_ given: MadeSound.Source, _ language: String, _ sample: () async -> (text: String, position: Double)?) async -> (shift: Double?, message: String)? {
        guard MadeSound.isSupported else { return (nil, "This build can't read sound.") }
        if let problem = await AppleEars.problem(language) { return (nil, problem) }
        if await !AppleEars.installed(language), await !Self.mayDownload(language) { return (nil, "The speech files were not downloaded.") }
        guard !Task.isCancelled, let first = await sample(), let ears = AppleEars.make(language, live: false) else { return nil }
        // A little from before too: the words of a late subtitle were already said.
        let start = max(0, first.position - 20)
        var source = given
        source.start = start
        begin = start
        let listener = MadeListener(language: language, ears: ears)
        listener.onEvent = { [weak self] event in MainActor.assumeIsolated { self?.handle(event) } }
        self.listener = listener
        listener.allow(65)
        listener.start(source)

        var lines: [Line] = [], current: Line?, last = first.position, nextTry = first.position + 45
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
            if let failure { return (nil, failure) }
            guard !Task.isCancelled, let now = await sample() else { return nil }
            if now.position < last - 1 || now.position > last + 15 { return (nil, "Stopped matching the subtitles because you skipped. Try again.") }
            let text = now.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text != current?.text ?? "" {
                if var line = current { line.to = now.position; lines.append(line) }
                // The line that was up already when this began has no known start.
                current = text.isEmpty ? nil : Line(text: text, from: now.position, to: now.position)
            }
            last = now.position
            listener.allow(last - start + 45)
            phase = heard > 0 ? .listening(min(0.99, (last - first.position) / 120)) : .preparing
            guard last >= nextTry else { continue }
            nextTry += 15
            if let shift = Self.shift(lines: Array(lines.dropFirst()), words: words, from: start, to: heard) {
                return abs(shift) < 0.15 ? (nil, "The subtitles already fit the sound.")
                    : (shift, "Subtitles moved \(String(format: "%.1f", abs(shift))) s \(shift > 0 ? "later" : "earlier").")
            }
            if last > first.position + 120 { return (nil, "Couldn't tell from the sound, so nothing was changed. A part with more talking works better.") }
        }
        return nil
    }

    private func handle(_ event: MadeListener.Event) {
        switch event {
        case .opened(let opened):
            base = opened.startTime
            // This stream doesn't count from zero, so the place to start was off by that much.
            if base > 1 { listener?.seek(begin + base) }
        case .words(let new, let final, let until):
            guard final, let clock = listener?.clock else { return }
            words += new.map { MadeWord(text: $0.text, start: clock.video($0.start) - base, end: clock.video($0.end) - base) }
            heard = max(heard, clock.video(until) - base)
        case .failed(let message): failure = message
        case .loading, .broken, .ended: break
        }
    }

    // MARK: Finding the shift

    /// Seconds to add so the lines fit the words heard between `from` and `to`; nil when it isn't clear.
    nonisolated static func shift(lines: [Line], words: [MadeWord], from: Double, to: Double) -> Double? {
        guard lines.count >= 5, words.count >= 12 else { return nil }
        return byWords(lines, words) ?? byTalking(lines, words, from, to)
    }

    private nonisolated static func pieces(_ text: String) -> [String] {
        text.replacingOccurrences(of: "<[^>]+>|\\[[^\\]]*\\]|\\([^)]*\\)", with: " ", options: .regularExpression)
            .lowercased().replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Same language: the same words are in both.
    private nonisolated static func byWords(_ lines: [Line], _ words: [MadeWord]) -> Double? {
        var said: [String: [Double]] = [:]
        for word in words { for piece in pieces(word.text) where piece.count >= 3 { said[piece, default: []].append(word.start) } }
        var found: [(line: Int, shift: Double, first: Bool)] = []
        for (index, line) in lines.enumerated() {
            let parts = pieces(line.text), total = Double(max(1, parts.reduce(0) { $0 + $1.count }))
            var before = 0
            for (place, part) in parts.enumerated() {
                let guess = line.from + (line.to - line.from) * 0.85 * Double(before) / total
                before += part.count
                for time in said[part] ?? [] where abs(time - guess) <= 25 { found.append((index, time - guess, place == 0)) }
            }
        }
        func near(_ shift: Double) -> [(line: Int, shift: Double, first: Bool)] { found.filter { abs($0.shift - shift) < 0.6 } }
        func strength(_ shift: Double) -> Int { near(shift).count }
        let tries = stride(from: -25.0, through: 25.0, by: 0.2).map { (shift: $0, count: strength($0)) }
        guard let best = tries.max(by: { $0.count < $1.count }), best.count >= 8 else { return nil }
        let other = tries.filter { abs($0.shift - best.shift) > 2 }.map(\.count).max() ?? 0
        let fits = near(best.shift)
        guard Double(best.count) >= Double(other) * 1.7, Set(fits.map(\.line)).count >= 4 else { return nil }
        let starts = fits.filter(\.first).map(\.shift)
        return median(starts.count >= 4 ? starts : fits.map(\.shift))
    }

    /// Another language: lines are up while somebody talks, and gone in the pauses.
    private nonisolated static func byTalking(_ lines: [Line], _ words: [MadeWord], _ from: Double, _ to: Double) -> Double? {
        let step = 0.1, first = lines[0].from, last = lines[lines.count - 1].to
        guard last - first >= 60, lines.count >= 12, to - from > 60 else { return nil }
        var talk = [Double](repeating: 0, count: Int((to - from) / step) + 1)
        for word in words {
            let a = max(0, Int((word.start - from) / step)), b = min(talk.count - 1, Int((max(word.end, word.start + 0.2) - from) / step))
            if a <= b { for i in a...b { talk[i] = 1 } }
        }
        var shown = [Double](repeating: 0, count: Int((last - first) / step) + 1)
        for line in lines {
            let a = max(0, Int((line.from - first) / step)), b = min(shown.count - 1, Int((line.to - first) / step))
            if a <= b { for i in a...b { shown[i] = 1 } }
        }
        func fit(_ shift: Double) -> Double {
            let offset = Int(((first + shift - from) / step).rounded())
            let low = max(0, -offset), high = min(shown.count, talk.count - offset)
            guard high - low >= Int(45 / step) else { return -1 }
            var n = 0.0, x = 0.0, y = 0.0, xy = 0.0
            for i in low..<high { n += 1; x += shown[i]; y += talk[i + offset]; xy += shown[i] * talk[i + offset] }
            let spread = (x * (n - x) * y * (n - y)).squareRoot()
            return spread > 0 ? (n * xy - x * y) / spread : -1
        }
        let tries = stride(from: -20.0, through: 20.0, by: step).map { (shift: $0, fit: fit($0)) }
        guard let best = tries.max(by: { $0.fit < $1.fit }), best.fit >= 0.45 else { return nil }
        let other = tries.filter { abs($0.shift - best.shift) > 1.5 }.map(\.fit).max() ?? -1
        return best.fit - other >= 0.12 ? best.shift : nil
    }

    private nonisolated static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    // MARK: Language

    /// "eng", "en-US" → "en".
    private static func short(_ language: String?) -> String? {
        guard let language, !language.isEmpty, language != "und" else { return nil }
        return Locale.Language(identifier: language).languageCode?.identifier(.alpha2) ?? language
    }

    /// Nothing is downloaded without a yes.
    private static func mayDownload(_ language: String) async -> Bool {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let top else { return false }
        let name = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        return await withCheckedContinuation { go in
            let alert = UIAlertController(title: "Download speech files for \(name)?",
                message: "Harbor matches the subtitles by listening to the film on this device. Apple's speech files for this language are downloaded once. The sound stays here.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Not now", style: .cancel) { _ in go.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "Download", style: .default) { _ in go.resume(returning: true) })
            top.present(alert, animated: true)
        }
    }
}
