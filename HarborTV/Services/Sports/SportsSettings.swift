import Foundation
import Observation

extension SettingKey where Value == Bool {
    /// Covers scores and winners until a game is opened and revealed.
    static let sportsHidesScores = SettingKey("sports.hidesScores", default: false)
    /// Bookmaker lines a feed publishes with a game. Off until asked for.
    static let sportsShowsOdds = SettingKey("sports.showsOdds", default: false)
    /// Percentages from a public prediction market. Off until asked for.
    static let sportsShowsMarketOdds = SettingKey("sports.showsMarketOdds", default: false)
}

/// What the Sports pages may show.
@MainActor
@Observable
final class SportsSettings {
    static let shared = SportsSettings()
    private init() {}

    /// Games whose score was asked for while scores are hidden. Forgotten when Harbor closes.
    var revealed: Set<String> = []

    var hidesScores: Bool {
        get { AppSettings.shared[.sportsHidesScores] }
        set { AppSettings.shared[.sportsHidesScores] = newValue; if !newValue { revealed = [] } }
    }
    var showsOdds: Bool {
        get { AppSettings.shared[.sportsShowsOdds] }
        set { AppSettings.shared[.sportsShowsOdds] = newValue }
    }
    var showsMarketOdds: Bool {
        get { AppSettings.shared[.sportsShowsMarketOdds] }
        set { AppSettings.shared[.sportsShowsMarketOdds] = newValue }
    }

    /// Odds stay away from kid profiles and from anyone who set a PIN.
    var oddsAllowed: Bool { !ParentalGate.isActive && !ParentalGate.hasParentPIN }
    var oddsVisible: Bool { showsOdds && oddsAllowed }
    var marketOddsVisible: Bool { showsMarketOdds && oddsAllowed }

    func shows(_ game: SportsGame) -> Bool { !hidesScores || game.state == .pre || revealed.contains(game.uid) }
}
