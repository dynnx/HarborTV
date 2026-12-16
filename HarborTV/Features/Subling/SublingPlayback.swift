import AVFoundation
import Foundation
import Observation
import UIKit

extension SettingKey where Value == Bool {
    /// The master switch in Settings. Nothing of Subling runs while it is off; the player only offers to turn it on.
    static let sublingAvailable = SettingKey("subling.available", default: false)
    /// The switch in the player.
    static let sublingOn = SettingKey("subling.on", default: true)
    static let sublingTranslation = SettingKey("subling.translation", default: true)
    /// Furigana and pinyin above the words.
    static let sublingReadings = SettingKey("subling.readings", default: true)
    static let sublingUnderlines = SettingKey("subling.underlines", default: true)
}

extension SettingKey where Value == String {
    /// The language being learned and the viewer's own, as Subling's codes.
    static let sublingTarget = SettingKey("subling.target", default: "es")
    static let sublingNative = SettingKey("subling.native", default: SublingLanguage.ofDevice)
}

extension SettingKey where Value == SublingMeanings {
    static let sublingMeanings = SettingKey("subling.meanings", default: SublingMeanings.none)
}

/// Which words of the line carry a small translation underneath.
enum SublingMeanings: String, Codable, CaseIterable {
    case none, unknown, all
    var label: String {
        switch self {
        case .none: return "Off"
        case .unknown: return "Words I don't know"
        case .all: return "Every word"
        }
    }
}

struct SublingLanguage: Decodable, Hashable, Identifiable {
    var code: String
    var name: String
    var native: String
    var rtl: Bool
    var id: String { code }

    static var ofDevice: String {
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        return code == "zh" ? (Locale.current.language.script?.identifier == "Hant" ? "zh-TW" : "zh-CN") : (code == "nb" ? "no" : code)
    }

    /// Subling's code for a track's language; nil when the track does not say. Chinese tracks rarely say which
    /// Chinese, so they take the one being learned.
    static func code(of track: String?, target: String) -> String? {
        let raw = PlayerLanguage.normalize(track)
        guard !raw.isEmpty, raw != "und" else { return nil }
        let base = String(raw.prefix { $0 != "-" })
        switch base {
        case "zh": return target.hasPrefix("zh") || target == "yue" ? target : "zh-CN"
        case "tl", "fil": return target == "tl" ? "tl" : "fil"
        case "nb", "nn": return "no"
        case "iw": return "he"
        default: return base
        }
    }

    static let rightToLeft: Set<String> = ["ar", "he", "fa", "ur", "ps", "sd", "ug", "yi", "ku"]
}

enum SublingStatus: Int, CaseIterable {
    case new, learning, known, ignored
    var label: String {
        switch self {
        case .new: return "New"
        case .learning: return "Learning"
        case .known: return "Known"
        case .ignored: return "Ignore"
        }
    }
}

/// Subling over one video: follows mpv's subtitle text, finds its words and translation, and holds what the viewer is
/// looking at. The views draw it (SublingLayer, SublingCardView); `PlayerControls` sends it the remote.
@Observable
@MainActor
final class SublingPlayback {
    /// A piece of the line that stays together: one word with the punctuation stuck to it.
    struct Word: Identifiable, Equatable {
        var id: Int
        var before = ""
        var text: String
        var after = ""
        var key: String
        var status: Int
        var startsLine = false
        /// Followed by a space (Japanese, Chinese and Thai have none).
        var spaced = false
        var isWord: Bool { !key.isEmpty }
    }

    struct Line: Equatable {
        var text: String
        var words: [Word]
        var lang: String
        var start: Double?
        var end: Double?
        var indices: [Int] { words.indices.filter { words[$0].isWord } }
    }

    struct Meaning: Decodable, Equatable {
        struct Group: Decodable, Equatable { var pos: String; var terms: [String] }
        var translation: String
        var reading: String
        var base: String
        var note: String
        var dict: [Group]
    }

