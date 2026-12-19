import SwiftUI
import UIKit

// Studio's menu over the rooms: on the left in one of two styles (`MenuStyle`), or a bar across the top. Floating is the Mac
// app's panel, out of sight until focus enters it, then over the page. Classic is the column Harbor had before, joined to
// the edge of the screen and beside the page. The page never moves.

// MARK: - What is in the menu

/// What the left menu shows between Search at the top and Settings at the foot: the main rooms with a row each, then Library and
/// More, which open in place.
private struct MenuPlan {
    enum Group: String { case library, more }

    private static let mainOrder: [RoomID] = [.home, .movies, .shows, .anime, .manga, .discover, .live, .sports]
    private static let libraryOrder: [RoomID] = [.library, .books, .collections, .calendar]
    private static let moreOrder: [RoomID] = [.kids, .videos, .addons]

    let main: [RoomID]
    let library: [RoomID]
    /// A room without a place of its own lands here.
    let more: [RoomID]
    /// The room whose row is the way into the menu: the one on screen, or Home when that one is not in the menu.
    let anchor: RoomID?

    init(_ visible: [RoomID], selection: RoomID) {
        main = Self.mainOrder.filter(visible.contains)
        library = Self.libraryOrder.filter(visible.contains)
        let placed = Set(Self.mainOrder + Self.libraryOrder + Self.moreOrder + [.search, .settings])
        more = Self.moreOrder.filter(visible.contains) + visible.filter { !placed.contains($0) }
        anchor = visible.contains(selection) ? selection : visible.contains(.home) ? .home : visible.first
    }

    /// The first of the rooms to look around in; the classic menu leaves a little space above it.
    var explore: RoomID? { main.first { [.discover, .live, .sports].contains($0) } }

    /// The group a room is in. A group of one room is only that room's row.
    func group(of room: RoomID?) -> Group? {
        guard let room else { return nil }
        if library.count > 1, library.contains(room) { return .library }
        return more.contains(room) ? .more : nil
    }
}

extension RoomID {
    /// The Mac app's word for it.
    var menuTitle: String { self == .shows ? "TV" : title }
}

/// The groups of the bar across the top, with a thin line between them.
private enum MenuSection: CaseIterable {
    case main, watch, more, library, explore, manage

    private var order: [RoomID] {
        switch self {
        case .main: [.home, .anime, .manga, .kids, .search]
        case .watch: [.movies, .shows, .sports, .live, .videos]
        case .more: [.books]
        case .library: [.library, .collections, .calendar]
        case .explore: [.discover]
        case .manage: [.addons, .settings]
        }
    }

    /// The groups with something in them. A room no group knows lands in More.
    static func groups(_ visible: [RoomID]) -> [(section: MenuSection, rooms: [RoomID])] {
        let known = Set(allCases.flatMap(\.order))
        return allCases.map { section in
            (section, section.order.filter(visible.contains) + (section == .more ? visible.filter { !known.contains($0) } : []))
        }.filter { !$0.1.isEmpty }
    }
}

extension SettingKey where Value == Bool {
    /// Studio's floating menu is out of sight while you browse. Off: it stays open beside the page.
    static let menuCollapse = SettingKey("appearance.menuCollapse", default: true)
    /// The same for the classic menu, which is there to be seen.
    static let menuClassicCollapse = SettingKey("appearance.menuClassicCollapse", default: false)
}

// MARK: - Focus between the menu and the page

/// Who has focus, the menu or the page, and the way from one to the other.
@MainActor
@Observable
final class StudioMenu {
    static let shared = StudioMenu()

    /// Focus is on something in the menu.
    fileprivate(set) var hasFocus = false
    /// Focus only waits in the menu for a page that is still loading, so the menu stays closed.
    fileprivate(set) var waiting = true
    var isOpen: Bool { hasFocus && !waiting }
    /// The left menu stays open beside the page.
    static var isPinned: Bool { MenuPosition.current != .top && !AppSettings.shared[MenuStyle.current.collapse] }
    /// Columns of fixed width that fit on a page: six, or four beside a menu that stays open.
    static var columns: Int { Studio.on && isPinned ? 4 : 6 }

    /// The list open under the bar (StudioTopBar.swift). Back closes it before anything else.
    var list: TopBarList?
    /// Back asked the list to close; the bar then takes focus and puts it away.
    var isClosingList = false
    /// The bar lies over the page, and the page is scrolled down or another one is on top of it.
    fileprivate(set) var isAway = false
    /// What a page that starts at the top edge of the screen leaves free above its first line, for a bar that lies over it.
    static var headroom: CGFloat { MenuPosition.current == .top && !(Studio.on && TopBarStyle.current == .full) ? 56 : 0 }
    /// The bar has focus at the top of a room with nothing open, so the next Back leaves Pier.
    var backLeaves: Bool { hasFocus && list == nil && MenuPosition.current == .top && (Navigator.current?.path.isEmpty ?? true) }

    @ObservationIgnored fileprivate weak var deck: RoomDeckController?
    /// The rooms are on screen with this menu.
    var hasPage: Bool { deck != nil }
    /// The menu was asked for, so focus arriving there is no accident.
    @ObservationIgnored fileprivate var invited = false
    @ObservationIgnored private var entering: Task<Void, Never>?
    /// When focus last moved right inside the menu, so that press does not leave it too.
    @ObservationIgnored fileprivate var steppedRight: Date?
    /// Nothing was pressed since this room was opened, so where focus is was nobody's choice yet.
    @ObservationIgnored fileprivate(set) var isUntouched = true
    /// Home may still hold back focus until its hero is there.
    @ObservationIgnored fileprivate var mayWaitForTop = true
    /// The page took focus by itself, and may still give it to something better.
    var pageChoseFocus: Bool { isUntouched && deck?.holdsFocus == true && !RemoteKeys.isCovered }

