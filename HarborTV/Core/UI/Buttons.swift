import SwiftUI

/// Focus treatment for artwork cards: the card lifts, grows and gets a bright ring.
///
///     Button { … } label: { artwork }.buttonStyle(CardButtonStyle())
struct CardButtonStyle: ButtonStyle {
    var radius: CGFloat? = nil
    var focusScale: CGFloat = 1.08

    func makeBody(configuration: Configuration) -> some View {
        CardButtonBody(configuration: configuration, radius: radius, focusScale: focusScale)
    }
}

private struct CardButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let radius: CGFloat?
    let focusScale: CGFloat
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            StudioCardStyle(radius: radius ?? theme.cardRadius, scale: min(focusScale, Studio.cardLift)).makeBody(configuration: configuration)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        let r = radius ?? theme.cardRadius
        configuration.label
            .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .strokeBorder(focused ? theme.ink : theme.edgeSoft, lineWidth: focused ? 4 : 1)
            )
            .scaleEffect(configuration.isPressed ? focusScale - 0.03 : (focused ? focusScale : 1))
            .shadow(color: .black.opacity(focused ? 0.55 : 0), radius: focused ? 26 : 0, y: focused ? 16 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.78), value: focused)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Harbor's pill buttons.
///
///     Button("Play") { … }.buttonStyle(HarborButtonStyle(.primary))
struct HarborButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, ghost, destructive }
    var kind: Kind = .secondary
    var compact = false

    init(_ kind: Kind = .secondary, compact: Bool = false) {
        self.kind = kind; self.compact = compact
    }

    func makeBody(configuration: Configuration) -> some View {
        HarborButtonBody(configuration: configuration, kind: kind, compact: compact)
    }
}

private struct HarborButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let kind: HarborButtonStyle.Kind
    let compact: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme

    private var studioKind: StudioButtonStyle.Kind {
        switch kind {
        case .primary: .primary
        case .secondary: .secondary
        case .ghost: .quiet
        case .destructive: .danger
        }
    }
    private var fill: Color {
        if focused { return kind == .destructive ? theme.danger : theme.ink }
        switch kind {
        case .primary: return theme.accent
        case .secondary: return theme.raised.opacity(0.85)
        case .ghost: return .clear
        case .destructive: return theme.danger.opacity(0.25)
        }
    }
    private var text: Color {
        if focused { return kind == .destructive ? .white : theme.canvas }
        switch kind {
        case .primary: return theme.onAccent
        case .destructive: return theme.danger
        default: return theme.ink
        }
    }

    var body: some View {
        if Studio.on {
            StudioButtonStyle(kind: studioKind, size: compact ? .small : .regular).makeBody(configuration: configuration)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        configuration.label
            .font(compact ? .harborCaption : .harborLabel)
            .fontWeight(.semibold)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(text)
            .padding(.horizontal, compact ? 22 : 34)
            .padding(.vertical, compact ? 12 : 18)
            .background(fill, in: Capsule(style: .continuous))
            .overlay(Capsule(style: .continuous).strokeBorder(kind == .ghost && !focused ? theme.edge : .clear, lineWidth: 2))
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : (focused ? 1.06 : 1))
            .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 16, y: 8)
            .animation(.spring(response: 0.28, dampingFraction: 0.8), value: focused)
    }
}

/// A full-width list row (settings, track lists, stream lists): quiet at rest, filled when focused.
///
///     Button { … } label: { ListRowLabel(title: "Subtitles", value: "English") }.buttonStyle(ListRowButtonStyle())
struct ListRowButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        ListRowBody(configuration: configuration, selected: selected)
    }
}

private struct ListRowBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            StudioListRowBody(configuration: configuration, selected: selected)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        configuration.label
            .foregroundStyle(focused ? theme.canvas : theme.ink)
            .environment(\.rowIsFocused, focused)
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(focused ? theme.ink : (selected ? theme.accentSoft : theme.surface.opacity(0.7)))
            )
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(focused ? 1.02 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.85), value: focused)
    }
}

private struct RowIsFocusedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True inside the label of a focused `ListRowButtonStyle` button, so secondary text can switch color.
    var rowIsFocused: Bool {
        get { self[RowIsFocusedKey.self] }
        set { self[RowIsFocusedKey.self] = newValue }
    }
}

/// The standard label for a list row: icon, title, optional detail under it, optional value and checkmark on the right.
struct ListRowLabel: View {
    var symbol: String? = nil
    let title: String
    var detail: String? = nil
    var value: String? = nil
    var checked = false
    var showsChevron = false
    /// For a row that switches something: a switch in Studio, "On" or "Off" in the classic look.
    var isOn: Bool? = nil
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        let studio = Studio.on
        HStack(spacing: 20) {
            if let symbol {
                let icon = Image(systemName: symbol).font(.system(size: studio ? 25 : 28, weight: studio ? .regular : .medium)).frame(width: 40)
                if studio { icon.foregroundStyle(focused ? theme.canvas : theme.inkMuted) } else { icon }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.harborLabel).lineLimit(1)
                if let detail {
                    Text(detail).font(.harborCaption).lineLimit(2)
                        .foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkMuted)
                }
            }
            Spacer(minLength: 16)
            if let value = value ?? isOn.flatMap({ studio ? nil : ($0 ? "On" : "Off") }) {
                Text(value).font(.harborLabel).lineLimit(1)
                    .foregroundStyle(focused ? theme.canvas.opacity(0.75) : theme.inkMuted)
            }
            if studio, let isOn { StudioSwitch(isOn: isOn) }
            if checked { Image(systemName: "checkmark").font(.system(size: 24, weight: .bold)) }
            if showsChevron {
                Image(systemName: "chevron.right").font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(focused ? theme.canvas.opacity(0.6) : theme.inkSubtle)
            }
        }
    }
}

/// A toggle row for settings.
struct ToggleRow: View {
    var symbol: String? = nil
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            ListRowLabel(symbol: symbol, title: title, detail: detail, isOn: isOn)
        }
        .buttonStyle(ListRowButtonStyle())
        .accessibilityValue(Studio.on ? (isOn ? "On" : "Off") : "")
    }
}

/// A row that cycles through options on click (and shows the current one).
struct PickerRow<Option: Hashable>: View {
    var symbol: String? = nil
    let title: String
    var detail: String? = nil
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = option
                } label: {
                    if option == selection { Label(label(option), systemImage: "checkmark") } else { Text(label(option)) }
                }
            }
        } label: {
            ListRowLabel(symbol: symbol, title: title, detail: detail, value: label(selection), showsChevron: true)
        }
        .buttonStyle(ListRowButtonStyle())
    }
}

/// A selectable chip (filters, genres, seasons).
struct Chip: View {
    let title: String
    var symbol: String? = nil
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
        }
        .buttonStyle(ChipButtonStyle(selected: selected))
    }
}

struct ChipButtonStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        ChipBody(configuration: configuration, selected: selected)
    }
}

private struct ChipBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            StudioChipStyle(selected: selected).makeBody(configuration: configuration)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        configuration.label
            .font(.harborCaption)
            .lineLimit(1)
            .foregroundStyle(focused ? theme.canvas : (selected ? theme.onAccent : theme.ink))
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(focused ? theme.ink : (selected ? theme.accent : theme.raised.opacity(0.8)), in: Capsule(style: .continuous))
            .scaleEffect(focused ? 1.07 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: focused)
    }
}