    struct More: Decodable, Equatable {
        struct Sense: Decodable, Equatable { var pos: String; var defs: [String] }
        struct Example: Decodable, Equatable { var text: String; var translation: String }
        var defs: [Sense]
        var examples: [Example]
    }

    @Observable
    final class Card {
        enum Saving: Equatable { case no, busy, saved, failed(String) }
        let word: Word
        let lang: String
        let sentence: String
        var status: Int
        var meaning: Meaning?
        var more: More?
        var error: String?
        var saving = Saving.no
        var marking = Saving.no
        /// Its place among the language's most used words; 0 when it is not among them.
        var rank: Int?
        init(word: Word, lang: String, sentence: String) {
            self.word = word; self.lang = lang; self.sentence = sentence; status = word.status
        }
    }

    let session: PlayerSession
    /// Subtitles made from the sound, when the video has none to learn from.
    let made: SublingMade
    private(set) var isShowing = false
    private(set) var line: Line?
    private(set) var translation: String?
    private(set) var readings: [String: String] = [:]
    private(set) var meanings: [String: String] = [:]
    /// Why there is nothing to show although Subling is on.
    private(set) var problem: String?
    private(set) var lang = "es"
    /// The word the remote is on, while moving between words.
    private(set) var focus: Int?
    private(set) var peek: String?
    private(set) var card: Card?

    @ObservationIgnored private let engine = SublingEngine.shared
    @ObservationIgnored private var lineTask: Task<Void, Never>?
    @ObservationIgnored private var translationTask: Task<Void, Never>?
    @ObservationIgnored private var peekTask: Task<Void, Never>?
    @ObservationIgnored private var cueTask: Task<Void, Never>?
    @ObservationIgnored private var cues: [String] = []
    @ObservationIgnored private var cuesFrom: String?
    @ObservationIgnored private var prefetchedTo = 0
    @ObservationIgnored private var wasPlaying = false
    /// Waiting for the line a step past the end of this one leads to: -1 or 1.
    @ObservationIgnored private var stepping: Int?
    /// What was selected before Subling picked its tracks, to put back when it is turned off.
    @ObservationIgnored private var before: (subtitle: Int?, secondary: Int?)?
    @ObservationIgnored private var picked: Int?
    @ObservationIgnored private var pickedSecondary: Int?
    @ObservationIgnored private var choiceWhenPicked: PlayerSubtitleChoice?
    @ObservationIgnored private var requestedOffer: String?
    /// Start listening as soon as the video plays.
    @ObservationIgnored private var wantsMade = false
    /// The show whose sound was being turned into subtitles when its last episode ended.
    private static var listenedTo: String?
    /// The lines before one made from the sound, which help to translate it.
    @ObservationIgnored private var contexts: [String: [String]] = [:]

    init(session: PlayerSession) {
        self.session = session
        made = SublingMade(session: session)
        made.onLine = { [weak self] cue, before in self?.translateAhead(cue, before: before) }
        // The next episode of a show that was being listened to goes on with it.
        if let item = session.request.item?.id, item == SublingPlayback.listenedTo { wantsMade = true }
        #if DEBUG
        if let language = ProcessInfo.processInfo.environment["HARBOR_MADE"] {
            AppSettings.shared[.sublingAvailable] = true
            AppSettings.shared[.sublingOn] = true
            AppSettings.shared[.sublingTarget] = language
            // `HARBOR_MADE_AFTER=<seconds>[:<seconds>]`: only after that long, and off again that much later.
            let waits = (ProcessInfo.processInfo.environment["HARBOR_MADE_AFTER"] ?? "").split(separator: ":").compactMap { Double($0) }
            wantsMade = waits.isEmpty
            Task { [weak self] in
                for (index, wait) in waits.enumerated() {
                    try? await Task.sleep(for: .seconds(wait))
                    self?.setMade(index == 0)
                }
            }
        }
        #endif
    }

    // MARK: Switches

    var isAvailable: Bool { AppSettings.shared[.sublingAvailable] }
    var isOn: Bool { isAvailable && AppSettings.shared[.sublingOn] }