    /// The rooms came up, or another room was chosen.
    fileprivate func openRoom(changing: Bool) {
        isUntouched = true
        mayWaitForTop = true
        enterPage(changingRoom: changing)
    }

    /// Back at the top of a room.
    func focusMenu() {
        stopWaiting()
        invited = true
        deck?.giveFocusToMenu()
    }

    /// Closes the menu and gives focus to the page, as soon as there is something to focus on.
    func enterPage(changingRoom: Bool = false) {
        waiting = true
        entering?.cancel()
        if !changingRoom, deck?.waitsForTop != true {
            deck?.takeFocus()
            if deck?.holdsFocus == true { return stopWaiting() }
        }
        entering = Task { [weak self] in
            for attempt in 0..<70 {
                guard let self, let deck = self.deck, !RemoteKeys.isCovered else { break }
                // A room that comes back needs a moment before what had focus can have it again.
                if attempt < 6, deck.isComingBack { try? await Task.sleep(for: .milliseconds(40)); if Task.isCancelled { return }; continue }
                // About six seconds; then whatever Home has is better than nothing.
                if attempt >= 26 { self.mayWaitForTop = false }
                if deck.waitsForTop { try? await Task.sleep(for: .milliseconds(attempt < 20 ? 150 : 500)); if Task.isCancelled { return }; continue }
                deck.takeFocus()
                if deck.holdsFocus { break }
                try? await Task.sleep(for: .milliseconds(attempt < 20 ? 150 : 500))
                if Task.isCancelled { return }
            }
            self?.waiting = false
        }
    }

    /// The viewer pressed something, or the page has focus.
    fileprivate func stopWaiting() {
        entering?.cancel()
        if waiting { waiting = false }
    }
}

// MARK: - The rooms

/// The page and the menu over it. Both live in one controller because the focus system only moves focus for something that
/// holds it already. Every room that was opened is kept, and one is shown: a room off screen is taken out of the window like
/// a tab's, so it gets its `onDisappear` and nothing in it can take focus, but it comes back as it was.
private struct RoomDeck: UIViewControllerRepresentable {
    let room: RoomID
    let place: PagePlace
    let content: (RoomID) -> AnyView
    let menu: AnyView

    func makeUIViewController(context: Context) -> RoomDeckController {
        let deck = RoomDeckController(menu: menu)
        StudioMenu.shared.deck = deck
        return deck
    }

    func updateUIViewController(_ deck: RoomDeckController, context: Context) {
        deck.loadViewIfNeeded()
        deck.menuHost.rootView = menu
        deck.show(room, at: place, AnyView(content(room).environment(\.scenePhase, context.environment.scenePhase)))
    }
}

/// Where the page goes, and what the menu leaves it.
private struct PagePlace: Equatable {
    /// Where the page starts, from the left and the top of the screen.
    var start = UIEdgeInsets.zero
    /// The menu is across the top.
    var isTop = false
    /// The bar lies over the page, which then starts this much lower inside the TV's safe area.
    var headroom: CGFloat = 0
    /// The page ends softly under a bar without a background of its own.
    var fadesTop = false
    /// The bar goes away while the page is scrolled down.
    var barLeaves = false
}

private final class RoomDeckController: UIViewController {
    let menuHost: UIHostingController<AnyView>
    private let page = UIView()
    private var hosts: [RoomID: UIHostingController<AnyView>] = [:]
    private var room: RoomID?
    /// The room to show once the page that is sliding has arrived.
    private var upcoming: RoomID?
    /// What had focus last in each room, for the way back from the menu.
    private var last: [RoomID: Remembered] = [:]
    private struct Remembered { weak var item: (any UIFocusItem)? }
    private var place = PagePlace()
    /// For the room that is about to be shown.
    private var nextPlace = PagePlace()
    private var pageStart: UIEdgeInsets { place.start }
    /// The list that fills the page, and whether it is scrolled down.
    private weak var scroll: UIScrollView?
    private var scrollWatch: NSKeyValueObservation?
    private weak var watchedNavigator: Navigator?
    private var wantsMenu = false
    private var correcting = false
    private var backIsDown = false
    /// Beside a menu that stays open the page fades out under the panel, so nothing of it shows around the panel's edge.
    private let fade = CAGradientLayer()

