import Foundation

/// Sign-in for a Subsonic-compatible server (Navidrome, Airsonic, Gonic …): salted token auth, never the password.
struct MusicSubsonicPairing: Codable, Hashable, Sendable {
    var baseURL: String
    var username: String
    var salt: String
    var token: String
}

struct MusicJellyfinConfig: Codable, Hashable, Sendable {
    var origin: String
    var userID: String
    var userName: String
    var token: String
    var deviceID: String
    var serverName: String
    var libraryID: String?
}

extension SettingKey where Value == MusicSubsonicPairing? {
    static let musicSubsonic = SettingKey("music.subsonic", default: nil)
}

extension SettingKey where Value == MusicJellyfinConfig? {
    static let musicJellyfin = SettingKey("music.jellyfin", default: nil)
}

extension SettingKey where Value == String {
    /// The source asked first when a catalog track needs audio. Desktop defaults to YouTube, which needs yt-dlp;
    /// on Apple TV the anonymous HTTP source is SoundCloud.
    static let musicPreferredSource = SettingKey("music.preferredSource", default: "soundcloud")
    /// SoundCloud's public web client id, scraped from its web app and reused until it is rejected.
    static let musicSoundCloudClientID = SettingKey("music.soundcloud.clientID", default: "", scope: .global)
    static let musicRepeatMode = SettingKey("music.repeat", default: "off")
}

extension SettingKey where Value == Bool {
    static let musicShuffle = SettingKey("music.shuffle", default: false)
    /// Show SoundCloud rows on the Music home.
    static let musicSoundCloudEnabled = SettingKey("music.soundcloud.enabled", default: true)
}

extension Notification.Name {
    /// Posted when a music source is connected or disconnected, so the home shelves reload.
    static let harborMusicSourcesChanged = Notification.Name("harbor.music.sourcesChanged")
}
