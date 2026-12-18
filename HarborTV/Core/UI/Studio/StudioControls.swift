import SwiftUI

// MARK: - Buttons

/// Studio's pills. One `.primary` (white) per view, `.secondary` (dark) beside it, `.quiet` without a fill.
///
///     Button { play() } label: { Label("Resume", systemImage: "play.fill") }.buttonStyle(.studio(.primary))
struct StudioButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet, danger }
    enum Size {
        case small, regular, large
        var height: CGFloat { switch self { case .small: 50; case .regular: 64; case .large: 74 } }
        var font: CGFloat { switch self { case .small: 21; case .regular: 24; case .large: 26 } }
        var inset: CGFloat { switch self { case .small: 24; case .regular: 32; case .large: 40 } }
    }
    var kind: Kind = .secondary
    var size: Size = .regular
    /// On top of artwork the dark pill is translucent black.
    var onArt = false

    func makeBody(configuration: Configuration) -> some View {
        StudioButtonBody(configuration: configuration, kind: kind, size: size, onArt: onArt)
    }
}

extension ButtonStyle where Self == StudioButtonStyle {
    static func studio(_ kind: StudioButtonStyle.Kind = .secondary, size: StudioButtonStyle.Size = .regular, onArt: Bool = false) -> StudioButtonStyle {
        StudioButtonStyle(kind: kind, size: size, onArt: onArt)
    }
}

private struct StudioButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let kind: StudioButtonStyle.Kind
    let size: StudioButtonStyle.Size
    let onArt: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme

    private var fill: Color {
        if focused { return kind == .danger ? theme.danger : theme.ink }
        switch kind {
        case .primary: return theme.ink
        case .secondary, .danger: return onArt ? Studio.onArt : theme.raised
        case .quiet: return .clear
        }
    }
    private var text: Color {
        if focused { return kind == .danger ? .white : theme.canvas }
        switch kind {
        case .primary: return theme.canvas
        case .danger: return theme.danger
        case .secondary: return onArt ? .white : theme.ink
        case .quiet: return theme.inkMuted
        }
    }

    var body: some View {
        configuration.label
            .labelStyle(StudioInlineLabel())
            .font(.studio(size.font, .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(text)
            .padding(.horizontal, size.inset)
            .frame(minHeight: size.height)
            .background(fill, in: Capsule())
            .opacity(enabled ? 1 : 0.4)
            .studioFocus(focused, pressed: configuration.isPressed, radius: 100)
    }
}

private struct StudioInlineLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) { configuration.icon; configuration.title }
    }
}

/// A round button with one symbol.
///
///     StudioIconButton(symbol: "bookmark", label: "Add to Library", isOn: saved) { toggle() }
struct StudioIconButton: View {
    let symbol: String
    /// Read out by VoiceOver.
    let label: String
    var size: CGFloat = 64
    var isOn = false
    var onArt = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(StudioIconStyle(size: size, isOn: isOn, onArt: onArt))
            .accessibilityLabel(label)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The look of `StudioIconButton`, for a `Menu` whose label is an `Image`.
struct StudioIconStyle: ButtonStyle {
    var size: CGFloat = 64
    var isOn = false
    var onArt = false

    func makeBody(configuration: Configuration) -> some View {
        StudioIconBody(configuration: configuration, size: size, isOn: isOn, onArt: onArt)
    }
}

private struct StudioIconBody: View {
    let configuration: ButtonStyle.Configuration
    let size: CGFloat
    let isOn: Bool
    let onArt: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme

    var body: some View {
        let white = isOn || focused
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: size * 0.38, weight: .medium))
            .foregroundStyle(white ? theme.canvas : (onArt ? .white : theme.ink))
            .frame(width: size, height: size)
            .background(white ? theme.ink : (onArt ? Studio.onArt : theme.raised), in: Circle())
            .opacity(enabled ? 1 : 0.4)
            .studioFocus(focused, pressed: configuration.isPressed, radius: size / 2, scale: 1.08)
    }
}

/// "Season 1 ⌄", the label of a `Menu`; give the menu `.buttonStyle(.studio())`.
struct StudioMenuLabel: View {
    let title: String
    var symbol: String? = nil
    /// The quiet word before the value, as in "Play from **Torrents**".
    var prefix: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            if let symbol { Image(systemName: symbol) }
            if let prefix { Text(prefix).fontWeight(.medium).opacity(0.65) }
            Text(title)
            Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).opacity(0.6)
        }
    }
}

// MARK: - Chips

/// A filter chip: dark, or white when chosen. `Chip` and `ChipButtonStyle` look like this in Studio.
struct StudioChip: View {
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
        .buttonStyle(StudioChipStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct StudioChipStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View { StudioChipBody(configuration: configuration, selected: selected) }
}

private struct StudioChipBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme

