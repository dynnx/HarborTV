import SwiftUI
import UIKit

extension SettingKey where Value == Bool {
    /// Ask for the profile's PIN again when Harbor comes back from the Home Screen. (Opening Harbor always asks.)
    static let lockOnReturn = SettingKey("parental.lockOnReturn", default: false)
    /// Ask for the PIN before Settings opens, in a grown-up profile too.
    static let lockSettings = SettingKey("parental.lockSettings", default: false)
    static let hideLiveTV = SettingKey("parental.hideLiveTV", default: false)
    static let hideAnimeAndManga = SettingKey("parental.hideAnime", default: false)
}

/// The PIN pad over everything, the player included, when Harbor comes back and the profile asks for that.
@MainActor
@Observable
final class AppLock {
    static let shared = AppLock()
    private(set) var isLocked = false
    @ObservationIgnored private var window: UIWindow?

    static var isWanted: Bool { AppSettings.shared[.lockOnReturn] && !AppSettings.shared.activeProfile.pin.isEmpty }

    /// Harbor left the screen: nothing may keep playing behind the PIN, and the app switcher's picture shows the lock.
    func appWentAway() {
        guard Self.isWanted, AppGates.isPastGates else { return }
        lock()
    }

    func lock() {
        SettingsLock.shared.lock()
        guard !isLocked, !AppSettings.shared.activeProfile.pin.isEmpty, let scene = PlayerWindow.main?.windowScene else { return }
        PlayerPresenter.shared.dismiss()
        MangaReaderWindow.shared.close()
        isLocked = true
        AppGates.isPastGates = false
        let theme = HarborTheme.current
        let created = UIWindow(windowScene: scene)
        created.windowLevel = .alert + 1
        created.rootViewController = UIHostingController(rootView: AppLockView(open: { [weak self] in self?.close(past: true) }, switchProfile: { [weak self] in
            self?.close(past: false)
            NotificationCenter.default.post(name: .harborShowProfilePicker, object: nil)
        }).settingsCoverChrome(theme).preferredColorScheme(theme.isLight ? .light : .dark))
        created.makeKeyAndVisible()
        window = created
    }

    private func close(past: Bool) {
        guard let closing = window else { return }
        window = nil
        isLocked = false
        AppGates.isPastGates = past
        PlayerWindow.main?.makeKey()
        UIView.animate(withDuration: 0.25) { closing.alpha = 0 } completion: { _ in
            closing.isHidden = true
            closing.rootViewController = nil
        }
    }
}

private struct AppLockView: View {
    let open: () -> Void
    let switchProfile: () -> Void

    var body: some View {
        let profile = AppSettings.shared.activeProfile
        VStack(spacing: 34) {
            SettingsPinPad(title: "Welcome back", subtitle: "Enter the PIN for \(profile.name)", expected: profile.pin,
                           onComplete: { _ in open() }, onCancel: switchProfile)
        }
    }
}