    /// The switch in the player. Turning Subling on here also turns on the master switch in Settings.
    func setOn(_ on: Bool) {
        let settings = AppSettings.shared
        settings[.sublingOn] = on
        guard on, !settings[.sublingAvailable] else { return }
        settings[.sublingAvailable] = true
        Task {
            try? await SublingSync.shared.agreeOnLanguages()
            SublingSync.shared.start()
        }
    }

    /// The switch "Make subtitles from the sound", for this playback only.
    func setMade(_ on: Bool) {
        wantsMade = false
        if on { made.start(target) } else { made.stop() }
        SublingPlayback.listenedTo = on ? session.request.item?.id : nil
        refresh()
    }
    private var target: String { AppSettings.shared[.sublingTarget] }
    private var native: String { AppSettings.shared[.sublingNative] }
    /// The language of the sound when the file says it is another one than the one being learned.
    var spokenLanguage: String? {
        let state = session.state
        guard let track = state.audioTracks.first(where: { $0.id == state.audioID }), let spoken = SublingLanguage.code(of: track.lang, target: target),
              spoken.prefix(2) != target.prefix(2), !["mul", "zxx", "mis"].contains(spoken) else { return nil }
        return name(spoken)
    }
    var isStudying: Bool { focus != nil }
    var canStudy: Bool { isShowing && line?.indices.isEmpty == false }