    var body: some View {
        configuration.label
            .font(.studio(Studio.metaSize, .medium))
            .lineLimit(1)
            .foregroundStyle(selected ? theme.canvas : theme.ink)
            .padding(.horizontal, 24)
            .frame(minHeight: 50)
            .background(selected ? theme.ink : (focused ? theme.raised : theme.elevated), in: Capsule())
            .opacity(enabled ? 1 : 0.4)
            .studioFocus(focused, pressed: configuration.isPressed, radius: 100, scale: 1.07)
    }
}

// MARK: - Choosing one of a few

/// Pills in one dark track with a white pill on the chosen one ("All  Watch  Read  Listen").
///
///     StudioSegments(options: [(.all, "All"), (.watch, "Watch")], selection: $filter)
struct StudioSegments<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    @Namespace private var space
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.0) { value, title in
                Button { withAnimation(.studio()) { selection = value } } label: { Text(title) }
                    .buttonStyle(StudioSegmentStyle(selected: value == selection, space: space))
                    .accessibilityAddTraits(value == selection ? .isSelected : [])
            }
        }
        .padding(6)
        .background(theme.surface, in: Capsule())
        .focusSection()
    }
}

private struct StudioSegmentStyle: ButtonStyle {
    let selected: Bool
    let space: Namespace.ID
    func makeBody(configuration: Configuration) -> some View { StudioSegmentBody(configuration: configuration, selected: selected, space: space) }
}

private struct StudioSegmentBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    let space: Namespace.ID
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        configuration.label
            .font(.studio(Studio.labelSize, .medium))
            .lineLimit(1)
            .foregroundStyle(selected ? theme.canvas : (focused ? theme.ink : theme.inkMuted))
            .padding(.horizontal, 28)
            .frame(height: 52)
            .background {
                if selected {
                    Capsule().fill(theme.ink).matchedGeometryEffect(id: "pill", in: space)
                } else if focused {
                    Capsule().fill(theme.raised)
                }
            }
            .studioFocus(focused, pressed: configuration.isPressed, radius: 100, scale: 1.05)
    }
}

/// Text tabs with a line under the chosen one ("Episodes  Details  Cast").
///
///     StudioTabs(options: [(.episodes, "Episodes"), (.cast, "Cast")], selection: $tab)
struct StudioTabs<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    /// Margin at both ends; the line under the tabs runs on to the edges.
    var inset: CGFloat = Metrics.gutter
    @Namespace private var space
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                ForEach(options, id: \.0) { value, title in
                    Button { withAnimation(.studio()) { selection = value } } label: { Text(title) }
                        .buttonStyle(StudioTabStyle(selected: value == selection, space: space))
                        .accessibilityAddTraits(value == selection ? .isSelected : [])
                }
            }
            // A tab's text, not the box its ring needs, lines up with the page.
            .padding(.horizontal, inset - 22)
            .padding(.top, 16)
        }
        .scrollClipDisabled()
        .background(alignment: .bottom) { Rectangle().fill(theme.edge).frame(height: 1).padding(.horizontal, inset) }
        .focusSection()
    }
}

struct StudioTabStyle: ButtonStyle {
    let selected: Bool
    let space: Namespace.ID
    func makeBody(configuration: Configuration) -> some View { StudioTabBody(configuration: configuration, selected: selected, space: space) }
}

private struct StudioTabBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    let space: Namespace.ID
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        configuration.label
            .font(.studio(Studio.bodySize, selected ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(selected || focused ? theme.ink : theme.inkMuted)
            .padding(.horizontal, 22)
            .frame(height: 54)
            .background(focused ? theme.raised : .clear, in: Capsule())
            .studioFocus(focused, pressed: configuration.isPressed, radius: 100, scale: 1.04)
            .padding(.bottom, 18)
            .overlay(alignment: .bottom) {
                if selected { Capsule().fill(theme.ink).frame(height: 4).padding(.horizontal, 22).matchedGeometryEffect(id: "line", in: space) }
            }
    }
}

// MARK: - Switch

/// The drawn switch at the end of a row. The row is the button; `ToggleRow` uses it in Studio.
struct StudioSwitch: View {
    let isOn: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        let front = focused ? theme.canvas : theme.ink, back = focused ? theme.ink : theme.canvas
        Capsule()
            .fill(isOn ? front : front.opacity(0.22))
            .frame(width: 68, height: 40)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(isOn ? back : front.opacity(focused ? 0.75 : 0.85)).frame(width: 30, height: 30).padding(5)
            }
            .animation(.studio(0.18), value: isOn)
            .accessibilityHidden(true)
    }
}
