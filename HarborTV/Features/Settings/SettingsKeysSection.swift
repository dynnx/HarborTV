import SwiftUI

/// Live tests for the metadata keys. Each asks the service one small question with the key and reads the answer.
enum SettingsKeyChecks {
    private static func status(_ url: String, headers: [String: String] = [:]) async -> Int? {
        do {
            _ = try await HTTP.data(url, headers: headers, timeout: 12)
            return 200
        } catch let failure as HTTP.Failure {
            return failure.statusCode
        } catch {
            return nil
        }
    }

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }

    private static func outcome(_ status: Int?, service: String, ok: String) -> SettingsCheckOutcome {
        switch status {
        case .some(200..<300): return .ok(ok)
        case .some(401), .some(403): return .failed("\(service) rejected the key. Check it and try again.")
        case .some(429): return .failed("\(service) says the key is over its limit for now. It is saved.")
        case .some(let code): return .failed("\(service) answered \(code). The key is saved; try the test again later.")
        case .none: return .failed("Could not reach \(service). The key is saved; check the connection.")
        }
    }

    /// v3 keys go in the query, v4 read tokens in the Authorization header, as `TMDBClient` sends them.
    static func tmdb(_ key: String) async -> SettingsCheckOutcome {
        let code: Int?
        if TMDBClient.isBearerToken(key) {
            code = await status("\(TMDBClient.apiBase)/configuration", headers: ["Authorization": "Bearer \(key)"])
        } else {
            code = await status("\(TMDBClient.apiBase)/configuration?api_key=\(encode(key))")
        }
        return outcome(code, service: "TMDB", ok: "TMDB accepted the key. Trending, cinema and service rows are on.")
    }

    static func omdb(_ key: String) async -> SettingsCheckOutcome {
        outcome(await status("https://www.omdbapi.com/?i=tt0111161&apikey=\(encode(key))"), service: "OMDb",
                ok: "OMDb accepted the key. Rotten Tomatoes and Metacritic scores are on.")
    }

    static func mdblist(_ key: String) async -> SettingsCheckOutcome {
        outcome(await status("https://api.mdblist.com/imdb/movie/tt0111161?apikey=\(encode(key))"), service: "MDBList",
                ok: "MDBList accepted the key.")
    }

    static func fanart(_ key: String) async -> SettingsCheckOutcome {
        outcome(await status("https://webservice.fanart.tv/v3/movies/603?api_key=\(encode(key))"), service: "Fanart.tv",
                ok: "Fanart.tv accepted the key.")
    }

    static func rpdb(_ key: String) async -> SettingsCheckOutcome {
        outcome(await status("https://api.ratingposterdb.com/\(encode(key))/isValid"), service: "RPDB",
                ok: "RPDB accepted the key. Posters now carry their ratings.")
    }
}

/// The editable keys, shared by Settings rows and onboarding.
@MainActor
enum SettingsKeyCatalog {
    private static func stored(_ key: SettingKey<String>) -> @MainActor () -> String {
        { AppSettings.shared[key] }
    }

    private static func store(_ key: SettingKey<String>) -> @MainActor (String) -> Void {
        { value in
            AppSettings.shared[key] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
        }
    }

    static let tmdbSteps = [
        "Open themoviedb.org on a phone or computer and sign in, or register for free.",
        "Go to Settings, then API, and request a key for personal use. The form is not checked and nothing is billed.",
        "Copy the short API Key at the bottom of the API page and type it here.",
    ]

    static var tmdb: SettingsValueSpec {
        SettingsValueSpec(id: "tmdb", title: "TMDB key",
                          blurb: "Free, two minutes. Unlocks Trending, In Theaters, Top Rated, every streaming service rail, cast pages and artwork in your language.",
                          steps: tmdbSteps, link: "https://www.themoviedb.org/settings/api",
                          placeholder: "32 characters", current: stored(.tmdbKey), save: store(.tmdbKey),
                          check: { await SettingsKeyChecks.tmdb($0) })
    }

    static var rpdb: SettingsValueSpec {
        SettingsValueSpec(id: "rpdb", title: "RPDB key",
                          blurb: "Rating Poster Database prints IMDb, Rotten Tomatoes and other scores onto posters. Keys come with an RPDB subscription.",
                          link: "https://ratingposterdb.com", current: stored(.rpdbKey), save: store(.rpdbKey),
                          check: { await SettingsKeyChecks.rpdb($0) })
    }

