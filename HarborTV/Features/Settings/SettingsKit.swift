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
                if Studio.on {
                    SettingsTitle(title, subtitle: subtitle)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.harborTitle).foregroundStyle(theme.ink)
                        if let subtitle {
                            Text(subtitle).font(.harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.bottom, 18)
                }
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

/// The Studio page title for screens that already keep the gutter themselves.
struct SettingsTitle: View {
    let title: String
    var subtitle: String? = nil

    init(_ title: String, subtitle: String? = nil) { self.title = title; self.subtitle = subtitle }

    var body: some View {
        StudioPageHeader(title: title, subtitle: subtitle)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, -Metrics.gutter)
            .padding(.bottom, 12)
    }
}

// MARK: - Rows in groups

/// What a view is to the `SettingsStack` around it. Anything unmarked is a row.
enum SettingsPiece { case row, heading, note, block }

extension ContainerValues {
    @Entry var settingsPiece: SettingsPiece = .row
}

extension View {
    /// Keeps a view that is not a row (a form, swatches, a panel) out of the cards of a `SettingsStack`.
    func settingsBlock() -> some View { environment(\.studioGrouped, false).containerValue(\.settingsPiece, .block) }

    /// A flat card around a block in Studio. The classic look has none.
    func settingsPanel() -> some View { modifier(SettingsPanel()) }
}

private struct SettingsPanel: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        if Studio.on {
            content.padding(36)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: Studio.groupRadius, style: .continuous))
        } else {
            content
        }
    }
}

/// The rows of a section. In Studio every run of rows between headings and notes sits in one `StudioGroup`;
/// the classic look is a plain column.
///
///     SettingsStack { SettingsHeading("Motion"); ToggleRow(…); ToggleRow(…); SettingsNote("…") }
struct SettingsStack<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        if Studio.on {
            Group(subviews: content()) { pieces in
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Self.runs(pieces)) { run in
                        if run.isCard {
                            StudioGroup { ForEach(run.pieces) { $0 } }
                        } else {
                            ForEach(run.pieces) { $0 }
                        }
                    }
                }
            }
            // Set out here because the rows take their environment from this place, not from the card they end up in.
            .environment(\.studioGrouped, true)
        } else {
            VStack(alignment: .leading, spacing: spacing, content: content)
        }
    }

    private struct Run: Identifiable {
        let id: AnyHashable
        let isCard: Bool
        var pieces: [Subview]
    }

    /// A card is named after what stands above it, so rows coming and going inside it do not move the focus.
    private static func runs(_ pieces: SubviewsCollection) -> [Run] {
        var runs: [Run] = []
        var above: AnyHashable = "top"
        for piece in pieces {
            if piece.containerValues.settingsPiece != .row {
                above = AnyHashable(piece.id)
                runs.append(Run(id: above, isCard: false, pieces: [piece]))
            } else if let last = runs.indices.last, runs[last].isCard {
                runs[last].pieces.append(piece)
            } else {
                runs.append(Run(id: [AnyHashable("card"), above], isCard: true, pieces: [piece]))
            }
        }
        return runs
    }
}

/// A small caps heading between groups of rows; a plain title in Studio.
struct SettingsHeading: View {
    let text: String
    @Environment(\.theme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Group {
            if Studio.on {
                Text(text).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(theme.ink)
                    .padding(.top, 26).padding(.leading, 8)
            } else {
                Text(text.uppercased()).font(.harborTiny).tracking(2).foregroundStyle(theme.inkSubtle)
                    .padding(.top, 26).padding(.bottom, 2).padding(.leading, 6)
            }
        }
        .accessibilityAddTraits(.isHeader)
        .containerValue(\.settingsPiece, .heading)
    }
}

/// Explanatory text under a group of rows.
struct SettingsNote: View {
    let text: String
    @Environment(\.theme) private var theme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(Studio.on ? .studio(Studio.metaSize) : .harborCaption)
            .foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Studio.on ? 8 : 6).padding(.top, Studio.on ? 0 : 4)
            .containerValue(\.settingsPiece, .note)
    }
}

/// A row that shows a fact and cannot be focused.
struct SettingsInfoRow: View {
    var symbol: String? = nil
    let title: String
    var detail: String? = nil
    var value: String? = nil
    @Environment(\.studioGrouped) private var grouped
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            ListRowLabel(symbol: symbol, title: title, detail: detail, value: value)
                .padding(.horizontal, 24).padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                .foregroundStyle(theme.ink)
                .background(grouped ? .clear : theme.surface, in: RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
        } else {
            ListRowLabel(symbol: symbol, title: title, detail: detail, value: value)
                .padding(.horizontal, 28).padding(.vertical, 18)
                .foregroundStyle(theme.ink)
                .background(theme.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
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
    @Environment(\.studioGrouped) private var grouped
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: outcome.isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(outcome.isOK ? Color(red: 0.42, green: 0.80, blue: 0.50) : theme.danger)
            Text(outcome.text).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
        }
        .font(.harborLabel)
        .padding(.horizontal, Studio.on && grouped ? 24 : 6).padding(.vertical, Studio.on && grouped ? 18 : 8)
        .frame(maxWidth: Studio.on && grouped ? .infinity : nil, alignment: .leading)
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
            Text(label).font(.harborCaption).foregroundStyle(theme.inkMuted).padding(.leading, Studio.on ? 8 : 6)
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
        .settingsBlock()
    }
}

/// Numbered instructions.
struct SettingsSteps: View {
    let steps: [String]
    var font: Font = .harborCaption
    var numberWidth: CGFloat = 26
    /// The classic look; Studio always uses the muted ink.
    var color: Color? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
            if Studio.on {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    Text("\(index + 1)").font(.studio(Studio.microSize, .semibold)).foregroundStyle(theme.ink)
                        .frame(width: 36, height: 36).background(theme.raised, in: Circle())
                    Text(step).font(font).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("\(index + 1)").font(font).foregroundStyle(theme.accent).frame(width: numberWidth, alignment: .leading)
                    Text(step).font(font).foregroundStyle(color ?? theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
            }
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
            .themeTint(theme)
    }
}

extension Route {
    /// A section of the Settings room, built here so it works before the app wires `Destinations.settings`.
    static func settingsSection(_ id: String) -> Route {
        Route(id: "settings:\(id)") { SettingsSectionView(section: id) }
    }
}
