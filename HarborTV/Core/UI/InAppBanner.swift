import SwiftUI
import UIKit

/// One short message over whatever is on screen. `id` names what it is about: the same id is never shown twice at once.
struct InAppBanner: Identifiable {
    let id: String
    var symbol: String
    var title: String
    var message: String = ""
    /// What holding Play/Pause does, as a verb: "Watch". Both or neither.
    var actionTitle: String? = nil
    var action: (@MainActor () -> Void)? = nil
}

/// Messages over the rooms and the player, one after the other. tvOS shows no notification banners of other apps, so
/// programme reminders and the like appear here while Harbor is open.
///
///     InAppBanners.shared.show(InAppBanner(id: "x", symbol: "bell.fill", title: "Starting now", message: "Channel 5",
///                                          actionTitle: "Watch", action: { … }))
///
/// A banner never takes focus and never swallows a click: a click on Play/Pause still pauses, holding it opens the banner.
@MainActor @Observable
final class InAppBanners {
    static let shared = InAppBanners()

    private(set) var current: InAppBanner?
    @ObservationIgnored private var queue: [InAppBanner] = []
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private let window = InAppBannerWindow()

    /// How long one stays.
    static let duration: Duration = .seconds(8)
    private static let maxQueued = 12

    private init() {
        NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeAll() }
        }
    }

    func show(_ banner: InAppBanner) {
        guard current?.id != banner.id else { return }
        if let index = queue.firstIndex(where: { $0.id == banner.id }) {
            queue[index] = banner
            return
        }
        guard queue.count < Self.maxQueued else { return }
        queue.append(banner)
        runIfNeeded()
    }

    /// Takes one away, shown or waiting.
    func dismiss(id: String) {
        queue.removeAll { $0.id == id }
        if current?.id == id { endCurrent() }
    }

    func removeAll() {
        queue = []
        if current != nil { endCurrent() }
    }

    /// Play/Pause was held.
    fileprivate func openCurrent() {
        guard let banner = current, let action = banner.action else { return }
        endCurrent()
        action()
    }

    private func endCurrent() {
        running?.cancel()
        running = nil
        current = nil
        window.setOpenGesture(active: false)
        runIfNeeded()
    }

    private func runIfNeeded() {
        guard running == nil else { return }
        running = Task { [weak self] in
            while let self, !Task.isCancelled {
                // Nothing over "Who's watching?" or the first setup.
                while !AppGates.isPastGates {
                    try? await Task.sleep(for: .seconds(1))
                    if Task.isCancelled { return }
                }
                guard !self.queue.isEmpty else { break }
                // The banner before this one slides out first.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, !self.queue.isEmpty else { break }
                let banner = self.queue.removeFirst()
                self.window.show()
                self.current = banner
                self.window.setOpenGesture(active: banner.action != nil)
                UIAccessibility.post(notification: .announcement, argument: [banner.title, banner.message].filter { !$0.isEmpty }.joined(separator: ". "))
                try? await Task.sleep(for: Self.duration)
                if Task.isCancelled { return }
                self.current = nil
                self.window.setOpenGesture(active: false)
            }
            guard let self, !Task.isCancelled else { return }
            self.running = nil
            try? await Task.sleep(for: .milliseconds(500))
            if self.running == nil, self.current == nil { self.window.hide() }
        }
    }
}

/// A window above the player's (and the manga reader's) that can never become key, so focus and every press stay below it.
@MainActor
private final class InAppBannerWindow: NSObject, UIGestureRecognizerDelegate {
    private var window: UIWindow?
    private var keyObserver: NSObjectProtocol?

    private final class Passive: UIWindow {
        override var canBecomeKey: Bool { false }
    }

    func show() {
        if window != nil { return }
        guard let scene = PlayerWindow.main?.windowScene else { return }
        let created = Passive(windowScene: scene)
        created.windowLevel = .normal + 2
        created.overrideUserInterfaceStyle = .dark
        created.backgroundColor = .clear
        created.isUserInteractionEnabled = false
        let host = UIHostingController(rootView: InAppBannerHost())
        host.view.backgroundColor = .clear
        created.rootViewController = host
        created.isHidden = false
        window = created
    }

    func hide() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    // MARK: Opening

    /// Shorter than the player's hold for double speed, which a banner with an action takes the place of.
    private lazy var hold: UILongPressGestureRecognizer = {
        let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        recognizer.minimumPressDuration = 0.55
        recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        recognizer.delegate = self
        return recognizer
    }()

    func setOpenGesture(active: Bool) {
        hold.view?.removeGestureRecognizer(hold)
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        guard active else { return }
        attach()
        // The player may open or close while the banner is up.
        keyObserver = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.attach() }
        }
    }

    private func attach() {
        let key = window?.windowScene?.windows.first(where: \.isKeyWindow) ?? PlayerWindow.main
        guard hold.view !== key else { return }
        hold.view?.removeGestureRecognizer(hold)
        key?.addGestureRecognizer(hold)
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        if recognizer.state == .began { InAppBanners.shared.openCurrent() }
    }

    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                       shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private struct InAppBannerHost: View {
    @State private var banners = InAppBanners.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let theme = HarborTheme.preset(AppSettings.shared[.themeID])
        ZStack(alignment: .topTrailing) {
            Color.clear
            if let banner = banners.current {
                InAppBannerCard(banner: banner)
                    .id(banner.id)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 46)
        .padding(.trailing, 60)
        .ignoresSafeArea()
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: banners.current?.id)
        .environment(\.theme, theme)
        .preferredColorScheme(.dark)
    }
}

private struct InAppBannerCard: View {
    let banner: InAppBanner
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 22) {
            Image(systemName: banner.symbol)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(Studio.on ? theme.ink : theme.onAccent)
                .frame(width: 68, height: 68)
                .background(Studio.on ? theme.raised : theme.accent, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(banner.title).font(.harborLabel.weight(Studio.on ? .semibold : .bold)).foregroundStyle(theme.ink).lineLimit(2)
                if !banner.message.isEmpty {
                    Text(banner.message).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
                }
                if banner.action != nil, let title = banner.actionTitle {
                    HStack(spacing: 8) {
                        Text("Hold")
                        Image(systemName: "playpause.fill").font(.system(size: 17, weight: .bold))
                        Text("to \(title.prefix(1).lowercased() + title.dropFirst())")
                    }
                    .font(.harborTiny)
                    .foregroundStyle(Studio.on ? theme.inkMuted : theme.accent)
                    .padding(.top, 5)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 22)
        .padding(.leading, 24)
        .padding(.trailing, 34)
        .frame(maxWidth: 760, alignment: .trailing)
        .background(theme.elevated.opacity(0.97), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(theme.edge, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
        .accessibilityElement(children: .combine)
    }
}