    init(menu: AnyView) {
        menuHost = UIHostingController(rootView: menu)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(page)
        menuHost.safeAreaRegions = []
        menuHost.view.backgroundColor = .clear
        addChild(menuHost)
        view.addSubview(menuHost.view)
        menuHost.didMove(toParent: self)
        view.addGestureRecognizer(PressWatcher())
        NotificationCenter.default.addObserver(self, selector: #selector(focusMoved), name: UIFocusSystem.didUpdateNotification, object: nil)
    }

    private func use(_ next: PagePlace) {
        guard next != place else { return }
        place = next
        viewIfLoaded?.setNeedsLayout()
        placeBar()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        page.frame = view.bounds.inset(by: pageStart)
        if pageStart.left > 0 || place.fadesTop {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fade.frame = page.bounds
            fade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
            fade.startPoint = .zero
            fade.endPoint = place.fadesTop ? CGPoint(x: 0, y: 24 / max(page.bounds.height, 1))
                : CGPoint(x: max(StudioRail.edge - pageStart.left, 1) / max(page.bounds.width, 1), y: 0)
            CATransaction.commit()
        }
        page.layer.mask = pageStart.left > 0 || place.fadesTop ? fade : nil
        menuHost.view.frame = view.bounds
        placeRoom()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        placeRoom()
    }

    /// The page starts inside the TV's safe area, but keeps the same margins as a page that fills the screen.
    private func placeRoom() {
        guard let room, let host = hosts[room] else { return }
        let safe = view.safeAreaInsets
        let insets = UIEdgeInsets(top: min(pageStart.top, safe.top) + place.headroom, left: min(pageStart.left, safe.left), bottom: 0, right: 0)
        host.view.frame = page.bounds
        if host.additionalSafeAreaInsets != insets { host.additionalSafeAreaInsets = insets }
    }

    func show(_ next: RoomID, at place: PagePlace, _ content: AnyView) {
        nextPlace = place
        let host = hosts[next] ?? UIHostingController(rootView: content)
        if hosts[next] == nil { hosts[next] = host; host.view.backgroundColor = .clear } else { host.rootView = content }
        let isWaiting = upcoming != nil
        upcoming = nil
        guard room != next else { return use(place) }
        // Taking a room away while a page slides in it leaves the remote without anything to focus on, in every room.
        if let room, let old = hosts[room], let slide = Self.slide(in: old) {
            upcoming = next
            if !isWaiting {
                slide.animate(alongsideTransition: nil) { [weak self] _ in
                    DispatchQueue.main.async { self?.showUpcoming() }
                }
            }
            return
        }
        swap(to: next, host)
    }

    private func showUpcoming() {
        guard let next = upcoming, let host = hosts[next] else { return }
        upcoming = nil
        swap(to: next, host)
        StudioMenu.shared.enterPage(changingRoom: true)
    }

    private static func slide(in controller: UIViewController) -> (any UIViewControllerTransitionCoordinator)? {
        if let stack = controller as? UINavigationController, let slide = stack.transitionCoordinator { return slide }
        for child in controller.children { if let slide = slide(in: child) { return slide } }
        return nil
    }

    private func swap(to next: RoomID, _ host: UIHostingController<AnyView>) {
        if let room, let old = hosts[room] {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        room = next
        use(nextPlace)
        page.frame = view.bounds.inset(by: pageStart)
        addChild(host)
        placeRoom()
        page.addSubview(host.view)
        host.didMove(toParent: self)
        if !Studio.reduceMotion {
            host.view.alpha = 0
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { host.view.alpha = 1 }
        }
        // The new room's navigator is there once it has appeared.
        DispatchQueue.main.async { [weak self] in self?.placeBar() }
    }

    // MARK: A bar over the page

    /// The bar over the page is there at the top of a room. Further down, and on the pages of a room, it would lie on a title,
    /// so it goes away until focus comes back to it.
    private func placeBar() {
        let menu = StudioMenu.shared
        var away = false
        if place.barLeaves {
            away = isScrolled
            if let navigator = Navigator.current {
                if watchedNavigator === navigator {
                    if !navigator.path.isEmpty { away = true }
                } else {
                    watchedNavigator = navigator
                    let pushed = withObservationTracking { !navigator.path.isEmpty } onChange: { [weak self] in
                        DispatchQueue.main.async {
                            self?.watchedNavigator = nil
                            self?.placeBar()
                        }
                    }
                    if pushed { away = true }
                }
            }
        }
        if menu.isAway != away { menu.isAway = away }
    }

    private var isScrolled: Bool {
        guard let room, let host = hosts[room] else { return false }
        if scroll?.window == nil || scroll?.isDescendant(of: host.view) != true {
            scroll = Self.list(in: host.view, width: page.bounds.width * 0.6)
            scrollWatch = scroll?.observe(\.contentOffset) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.placeBar() }
            }
        }
        guard let scroll, scroll.contentOffset.y + scroll.adjustedContentInset.top > 24 else { return false }
        // A banner above the list has focus: that is the top of the room, wherever the list is.
        if let item = UIFocusSystem.focusSystem(for: self)?.focusedItem, isOnPage(item),
           let space = item.parentFocusEnvironment?.focusItemContainer?.coordinateSpace {
            return space.convert(item.frame, to: view).midY > scroll.convert(scroll.bounds, to: view).minY
        }
        return true
    }

    /// The first list in a page that is about as wide as the page and goes on below the screen.
    private static func list(in root: UIView, width: CGFloat) -> UIScrollView? {
        var row: [UIView] = [root]
        while !row.isEmpty {
            for view in row {
                guard let scroll = view as? UIScrollView, !scroll.isHidden, scroll.bounds.width >= width else { continue }
                if scroll.contentSize.height > scroll.bounds.height + 1, scroll.contentSize.width <= scroll.bounds.width + 1 { return scroll }
            }
            row = row.flatMap { $0.isHidden ? [] : $0.subviews }
        }
        return nil
    }

    // MARK: Focus

    private func isOnPage(_ item: any UIFocusItem) -> Bool {
        guard let room, let host = hosts[room] else { return false }
        return host.contains(item)
    }

    private var rememberedItem: (any UIFocusItem)? {
        guard let room, let item = last[room]?.item, item.canBecomeFocused, isOnPage(item) else { return nil }
        return item
    }

