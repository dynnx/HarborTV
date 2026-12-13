import SwiftUI
import UIKit

/// The window the player lives in, above the app's own. A `fullScreenCover` would be the obvious choice, but SwiftUI
/// closes its cover on Back whatever the player makes of the press, so Back inside a panel would end the video.
/// A window of its own also works when the app underneath is showing a sheet, as when the iPhone starts a title.
@MainActor
final class PlayerWindow {
    static let shared = PlayerWindow()

    private var window: UIWindow?
    private var closing: Task<Void, Never>?

    /// The app's own window: what the display mode and picture in picture belong to, since it outlives the player.
    static var main: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .first { $0.windowLevel == .normal }
    }

    func update(presented: Bool) {
        closing?.cancel()
        if presented { show() } else { hide() }
    }

    private func show() {
        if let window {
            window.alpha = 1
            window.makeKeyAndVisible()
            return
        }
        guard let scene = PlayerWindow.main?.windowScene else { return }
        let created = UIWindow(windowScene: scene)
        created.windowLevel = .normal + 1
        created.overrideUserInterfaceStyle = .dark
        created.backgroundColor = .clear
        let host = UIHostingController(rootView: PlayerWindowRoot())
        host.view.backgroundColor = .clear
        created.rootViewController = host
        created.alpha = 0
        created.makeKeyAndVisible()
        UIView.animate(withDuration: 0.25) { created.alpha = 1 }
        window = created
    }

    private func hide() {
        guard let window else { return }
        PlayerWindow.main?.makeKey()
        UIView.animate(withDuration: 0.25) { window.alpha = 0 }
        closing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            window.isHidden = true
            window.rootViewController = nil
            self?.window = nil
        }
    }
}

private struct PlayerWindowRoot: View {
    var body: some View {
        let theme = HarborTheme.preset(AppSettings.shared[.themeID])
        ZStack {
            if let request = PlayerPresenter.shared.current { PlayerView(request: request) }
        }
        .environment(\.theme, theme)
        .tint(theme.accent)
        .preferredColorScheme(.dark)
    }
}

extension View {
    /// Shows the player over everything whenever `PlayerPresenter.shared` has a request.
    func harborPlayerPresentation() -> some View {
        onChange(of: PlayerPresenter.shared.current != nil, initial: true) { _, presented in
            PlayerWindow.shared.update(presented: presented)
        }
    }
}
