import SwiftUI

/// A four-digit PIN pad for the Siri Remote: big number keys, four dots, shake on a wrong code.
///
///     PinEntryView(title: "Parent PIN", onSuccess: { unlocked = true }, onCancel: { dismiss() })
///
/// Checks against `pin` when given (e.g. the profile being unlocked), otherwise `ParentalGate.parentPIN`.
/// With no PIN set anywhere there is nothing to ask, so `onSuccess` fires as soon as the view appears.
struct PinEntryView: View {
    let title: String
    var subtitle: String? = nil
    var pin: String? = nil
    let onSuccess: () -> Void
    let onCancel: () -> Void

    @Environment(\.theme) private var theme
    @State private var entered = ""
    @State private var wrong = false
    @State private var shake: CGFloat = 0
    @FocusState private var focus: PinKey?

    init(title: String, subtitle: String? = nil, pin: String? = nil, onSuccess: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.title = title; self.subtitle = subtitle; self.pin = pin; self.onSuccess = onSuccess; self.onCancel = onCancel
    }

    private var expected: String { pin ?? ParentalGate.parentPIN }

    private static let rows: [[PinKey]] = [
        [.digit(1), .digit(2), .digit(3)],
        [.digit(4), .digit(5), .digit(6)],
        [.digit(7), .digit(8), .digit(9)],
        [.cancel, .digit(0), .delete],
    ]

    var body: some View {
        VStack(spacing: 34) {
            VStack(spacing: 10) {
                Image(systemName: "lock.fill").font(.system(size: 44, weight: .semibold)).foregroundStyle(theme.accent)
                Text(title).font(.harborTitle).foregroundStyle(theme.ink).multilineTextAlignment(.center)
                Text(wrong ? "That PIN is not right. Try again." : (subtitle ?? "Enter the four-digit PIN."))
                    .font(.harborBody)
                    .foregroundStyle(wrong ? theme.danger : theme.inkMuted)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 26) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(index < entered.count ? theme.accent : theme.raised)
                        .overlay(Circle().strokeBorder(wrong ? theme.danger : theme.edge, lineWidth: 2))
                        .frame(width: 30, height: 30)
                }
            }
            .offset(x: shake)
            .accessibilityLabel("\(entered.count) of 4 digits entered")
            VStack(spacing: 18) {
                ForEach(Array(Self.rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 18) {
                        ForEach(row) { key in
                            Button { press(key) } label: { PinKeyLabel(key: key) }
                                .buttonStyle(PinKeyButtonStyle(quiet: key.digitValue == nil))
                                .focused($focus, equals: key)
                                .disabled(key == .delete && entered.isEmpty)
                        }
                    }
                }
            }
            .focusSection()
        }
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultFocus($focus, .digit(5))
        .onExitCommand(perform: onCancel)
        .onAppear { if expected.isEmpty { onSuccess() } }
    }

    private func press(_ key: PinKey) {
        switch key {
        case .cancel:
            onCancel()
        case .delete:
            if !entered.isEmpty { entered.removeLast() }
        case .digit(let value):
            guard entered.count < 4 else { return }
            if wrong { wrong = false }
            entered.append(String(value))
            if entered.count == 4 { check() }
        }
    }

    private func check() {
        if entered == expected {
            onSuccess()
            return
        }
        wrong = true
        entered = ""
        guard !AppSettings.shared[.reduceMotion] else { return }
        withAnimation(.linear(duration: 0.07).repeatCount(5, autoreverses: true)) { shake = 14 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(380))
            withAnimation(.easeOut(duration: 0.1)) { shake = 0 }
        }
    }
}

private enum PinKey: Hashable, Identifiable {
    case digit(Int), delete, cancel

    var id: String {
        switch self {
        case .digit(let value): return "d\(value)"
        case .delete: return "delete"
        case .cancel: return "cancel"
        }
    }
    var digitValue: Int? { if case .digit(let value) = self { return value } else { return nil } }
}

private struct PinKeyLabel: View {
    let key: PinKey

    var body: some View {
        Group {
            switch key {
            case .digit(let value):
                Text("\(value)").font(.harborTitle).monospacedDigit()
            case .delete:
                Image(systemName: "delete.left.fill").font(.system(size: 36, weight: .semibold)).accessibilityLabel("Delete")
            case .cancel:
                Text("Cancel").font(.harborLabel)
            }
        }
        .frame(width: 150, height: 104)
    }
}

private struct PinKeyButtonStyle: ButtonStyle {
    var quiet = false
    func makeBody(configuration: Configuration) -> some View {
        PinKeyBody(configuration: configuration, quiet: quiet)
    }
}

private struct PinKeyBody: View {
    let configuration: ButtonStyle.Configuration
    let quiet: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme

    var body: some View {
        configuration.label
            .foregroundStyle(focused ? theme.canvas : theme.ink)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(focused ? theme.ink : (quiet ? theme.surface : theme.raised.opacity(0.85)))
            )
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.96 : (focused ? 1.08 : 1))
            .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 16, y: 8)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: focused)
    }
}
