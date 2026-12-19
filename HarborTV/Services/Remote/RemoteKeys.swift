import UIKit

/// Presses buttons in this app for a paired iPhone.
///
/// tvOS has no public way to move focus in a direction or to press Select, so each press goes in as a keyboard key, the
/// way a Bluetooth keyboard's arrow keys arrive. It reaches Harbor only, never another app or the Home Screen. When the
/// system no longer offers these calls, `isAvailable` is false and the iPhone hides its pad.
@MainActor
enum RemoteKeys {
    enum Key: String, CaseIterable {
        case up, down, left, right, select, back, playPause

        /// Usage page and usage from the USB HID tables.
        fileprivate var usage: (page: UInt32, code: UInt32) {
            switch self {
            case .up: (7, 0x52)
            case .down: (7, 0x51)
            case .left: (7, 0x50)
            case .right: (7, 0x4F)
            case .select: (7, 0x28)
            case .back: (7, 0x29)
            case .playPause: (0x0C, 0xCD)
            }
        }
    }

    private typealias MakeEvent = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, UInt8, UInt32) -> Unmanaged<CFTypeRef>?
    private static let makeEvent: MakeEvent? = {
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let symbol = dlsym(library, "IOHIDEventCreateKeyboardEvent") else { return nil }
        return unsafeBitCast(symbol, to: MakeEvent.self)
    }()
    /// Addresses an event to one of our windows; UIKit drops keys that name none.
    private typealias Address = @convention(c) (CFTypeRef, UInt32, UInt8, UInt8, CFString?, Double, Float) -> Void
    private static let address: Address? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_NOW),
              let symbol = dlsym(library, "BKSHIDEventSetDigitizerInfo") else { return nil }
        return unsafeBitCast(symbol, to: Address.self)
    }()
    private static let contextID = NSSelectorFromString("_contextId")
    private static var window: UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }
    private static let enqueue = NSSelectorFromString("_enqueueHIDEvent:")

    static var isAvailable: Bool {
        makeEvent != nil && address != nil && UIApplication.shared.responds(to: enqueue) && UIWindow.instancesRespond(to: contextID)
    }

    private static var held: [Key: Task<Void, Never>] = [:]

    /// Something is presented over the rooms.
    static var isCovered: Bool { window?.rootViewController?.presentedViewController != nil }

    /// The keyboard that is part of a search page has focus.
    static var isOnKeyboard: Bool {
        guard let window, let item = UIFocusSystem.focusSystem(for: window)?.focusedItem else { return false }
        return String(describing: type(of: item)).contains("Keyboard")
    }

    /// Gives focus back to the screen when the view that had it went away.
    static func recoverFocus() async {
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(200))
            guard let window, let root = window.rootViewController, let system = UIFocusSystem.focusSystem(for: window) else { return }
            if system.focusedItem != nil, !isOnKeyboard { return }
            if Studio.on, StudioMenu.shared.hasPage { return StudioMenu.shared.enterPage() }
            system.requestFocusUpdate(to: root)
            system.updateFocusIfNeeded()
        }
    }

    /// Studio's own menu says so itself. Of the system's menus, the sidebar is the only list at the left edge of the screen,
    /// and the top menu (Settings, Appearance) the only one across its top.
    private static var isInSidebar: Bool {
        if Studio.on, StudioMenu.shared.hasPage { return StudioMenu.shared.backLeaves }
        guard let window, let cell = UIFocusSystem.focusSystem(for: window)?.focusedItem as? UICollectionViewCell else { return false }
        let frame = cell.convert(cell.bounds, to: window)
        if MenuPosition.current == .top { return frame.maxY < 160 && frame.height < 100 }
        return frame.minX < 120 && frame.width < window.bounds.width / 3
    }

    static func press(_ key: Key) {
        // Back in the sidebar leaves Harbor, and an iPhone can't open it again.
        if key == .back, !isCovered, !AppGates.isPastGates || isInSidebar { return }
        release(key)
        send(key, down: true)
        held[key] = Task {
            try? await Task.sleep(for: .milliseconds(50))
            if !Task.isCancelled { release(key) }
        }
    }

    /// Keeps a key down until `release`, for a long press. Lets go by itself should the iPhone go quiet.
    static func hold(_ key: Key) {
        release(key)
        send(key, down: true)
        held[key] = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { release(key) }
        }
    }

    static func release(_ key: Key) {
        guard let task = held.removeValue(forKey: key) else { return }
        task.cancel()
        send(key, down: false)
    }

    private static func send(_ key: Key, down: Bool) {
        guard isAvailable, let window, let id = window.value(forKey: "_contextId") as? UInt32,
              let event = makeEvent?(kCFAllocatorDefault, mach_absolute_time(), key.usage.page, key.usage.code, down ? 1 : 0, 0)?.takeRetainedValue() else { return }
        address?(event, id, 0, 0, nil, 0, 0)
        UIApplication.shared.perform(enqueue, with: event)
    }
}
