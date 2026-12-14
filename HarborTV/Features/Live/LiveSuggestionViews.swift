import SwiftUI

/// The free channel lists, one row each. Picking one asks before anything is added.
struct LiveSuggestionsList: View {
    @State private var store = IPTVStore.shared
    @State private var asking: LiveSuggestion?

    var body: some View {
        VStack(spacing: 14) {
            ForEach(store.suggestions) { suggestion in
                Button { asking = suggestion } label: {
                    ListRowLabel(symbol: suggestion.symbol, title: suggestion.name, detail: suggestion.pitch, value: "Add")
                }
                .buttonStyle(ListRowButtonStyle())
            }
        }
        .focusSection()
        .alert("Add \(asking?.name ?? "")?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { suggestion in
            Button("Add") { store.add(suggestion) }
            Button("Cancel", role: .cancel) {}
        } message: { suggestion in
            Text("\(suggestion.source) You can remove it in Sources at any time.")
        }
    }
}

/// "Want free channels?" in the Live TV room, for viewers who already have a playlist of their own.
struct LiveSuggestionsCard: View {
    @State private var store = IPTVStore.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        if store.asksAboutSuggestions {
            HStack(spacing: 40) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Want free channels too?").font(.harborRowTitle).foregroundStyle(theme.ink)
                    Text("Pluto TV, Samsung TV Plus, Roku and open lists from around the world. Nothing is added unless you pick it.")
                        .font(.harborLabel).foregroundStyle(theme.inkMuted)
                }
                Spacer(minLength: 0)
                Button("Choose") { navigate(.liveSources) }.buttonStyle(HarborButtonStyle(.primary, compact: true))
                Button("Not now") { AppSettings.shared[.liveSuggestionsDismissed] = true }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
            }
            .padding(36)
            .background(theme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, Metrics.gutter)
            .focusSection()
        }
    }
}
