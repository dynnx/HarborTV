import SwiftUI
import UIKit

/// Keeps tvOS from starting its screen saver (and from going to sleep) while something is being watched.
///
/// AVPlayerViewController does this by itself; libmpv draws into a plain Metal layer, so to tvOS a film with nobody
/// touching the remote looks like an idle app. Anything that plays holds the screen under its own key, so one
/// of them ending never lets go for another.
@MainActor
enum ScreenAwake {
    /// How long the screen stays awake after the last hold ends. The system's idle clock may have run out long ago, so
    /// letting go at once would bring the screen saver up between two episodes or in the middle of a short pause.
    private static let grace: Duration = .seconds(60)

    private static var holders: Set<AnyHashable> = []
    private static var release: Task<Void, Never>?

    static func hold(_ key: AnyHashable, while active: Bool) {
        if active {
            holders.insert(key)
            release?.cancel()
            release = nil
            if !UIApplication.shared.isIdleTimerDisabled { UIApplication.shared.isIdleTimerDisabled = true }
        } else if holders.remove(key) != nil, holders.isEmpty {
            release = Task {
                try? await Task.sleep(for: grace)
                guard !Task.isCancelled else { return }
                UIApplication.shared.isIdleTimerDisabled = false
                release = nil
            }
        }
    }
}

private struct ScreenAwakeModifier: ViewModifier {
    let active: Bool
    @State private var key = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: active, initial: true) { _, active in ScreenAwake.hold(key, while: active) }
            .onDisappear { ScreenAwake.hold(key, while: false) }
    }
}

extension View {
    /// No screen saver while this view is on screen and `active` is true.
    func keepsScreenAwake(while active: Bool) -> some View { modifier(ScreenAwakeModifier(active: active)) }
}
