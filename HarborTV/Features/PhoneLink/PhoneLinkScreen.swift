import SwiftUI

/// "Set up from your phone": the full-screen way in from Settings and the Addons room.
///
///     navigate(Route(id: "phone-link") { PhoneLinkScreen() })
struct PhoneLinkScreen: View {
    @Environment(\.theme) private var theme
    @FocusState private var resetFocused: Bool

    private static let abilities: [(symbol: String, title: String, detail: String)] = [
        ("puzzlepiece.extension", "Install addons", "Configure an addon in your phone's browser, copy its Install link and paste it."),
        ("keyboard", "Type for the TV", "API keys, addresses and searches go to whichever field asked for them."),
        ("tv", "Add Live TV", "Send an M3U address or an Xtream login."),
        ("key", "Save API keys", "TMDB, RPDB, OMDb, Fanart.tv, MDBList and debrid keys."),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                RoomTitle(title: "Set up from your phone", subtitle: "No app needed. Your phone's browser becomes Harbor's keyboard.")
                VStack(alignment: .leading, spacing: 36) {
                    PhoneLinkPanel(
                        title: "Scan to connect",
                        message: "Point your phone's camera at the code, open the link and enter the 4-digit code. Your phone must be on the same Wi-Fi as this Apple TV.")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 28), GridItem(.flexible(), spacing: 28)], alignment: .leading, spacing: 28) {
                        ForEach(Self.abilities, id: \.title) { ability in
                            HStack(alignment: .top, spacing: 20) {
                                Image(systemName: ability.symbol)
                                    .font(.system(size: Studio.on ? 26 : 30, weight: Studio.on ? .regular : .medium))
                                    .foregroundStyle(theme.addonSymbolInk)
                                    .frame(width: 44)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(ability.title).font(.harborLabel).foregroundStyle(theme.ink)
                                    Text(ability.detail).font(.harborCaption).foregroundStyle(theme.inkMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    HStack(spacing: 24) {
                        Button {
                            PhoneLinkServer.shared.resetSession()
                        } label: {
                            Label("New link and code", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .focused($resetFocused)
                        Text("Disconnects every phone. Anything they already sent stays.")
                            .font(.harborCaption).foregroundStyle(theme.addonHintInk)
                    }
                    .focusSection()
                }
                .padding(.horizontal, Metrics.gutter)
            }
            .padding(.vertical, 40)
        }
        .defaultFocus($resetFocused, true)
    }
}
