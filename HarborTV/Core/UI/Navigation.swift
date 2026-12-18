import SwiftUI
import Observation

/// One pushed screen. Routes are open-ended: any feature can build one from an id and a view.
///
///     navigate(.detail(item))                                  // well-known destinations, see `Destinations`
///     navigate(Route(id: "live-guide") { LiveGuideView() })    // a feature's own screen
struct Route: Hashable, Identifiable {
    let id: String
    let build: () -> AnyView

    init<V: View>(id: String, @ViewBuilder _ build: @escaping () -> V) {
        self.id = id
        self.build = { AnyView(build()) }
    }
    static func == (a: Route, b: Route) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Screens that many features link to. Each is implemented by one feature and installed at launch
/// (`AppWiring.install()`); everyone else just calls `Route.detail(item)` and friends.
enum Destinations {
    static var detail: (MediaItem) -> AnyView = { item in AnyView(MissingDestination(name: item.title)) }
    static var person: (_ tmdbID: Int, _ name: String) -> AnyView = { _, name in AnyView(MissingDestination(name: name)) }
    /// A TMDB collection ("The Dark Knight Collection").
    static var collection: (_ tmdbID: Int, _ name: String) -> AnyView = { _, name in AnyView(MissingDestination(name: name)) }
    /// A streaming service's catalog (id from `StreamingServiceCatalog`).
    static var service: (_ serviceID: String) -> AnyView = { id in AnyView(MissingDestination(name: id)) }
    /// A genre page. `mediaType` is "movie" or "tv"; `genreID` is the TMDB genre id.
    static var genre: (_ mediaType: String, _ genreID: Int, _ name: String) -> AnyView = { _, _, name in AnyView(MissingDestination(name: name)) }
    /// An addon's page in the Addons room, by manifest URL.
    static var addon: (_ manifestURL: String) -> AnyView = { url in AnyView(MissingDestination(name: url)) }
    /// A settings section by id ("account", "addons", "player", "streams", "live", "integrations", "appearance", "profiles" …).
    static var settings: (_ section: String?) -> AnyView = { _ in AnyView(MissingDestination(name: "Settings")) }
    /// The stream picker for a movie or an episode. Presented as a pushed screen; picking a stream starts playback.
    static var streams: (MediaItem, Episode?, _ allEpisodes: [Episode]) -> AnyView = { item, _, _ in AnyView(MissingDestination(name: item.title)) }
}

extension Route {
    static func detail(_ item: MediaItem) -> Route { Route(id: "detail:\(item.type.rawValue):\(item.id)") { Destinations.detail(item) } }
    static func person(_ tmdbID: Int, name: String) -> Route { Route(id: "person:\(tmdbID)") { Destinations.person(tmdbID, name) } }
    static func collection(_ tmdbID: Int, name: String) -> Route { Route(id: "collection:\(tmdbID)") { Destinations.collection(tmdbID, name) } }
    static func service(_ serviceID: String) -> Route { Route(id: "service:\(serviceID)") { Destinations.service(serviceID) } }
    static func genre(mediaType: String, id: Int, name: String) -> Route { Route(id: "genre:\(mediaType):\(id)") { Destinations.genre(mediaType, id, name) } }
    static func addon(_ manifestURL: String) -> Route { Route(id: "addon:\(manifestURL)") { Destinations.addon(manifestURL) } }
    static func settings(_ section: String? = nil) -> Route { Route(id: "settings:\(section ?? "")") { Destinations.settings(section) } }
    static func streams(_ item: MediaItem, episode: Episode? = nil, episodes: [Episode] = []) -> Route {
        Route(id: "streams:\(item.id):\(episode?.id ?? "")") { Destinations.streams(item, episode, episodes) }
    }
    /// A "See all" grid that pages through `spec`.
    static func grid(_ spec: GridSpec) -> Route { Route(id: "grid:\(spec.id)") { MediaGridScreen(spec: spec) } }
}

extension Route {
    /// The same screen, with `\.navigate` bound to the stack that pushed it.
    fileprivate func pushed(by navigator: Navigator) -> Route {
        let build = self.build
        return Route(id: id) { [weak navigator] in
            build().environment(\.navigate, NavigateAction { navigator?.push($0) })
        }
    }
}

private struct MissingDestination: View {
    let name: String
    @Environment(\.theme) private var theme
    var body: some View {
        StatusView(symbol: "questionmark.square.dashed", title: name, message: "This screen is not available.")
    }
}

/// The navigation path of one tab.
@Observable
final class Navigator {
    /// The one of the room on screen, for pages opened from an iPhone.
    static weak var current: Navigator?
    var path: [Route] = []
    func push(_ route: Route) {
        if path.last == route { return }
        path.append(route.pushed(by: self))
    }
    func pop() { if !path.isEmpty { path.removeLast() } }
    func popToRoot() { path.removeAll() }
}

/// `@Environment(\.navigate) private var navigate` then `navigate(.detail(item))`.
struct NavigateAction {
    let handler: (Route) -> Void
    func callAsFunction(_ route: Route) { handler(route) }
}

private struct NavigateKey: EnvironmentKey {
    static let defaultValue = NavigateAction { _ in }
}

extension EnvironmentValues {
    var navigate: NavigateAction {
        get { self[NavigateKey.self] }
        set { self[NavigateKey.self] = newValue }
    }
}

/// Wraps a room in its own navigation stack and provides `\.navigate`.
struct RoomStack<Content: View>: View {
    @State private var navigator = Navigator()
    @Environment(\.theme) private var theme
    @ViewBuilder var content: () -> Content

