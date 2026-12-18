import SwiftUI

/// Recording's seams: Live TV installs these (`LiveRecorder.install()`), so the player can offer Record
/// without knowing where recordings are kept.
@MainActor
enum PlayerRecordingHooks {
    /// Seconds recorded so far while `session` is being recorded, nil otherwise.
    static var elapsed: (PlayerSession) -> Double? = { _ in nil }
    /// Start recording `session`, or stop when it is being recorded.
    static var toggle: (PlayerSession) -> Void = { _ in }
    /// The session is about to open its stream (again): mpv would overwrite the file being recorded.
    static var willOpen: (PlayerSession) -> Void = { _ in }
    /// The session is stopping and its engine is going away.
    static var closed: (PlayerSession) -> Void = { _ in }
}

extension PlayerSession {
    /// Seconds recorded so far, nil when this playback is not being recorded.
    var recordingElapsed: Double? { PlayerRecordingHooks.elapsed(self) }

    func toggleRecording() {
        guard isLive else { return }
        PlayerRecordingHooks.toggle(self)
    }
}

extension PlayerControls {
    /// The menu row's text for `panel`. Record is an action, not a panel, and its label follows the recording.
    func menuTitle(for panel: PlayerPanelKind) -> String {
        if panel == .harbors { return "Play on…" }
        guard panel == .record, let elapsed = session.recordingElapsed else { return panel.title }
        return "Stop recording  \(PlayerTimeFormat.clock(elapsed))"
    }

    func menuSymbol(for panel: PlayerPanelKind) -> String {
        panel == .record && session.recordingElapsed != nil ? "stop.circle.fill" : panel.symbol
    }
}

/// The red dot and running time shown over the picture for as long as the channel is being recorded.
struct PlayerRecordingBadge: View {
    let session: PlayerSession
    @Environment(\.theme) private var theme

    var body: some View {
        if let elapsed = session.recordingElapsed {
            HStack(spacing: 10) {
                Circle().fill(Studio.on ? theme.danger : Color.red).frame(width: 14, height: 14)
                Text("REC  \(PlayerTimeFormat.clock(elapsed))").font(.harborLabel).fontWeight(Studio.on ? .semibold : .bold).monospacedDigit()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(Studio.on ? Studio.onArt : .black.opacity(0.55), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            // Under the clock, which sits on the top edge of the safe area while the controls are up.
            .padding(.top, 64)
            .accessibilityLabel("Recording")
        }
    }
}
