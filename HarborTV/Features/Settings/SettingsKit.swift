import SwiftUI

/// The frame of a pushed settings screen: title, optional lead text, then rows in a readable column.
struct SettingsPage<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var width: CGFloat = 1240
    @ViewBuilder var content: () -> Content
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.harborTitle).foregroundStyle(theme.ink)
                    if let subtitle {
                        Text(subtitle).font(.harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.bottom, 18)
                content()
            }
            .frame(maxWidth: width, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 40)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A small caps heading between groups of rows.
struct SettingsHeading: View {
    let text: String
    @Environment(\.theme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased()).font(.harborTiny).tracking(2).foregroundStyle(theme.inkSubtle)
            .padding(.top, 26).padding(.bottom, 2).padding(.leading, 6)
    }
}

/// Explanatory text under a group of rows.
struct SettingsNote: View {
    let text: String
    @Environment(\.theme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.harborCaption).foregroundStyle(theme.inkSubtle)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6).padding(.top, 4)
    }
}

/// A row that shows a fact and cannot be focused.
struct SettingsInfoRow: View {
    var symbol: String? = nil
    let title: String
    var detail: String? = nil
    var value: String? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        ListRowLabel(symbol: symbol, title: title, detail: detail, value: value)
            .padding(.horizontal, 28).padding(.vertical, 18)
            .foregroundStyle(theme.ink)
            .background(theme.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A row that pushes another settings screen.
struct SettingsLinkRow: View {
    var symbol: String? = nil
    let title: String
    var detail: String? = nil
    var value: String? = nil
    let route: () -> Route
    @Environment(\.navigate) private var navigate

    var body: some View {
        Button { navigate(route()) } label: {
            ListRowLabel(symbol: symbol, title: title, detail: detail, value: value, showsChevron: true)
        }
        .buttonStyle(ListRowButtonStyle())
    }
}

/// A row that runs an action.
struct SettingsActionRow: View {
    var symbol: String? = nil
    let title: String
    var detail: String? = nil
    var value: String? = nil
    var busy = false
    let action: () -> Void

    var body: some View {
        // Not disabled while busy: that would throw the focus to another row, away from what this one is about to show.
        Button { if !busy { action() } } label: {
            ListRowLabel(symbol: symbol, title: title, detail: detail, value: busy ? "Working…" : value)
        }
        .buttonStyle(ListRowButtonStyle())
    }
}

/// The result of testing a key, an address or an account.
enum SettingsCheckOutcome: Equatable {
    case ok(String)
    case failed(String)

    var text: String {
        switch self {
        case .ok(let text), .failed(let text): return text
        }
    }
    var isOK: Bool { if case .ok = self { return true } else { return false } }
}

/// A one-line result under a form: green tick or red warning.
struct SettingsOutcomeLine: View {
    let outcome: SettingsCheckOutcome
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: outcome.isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(outcome.isOK ? Color(red: 0.42, green: 0.80, blue: 0.50) : theme.danger)
            Text(outcome.text).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
        }
        .font(.harborLabel)
        .padding(.horizontal, 6).padding(.vertical, 8)
    }
}

/// A labelled text field. tvOS opens its own keyboard when the field is clicked.
struct SettingsField: View {
    let label: String
    var placeholder: String = ""
    @Binding var text: String
    var secure = false
    var contentType: UITextContentType? = nil
    var keyboard: UIKeyboardType = .default
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.harborCaption).foregroundStyle(theme.inkMuted).padding(.leading, 6)
            Group {
                if secure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                }
            }
            .textContentType(contentType)
            .keyboardType(keyboard)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        }
    }
}

enum SettingsFormat {
    /// "••••1a2b" for a saved secret, "Not set" for none.
    static func masked(_ secret: String) -> String {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Not set" }
        return trimmed.count <= 6 ? "••••" : "••••" + trimmed.suffix(4)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

extension View {
    /// Dresses a full-screen cover like the rest of the app (covers do not sit inside a `RoomStack`).
    func settingsCoverChrome(_ theme: HarborTheme) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.background)
            .environment(\.theme, theme)
            .tint(theme.accent)
    }
}

extension Route {
    /// A section of the Settings room, built here so it works before the app wires `Destinations.settings`.
    static func settingsSection(_ id: String) -> Route {
        Route(id: "settings:\(id)") { SettingsSectionView(section: id) }
    }
}
