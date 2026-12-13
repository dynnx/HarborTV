import SwiftUI

/// Describes one typed value (an API key, a server address) for `SettingsValueEditor`.
struct SettingsValueSpec {
    var id: String
    var title: String
    var blurb: String
    /// Short numbered instructions shown beside the field.
    var steps: [String] = []
    /// A page the viewer opens on a phone to get the value; shown as text and a QR code.
    var link: String? = nil
    var fieldLabel = "API key"
    var placeholder = ""
    /// Masked on rows once saved.
    var isSecret = true
    var current: @MainActor () -> String
    var save: @MainActor (String) -> Void
    /// Tests the saved value. Nil when the service offers nothing to test against.
    var check: (@MainActor (String) async -> SettingsCheckOutcome)? = nil

    @MainActor var rowValue: String {
        let value = current().trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return "Not set" }
        return isSecret ? SettingsFormat.masked(value) : value
    }

    var route: Route {
        let spec = self
        return Route(id: "settings-value:\(id)") { SettingsValueEditor(spec: spec) }
    }
}

/// A pushed screen for typing, testing and removing one value.
struct SettingsValueEditor: View {
    let spec: SettingsValueSpec
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var outcome: SettingsCheckOutcome?
    @State private var checking = false
    @State private var loaded = false

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 70) {
                VStack(alignment: .leading, spacing: 22) {
                    Text(spec.title).font(.harborTitle).foregroundStyle(theme.ink)
                    Text(spec.blurb).font(.harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                    SettingsField(label: spec.fieldLabel, placeholder: spec.placeholder, text: $draft)
                        .padding(.top, 8)
                    HStack(spacing: 20) {
                        Button(spec.check == nil ? "Save" : (checking ? "Checking…" : "Save and test")) { save() }
                            .buttonStyle(HarborButtonStyle(.primary))
                            .disabled(trimmed.isEmpty || checking)
                        if !spec.current().isEmpty {
                            Button("Remove") {
                                spec.save("")
                                dismiss()
                            }
                            .buttonStyle(HarborButtonStyle(.destructive))
                        }
                    }
                    if let outcome { SettingsOutcomeLine(outcome: outcome) }
                }
                .frame(maxWidth: 900, alignment: .leading)
                .focusSection()

                if spec.link != nil || !spec.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 22) {
                        if let link = spec.link {
                            QRCodeView(string: link, size: 250)
                            Text(link.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "www.", with: ""))
                                .font(.harborLabel).foregroundStyle(theme.ink)
                        }
                        ForEach(Array(spec.steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                Text("\(index + 1)").font(.harborCaption).foregroundStyle(theme.accent).frame(width: 26, alignment: .leading)
                                Text(step).font(.harborCaption).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(width: 520, alignment: .leading)
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 40)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            draft = spec.current()
        }
    }

    private func save() {
        let value = trimmed
        spec.save(value)
        guard let check = spec.check else {
            dismiss()
            return
        }
        checking = true
        outcome = nil
        Task {
            let result = await check(value)
            checking = false
            outcome = result
        }
    }
}
