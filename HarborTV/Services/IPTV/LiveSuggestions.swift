import Foundation

/// Free channel lists Harbor can suggest. Nothing is added until the viewer says yes to one.
///
/// The first three are the free, ad-supported services' own streams, listed by a community project with a matching guide;
/// 27 to 30 of 30 channels tried from each played (December 2026). iptv-org is the open directory of public streams that
/// sites like iptv-web.app are built on: far bigger, kept by volunteers, and some of its links are always down.
struct LiveSuggestion: Identifiable, Hashable {
    let id: String
    let name: String
    let symbol: String
    let pitch: String
    /// Said before adding: where the channels come from.
    let source: String
    let url: String

    private static let services = "https://raw.githubusercontent.com/BuddyChewChew/app-m3u-generator/main/playlists/"
    private static let directory = "https://iptv-org.github.io/iptv/"
    private static let openSource = "These are public streams listed by volunteers at iptv-org. Harbor doesn't check them: some won't play, and some may not be licensed where you live, and some connections aren't encrypted."

    private static func service(_ name: String) -> String {
        "The channels stream from \(name), with its ads. The list is kept up to date by a community project, not by \(name) or Harbor."
    }

    /// `region` is a two-letter country code: the viewer's own country gets its list.
    static func all(region: String) -> [LiveSuggestion] {
        let code = region.lowercased()
        let country = Locale.current.localizedString(forRegionCode: region) ?? region
        var list: [LiveSuggestion] = [
            .init(id: "pluto", name: "Pluto TV", symbol: "sparkles.tv", pitch: "Over 400 US channels with a full guide: movies, shows, news, anime and some sports.",
                  source: service("Pluto TV"), url: services + "plutotv_us.m3u"),
            .init(id: "samsung", name: "Samsung TV Plus", symbol: "play.tv", pitch: "Over 500 US channels with a full guide. You don't need a Samsung TV.",
                  source: service("Samsung TV Plus"), url: services + "samsungtvplus_us.m3u"),
            .init(id: "roku", name: "The Roku Channel", symbol: "tv", pitch: "Over 200 US channels. The guide is sometimes empty. You don't need a Roku.",
                  source: service("The Roku Channel"), url: services + "roku_all.m3u"),
        ]
        if code.count == 2 {
            list.append(.init(id: "iptv-org-country", name: "\(country) channels", symbol: "globe",
                              pitch: "Local, news and public channels from iptv-org, the open list behind sites like iptv-web.app. Some won't play.",
                              // The directory files the United Kingdom under "uk".
                              source: openSource, url: directory + "countries/\(code == "gb" ? "uk" : code).m3u"))
        }
        list.append(.init(id: "iptv-org-sports", name: "Sports channels", symbol: "sportscourt",
                          pitch: "Free sports channels from around the world, from iptv-org. About half played when tried.",
                          source: openSource, url: directory + "categories/sports.m3u"))
        list.append(.init(id: "iptv-org-news", name: "World news channels", symbol: "newspaper",
                          pitch: "Over 1,000 news channels from around the world, from iptv-org. Some won't play.",
                          source: openSource, url: directory + "categories/news.m3u"))
        return list
    }
}

extension SettingKey where Value == Bool {
    static let liveSuggestionsDismissed = SettingKey("iptv.suggestions.dismissed", default: false)
}

extension IPTVStore {
    /// Suggestions not added yet. None in a kid profile: Harbor can't tell what the channels show.
    var suggestions: [LiveSuggestion] {
        guard !ParentalGate.isActive else { return [] }
        let held = Set(playlists.map(\.url))
        return LiveSuggestion.all(region: AppSettings.shared[.region]).filter { !held.contains($0.url) }
    }

    /// The room asks once: until something suggested is added or the viewer says no.
    var asksAboutSuggestions: Bool {
        !ParentalGate.isActive && !AppSettings.shared[.liveSuggestionsDismissed]
            && suggestions.count == LiveSuggestion.all(region: AppSettings.shared[.region]).count
    }

    func add(_ suggestion: LiveSuggestion) {
        guard suggestions.contains(suggestion) else { return }
        addPlaylist(.m3u(name: suggestion.name, url: suggestion.url))
    }
}
