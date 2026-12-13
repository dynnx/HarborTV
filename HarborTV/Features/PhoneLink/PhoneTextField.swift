import SwiftUI

/// A text field for the ten-foot UI with a way out of the on-screen keyboard: the normal tvOS field plus a
/// "Type on phone" button that shows the QR panel and fills `text` with what the phone sends.
///
///     PhoneTextField(title: "TMDB key", text: $key, prompt: "Paste your TMDB key", isSecure: true)
struct PhoneTextField: View {
    let title: String
    @Binding var text: String
    /// What the phone page shows above its text box. Defaults to `title`.
    var prompt: String? = nil
    var isSecure = false
    /// Called after the phone filled the field, with the new text.
    var onPhoneText: ((String) -> Void)? = nil

    @Environment(\.theme) private var theme
    @State private var asking = false

    var body: some View {
        HStack(spacing: 20) {
            Group {
                if isSecure {
                    SecureField(title, text: $text)
                } else {
                    TextField(title, text: $text)
                }
            }
            .font(.harborLabel)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .frame(maxWidth: .infinity)

            Button { asking = true } label: {
                Label("Type on phone", systemImage: "iphone")
            }
            .buttonStyle(HarborButtonStyle(.secondary))
        }
        .fullScreenCover(isPresented: $asking) {
            PhoneTextSheet(prompt: prompt ?? title, isSecure: isSecure) { received in
                text = received
                onPhoneText?(received)
            }
            .environment(\.theme, theme)
        }
    }
}

/// The modal shown while a field waits for the phone. Menu or Cancel gives up; text from the phone closes it.
private struct PhoneTextSheet: View {
    let prompt: String
    let isSecure: Bool
    let onText: (String) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var cancelFocused: Bool

    var body: some View {
        ZStack {
            theme.background
            VStack(alignment: .leading, spacing: 36) {
                PhoneLinkPanel(
                    title: "Type on your phone",
                    message: "Scan the code, then type or paste \"\(prompt)\" on your phone and send it. It appears here straight away.")
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .focused($cancelFocused)
                }
            }
            .frame(maxWidth: 1320)
            .padding(Metrics.gutter)
        }
        .defaultFocus($cancelFocused, true)
        .task {
            // Cancelled automatically (and the request withdrawn) when the sheet goes away.
            if let received = await PhoneLinkServer.shared.requestText(prompt: prompt, isSecure: isSecure) {
                onText(received)
                dismiss()
            }
        }
    }
}