    var body: some View {
        // Not `$navigator.path`: in the sidebar TabView that binding can write a Back pop into another room's navigator,
        // leaving this one's path a screen too long. A binding on this room's own navigator object cannot.
        let navigator = navigator
        NavigationStack(path: Binding(get: { navigator.path }, set: { navigator.path = $0 })) {
            content()
                .roomEdges()
                .background(theme.background)
                .navigationDestination(for: Route.self) { route in
                    // Every room registers this destination and SwiftUI may run another room's copy of this closure,
                    // so the screen's `\.navigate` comes with the route (`Navigator.push`), not from a capture here.
                    route.build()
                        .roomEdges()
                        .background(theme.background)
                }
        }
        .environment(\.navigate, NavigateAction { navigator.push($0) })
        .environment(navigator)
        .onAppear { Navigator.current = navigator }
    }
}

/// The rooms in the sidebar.
enum RoomID: String, CaseIterable, Identifiable, Codable {
    // Sidebar order, same as the other apps: Home, Anime, Manga (Kids); Watch; More; Library; Explore; then Addons, Settings.
    case search, home, anime, manga, kids, movies, shows, sports, live, videos, books, library, collections, calendar, discover, addons, settings

    var id: String { rawValue }
    var title: String {
        switch self {
        case .search: return "Search"
        case .home: return "Home"
        case .discover: return "Discover"
        case .movies: return "Movies"
        case .shows: return "Shows"
        case .anime: return "Anime"
        case .live: return "Live TV"
        case .sports: return "Sports"
        case .videos: return "Video sites"
        case .manga: return "Manga"
        case .books: return "Books"
        case .kids: return "Kids"
        case .calendar: return "Calendar"
        case .library: return "My Library"
        case .collections: return "Collections"
        case .addons: return "Addons"
        case .settings: return "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .search: return "magnifyingglass"
        case .home: return "house.fill"
        case .discover: return "sparkles"
        case .movies: return "film.fill"
        case .shows: return "tv.fill"
        case .anime: return "sparkles.tv.fill"
        case .live: return "dot.radiowaves.left.and.right"
        case .sports: return "sportscourt.fill"
        case .videos: return "play.rectangle.on.rectangle.fill"
        case .manga: return "book.pages.fill"
        case .books: return "books.vertical.fill"
        case .kids: return "figure.and.child.holdinghands"
        case .calendar: return "calendar"
        case .library: return "books.vertical.fill"
        case .collections: return "square.stack.fill"
        case .addons: return "puzzlepiece.extension.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Root views of the rooms, installed at launch. A room with no registered view is left out of the sidebar.
enum RoomRegistry {
    static var views: [RoomID: () -> AnyView] = [:]
    static func register<V: View>(_ room: RoomID, @ViewBuilder _ view: @escaping () -> V) {
        views[room] = { AnyView(view()) }
    }
}

extension SettingKey where Value == [String] {
    /// Rooms the user hid from the sidebar (RoomID raw values).
    static let hiddenRooms = SettingKey("appearance.hiddenRooms", default: [])
}

extension Notification.Name {
    /// Ask the root to show the "Who's watching?" screen.
    static let harborShowProfilePicker = Notification.Name("harbor.showProfilePicker")
    /// Ask the root to switch rooms; `object` is a `RoomID` raw value.
    static let harborOpenRoom = Notification.Name("harbor.openRoom")
}

extension View {
    /// Rooms keep a slim margin instead of the full TV overscan inset, so heroes run nearly edge to edge while
    /// focusable content (at `Metrics.roomInset + Metrics.gutter`) stays clear of the sidebar's edge.
    func roomEdges() -> some View {
        safeAreaPadding(.horizontal, Metrics.roomInset).ignoresSafeArea(.container, edges: .horizontal)
    }
}