    static var omdb: SettingsValueSpec {
        SettingsValueSpec(id: "omdb", title: "OMDb key",
                          blurb: "Adds Rotten Tomatoes and Metacritic scores and award counts to title pages. The free key allows 1,000 lookups a day.",
                          link: "https://www.omdbapi.com/apikey.aspx", current: stored(.omdbKey), save: store(.omdbKey),
                          check: { await SettingsKeyChecks.omdb($0) })
    }

    static var fanart: SettingsValueSpec {
        SettingsValueSpec(id: "fanart", title: "Fanart.tv key",
                          blurb: "Extra logos, backdrops and season posters where TMDB has none.",
                          link: "https://fanart.tv/get-an-api-key/", current: stored(.fanartKey), save: store(.fanartKey),
                          check: { await SettingsKeyChecks.fanart($0) })
    }

    static var mdblist: SettingsValueSpec {
        SettingsValueSpec(id: "mdblist", title: "MDBList key",
                          blurb: "Adds Letterboxd, Trakt and audience scores to title pages.",
                          link: "https://mdblist.com/preferences/", current: stored(.mdblistKey), save: store(.mdblistKey),
                          check: { await SettingsKeyChecks.mdblist($0) })
    }

    static var wyzie: SettingsValueSpec {
        SettingsValueSpec(id: "wyzie", title: "Wyzie key",
                          blurb: "Wyzie Subs searches several subtitle sites at once. It is only asked when a key is set and Wyzie is turned on.",
                          link: "https://sub.wyzie.io/redeem", current: stored(.wyzieApiKey), save: store(.wyzieApiKey))
    }

    static var theIntroDB: SettingsValueSpec {
        SettingsValueSpec(id: "theintrodb", title: "TheIntroDB key",
                          blurb: "Optional. TheIntroDB answers without a key; one raises its limits.",
                          link: "https://theintrodb.org", current: stored(.theIntroDbKey), save: store(.theIntroDbKey))
    }
}

/// API keys for metadata and artwork.
struct SettingsKeysSection: View {
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    var body: some View {
        let hasTMDB = settings[.tmdbKey].nilIfEmpty != nil
        SettingsStack {
            if !hasTMDB, Studio.on {
                VStack(alignment: .leading, spacing: 18) {
                    Text("How to get a free TMDB key").font(.studio(Studio.labelSize, .semibold)).foregroundStyle(theme.ink)
                    SettingsSteps(steps: SettingsKeyCatalog.tmdbSteps)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsPanel()
                .settingsBlock()
            } else if !hasTMDB {
                VStack(alignment: .leading, spacing: 10) {
                    Label("How to get a free TMDB key", systemImage: "lightbulb.fill").font(.harborLabel).foregroundStyle(theme.accent)
                    ForEach(Array(SettingsKeyCatalog.tmdbSteps.enumerated()), id: \.offset) { index, step in
                        Text("\(index + 1).  \(step)").font(.harborCaption).foregroundStyle(theme.inkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(26)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.accentSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }

            SettingsHeading("Catalog and artwork")
            row(SettingsKeyCatalog.tmdb, symbol: "film.stack", detail: hasTMDB ? "Trending, cinema and service rows are on" : "Without it Harbor uses Cinemeta only")
            row(SettingsKeyCatalog.fanart, symbol: "photo.on.rectangle", detail: "Extra logos and backdrops")

            SettingsHeading("Ratings")
            row(SettingsKeyCatalog.omdb, symbol: "star.leadinghalf.filled", detail: "Rotten Tomatoes, Metacritic and awards")
            row(SettingsKeyCatalog.mdblist, symbol: "chart.bar.fill", detail: "Letterboxd, Trakt and audience scores")
            row(SettingsKeyCatalog.rpdb, symbol: "rectangle.portrait.badge.plus", detail: "Posters with ratings printed on them")
            ToggleRow(symbol: "rectangle.portrait.on.rectangle.portrait", title: "Use rated posters",
                      detail: "Show RPDB posters on cards when a key is set", isOn: settings.binding(.metadataRatedPosters))

            SettingsNote("Keys are stored on this Apple TV for this profile only. Each one is typed once; the screen that opens can test it.")
        }
    }

    private func row(_ spec: SettingsValueSpec, symbol: String, detail: String) -> some View {
        SettingsLinkRow(symbol: symbol, title: spec.title, detail: detail, value: spec.rowValue) { spec.route }
    }
}
