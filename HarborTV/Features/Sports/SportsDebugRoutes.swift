import SwiftUI

/// Development aids for checking sports screens without a remote.
@MainActor
enum SportsDebugRoutes {
    #if DEBUG
    private static func value(_ name: String) -> String? { ProcessInfo.processInfo.environment[name]?.nilIfEmpty }
    /// `HARBOR_SPORTS_TAB=Plays` picks the tab a game opens on.
    static var tab: String? { value("HARBOR_SPORTS_TAB") }

    /// `HARBOR_SPORTS_GAME=NHL:401892942` opens that game; `HARBOR_SPORTS_KICK=<channel>` hands a Kick stream off.
    static func run() {
        if let parts = value("HARBOR_SPORTS_GAME")?.split(separator: ":").map(String.init), parts.count == 2 {
            Task {
                try? await Task.sleep(for: .seconds(3))
                let seed = SportsGame(id: parts[1], league: parts[0], state: .post, detail: "", home: SportsSide(), away: SportsSide())
                if let game = try? await SportsESPNClient.shared.summary(for: seed)?.game { Navigator.current?.push(SportsRoutes.match(game)) }
            }
        }
        if let channel = value("HARBOR_SPORTS_KICK") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                SportsHandoff.stream(SportsEsportsStream(title: "Official broadcast", url: SportsKick.url(channel), platform: .kick)) { Navigator.current?.push($0) }
            }
        }
    }
    #else
    static let tab: String? = nil
    #endif
}
