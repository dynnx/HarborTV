#if DEBUG
import SwiftUI

/// Development aids that open the player's and the stream picker's screens without a remote.
@MainActor
enum PlayerDebugRoutes {
    private static let environment = ProcessInfo.processInfo.environment
    static func value(_ name: String) -> String? { environment[name]?.nilIfEmpty }

    static func run() {
        // `HARBOR_TEST_SETTINGS=<section id>` opens that settings section.
        if let section = value("HARBOR_TEST_SETTINGS") {
            after(3) { Navigator.current?.push(.settings(section)) }
        }
        // `HARBOR_TEST_PICKER=<imdb id>|<title>|<year>` opens the stream picker; with `HARBOR_TEST_HIDDEN=1` also
        // its list of hidden sources.
        if let picker = value("HARBOR_TEST_PICKER") {
            let parts = picker.components(separatedBy: "|")
            guard parts.count == 3 else { return }
            let item = MediaItem(id: parts[0], type: .movie, title: parts[1], year: Int(parts[2]), imdbID: parts[0])
            after(5) {
                if value("HARBOR_TEST_HIDDEN") == nil { Navigator.current?.push(.streams(item)); return }
                let model = StreamPickerModel(item: item, episode: nil, episodes: [], autoPlay: false)
                model.start()
                Navigator.current?.push(Route(id: "hidden") { StreamHiddenView(model: model) })
            }
        }
    }

    private static func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            work()
        }
    }
}
#endif
