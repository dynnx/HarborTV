import SwiftUI

/// Entry points of Watch Together for the rest of the app.
///
///     navigate(TogetherRoutes.home())
///     SettingsRegistry.register(id: "together", title: "Watch Together", symbol: "person.2.fill", order: 260) { TogetherSettingsSection() }
@MainActor
enum TogetherRoutes {
    /// The Watch Together screen: start or join a room, see who is there, chat, leave.
    static func home() -> Route { Route(id: "together") { TogetherHomeView() } }
}

/// The Watch Together rows for the Settings room (it is shown inside a `SettingsPage`).
struct TogetherSettingsSection: View {
    @State private var store = TogetherStore.shared

    var body: some View {
        if Studio.on {
            StudioGroup { room }
            StudioGroup("While watching") { chat }.padding(.top, 26)
            StudioGroup("Relay") { relay }.padding(.top, 26)
        } else {
            room
            SettingsHeading("While watching")
            chat
            SettingsHeading("Relay")
            relay
        }
    }

    @ViewBuilder
    private var room: some View {
        SettingsLinkRow(symbol: "person.2.fill",
                        title: store.isInRoom ? "Open room" : "Start or join a room",
                        detail: store.isInRoom ? TogetherFormat.people(store.participants.count) : "Watch in step with friends on their own devices.",
                        value: store.room) { TogetherRoutes.home() }
        if store.isInRoom {
            SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "Leave room") { store.leave() }
        }
    }

    private var chat: some View {
        @Bindable var store = store
        return ToggleRow(symbol: "bubble.left.fill", title: "Show chat over the video",
                  detail: "New messages appear briefly while you watch.", isOn: $store.chatInPlayer)
    }

    private var relay: some View {
        SettingsInfoRow(symbol: "antenna.radiowaves.left.and.right", title: "Relay",
                        detail: "Rooms run on a small relay. Change it from the Watch Together screen.",
                        value: store.hasRelay ? TogetherRelayURL.host(store.relayURL) : "Not set")
    }
}

enum TogetherFormat {
    static func people(_ count: Int) -> String { count == 1 ? "1 person" : "\(count) people" }

    /// "S2 · E5 — The Name"
    static func episode(_ episode: TogetherEpisode) -> String {
        "S\(episode.season) · E\(episode.episode)" + (episode.name.map { " — \($0)" } ?? "")
    }
}