    var isComingBack: Bool {
        guard let room, last[room]?.item != nil else { return false }
        return rememberedItem == nil
    }

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        if wantsMenu || waitsForTop { return [menuHost] }
        var targets: [any UIFocusEnvironment] = []
        if let rememberedItem { targets.append(rememberedItem) }
        if let room, let host = hosts[room] { targets.append(host) }
        return targets
    }

    /// Home without its hero has only a banner and lower rows to focus on, and focus would stay there once the hero comes.
    var waitsForTop: Bool {
        let menu = StudioMenu.shared
        return room == .home && menu.mayWaitForTop && menu.isUntouched && (Navigator.current?.path.isEmpty ?? true) && HomeModel.shared.heroIsComing
    }

    var holdsFocus: Bool {
        guard let item = UIFocusSystem.focusSystem(for: self)?.focusedItem else { return false }
        return isOnPage(item)
    }

    func takeFocus() {
        guard let system = UIFocusSystem.focusSystem(for: self), !holdsFocus else { return }
        system.requestFocusUpdate(to: self)
        system.updateFocusIfNeeded()
    }

    func giveFocusToMenu() {
        guard let system = UIFocusSystem.focusSystem(for: self) else { return }
        wantsMenu = true
        system.requestFocusUpdate(to: self)
        system.updateFocusIfNeeded()
        wantsMenu = false
    }

    /// Coming from the menu, focus goes back to where it was and not to whatever lies nearest.
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        guard !correcting, let next = context.nextFocusedItem, isOnPage(next),
              let from = context.previouslyFocusedItem, !isOnPage(from) else { return super.shouldUpdateFocus(in: context) }
        // Along the menu never leads into the page, also not in the moment before all entries are ready, and nothing leads
        // out of an open list.
        let along: UIFocusHeading = StudioMenu.shared.list != nil ? [.up, .down, .left, .right] : place.isTop ? [.left, .right] : [.up, .down]
        if menuHost.contains(from), !context.focusHeading.isDisjoint(with: along) { return false }
        guard let target = rememberedItem, target !== next else { return super.shouldUpdateFocus(in: context) }
        DispatchQueue.main.async { [self] in
            correcting = true
            takeFocus()
            correcting = false
        }
        return false
    }

    @objc private func focusMoved(_ note: Notification) {
        guard let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
              let next = context.nextFocusedItem, view.window != nil else { return }
        let menu = StudioMenu.shared
        if !context.focusHeading.isEmpty { menu.isUntouched = false }
        if isOnPage(next) {
            menu.hasFocus = false
            menu.list = nil
            if let room { last[room] = Remembered(item: next) }
            placeBar()
            menu.invited = false
            menu.stopWaiting()
            return
        }
        // The player, a reader or the PIN pad in a window of its own.
        guard view.window?.contains(next) == true else {
            menu.hasFocus = false
            menu.list = nil
            menu.stopWaiting()
            return
        }
        guard !RemoteKeys.isCovered else { return }
        let wasOpen = menu.isOpen
        let cameFromMenu = context.previouslyFocusedItem.map { menuHost.contains($0) } ?? false
        menu.steppedRight = cameFromMenu && context.focusHeading.contains(.right) ? .now : nil
        menu.hasFocus = menuHost.contains(next)
        if !wasOpen, menu.isOpen { menuHost.view.layoutIfNeeded() }
        // Nobody went to the menu: what had focus on the page went away, and the system picked the next best thing.
        if context.focusHeading.isEmpty, !menu.invited, !wasOpen, !menu.waiting { menu.enterPage() }
        menu.invited = false
    }

    // MARK: Back

    /// The Siri Remote sends Menu; a keyboard, the iPhone's pad and the simulator send Escape (keys are numbered from 2000).
    private func isBack(_ presses: Set<UIPress>) -> Bool {
        presses.contains { $0.type == .menu || $0.type.rawValue == 2000 + UIKeyboardHIDUsage.keyboardEscape.rawValue }
    }

    /// Back while the menu has focus. Open, it closes again. Focus that only waits there for a page that is loading belongs
    /// to that page. From the bar across the top of a room, Back leaves Harbor, unless a list is open under it.
    private var menuAnswersBack: Bool {
        guard let item = UIFocusSystem.focusSystem(for: self)?.focusedItem, menuHost.contains(item) else { return false }
        return !place.isTop || StudioMenu.shared.list != nil || !(Navigator.current?.path.isEmpty ?? true)
    }

    /// At the top of a room, also in the moment after a page slid away when nothing has focus yet: without an answer tvOS
    /// would take a second quick Back as leaving Harbor.
    private var pageAnswersBack: Bool {
        guard Navigator.current?.path.isEmpty ?? true else { return false }
        guard let item = UIFocusSystem.focusSystem(for: self)?.focusedItem else { return true }
        return isOnPage(item) || view.window?.contains(item) == false
    }

    private func backInMenu() {
        let menu = StudioMenu.shared
        if menu.list != nil { menu.isClosingList = true; return }
        if menu.isOpen { return menu.enterPage() }
        if let navigator = Navigator.current, !navigator.path.isEmpty { navigator.pop() } else { menu.focusMenu() }
    }

    /// Whatever a page does with Back comes first; what is left over at the top of a room goes to the menu.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if isBack(presses), menuAnswersBack || pageAnswersBack { backIsDown = true } else { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard backIsDown, isBack(presses) else { return super.pressesEnded(presses, with: event) }
        backIsDown = false
        if menuAnswersBack { backInMenu() } else { StudioMenu.shared.focusMenu() }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        backIsDown = false
        super.pressesCancelled(presses, with: event)
    }
}

