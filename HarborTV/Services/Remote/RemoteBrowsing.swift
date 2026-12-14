import UIKit

/// Moves around Harbor for a paired iPhone: opens a room, or a title's page.
@MainActor
enum RemoteBrowsing {
    static func open(_ room: RoomID) async {
        await clearScreen()
        leaveKeyboard()
        NotificationCenter.default.post(name: .harborOpenRoom, object: room.rawValue)
        // The room's own navigator becomes the current one when it appears.
        try? await Task.sleep(for: .milliseconds(150))
        Navigator.current?.popToRoot()
        if room != .search { await RemoteKeys.recoverFocus() }
    }

    static func show(_ item: MediaItem) async {
        await clearScreen()
        leaveKeyboard()
        Navigator.current?.push(.detail(item))
        await RemoteKeys.recoverFocus()
    }

    /// Focus would stay behind in the search keyboard.
    private static func leaveKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Leaves the player, the manga reader and anything else that covers the rooms.
    private static func clearScreen() async {
        RemoteOpener.shared.cancel()
        PlaybackMonitor.shared.clearOpenError()
        _ = PlaybackMonitor.shared.perform("stop", value: nil, id: nil)
        MangaReaderWindow.shared.close()
        for _ in 0..<5 where RemoteKeys.isCovered {
            try? await Task.sleep(for: .milliseconds(400))
            if RemoteKeys.isCovered { RemoteKeys.press(.back) }
        }
    }
}
