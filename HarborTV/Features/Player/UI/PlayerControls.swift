import Foundation
import Observation
import SwiftUI
import UIKit

enum PlayerPanelKind: String, Identifiable, Hashable {
    case audio, subtitles, subling, speed, streams, episodes, chapters, channels, video, picture, info, sleep, harbors
    /// Not a panel: the menu row's Record button for live channels (PlayerSession+Recording.swift).
    case record
    var id: String { rawValue }

    /// The panel this one is opened from, for those without a button of their own.
    var parent: PlayerPanelKind? {
        switch self {
        case .subling: return .subtitles
        case .picture: return .video
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .audio: return "Audio"
        case .subtitles: return "Subtitles"
        case .subling: return "Subling"
        case .speed: return "Speed & Loop"
        case .streams: return "Streams"
        case .episodes: return "Episodes"
        case .chapters: return "Chapters"
        case .channels: return "Channels"
        case .video: return "Video"
        case .picture: return "Picture"
        case .info: return "Info"
        case .sleep: return "Sleep Timer"
        case .harbors: return "Cast to another screen"
        case .record: return "Record"
        }
    }

    var symbol: String {
        switch self {
        case .audio: return "speaker.wave.2"
        case .subtitles: return "captions.bubble"
        case .subling: return "character.book.closed"
        case .speed: return "gauge.with.dots.needle.67percent"
        case .streams: return "square.stack.3d.up"
        case .episodes: return "list.and.film"
        case .chapters: return "list.bullet"
        case .channels: return "tv"
        case .video: return "aspectratio"
        case .picture: return "slider.horizontal.3"
        case .info: return "info.circle"
        case .sleep: return "moon.zzz"
        case .harbors: return "rectangle.on.rectangle.angled"
        case .record: return "record.circle"
        }
    }
}

/// The player chrome's state machine: which layer owns the remote, the pending scrub, and auto-hide.
///
/// - `hidden` / `transport`: the UIKit surface has focus; presses drive playback directly.
/// - `menu`: the bottom row of panel buttons has (SwiftUI) focus.
/// - `panel`: a side panel has focus.
@Observable
@MainActor
final class PlayerControls {
    enum Mode: Equatable {
        case hidden, transport, menu
        case panel(PlayerPanelKind)
        /// Moving between the words of Subling's line, and reading about one.
        case words, wordCard
    }

    let session: PlayerSession
    let subling: SublingPlayback
    var mode: Mode = .transport
    /// Where a scrub would land if committed; nil when not scrubbing.
    var scrubTarget: Double?
    /// The panel button to focus when the menu row appears.
    var menuFocus: PlayerPanelKind?

    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var scrubBase = 0.0
    @ObservationIgnored private var panActive = false
    @ObservationIgnored private var holding = false
    @ObservationIgnored private var speedHoldBoosting = false
    @ObservationIgnored private var lastSeek: (target: Double, at: Date)?
    /// Back from a panel inside a panel: the outer one puts focus on the row that led there.
    @ObservationIgnored private(set) var cameFrom: PlayerPanelKind?

    init(session: PlayerSession) {
        self.session = session
        subling = SublingPlayback(session: session)
    }

    var chromeVisible: Bool { mode != .hidden }
    /// True when the UIKit surface should own focus.
    var surfaceHasFocus: Bool {
        if case .failed = session.phase { return false }
        return mode == .hidden || mode == .transport || mode == .words
    }

    /// The panels that make sense for what is playing, in menu order.
    var panels: [PlayerPanelKind] {
        var list: [PlayerPanelKind] = []
        if session.isLive { list += [.channels, .record] }
        if session.hasEpisodes { list.append(.episodes) }
        if !session.request.chapters.isEmpty { list.append(.chapters) }
        // Something to listen to has no subtitles and no picture to set.
        if !session.request.parts.isEmpty { return list + [.speed, .sleep, .info] }
        list += [.audio, .subtitles]
        if !session.isLive { list.append(.speed) }
        if session.request.kind == .video, session.request.item != nil { list.append(.streams) }
        list.append(.video)
        if session.castTitle != nil || session.canCastToTVs { list.append(.harbors) }
        list += [.sleep, .info]
        return list
    }

    // MARK: Visibility

    func showTransport() {
        if mode == .hidden {
            mode = .transport
            session.armSkipPrompt()
        }
        scheduleHide()
    }

    func hide() {
        hideTask?.cancel()
        scrubTarget = nil
        panActive = false
        mode = .hidden
    }

    func openMenu() {
        scrubTarget = nil
        if menuFocus == nil || !panels.contains(menuFocus!) { menuFocus = panels.first }
        mode = .menu
        scheduleHide()
    }

