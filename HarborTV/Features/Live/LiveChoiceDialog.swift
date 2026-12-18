import SwiftUI
import UIKit

/// A short list of choices over whatever is on screen, the player included. It lives in a window of its own, because the
/// player takes Back for its whole window and would close instead of the list.
@MainActor
enum LiveChoiceDialog {
    private static var window: UIWindow?
    private static weak var before: UIWindow?

    static func show(title: String, message: String?, choices: [(title: String, action: () -> Void)]) {
        guard window == nil, let scene = PlayerWindow.main?.windowScene else { return }
        before = scene.windows.first(where: \.isKeyWindow) ?? PlayerWindow.main
        let created = UIWindow(windowScene: scene)
        created.windowLevel = .normal + 1.5
        created.overrideUserInterfaceStyle = .dark
        created.backgroundColor = .clear
        let root = UIViewController()
        root.view.backgroundColor = .clear
        created.rootViewController = root
        created.makeKeyAndVisible()
        window = created

        if Studio.on {
            let host = UIHostingController(rootView: LiveChoiceView(title: title, message: message, choices: choices.map(\.title), pick: { index in
                close()
                choices[index].action()
            }, cancel: close).environment(\.theme, HarborTheme.preset(AppSettings.shared[.themeID])))
            host.modalPresentationStyle = .overFullScreen
            host.modalTransitionStyle = .crossDissolve
            host.view.backgroundColor = .clear
            root.present(host, animated: !Studio.reduceMotion)
            return
        }

        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for choice in choices {
            alert.addAction(UIAlertAction(title: choice.title, style: .default) { _ in
                close()
                choice.action()
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in close() })
        root.present(alert, animated: true)
    }

    private static func close() {
        before?.makeKey()
        if Studio.on { window?.rootViewController?.dismiss(animated: false) }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }
}

private struct LiveChoiceView: View {
    let title: String
    let message: String?
    let choices: [String]
    let pick: (Int) -> Void
    let cancel: () -> Void

    var body: some View {
        StudioDialog(title: title, message: message, width: 820) {
            VStack(spacing: 4) {
                ForEach(choices.indices, id: \.self) { index in
                    Button { pick(index) } label: { ListRowLabel(title: choices[index]) }.buttonStyle(ListRowButtonStyle())
                }
            }
            // A row's text lines up with the title.
            .padding(.horizontal, -24)
            Button("Cancel", action: cancel).buttonStyle(.studio()).padding(.top, 8)
        }
        .onBack(perform: cancel)
    }
}