/// Notices that the viewer pressed something, and leaves the press to everyone else.
private final class PressWatcher: UIGestureRecognizer {
    override func shouldReceive(_ event: UIEvent) -> Bool {
        if event.type == .presses { StudioMenu.shared.isUntouched = false }
        return false
    }
}

// MARK: - The shell

/// The rooms with Studio's menu beside or above them.
struct StudioShell: View {
    let rooms: [RoomID]
    @Binding var selection: RoomID
    let content: (RoomID) -> AnyView
    @State private var menu = StudioMenu.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let top = MenuPosition.current == .top
        let style = TopBarStyle.current
        // These bars lie over the page. On Search and Settings, where nothing is behind them, they stay and the page starts below.
        let over = top && style != .full
        let below = !over || TopBarStyle.pagesBelow.contains(selection)
        // The system's keyboard is as wide as the screen, so on Search the menu always slides away.
        let pinned = StudioMenu.isPinned && selection != .search
        // The page reaches a little under a panel that stays open, so its content sits as close to it as on the Mac.
        let start = top ? (below ? StudioBar.closedHeight : 0) : pinned ? StudioRail.edge + (MenuStyle.current == .classic ? 60 : 44) - Metrics.roomInset - Metrics.gutter : 0
        RoomDeck(room: selection,
                 place: PagePlace(start: top ? UIEdgeInsets(top: start, left: 0, bottom: 0, right: 0) : UIEdgeInsets(top: 0, left: start, bottom: 0, right: 0),
                                  isTop: top, headroom: below ? 0 : StudioTopBar.headroom,
                                  fadesTop: over && below, barLeaves: over && !below),
                 content: content,
                 menu: AnyView(MenuLayer(rooms: rooms, selection: selection, top: top, style: style, pinned: pinned, pick: pick)
                    .environment(\.theme, theme).themeTint(theme)))
        .ignoresSafeArea()
        .onAppear { menu.openRoom(changing: false) }
        .onChange(of: selection) { _, _ in menu.openRoom(changing: true) }
    }

    private func pick(_ room: RoomID) {
        if room == selection { menu.enterPage() } else { selection = room }
    }
}

/// The menu, and the shade it puts over the page while it is open.
private struct MenuLayer: View {
    let rooms: [RoomID]
    let selection: RoomID
    let top: Bool
    let style: TopBarStyle
    let pinned: Bool
    let pick: (RoomID) -> Void
    @State private var menu = StudioMenu.shared

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(menu.isOpen && !pinned && !(top && style != .full) ? (top ? 0.45 : 0.3) : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .animation(.studio(0.26), value: menu.isOpen)
            if top, style != .full {
                StudioTopBar(style: style, rooms: rooms, selection: selection, pick: pick)
            } else if top {
                StudioBar(rooms: rooms, selection: selection, pick: pick)
            } else {
                StudioRail(rooms: rooms, selection: selection, pinned: pinned, classic: MenuStyle.current == .classic, pick: pick)
            }
        }
    }
}

/// What can have focus in the menu.
private enum MenuEntry: Hashable {
    case room(RoomID), group(MenuPlan.Group), together, profile
}

/// The parts the rail and the bar share: which entries can take focus, and what the arrows do while a page loads.
struct MenuFocus: ViewModifier {
    /// The way out of the menu, to the page.
    let exit: MoveCommandDirection
    private let menu = StudioMenu.shared

    /// Right from the profile goes to Watch Together beside it, not out of the menu.
    private func leaves(_ direction: MoveCommandDirection) -> Bool {
        let stepped = menu.steppedRight.map { Date.now.timeIntervalSince($0) < 0.3 } ?? false
        menu.steppedRight = nil
        return direction == exit && menu.list == nil && !(direction == .right && stepped)
    }

    func body(content: Content) -> some View {
        content
            .focusSection()
            .onMoveCommand { direction in
                if leaves(direction) { menu.enterPage() } else if menu.waiting { menu.stopWaiting() }
            }
            .onDisappear { menu.hasFocus = false; menu.list = nil }
    }
}

/// Opens Watch Together on the room on screen.
@MainActor func openTogether() {
    Navigator.current?.push(TogetherRoutes.home())
    StudioMenu.shared.enterPage()
}

/// "Who's watching?", or the profile settings when there is only one to choose.
@MainActor func openProfiles() {
    if AppSettings.shared.profiles.count > 1 {
        NotificationCenter.default.post(name: .harborShowProfilePicker, object: nil)
    } else {
        Navigator.current?.push(.settings("profiles"))
        StudioMenu.shared.enterPage()
    }
}

struct MenuIcon: View {
    let name: String
    var active = false
    var size: CGFloat = 30

    var body: some View {
        Image(active ? "rail-\(name)-on" : "rail-\(name)").resizable().scaledToFit().frame(width: size, height: size)
    }
}

/// Focused: white with dark text. The room on screen: a faint fill.
private struct MenuButtonStyle: ButtonStyle {
    let active: Bool
    var radius: CGFloat = 14
    var lift: CGFloat = 1.03
    var fill = 0.11
    /// How much further right than it looks the button can be found by the arrows.
    var reach: CGFloat = 0
    /// The classic menu: a grey fill, and a ring around the one that has focus.
    var ring = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, active: active, radius: radius, lift: lift, fill: fill, ring: ring).padding(.trailing, reach)
    }

    private struct Face: View {
        let configuration: Configuration
        let active: Bool
        let radius: CGFloat
        let lift: CGFloat
        let fill: Double
        let ring: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            configuration.label
                .foregroundStyle(focused ? (ring ? theme.ink : theme.canvas) : active ? theme.ink : theme.inkMuted)
                .clipShape(shape)
                .background(ring ? (focused || active ? theme.elevated : .clear) : focused ? theme.ink : active ? theme.ink.opacity(fill) : .clear, in: shape)
                .overlay {
                    if ring, focused { shape.inset(by: -4).stroke(theme.accent, lineWidth: 4) } else if ring, active { shape.strokeBorder(theme.edge, lineWidth: 2) }
                }
                .scaleEffect(Studio.reduceMotion ? 1 : configuration.isPressed ? 0.97 : focused ? lift : 1)
                .animation(.studio(0.15), value: focused)
                .animation(.studio(0.15), value: configuration.isPressed)
        }
    }
}