    func open(_ panel: PlayerPanelKind) {
        menuFocus = panel.parent ?? panel
        cameFrom = nil
        session.viewerIsHere()
        scheduleHide()
        if panel == .record {
            // An action: the menu row stays up and its button turns into "Stop recording".
            session.toggleRecording()
            return
        }
        switch panel {
        case .streams: Task { await session.loadAlternatives() }
        case .channels: session.loadLiveChannels()
        default: break
        }
        mode = .panel(panel)
    }

    /// Menu/Back inside the SwiftUI layers: panel → menu row → transport.
    func back() {
        if case .failed = session.phase { return session.close() }
        switch mode {
        case .panel(let panel):
            if let parent = panel.parent {
                cameFrom = panel
                mode = .panel(parent)
            } else {
                mode = .menu
            }
            scheduleHide()
        case .menu:
            mode = .transport
            scheduleHide()
        case .transport: hide()
        case .wordCard:
            subling.closeCard()
            mode = .words
        case .words: leaveWords()
        case .hidden: session.close()
        }
    }

    /// Returns the remote to the transport (used when the error screen appears).
    func dismissPanels() {
        hideTask?.cancel()
        scrubTarget = nil
        subling.leaveWords(resume: false)
        mode = .transport
    }

    // MARK: Subling

    private func enterWords() {
        guard subling.enterWords() else { return }
        hideTask?.cancel()
        scrubTarget = nil
        mode = .words
    }

    /// Back to the picture. `resume` starts playback again if it was playing before.
    func leaveWords(resume: Bool = true) {
        guard mode == .words || mode == .wordCard else { return }
        subling.leaveWords(resume: resume)
        mode = .hidden
    }

    @ObservationIgnored private var wordPan: CGFloat = 0

    private func handleWords(_ command: PlayerRemoteCommand) {
        switch command {
        case .step(let direction): subling.move(direction)
        case .hold(let direction, let tick): if tick.isMultiple(of: 2) { subling.move(direction, withinLine: true) }
        case .select:
            if subling.openCard() { mode = .wordCard }
        case .up, .swipeUp: subling.speakFocused()
        case .playPause, .menu, .down, .swipeDown: leaveWords()
        case .panBegan: wordPan = 0
        case .panChanged(let fraction):
            // A swipe across the whole surface passes about eight words.
            while abs(fraction - wordPan) >= 0.12 {
                let direction = fraction > wordPan ? 1 : -1
                wordPan += CGFloat(direction) * 0.12
                subling.move(direction, withinLine: true)
            }
        case .holdEnded, .panEnded, .speedHoldBegan, .speedHoldEnded: break
        }
    }

    /// The viewer touched the remote: whatever is on screen stays for its full time again.
    func noteActivity() {
        if hideDelay != nil { scheduleHide() }
    }

    /// A press or swipe the SwiftUI layers had first.
    func remoteTouched() {
        session.viewerIsHere()
        noteActivity()
    }

    /// How long the current layer stays without a touch of the remote; nil when it does not leave by itself.
    private var hideDelay: Duration? {
        switch mode {
        // Paused, or with a scrub waiting for its click, there is more to look at.
        case .transport: return .seconds(session.state.paused || scrubTarget != nil ? 10 : 4)
        case .menu: return .seconds(session.state.paused ? 10 : 6)
        // Adjusting the picture means looking at it for a while.
        case .panel(.picture): return .seconds(45)
        // Another device is being looked for, or its code walked over to.
        case .panel(.harbors): return .seconds(120)
        case .panel: return .seconds(15)
        case .hidden, .words, .wordCard: return nil
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard let delay = hideDelay else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.hideDelay != nil else { return }
            // Nothing to watch yet, a button still down, or VoiceOver reading the buttons out.
            if self.session.phase != .playing || self.holding || self.panActive || (self.mode != .transport && UIAccessibility.isVoiceOverRunning) {
                self.scheduleHide()
            } else {
                self.hide()
            }
        }
    }

    /// Play/Pause pressed while the menu row or a panel has the remote.
    func playPauseFromMenu() {
        session.togglePause()
        scheduleHide()
    }

    // MARK: Remote

