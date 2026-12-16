import SwiftUI
import UIKit

/// The window the reader lives in, for the reason `PlayerWindow` gives: SwiftUI closes a full-screen cover on Back
/// whatever the view makes of the press, so Back in the reader's menu would end the reading.
@MainActor
@Observable
final class MangaReaderWindow {
    static let shared = MangaReaderWindow()
    @ObservationIgnored private var window: UIWindow?
    private(set) var isOpen = false

    func open(_ session: MangaReaderSession) {
        guard window == nil, let scene = PlayerWindow.main?.windowScene else { return }
        let created = UIWindow(windowScene: scene)
        created.windowLevel = .normal + 1
        created.overrideUserInterfaceStyle = .dark
        let theme = HarborTheme.preset(AppSettings.shared[.themeID])
        created.rootViewController = UIHostingController(rootView: MangaReaderView(session: session) { [weak self] in self?.close() }
            .environment(\.theme, theme).tint(theme.accent).preferredColorScheme(.dark))
        created.alpha = 0
        created.makeKeyAndVisible()
        UIView.animate(withDuration: 0.25) { created.alpha = 1 }
        window = created
        isOpen = true
    }

    func close() {
        guard let closing = window else { return }
        window = nil
        isOpen = false
        PlayerWindow.main?.makeKey()
        UIView.animate(withDuration: 0.25) { closing.alpha = 0 } completion: { _ in
            closing.isHidden = true
            closing.rootViewController = nil
        }
    }
}
