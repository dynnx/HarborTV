import UIKit

/// The text field open on this TV, typed into from a paired iPhone. A password field never says what is in it.
@MainActor
enum RemoteTyping {
    struct Field: Equatable {
        var label: String
        var secret: Bool
        var value: String?
        var json: [String: Any] { ["label": label, "secret": secret, "value": value ?? NSNull()] }
    }

    /// The Search room while it is on screen. Its keyboard is part of the page, and counts as open while it has focus.
    static weak var search: SearchRoomModel?

    static var field: Field? {
        guard AppGates.isPastGates || openField != nil else { return nil }
        if let open = openField {
            let secret = open.isSecureTextEntry
            return Field(label: open.placeholder ?? "", secret: secret, value: secret ? nil : open.text ?? "")
        }
        guard let search, RemoteKeys.isOnKeyboard, PlayerPresenter.shared.current == nil else { return nil }
        return Field(label: "Search", secret: false, value: search.query)
    }

    static func enter(_ text: String) -> Bool {
        if let open = openField {
            open.text = text
            open.sendActions(for: .editingChanged)
            NotificationCenter.default.post(name: UITextField.textDidChangeNotification, object: open)
            return true
        }
        guard field != nil, let search else { return false }
        search.query = text
        return true
    }

    static func finish() {
        guard let open = openField else {
            guard field != nil, let search else { return }
            search.commit()
            Task { await goToResults(of: search) }
            return
        }
        _ = open.delegate?.textFieldShouldReturn?(open)
        open.resignFirstResponder()
    }

    /// Moves on to the results once there are some, unless the viewer types on or moves first.
    private static func goToResults(of search: SearchRoomModel) async {
        let query = search.query
        var presses = 0
        for _ in 0..<40 where presses < 3 {
            guard RemoteKeys.isOnKeyboard, search.query == query else { return }
            if search.phase == .settled {
                RemoteKeys.press(.down)
                presses += 1
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// The field being edited, other than the Search room's.
    private static var openField: UITextField? {
        guard let field = UIResponder.firstResponder as? UITextField, !String(describing: Swift.type(of: field)).contains("Search") else { return nil }
        return field
    }
}

private extension UIResponder {
    private static weak var found: UIResponder?

    static var firstResponder: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(reportFirst), to: nil, from: nil, for: nil)
        return found
    }

    @objc func reportFirst() { UIResponder.found = self }
}
