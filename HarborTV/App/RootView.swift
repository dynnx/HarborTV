import SwiftUI

/// App-level gates shown before the rooms: onboarding on first launch and the profile picker.
/// Installed by the feature that owns them; a nil gate is skipped.
enum AppGates {
    /// First-run setup. Call `finish` when the viewer is done.
    static var onboarding: ((_ finish: @escaping () -> Void) -> AnyView)?
    /// "Who's watching?" Call `finish` once a profile is chosen (and unlocked).
    static var profilePicker: ((_ finish: @escaping () -> Void) -> AnyView)?
    /// Wraps the root to present the full-screen player whenever `PlayerPresenter.shared.current` is set.
    static var playerPresentation: ((AnyView) -> AnyView)?
    /// Whether the active profile may see a room (kid profiles see fewer).
    static var roomAllowed: (RoomID) -> Bool = { _ in true }
    /// False during onboarding and "Who's watching?": nothing may start playing before a profile is chosen.
    static var isPastGates = false
    /// The rooms in the sidebar.
    static var visibleRooms: [RoomID] {
        let hidden = Set(AppSettings.shared[.hiddenRooms])
        return RoomID.allCases.filter { RoomRegistry.views[$0] != nil && (!hidden.contains($0.rawValue) || $0 == .settings) && roomAllowed($0) }
    }
    /// The room a profile lands on.
    static var landingRoom: () -> RoomID = { .home }
}

/// The window's root: gates, then the sidebar of rooms, with the player presented over everything.
struct RootView: View {
    @State private var settings = AppSettings.shared
    @State private var presenter = PlayerPresenter.shared
    @State private var stage: Stage = .launching
    @State private var selection: RoomID = .home
    @Environment(\.scenePhase) private var phase

    private enum Stage { case launching, onboarding, profiles, rooms }

    var body: some View {
        let theme = HarborTheme.current
        let _ = Font.titleDesign = theme.serif ? .serif : .default
        let content = AnyView(stages(theme).environment(\.theme, theme))
        return (AppGates.playerPresentation?(content) ?? content)
            .environment(\.theme, theme)
            .tint(theme.accent)
            .preferredColorScheme(theme.isLight ? .light : .dark)
            .onAppear { if stage == .launching { advance() } }
            .onChange(of: stage, initial: true) { _, stage in AppGates.isPastGates = stage == .rooms }
            .onChange(of: phase) { _, phase in if phase == .background { AppLock.shared.appWentAway() } }
            .onOpenURL { DeepLinks.handle($0) }
            .onReceive(NotificationCenter.default.publisher(for: .harborShowProfilePicker)) { _ in
                if AppGates.profilePicker != nil { stage = .profiles }
            }
            .onReceive(NotificationCenter.default.publisher(for: .harborOpenRoom)) { note in
                if let raw = note.object as? String, let room = RoomID(rawValue: raw) { selection = room }
            }
            .onChange(of: settings.activeProfileID) { _, _ in selection = AppGates.landingRoom() }
    }

    private func stages(_ theme: HarborTheme) -> some View {
        ZStack {
            theme.background
            switch stage {
            case .launching:
                Color.clear
            case .onboarding:
                AppGates.onboarding?({ settings[.onboardingDone] = true; advance() })
            case .profiles:
                AppGates.profilePicker?({ selection = AppGates.landingRoom(); stage = .rooms })
            case .rooms:
                rooms(theme)
                    .id(settings.activeProfileID)
                // Never over the player, live channels or the manga reader (which has a window of its own).
                if presenter.current == nil, selection != .live, !MangaReaderWindow.shared.isOpen { FestiveOverlay() }
            }
        }
    }

    private func advance() {
        if !settings[.onboardingDone], AppGates.onboarding != nil {
            stage = .onboarding
        } else if AppGates.profilePicker != nil, settings.profiles.count > 1 || !settings.activeProfile.pin.isEmpty {
            stage = .profiles
        } else {
            selection = AppGates.landingRoom()
            stage = .rooms
        }
    }

    private func rooms(_ theme: HarborTheme) -> some View {
        TabView(selection: $selection) {
            ForEach(AppGates.visibleRooms) { room in
                Tab(room.title, systemImage: room.symbol, value: room, role: room == .search ? .search : nil) {
                    if room == .live, theme.isLight {
                        // Channels and their guide are made for a dark room.
                        RoomStack { RoomRegistry.views[room]?() }
                            .environment(\.theme, .preset(settings[.themeID]))
                            .environment(\.colorScheme, .dark)
                    } else {
                        RoomStack { RoomRegistry.views[room]?() }
                    }
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}

/// harbor:// and stremio:// links (addon installs, title pages). The owning feature installs a handler.
enum DeepLinks {
    static var handlers: [(URL) -> Bool] = []
    static func handle(_ url: URL) {
        for handler in handlers where handler(url) { return }
    }
}