// MARK: - Left

private struct StudioRail: View {
    private struct Sizes {
        var width: CGFloat = 440
        /// Around the panel.
        var margin: CGFloat = 28
        /// From the menu's edges to its rows.
        var leading: CGFloat = 20
        var trailing: CGFloat = 20
        var top: CGFloat = 18
        var bottom: CGFloat = 14
        var rowHeight: CGFloat = 64
        var searchHeight: CGFloat = 58
        var pageHeight: CGFloat = 56
        var gap: CGFloat = 2
        /// Above Discover, and above Library.
        var groupGap: CGFloat = 0
        var text: CGFloat = 27
        var weight = Font.Weight.medium
        var icon: CGFloat = 28
        /// From a row's edge to its icon, and from the icon to the name.
        var lead: CGFloat = 20
        var radius: CGFloat = 18
        var lift: CGFloat = 1.02
        var rowWidth: CGFloat { width - leading - trailing }
        var edge: CGFloat { margin + width }

        static let floating = Sizes()
        static let classic = Sizes(width: 408, margin: 0, leading: 44, trailing: 24, top: 36, bottom: 36, rowHeight: 54, searchHeight: 54,
                                   pageHeight: 48, gap: 5, groupGap: 22, text: 26, weight: .regular, icon: 30, lead: 24, radius: 12, lift: 1)
    }

    /// Where the open menu ends.
    @MainActor static var edge: CGFloat { (MenuStyle.current == .classic ? Sizes.classic : .floating).edge }
    /// While the panel is out of sight, this much of its rows still lies on the screen. Nothing is drawn there: it is how
    /// Left finds the menu, and where focus waits while a page loads.
    private static let door: CGFloat = 8
    private var reach: CGFloat { size.trailing + Self.door }

    let rooms: [RoomID]
    let selection: RoomID
    let pinned: Bool
    let classic: Bool
    let pick: (RoomID) -> Void
    @FocusState private var focus: MenuEntry?
    @State private var menu = StudioMenu.shared
    /// Library or More, when it is open. One at a time.
    @State private var unfolded: MenuPlan.Group?
    /// The list goes on above or below what is on screen.
    @State private var hidden = Overflow()
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var solid

    private struct Overflow: Equatable { var top = false, bottom = false }

    private var shown: Bool { pinned || menu.isOpen }
    private var size: Sizes { classic ? .classic : .floating }

    var body: some View {
        let plan = MenuPlan(rooms, selection: selection)
        VStack(alignment: .leading, spacing: 0) {
            brand.foregroundStyle(theme.ink).accessibilityHidden(true)
            if rooms.contains(.search) {
                roomRow(.search, plan).padding(.leading, size.leading).padding(.top, 8)
            }
            list(plan).padding(.top, 10)
            foot(plan)
        }
        .padding(.top, size.top)
        .padding(.bottom, size.bottom)
        .frame(width: size.width + Self.door, alignment: .leading)
        .background(alignment: .leading) { Group { if classic { column } else { glass } }.frame(width: size.width) }
        .padding(.vertical, size.margin)
        .padding(.leading, size.margin)
        .frame(maxHeight: .infinity)
        .modifier(MenuFocus(exit: .right))
        .offset(x: shown ? 0 : -size.edge)
        .animation(.studio(0.36), value: shown)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Main menu")
    }

    @ViewBuilder private var brand: some View {
        if classic {
            HStack(spacing: 12) {
                Image(decorative: "HarborMark").resizable().scaledToFit().frame(width: 58, height: 58)
                Text("Pier")
                    .font(.system(size: 62, weight: .medium, design: .serif)).tracking(-1.5).fixedSize()
            }
            .padding(.leading, size.leading + 16)
            .frame(height: 84)
        } else {
            HStack(spacing: size.lead) {
                Image(decorative: "HarborMark").resizable().scaledToFit().frame(width: 34, height: 34)
                Text("Pier").font(.studio(31, .semibold)).fixedSize()
            }
            .padding(.leading, size.leading + size.lead - 3)
            .frame(height: 50)
        }
    }

    private var column: some View {
        theme.canvas
            .overlay(alignment: .trailing) { Rectangle().fill(theme.edge).frame(width: 2) }
            .shadow(color: .black.opacity(shown && !pinned ? 0.6 : 0), radius: 36)
            .accessibilityHidden(true)
    }

    private var glass: some View {
        let shape = RoundedRectangle(cornerRadius: Studio.panelRadius, style: .continuous)
        return ZStack {
            // Only around the panel, not behind the glass.
            ZStack {
                shape.fill(.black).shadow(color: .black.opacity(shown ? 0.55 : 0), radius: 36, y: 18)
                shape.fill(.black).blendMode(.destinationOut)
            }
            .compositingGroup()
            if solid {
                shape.fill(theme.elevated)
            } else {
                shape.fill(.regularMaterial)
                shape.fill(theme.elevated.opacity(0.66))
            }
            shape.strokeBorder(theme.edge, lineWidth: 2)
        }
        .accessibilityHidden(true)
    }

