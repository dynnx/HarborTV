import Foundation

// Settings owned by the integrations layer. Everything is per profile unless noted.

extension SettingKey where Value == TraktSession {
    /// The Trakt OAuth session of the active profile. An empty access token means "not connected".
    static let traktSession = SettingKey("trakt.session", default: TraktSession.none)
}

extension SettingKey where Value == SimklSession {
    static let simklSession = SettingKey("simkl.session", default: SimklSession.none)
}

extension SettingKey where Value == AniListSession {
    /// The AniList token of the active profile. An empty access token means "not connected".
    static let aniListSession = SettingKey("anilist.session", default: AniListSession.none)
}

extension SettingKey where Value == MALSession {
    static let malSession = SettingKey("mal.session", default: MALSession.none)
}

extension SettingKey where Value == [MediaServerConnection] {
    /// Home media server connections (definition and access token; a few hundred bytes each).
    static let mediaServerConnections = SettingKey("mediaServer.connections", default: [MediaServerConnection]())
}

extension SettingKey where Value == Bool {
    /// Send start/pause/stop scrobbles to Trakt while playing.
    static let traktScrobbleEnabled = SettingKey("trakt.scrobble", default: true)
    /// Send start/pause/stop scrobbles to Simkl while playing (upstream `simklScrobbleEnabled`).
    static let simklScrobbleEnabled = SettingKey("simkl.scrobble", default: true)
    /// Move AniList / MyAnimeList episode progress forward when an anime episode is finished.
    static let aniListSyncEnabled = SettingKey("anilist.sync", default: true)
    static let malSyncEnabled = SettingKey("mal.sync", default: true)
    /// Move manga progress forward when a chapter is finished.
    static let aniListMangaSyncEnabled = SettingKey("anilist.mangaSync", default: true)
    static let malMangaSyncEnabled = SettingKey("mal.mangaSync", default: true)
    /// Show what the AniList lists have next on Home and in the Anime and Manga rooms.
    static let aniListOnHome = SettingKey("anilist.showOnHome", default: true)
    /// Subtitle providers (upstream defaults: OpenSubtitles v3 and addons on, Wyzie only with a key).
    static let subtitlesUseOpenSubtitles = SettingKey("subtitles.providers.opensubtitles", default: true)
    static let subtitlesUseAddons = SettingKey("subtitles.providers.addons", default: true)
    static let subtitlesUseWyzie = SettingKey("subtitles.providers.wyzie", default: false)
    /// Skip-segment providers.
    static let skipUseAniSkip = SettingKey("skip.providers.aniskip", default: true)
    static let skipUseTheIntroDB = SettingKey("skip.providers.theintrodb", default: true)
    static let skipUseSkipDB = SettingKey("skip.providers.skipdb", default: true)
    static let skipUseIntroDBApp = SettingKey("skip.providers.introdbapp", default: true)
}

extension SettingKey where Value == String {
    /// Wyzie Subs API key; Wyzie is only queried when this is set.
    static let wyzieApiKey = SettingKey("keys.wyzie", default: "")
    /// Optional TheIntroDB API key (sent as a bearer token when present).
    static let theIntroDbKey = SettingKey("keys.theintrodb", default: "")
    /// Optional client id of the viewer's own AniList API client (redirect https://anilist.co/api/v2/oauth/pin).
    /// Empty uses Harbor's public client.
    static let aniListClientID = SettingKey("anilist.clientId", default: "")
    /// Optional client id of the viewer's own MyAnimeList API app (App Type "other"). Empty uses Harbor's public client.
    static let malClientID = SettingKey("mal.clientId", default: "")
    /// Stable client identifier sent to plex.tv and Plex servers.
    static let plexClientIdentifier = SettingKey("mediaServer.plexClientID", default: "")
    /// Id of the media server preferred when several hold a copy; empty means no preference.
    static let preferredMediaServerID = SettingKey("mediaServer.preferred", default: "")
}

extension SettingKey where Value == Int {
    /// Percent of the runtime after which trackers and media servers record a title as watched (upstream default 90).
    static let trackerWatchedPercent = SettingKey("trackers.watchedPercent", default: 90)
}

extension SettingKey where Value == [String: Int] {
    /// AniList titles taken off the Continue rows, with the progress they had: they return when it moves.
    static let aniListHidden = SettingKey("anilist.hidden", default: [:])
}

extension Notification.Name {
    /// Posted after the Trakt, Simkl, AniList or MyAnimeList session of the active profile changes (sign in, refresh, sign out).
    static let harborTrackersChanged = Notification.Name("harbor.trackersChanged")
    /// Posted after media server connections change.
    static let harborMediaServersChanged = Notification.Name("harbor.mediaServersChanged")
}