    func handle(_ command: PlayerRemoteCommand) {
        let session = session
        session.viewerIsHere()
        if mode == .words {
            handleWords(command)
            return
        }
        switch command {
        case .select:
            if let target = scrubTarget {
                commitScrub(target)
            } else if session.upNext != nil {
                session.playNextNow()
            } else if session.skipPromptArmed, session.activeSkip != nil, AppSettings.shared[.playerShowSkipButton] {
                session.skipActiveSegment()
            } else if session.isLive, mode == .hidden {
                // Live TV: the first click only brings up the channel banner; Up and Down are busy zapping.
            } else {
                session.togglePause()
            }
            showTransport()

        case .playPause:
            if let target = scrubTarget {
                commitScrub(target)
                session.setPaused(false)
            } else {
                session.togglePause()
            }
            showTransport()

        case .menu:
            if scrubTarget != nil {
                scrubTarget = nil
                panActive = false
            } else if session.upNext != nil {
                session.cancelUpNext()
            } else if mode == .transport, session.phase == .playing {
                hide()
            } else {
                session.close()
            }

        case .up:
            if session.isLive, mode == .hidden { session.stepChannel(1) } else if subling.canStudy, scrubTarget == nil { enterWords() } else { showTransport() }

        case .down:
            if session.isLive, mode == .hidden { session.stepChannel(-1) } else { openMenu() }

        case .step(let direction):
            showTransport()
            guard session.isSeekable else { return }
            let step = PlayerSettingsOptions.seekStep(direction)
            if let target = scrubTarget {
                scrubTarget = clamp(target + Double(direction) * step)
            } else {
                // Quick repeated clicks add up even though the engine has not reported the last seek yet.
                let base = lastSeek.flatMap { Date().timeIntervalSince($0.at) < 1.2 ? $0.target : nil } ?? session.state.position
                let target = clamp(base + Double(direction) * step)
                lastSeek = (target, Date())
                session.seek(to: target)
            }

        case .hold(let direction, let tick):
            showTransport()
            guard session.isSeekable else { return }
            holding = true
            let step = PlayerSettingsOptions.seekStep(direction)
            // Accelerate the longer the button is held.
            let multiplier: Double = tick < 6 ? 1 : (tick < 14 ? 2 : (tick < 28 ? 4 : 8))
            let base = scrubTarget ?? session.state.position
            scrubTarget = clamp(base + Double(direction) * step * multiplier)

        case .holdEnded:
            holding = false
            if let target = scrubTarget, !panActive { commitScrub(target) }
            scheduleHide()

        case .speedHoldBegan:
            // With a scrub or the Up Next card waiting, or nothing to speed up, the hold stays a plain press.
            speedHoldBoosting = scrubTarget == nil && session.upNext == nil && session.beginSpeedBoost()

        case .speedHoldEnded(let cancelled):
            if speedHoldBoosting {
                speedHoldBoosting = false
                session.endSpeedBoost()
            } else if !cancelled {
                handle(.playPause)
            }

        case .panBegan:
            guard session.isSeekable else {
                showTransport()
                return
            }
            // A swipe on a hidden, playing picture only brings the controls up: resting thumbs must not scrub.
            if mode == .hidden, !session.state.paused {
                showTransport()
                panActive = false
                return
            }
            showTransport()
            panActive = true
            scrubBase = scrubTarget ?? session.state.position

        case .panChanged(let fraction):
            guard panActive, session.isSeekable else { return }
            let duration = session.state.duration
            // A full swipe covers a quarter of the runtime, at least two minutes.
            let span = min(duration, max(120, duration * 0.25))
            scrubTarget = clamp(scrubBase + Double(fraction) * span)

        case .panEnded:
            panActive = false
            scheduleHide()

        case .swipeUp:
            if subling.canStudy, scrubTarget == nil { enterWords() } else { showTransport() }

        case .swipeDown:
            openMenu()
        }
    }

    private func commitScrub(_ target: Double) {
        scrubTarget = nil
        panActive = false
        lastSeek = (target, Date())
        session.seek(to: target)
    }

    private func clamp(_ seconds: Double) -> Double {
        min(max(0, seconds), max(0, session.state.duration - 1))
    }
}

enum PlayerTimeFormat {
    /// "1:02:03" or "2:03".
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func wallClock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func bitrate(_ bitsPerSecond: Int) -> String {
        guard bitsPerSecond > 0 else { return "—" }
        let mbps = Double(bitsPerSecond) / 1_000_000
        return mbps >= 1 ? String(format: "%.1f Mbps", mbps) : String(format: "%.0f kbps", Double(bitsPerSecond) / 1000)
    }

    static func signedSeconds(_ seconds: Double) -> String {
        if abs(seconds) < 0.0005 { return "0 s" }
        let tenths = seconds * 10
        return String(format: abs(tenths - tenths.rounded()) < 0.001 ? "%+.1f s" : "%+.2f s", seconds)
    }
}
