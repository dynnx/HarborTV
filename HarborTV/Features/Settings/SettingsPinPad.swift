import SwiftUI

/// A four-digit PIN pad driven by the remote. With `expected` set the entry must match it; without, any four
/// digits are handed to `onComplete` (used when choosing a new PIN).
struct SettingsPinPad: View {
    let title: String
    var subtitle: String? = nil
    var expected: String? = nil
    let onComplete: (String) -> Void
    let onCancel: () -> Void

    @Environment(\.theme) private var theme
    @State private var entry = ""
    @State private var wrong = false
    @State private var shake: CGFloat = 0
    @FocusState private var focus: String?

    private static let rows: [[String]] = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["delete", "0", "cancel"]]

    var body: some View {
        VStack(spacing: 34) {
            VStack(spacing: 10) {
                Text(title).font(.harborTitle).foregroundStyle(theme.ink)
                Text(wrong ? "That PIN is not right. Try again." : (subtitle ?? "Enter the four digits"))
                    .font(Studio.on ? .studio(Studio.labelSize) : .harborBody).foregroundStyle(wrong ? theme.danger : theme.inkMuted)
            }
            HStack(spacing: 26) {
                ForEach(0..<4, id: \.self) { index in
                    if Studio.on {
                        Circle().fill(index < entry.count ? theme.ink : theme.raised).frame(width: 22, height: 22)
                    } else {
                        Circle()
                            .fill(index < entry.count ? theme.accent : theme.raised)
                            .frame(width: 26, height: 26)
                            .overlay(Circle().strokeBorder(theme.edge, lineWidth: 2))
                    }
                }
            }
            .offset(x: shake)
            VStack(spacing: 18) {
                ForEach(Self.rows, id: \.self) { row in
                    HStack(spacing: 22) {
                        ForEach(row, id: \.self) { key in
                            Button { press(key) } label: { label(for: key) }
                                .buttonStyle(SettingsPinKeyStyle(quiet: key == "delete" || key == "cancel"))
                                .focused($focus, equals: key)
                        }
                    }
                }
            }
            .focusSection()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultFocus($focus, "1")
        .onExitCommand(perform: onCancel)
    }

    @ViewBuilder
    private func label(for key: String) -> some View {
        switch key {
        case "delete": Image(systemName: "delete.left").font(.system(size: 34, weight: .medium))
        case "cancel": Text("Cancel").font(.harborCaption)
        default: Text(key).font(Studio.on ? .studio(42, .medium) : .system(size: 46, weight: .semibold, design: .rounded))
        }
    }

    private func press(_ key: String) {
        switch key {
        case "cancel": onCancel()
        case "delete":
            if !entry.isEmpty { entry.removeLast() }
        default:
            guard entry.count < 4 else { return }
            wrong = false
            entry.append(key)
            if entry.count == 4 { finish() }
        }
    }

    private func finish() {
        let value = entry
        if let expected, expected != value {
            wrong = true
            entry = ""
            if !AppSettings.shared[.reduceMotion] {
                withAnimation(.spring(response: 0.12, dampingFraction: 0.2)) { shake = 16 }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.5).delay(0.12)) { shake = 0 }
            }
            return
        }
        onComplete(value)
    }
}

struct SettingsPinKeyStyle: ButtonStyle {
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        SettingsPinKeyBody(configuration: configuration, quiet: quiet)
    }
}

private struct SettingsPinKeyBody: View {
    let configuration: ButtonStyle.Configuration
    let quiet: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            configuration.label
                .foregroundStyle(focused ? theme.canvas : (quiet ? theme.inkMuted : theme.ink))
                .frame(width: 132, height: 100)
                .background(focused ? theme.ink : (quiet ? .clear : theme.surface), in: RoundedRectangle(cornerRadius: Studio.groupRadius, style: .continuous))
                .studioFocus(focused, pressed: configuration.isPressed, radius: Studio.groupRadius)
        } else {
            classic
        }
    }

    private var classic: some View {
        configuration.label
            .foregroundStyle(focused ? theme.canvas : (quiet ? theme.inkMuted : theme.ink))
            .frame(width: 132, height: 104)
            .background(focused ? theme.ink : (quiet ? theme.surface.opacity(0.5) : theme.raised.opacity(0.85)),
                        in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.95 : (focused ? 1.08 : 1))
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: focused)
    }
}

/// Choosing a new PIN: enter it, then enter it again.
struct SettingsPinSetup: View {
    let onDone: (String) -> Void
    let onCancel: () -> Void
    @State private var first: String?

    var body: some View {
        if let first {
            SettingsPinPad(title: "Confirm the PIN", subtitle: "Enter the same four digits again", expected: first,
                           onComplete: onDone, onCancel: { self.first = nil })
                .id("confirm")
        } else {
            SettingsPinPad(title: "Choose a PIN", subtitle: "Four digits you will remember",
                           onComplete: { first = $0 }, onCancel: onCancel)
                .id("choose")
        }
    }
}