    static func install() {
        RemoteSublingHooks.isAvailable = { _ in AppSettings.shared[.sublingAvailable] }
        RemoteSublingHooks.isEnabled = { _ in AppSettings.shared[.sublingOn] }
        RemoteSublingHooks.setEnabled = { _, on in AppSettings.shared[.sublingOn] = on }
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { _ in
            SublingEngine.shared.reset()
            MainActor.assumeIsolated { SublingSync.shared.profileChanged() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            guard AppSettings.shared[.sublingAvailable] else { return }
            SublingEngine.shared.flush()
            MainActor.assumeIsolated { SublingSync.shared.leave() }
        }
        SublingSync.shared.install()
    }

    // MARK: Following the player

    /// What the choice of tracks depends on; the layer calls `refresh()` whenever it changes.
    struct Inputs: Equatable {
        var on: Bool
        var playing: Bool
        var subtitle: Int?
        var tracks: Int
        var offers: Int
        var target: String
        var native: String
        var translate: Bool
        var made: Bool
        var message: String?
    }

    var inputs: Inputs {
        Inputs(on: isOn, playing: session.phase == .playing, subtitle: session.state.subtitleID, tracks: session.state.subtitleTracks.count,
               offers: session.subtitleOffers.count, target: target, native: native, translate: AppSettings.shared[.sublingTranslation],
               made: made.isOn, message: made.message)
    }

    func refresh() {
        guard isOn, session.phase == .playing else {
            // While a stream reopens the tracks are gone for a moment; they are picked again once it plays.
            if isOn { picked = nil; pickedSecondary = nil; requestedOffer = nil; before = nil } else { turnOff() }
            hideLine()
            if !isOn { made.stop() }
            return
        }
        if wantsMade { wantsMade = false; made.start(target) }
        if made.isOn {
            if madeLanguage != target { made.start(target) }
            return showMade()
        }
        chooseTracks()
    }

    @ObservationIgnored private var madeLanguage: String { made.language }

    /// The lines come from the sound: the video's own subtitles step aside.
    private func showMade() {
        if lang != target { readings = [:]; meanings = [:] }
        lang = target
        if before == nil { before = (session.state.subtitleID, session.state.secondarySubtitleID) }
        if pickedSecondary != nil { pickedSecondary = nil; session.engine?.selectSecondarySubtitle(before?.secondary) }
        show(true, problem: made.message)
    }

    private func code(_ track: PlayerTrack) -> String? { SublingLanguage.code(of: track.lang, target: target) }

    private func chooseTracks() {
        let state = session.state
        let tracks = state.subtitleTracks
        let current = tracks.first { $0.id == state.subtitleID }
        let usable = { (track: PlayerTrack) in !track.isImageSubtitle && !track.isForced }

        // The viewer picked another track themselves: that choice stands.
        let chosenByViewer = picked != nil && session.manualSubtitle != choiceWhenPicked
        let wanted = current.flatMap { code($0) == target && usable($0) ? $0 : nil }
            ?? tracks.first { code($0) == target && usable($0) && !$0.isHearingImpaired }
            ?? tracks.first { code($0) == target && usable($0) }
        // On a channel only what the viewer turned on is used: most have nothing in the language being learned, and
        // saying so on each of them would be in the way.
        if session.isLive {
            guard let current, usable(current), let spoken = code(current), spoken == target else {
                show(false, problem: made.message)
                return
            }
            lang = spoken
            return show(true, problem: nil)
        }
        if let wanted, !chosenByViewer {
            if before == nil { before = (state.subtitleID, state.secondarySubtitleID) }
            if picked != wanted.id {
                picked = wanted.id
                choiceWhenPicked = session.manualSubtitle
            }
            if state.subtitleID != wanted.id {
                session.engine?.selectSubtitle(wanted.id)
                return
            }
        } else if wanted == nil, !chosenByViewer, requestedOffer == nil,
                  let offer = session.subtitleOffers.first(where: { SublingLanguage.code(of: $0.lang, target: target) == target }) {
            // Nothing in the file: the subtitle addons may have it. Its track arrives like any other.
            if before == nil { before = (state.subtitleID, state.secondarySubtitleID) }
            requestedOffer = offer.url
            session.showForSubling(offer)
            problem = "Getting \(name(target)) subtitles…"
            return
        }

        guard let track = wanted != nil && !chosenByViewer ? wanted : current else {
            // Trailers and highlight clips rarely have subtitles; saying so each time would only cover the picture.
            if session.request.kind == .trailer { show(false, problem: made.message); return }
            show(false, problem: made.message ?? (requestedOffer != nil ? problem : "There are no \(name(target)) subtitles for this video. Pick a track under Subtitles, or have them made from the sound there."))
            return
        }
        if track.isImageSubtitle {
            show(false, problem: "These subtitles are pictures, so Subling can't read them. Pick another track under Subtitles.")
            return
        }
        let spoken = code(track) ?? target
        if spoken == native {
            show(false, problem: made.message ?? "There are no \(name(target)) subtitles for this video. The ones on now are in your own language.")
            return
        }
        if lang != spoken { readings = [:]; meanings = [:] }
        lang = spoken
        chooseTranslationTrack(tracks, besides: track)
        show(true, problem: nil)
        loadCues(of: track)
    }

    /// The video's own subtitles in the viewer's language are the best translation, and need no network. Files from
    /// addons don't count: they are often timed for another release and would put the wrong sentence under the line.
    private func chooseTranslationTrack(_ tracks: [PlayerTrack], besides track: PlayerTrack) {
        let wanted = AppSettings.shared[.sublingTranslation]
            ? tracks.first { $0.id != track.id && code($0) == native && $0.externalFilename == nil && !$0.isImageSubtitle && !$0.isForced } : nil
        guard wanted?.id != pickedSecondary else { return }
        pickedSecondary = wanted?.id
        session.engine?.selectSecondarySubtitle(wanted?.id)
    }

    private func show(_ on: Bool, problem: String?) {
        self.problem = problem
        if on != isShowing { isShowing = on }
        session.engine?.setSubtitlesHidden(on)
        if on { textChanged() } else { hideLine() }
    }

    private func turnOff() {
        guard isShowing || picked != nil || before != nil || problem != nil else { return }
        let state = session.state
        session.engine?.setSubtitlesHidden(false)
        if let before {
            // A track the viewer switched to in the meantime stays.
            if picked != nil, state.subtitleID == picked || session.manualSubtitle == choiceWhenPicked { session.engine?.selectSubtitle(before.subtitle) }
            if pickedSecondary != nil { session.engine?.selectSecondarySubtitle(before.secondary) }
        }
        before = nil
        picked = nil
        pickedSecondary = nil
        requestedOffer = nil
        problem = nil
        isShowing = false
    }

    /// The player is going away or into picture in picture, where only mpv can draw subtitles.
    func suspend() {
        leaveWords(resume: false)
        made.stop()
        turnOff()
        hideLine()
        cueTask?.cancel()
    }

    private func hideLine() {
        lineTask?.cancel()
        translationTask?.cancel()
        line = nil
        translation = nil
    }

    private func name(_ code: String) -> String { Locale(identifier: "en").localizedString(forIdentifier: code) ?? code }

    // MARK: The line

    private static func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// What is on screen now: the line made from the sound, or the one of the subtitle track.
    private var current: (text: String, start: Double?, end: Double?) {
        if made.isOn {
            guard let cue = made.shown else { return ("", nil, nil) }
            return (cue.text, made.position(of: cue.start), made.position(of: cue.end))
        }
        return (session.state.subtitleText, session.state.subtitleStart, session.state.subtitleEnd)
    }

    func textChanged() {
        guard isShowing else { return }
        let current = current
        let text = current.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // While the viewer is reading, the line stays until they step to another one.
        if isStudying, text.isEmpty || stepping == nil { return }
        lineTask?.cancel()
        guard !text.isEmpty else {
            hideLine()
            return
        }
        guard text != line?.text else {
            // What was still being said is finished now, just as it was.
            if made.isOn, translation == nil, made.shown?.draft == false { translateLine() }
            return
        }
        let lang = lang
        lineTask = Task { [weak self, engine] in
            let tokens: [Token]? = try? await engine.call("line", ["text": text, "lang": lang])
            guard let self, !Task.isCancelled else { return }
            self.line = Line(text: text, words: SublingPlayback.words(tokens ?? [Token(t: text, w: false, k: "", s: 0)]), lang: lang,
                             start: current.start ?? self.session.state.subtitleStart, end: current.end ?? self.session.state.subtitleEnd)
            self.translation = nil
            if let direction = self.stepping {
                self.stepping = nil
                self.setFocus(direction > 0 ? self.line?.indices.first : self.line?.indices.last)
            }
            self.translateLine()
            self.describeWords()
            self.prefetch(after: text)
        }
    }

    private struct Token: Decodable { var t: String; var w: Bool; var k: String; var s: Int }

    /// Joins punctuation to the words it belongs to, so a line never wraps between a word and its comma.
    private static func words(_ tokens: [Token]) -> [Word] {
        let opening = Set("¿¡([{«“‘\"'「『（【-–—")
        var out: [Word] = []
        var lead = ""
        var newLine = false
        for token in tokens {
            if token.w {
                var word = Word(id: out.count, text: token.t, key: token.k, status: token.s)
                word.before = lead
                word.startsLine = newLine
                lead = ""
                newLine = false
                out.append(word)
                continue
            }
            for character in token.t {
                if character.isNewline {
                    if !lead.isEmpty { out.append(Word(id: out.count, text: lead, key: "", status: 0, startsLine: newLine)); lead = "" }
                    newLine = true
                } else if character.isWhitespace {
                    if lead.isEmpty, !out.isEmpty { out[out.count - 1].spaced = true } else if !lead.isEmpty { lead.append(" ") }
                } else if lead.isEmpty, !out.isEmpty, !newLine, !out[out.count - 1].spaced {
                    out[out.count - 1].after.append(character)
                } else if opening.contains(character) || !lead.isEmpty || newLine || out.isEmpty {
                    lead.append(character)
                } else {
                    // A sign on its own between spaces ("…", "♪").
                    out.append(Word(id: out.count, text: String(character), key: "", status: 0))
                }
            }
        }
        if !lead.isEmpty { out.append(Word(id: out.count, text: lead, key: "", status: 0, startsLine: newLine)) }
        return out
    }

    /// Takes the line of the viewer's own-language track, or asks Subling's translators.
    func translateLine() {
        translationTask?.cancel()
        // A line that is still being said waits for its end.
        guard let line, AppSettings.shared[.sublingTranslation], !(made.isOn && made.shown?.draft == true) else {
            translation = nil
            return
        }
        let hasOwnTrack = pickedSecondary != nil
        if hasOwnTrack {
            let text = SublingPlayback.flat(session.state.secondarySubtitleText)
            if !text.isEmpty {
                translation = text
                return
            }
        }
        let (lang, native, text) = (line.lang, native, SublingPlayback.flat(line.text))
        let context = made.isOn ? contexts[text] ?? [] : []
        translationTask = Task { [weak self, engine] in
            struct Answer: Decodable { var text: String }
            // The two tracks rarely change at the same instant; only a line the other one really lacks is looked up.
            if hasOwnTrack { try? await Task.sleep(for: .milliseconds(700)) }
            guard !Task.isCancelled else { return }
            let answer: Answer? = try? await engine.call("translate", ["text": text, "sl": lang, "tl": native, "before": context])
            guard let self, !Task.isCancelled, self.line?.text == line.text else { return }
            self.translation = answer?.text
        }
    }

    func secondaryTextChanged() {
        guard isShowing, pickedSecondary != nil, !isStudying || translation == nil else { return }
        translateLine()
    }

    /// Readings above and meanings under the words, as far as they are turned on.
    func describeWords() {
        guard let line else { return }
        let keys = line.words.filter(\.isWord)
        if AppSettings.shared[.sublingReadings], ["ja", "zh-CN", "zh-TW", "yue"].contains(line.lang) {
            let missing = Array(Set(keys.map(\.text)).filter { readings[$0] == nil })
            if !missing.isEmpty {
                Task { [weak self, engine] in
                    guard let found: [String: String] = try? await engine.call("readings", ["words": missing, "lang": line.lang]),
                          let self, self.lang == line.lang else { return }
                    for word in missing { self.readings[word] = found[word] ?? "" }
                }
            }
        }
        let mode = AppSettings.shared[.sublingMeanings]
        if mode != .none {
            let wanted = keys.filter { mode == .all || $0.status <= 1 }.map(\.key)
            Task { [weak self] in await self?.fetchMeanings(wanted, lang: line.lang) }
        }
    }

    private func fetchMeanings(_ keys: [String], lang: String) async {
        let missing = Array(Set(keys)).filter { meanings[$0] == nil }
        guard !missing.isEmpty else { return }
        guard let found: [String: String] = try? await engine.call("glosses", ["words": missing, "sl": lang, "tl": native]), lang == self.lang else { return }
        for key in missing { meanings[key] = found[key] ?? "" }
    }

    /// Whether `word` carries a translation underneath with the current setting.
    func shownMeaning(_ word: Word) -> String? {
        let mode = AppSettings.shared[.sublingMeanings]
        guard word.isWord, mode == .all || (mode == .unknown && word.status <= 1), let text = meanings[word.key], !text.isEmpty else { return nil }
        return text
    }

    func shownReading(_ word: Word) -> String? {
        guard word.isWord, AppSettings.shared[.sublingReadings], let text = readings[word.text], !text.isEmpty else { return nil }
        return text
    }

    // MARK: Translating ahead

    /// A line made from the sound is often ready before it is said: Subling keeps the translation until then.
    private func translateAhead(_ cue: MadeSchedule.Cue, before: [String]) {
        guard AppSettings.shared[.sublingTranslation] else { return }
        let text = SublingPlayback.flat(cue.text)
        if contexts.count > 500 { contexts.removeAll() }
        contexts[text] = before
        let (lang, native) = (target, native)
        struct Ignored: Decodable { init(from decoder: Decoder) throws {} }
        Task { [engine] in let _: Ignored? = try? await engine.call("translate", ["text": text, "sl": lang, "tl": native, "before": before]) }
    }

    /// A subtitle that came as its own file can be read whole, so coming lines are translated before they are due.
    private func loadCues(of track: PlayerTrack) {
        guard pickedSecondary == nil, AppSettings.shared[.sublingTranslation], track.isExternal, let address = track.externalFilename,
              address != cuesFrom, let url = URL(string: address), url.scheme?.hasPrefix("http") == true else { return }
        cuesFrom = address
        cues = []
        prefetchedTo = 0
        cueTask?.cancel()
        cueTask = Task { [weak self, engine] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), data.count < 4_000_000, !Task.isCancelled,
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252),
                  let found: [String] = try? await engine.call("cues", ["text": text]), let self, self.cuesFrom == address else { return }
            self.cues = found
            if let line = self.line { self.prefetch(after: line.text) }
        }
    }

    private func prefetch(after text: String) {
        guard !cues.isEmpty, pickedSecondary == nil, let index = cues.firstIndex(of: SublingPlayback.flat(text)) else { return }
        // Ask again once half of the last batch has been shown, or after a jump.
        guard index + 10 > prefetchedTo || index + 40 < prefetchedTo else { return }
        let range = (index + 1)..<min(cues.count, index + 21)
        guard !range.isEmpty else { return }
        prefetchedTo = range.upperBound
        let (lines, lang, native) = (Array(cues[range]), lang, native)
        Task { [engine] in let _: [String?]? = try? await engine.call("translateBatch", ["lines": lines, "sl": lang, "tl": native]) }
    }

    // MARK: Moving between words

    /// Pauses and puts the remote on the first word the viewer does not know.
    func enterWords() -> Bool {
        guard canStudy, let line else { return false }
        wasPlaying = !session.state.paused
        if wasPlaying { session.setPaused(true) }
        setFocus(line.indices.first { line.words[$0].status == 0 } ?? line.indices.first)
        return true
    }

    func leaveWords(resume: Bool) {
        guard isStudying || card != nil else { return }
        focus = nil
        peek = nil
        card = nil
        stepping = nil
        peekTask?.cancel()
        made.release()
        if resume, wasPlaying { session.setPaused(false) }
        textChanged()
    }

    /// One word over. Past either end the video moves to the line before or after and stays paused there.
    func move(_ direction: Int, withinLine: Bool = false) {
        guard let line, let focus, stepping == nil else { return }
        let direction = SublingLanguage.rightToLeft.contains(line.lang) ? -direction : direction
        let indices = line.indices
        guard let at = indices.firstIndex(of: focus) else { return }
        if indices.indices.contains(at + direction) {
            setFocus(indices[at + direction])
        } else if !withinLine {
            stepping = direction
            if made.isOn { made.step(direction) } else { session.engine?.stepSubtitle(direction) }
            // The first and last line have nowhere to go.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if let self, self.stepping != nil, self.line == line { self.stepping = nil }
            }
        }
    }

    private func setFocus(_ index: Int?) {
        focus = index
        peek = nil
        peekTask?.cancel()
        guard let index, let line, line.words.indices.contains(index) else { return }
        let word = line.words[index]
        if let known = meanings[word.key] {
            peek = known
            return
        }
        peekTask = Task { [weak self] in
            // Passing over a word is not a question about it.
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            await self.fetchMeanings([word.key], lang: line.lang)
            if !Task.isCancelled, self.focus == index { self.peek = self.meanings[word.key] }
        }
    }

    // MARK: The word card

    func openCard() -> Bool {
        guard let line, let focus, line.words.indices.contains(focus) else { return false }
        let card = Card(word: line.words[focus], lang: line.lang, sentence: SublingPlayback.flat(line.text))
        self.card = card
        loadCard(card)
        return true
    }

    func loadCard(_ card: Card) {
        card.error = nil
        let arguments = ["word": card.word.text, "lang": card.lang, "native": native], title = videoTitle
        Task { [engine] in
            do {
                let meaning: Meaning = try await engine.call("meaning", arguments)
                card.meaning = meaning
                let entry = ["word": card.word.text, "lang": card.lang, "translation": meaning.translation, "sentence": card.sentence, "title": title]
                let _: Bool? = try? await engine.call("history.add", ["entry": entry])
            } catch { card.error = error.localizedDescription }
        }
        Task { [engine] in card.rank = try? await engine.call("rank", arguments) }
        Task { [engine] in card.more = try? await engine.call("more", arguments) }
    }

    func closeCard() { card = nil }

    private var videoTitle: String { [session.request.title, session.request.subtitle].compactMap { $0 }.joined(separator: " · ") }

    /// Goes back to the start of the card's line; leaving the words then plays it.
    func replayLine() {
        guard !session.isLive, let start = line?.start else { return }
        wasPlaying = true
        session.seek(to: max(0, start - 0.2))
    }
    var canReplay: Bool { !session.isLive && line?.start != nil }

    /// Keeps the line, with its place in the video, in Subling's bookmarks.
    func bookmarkLine() {
        guard let card, let line, let start = line.start, card.marking != .busy, card.marking != .saved else { return }
        card.marking = .busy
        let request = session.request, key = request.episode?.id ?? request.item?.id ?? request.title
        // Subling knows a video by its address. This one never opens anything; it only keeps episodes apart.
        let page = "https://harbor.invalid/watch/\(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "video")"
        let bookmark: [String: Any] = ["url": page, "title": videoTitle, "site": "Harbor", "time": start, "text": card.sentence, "translation": translation ?? "", "lang": card.lang]
        Task { [engine] in
            struct Kept: Decodable { var id: String }
            do { let _: Kept = try await engine.call("bookmarks.add", ["bookmark": bookmark]); card.marking = .saved } catch { card.marking = .failed(error.localizedDescription) }
        }
    }

    func setStatus(_ status: SublingStatus) {
        guard let card else { return }
        card.status = status.rawValue
        mark(card.word.key, status.rawValue)
        Task { [engine] in
            let _: Int? = try? await engine.call("words.set", ["lang": card.lang, "word": card.word.key, "status": status.rawValue, "explicit": true])
        }
    }

    private func mark(_ key: String, _ status: Int) {
        guard var line else { return }
        for index in line.words.indices where line.words[index].key == key { line.words[index].status = status }
        self.line = line
    }

    func saveCard() {
        guard let card, let line, card.saving != .busy, card.saving != .saved else { return }
        card.saving = .busy
        let definition = (card.more?.defs ?? []).flatMap(\.defs).prefix(3).joined(separator: "\n")
        let request = session.request
        var note: [String: Any] = [
            "word": card.word.text, "lang": card.lang, "sentence": card.sentence, "sentenceTranslation": translation ?? "",
            "wordTranslation": card.meaning?.translation ?? "", "reading": card.meaning?.reading ?? "", "definition": definition,
            "title": [request.title, request.subtitle].compactMap { $0 }.joined(separator: " · "), "site": "Harbor",
            "key": request.episode?.id ?? request.item?.id ?? request.title,
        ]
        if let start = line.start { note["time"] = start }
        if let end = line.end { note["end"] = end }
        Task { [weak self, engine] in
            do {
                let _: String = try await engine.call("save", ["note": note, "learning": true])
                card.saving = .saved
                if card.status == 0 { card.status = 1; self?.mark(card.word.key, 1) }
            } catch {
                card.saving = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Sound

    func speakFocused() {
        guard let line, let focus, line.words.indices.contains(focus) else { return }
        SublingVoice.shared.say(line.words[focus].text, lang: line.lang)
    }
}

/// Says a word or a line: Google's voice as Subling uses it, else the Apple TV's own.
@MainActor
final class SublingVoice {
    static let shared = SublingVoice()
    private var player: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    private var task: Task<Void, Never>?

    func say(_ text: String, lang: String) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["HARBOR_SILENT"] != nil { return }
        #endif
        task?.cancel()
        player?.stop()
        synthesizer.stopSpeaking(at: .immediate)
        task = Task {
            let sound: String? = try? await SublingEngine.shared.call("speech", ["text": text, "lang": lang])
            guard !Task.isCancelled else { return }
            if let data = sound.flatMap({ Data(base64Encoded: $0) }), let player = try? AVAudioPlayer(data: data), player.play() {
                self.player = player
                return
            }
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: lang)
            synthesizer.speak(utterance)
        }
    }
}