    private func list(_ plan: MenuPlan) -> some View {
        // The empty space around the rows does not count.
        let space: CGFloat = classic ? 9 : 3, slack = space + 3
        return ScrollViewReader { scroll in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: size.gap) {
                    ForEach(plan.main) { roomRow($0, plan).padding(.top, $0 == plan.explore ? size.groupGap : 0) }
                    if size.groupGap > 0 { Color.clear.frame(height: size.groupGap - size.gap) }
                    if plan.library.count == 1 { roomRow(plan.library[0], plan) } else if plan.library.count > 1 { group(.library, "Library", plan, scroll) }
                    if !plan.more.isEmpty || !TogetherStore.shared.isInRoom { group(.more, "More", plan, scroll) }
                }
                // Room for the row that has focus, which is drawn a little larger.
                .padding(.vertical, space)
                .padding(.leading, size.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onScrollGeometryChange(for: Overflow.self) { space in
                Overflow(top: space.visibleRect.minY > slack, bottom: space.visibleRect.maxY < space.contentSize.height - slack)
            } action: { _, now in hidden = now }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(hidden.top ? 0 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 32)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(hidden.bottom ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 32)
                }
            }
            .onAppear { rest(plan, scroll) }
            .onChange(of: selection) { _, _ in rest(plan, scroll) }
            .onChange(of: menu.isOpen) { _, open in if !open { rest(plan, scroll) } }
            // Left again while the panel still slides away finds all rows, and would take the one level with the card.
            .onChange(of: menu.hasFocus) { _, has in
                if has, let anchor = plan.anchor, focus != .room(anchor) { focus = .room(anchor) }
            }
        }
    }

    /// How the closed menu waits: the room on screen in view, its group open.
    private func rest(_ plan: MenuPlan, _ scroll: ScrollViewProxy) {
        guard let anchor = plan.anchor else { return }
        unfolded = plan.group(of: anchor)
        Task { @MainActor in scroll.scrollTo(MenuEntry.room(anchor)) }
    }

    // MARK: Rows

    private func style(_ active: Bool) -> MenuButtonStyle {
        MenuButtonStyle(active: active, radius: size.radius, lift: size.lift, fill: 0.14, reach: reach, ring: classic)
    }

    private func roomRow(_ room: RoomID, _ plan: MenuPlan, inGroup: Bool = false) -> some View {
        let active = room == selection
        let icon = inGroup ? nil : room.rawValue
        return Button { pick(room) } label: { label(room.menuTitle, icon: icon, active: active, field: room == .search) }
            .buttonStyle(style(active))
            .focused($focus, equals: .room(room))
            .disabled(!menu.isOpen && room != plan.anchor)
            .accessibilityAddTraits(active ? .isSelected : [])
            .id(MenuEntry.room(room))
    }

    /// Library or More, and under it, when open, its rooms by name.
    @ViewBuilder private func group(_ group: MenuPlan.Group, _ title: String, _ plan: MenuPlan, _ scroll: ScrollViewProxy) -> some View {
        let open = unfolded == group
        let active = !open && plan.group(of: selection) == group
        let together = group == .more && !TogetherStore.shared.isInRoom
        Button {
            withAnimation(.studio(0.3)) { unfolded = open ? nil : group }
            guard !open else { return }
            let last: MenuEntry = group == .library ? .group(.more) : together ? .together : plan.more.last.map(MenuEntry.room) ?? .group(.more)
            Task { @MainActor in
                // The new rows have to be there before the list can go to them. The first time they can take longer,
                // so it asks once more; a list that is there already stays put.
                for wait in [60, 360] {
                    try? await Task.sleep(for: .milliseconds(wait))
                    guard unfolded == group, focus == .group(group) else { return }
                    withAnimation(.studio(0.3)) { scroll.scrollTo(last) }
                }
            }
        } label: {
            label(title, icon: group.rawValue, active: active, opens: open)
        }
        .buttonStyle(style(active))
        .focused($focus, equals: .group(group))
        .disabled(!menu.isOpen)
        .accessibilityValue(open ? "Open" : "Closed")
        .id(MenuEntry.group(group))
        if open {
            ForEach(group == .library ? plan.library : plan.more) { roomRow($0, plan, inGroup: true) }
            if together { togetherRow(icon: nil) }
        }
    }

    /// In More; with an icon above the profile for as long as you are in a room, as on the Mac.
    private func togetherRow(icon: String?) -> some View {
        Button(action: openTogether) { label("Watch Together", icon: icon, active: icon != nil) }
            .buttonStyle(style(false))
            .focused($focus, equals: .together)
            .disabled(!menu.isOpen)
            .id(MenuEntry.together)
    }

    private func label(_ title: String, icon: String?, active: Bool, field: Bool = false, opens: Bool? = nil) -> some View {
        HStack(spacing: size.lead) {
            Group { if let icon { MenuIcon(name: icon, active: active, size: size.icon) } else { Color.clear } }
                .frame(width: size.icon, height: size.icon)
            Text(title).font(.studio(size.text, active ? .medium : size.weight)).lineLimit(1)
            Spacer(minLength: 0)
            if let opens {
                Image(systemName: "chevron.right").font(.system(size: 19, weight: .semibold)).opacity(0.7)
                    .rotationEffect(.degrees(opens ? 90 : 0))
            }
        }
        .padding(.horizontal, size.lead)
        .frame(width: size.rowWidth, height: icon == nil ? size.pageHeight : field ? size.searchHeight : size.rowHeight)
        .background(field && !active && !classic ? theme.canvas.opacity(0.55) : .clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private func foot(_ plan: MenuPlan) -> some View {
        let profile = AppSettings.shared.activeProfile
        return VStack(alignment: .leading, spacing: size.gap) {
            if TogetherStore.shared.isInRoom { togetherRow(icon: "together") }
            if rooms.contains(.settings) { roomRow(.settings, plan) }
            Button(action: openProfiles) {
                HStack(spacing: 16) {
                    SettingsAvatarBadge(avatar: profile.avatar, color: profile.color, size: classic ? 52 : 48)
                    // The classic menu has only the picture, as a round button.
                    if !classic {
                        Text(profile.name).font(.studio(size.text, size.weight)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, classic ? 5 : 10)
                .frame(width: classic ? 62 : size.rowWidth, height: classic ? 62 : size.rowHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Profile, \(profile.name)")
            }
            .buttonStyle(MenuButtonStyle(active: false, radius: classic ? 31 : size.radius, lift: size.lift,
                                         reach: classic ? size.rowWidth - 62 + reach : reach, ring: classic))
            .focused($focus, equals: .profile)
            .disabled(!menu.isOpen)
        }
        .padding(.leading, size.leading)
        .padding(.top, 6)
    }
}

// MARK: - Top

private struct StudioBar: View {
    static let closedHeight: CGFloat = 104
    static let openHeight: CGFloat = 132

    let rooms: [RoomID]
    let selection: RoomID
    let pick: (RoomID) -> Void
    @FocusState private var focus: MenuEntry?
    @State private var menu = StudioMenu.shared
    @Environment(\.theme) private var theme

    private var open: Bool { menu.isOpen }
    /// The entry the closed menu can be reached by: the room on screen, or the first one when that room is not in the menu.
    private var anchor: RoomID? { rooms.contains(selection) ? selection : rooms.first }

    var body: some View {
        let groups = MenuSection.groups(rooms)
        HStack(alignment: .top, spacing: 20) {
            Image(decorative: "HarborMark").resizable().scaledToFit().frame(width: 44, height: 44)
                .foregroundStyle(theme.ink)
                .padding(.top, 6)
                .accessibilityHidden(true)
            GeometryReader { space in ScrollViewReader { scroll in
                let width = itemWidth(space.size.width, groups)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 2) {
                        ForEach(groups, id: \.section) { group in
                            if group.section != groups.first?.section {
                                Rectangle().fill(theme.edge).frame(width: 2, height: 28).padding(.horizontal, 6).padding(.top, 14)
                            }
                            ForEach(group.rooms) { room in
                                Button { pick(room) } label: { item(room.title, width: width) { MenuIcon(name: room.rawValue, active: room == selection) } }
                                    .buttonStyle(MenuButtonStyle(active: room == selection, lift: 1.04))
                                    .focused($focus, equals: .room(room))
                                    .disabled(!open && room != anchor)
                                    .accessibilityAddTraits(room == selection ? .isSelected : [])
                                    .id(room)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .scrollClipDisabled()
                .mask { Rectangle().padding(.vertical, -40) }
                .onChange(of: selection, initial: true) { _, room in scroll.scrollTo(room) }
            } }
            strip
        }
        .padding(.horizontal, 60)
        .padding(.top, 28)
        .frame(height: open ? Self.openHeight : Self.closedHeight, alignment: .top)
        .frame(maxWidth: .infinity)
        .clipped()
        .background(theme.canvas)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.edge).frame(height: 1).opacity(open ? 1 : 0) }
        .animation(.studio(0.26), value: open)
        .modifier(MenuFocus(exit: .down))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Main menu")
    }

    /// Every entry gets the same width, as wide as fits. With very many rooms the bar scrolls.
    private func itemWidth(_ available: CGFloat, _ groups: [(section: MenuSection, rooms: [RoomID])]) -> CGFloat {
        let count = CGFloat(max(groups.reduce(0) { $0 + $1.rooms.count }, 1))
        return min(112, max(92, ((available - 16 - CGFloat(groups.count - 1) * 16) / count - 2).rounded(.down)))
    }

    private func item(_ title: String, width: CGFloat = 92, @ViewBuilder icon: () -> some View) -> some View {
        VStack(spacing: 5) {
            icon().frame(height: 30)
            Text(title).font(.studio(Studio.microSize, .medium)).lineLimit(1).minimumScaleFactor(0.8).opacity(open ? 1 : 0)
        }
        .padding(.top, 13)
        .padding(.horizontal, 5)
        .frame(width: width)
        .frame(height: open ? 82 : 56, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private var strip: some View {
        let profile = AppSettings.shared.activeProfile
        let together = TogetherStore.shared
        return HStack(alignment: .top, spacing: 2) {
            Button(action: openTogether) { item("Together") { MenuIcon(name: "together", active: together.isInRoom) } }
                .buttonStyle(MenuButtonStyle(active: false, lift: 1.04))
                .focused($focus, equals: .together)
            Button(action: openProfiles) {
                item(profile.name.count > 10 ? "Profile" : profile.name) { SettingsAvatarBadge(avatar: profile.avatar, color: profile.color, size: 36) }
            }
            .buttonStyle(MenuButtonStyle(active: false, lift: 1.04))
            .focused($focus, equals: .profile)
        }
        .disabled(!open)
    }
}
