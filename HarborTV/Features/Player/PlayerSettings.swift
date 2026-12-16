import Foundation

// Player settings, ported from the desktop app's player settings where they make sense on Apple TV.

extension SettingKey where Value == Bool {
    /// Play the next episode automatically when one ends.
    static let playerAutoplayNext = SettingKey("player.autoplayNext", default: true)
    static let playerAutoSkipIntro = SettingKey("player.autoSkipIntro", default: false)
    static let playerAutoSkipRecap = SettingKey("player.autoSkipRecap", default: false)
    static let playerAutoSkipCredits = SettingKey("player.autoSkipCredits", default: false)
    /// Start from the saved position.
    static let playerResume = SettingKey("player.resume", default: true)
    static let playerSubtitlesOffByDefault = SettingKey("player.subtitlesOffByDefault", default: false)
    /// Show only forced subtitles when the audio is already in a preferred language.
    static let playerForcedSubsWhenNativeAudio = SettingKey("player.forcedSubsWhenNativeAudio", default: false)
    /// Prefer subtitles for the deaf and hard of hearing when both kinds exist.
    static let playerPreferSDH = SettingKey("player.preferSDH", default: false)
    static let playerHardwareDecoding = SettingKey("player.hardwareDecoding", default: true)
    /// Send Dolby Digital and Dolby Digital Plus to the receiver undecoded when the output accepts it.
    static let playerAudioPassthrough = SettingKey("player.audioPassthrough", default: false)
    static let playerStereoDownmix = SettingKey("player.stereoDownmix", default: false)
    /// Switch the TV to the video's frame rate and dynamic range (needs Match Content in tvOS Settings).
    static let playerMatchDisplay = SettingKey("player.matchDisplay", default: true)
    /// Move on to the next stream by itself when one fails to load.
    static let playerAutoNextStream = SettingKey("player.autoNextStream", default: true)
    static let playerShowClock = SettingKey("player.showClock", default: true)
    /// Lift the subtitles while the controls are on screen.
    static let playerSubtitlesAboveControls = SettingKey("player.subtitlesAboveControls", default: true)
    /// Offer a Skip button during intros, recaps and credits.
    static let playerShowSkipButton = SettingKey("player.showSkipButton", default: true)
}

extension SettingKey where Value == Int {
    /// Seconds a left or right press seeks.
    static let playerSeekStep = SettingKey("player.seekStep", default: 10)
    /// The same for a left press; 0 uses `playerSeekStep`.
    static let playerSeekBackStep = SettingKey("player.seekBackStep", default: 0)
    /// How long the Skip button stays.
    static let playerSkipButtonSeconds = SettingKey("player.skipButtonSeconds", default: 8)
    /// Ask whether anybody is still watching after this many episodes without a touch of the remote. 0 never asks.
    static let playerStillWatchingAfter = SettingKey("player.stillWatchingAfter", default: 0)
    /// The viewer's own sleep timer, in minutes.
    static let playerSleepCustomMinutes = SettingKey("player.sleepCustomMinutes", default: 20)
    /// Percent of a title that counts as watched.
    static let playerWatchedThreshold = SettingKey("player.watchedThreshold", default: 85)
    static let playerAnimeWatchedThreshold = SettingKey("player.animeWatchedThreshold", default: 85)
    /// Seconds before the end the Up Next card appears. -1 is automatic (4% of the runtime, 15…45 s), 0 is off.
    static let playerNextEpisodeLead = SettingKey("player.nextEpisodeLead", default: -1)
    /// Seconds to wait for a stream to start before trying the next one. 0 waits for the stream to fail.
    static let playerStallWait = SettingKey("player.stallWait", default: 0)
}

extension SettingKey where Value == Double {
    static let playerDefaultSpeed = SettingKey("player.defaultSpeed", default: 1.0)
    /// Speed while Play/Pause is held down. 0 turns the gesture off.
    static let playerHoldSpeed = SettingKey("player.holdSpeed", default: 2.0)
    /// Seconds one press moves the subtitles in the player.
    static let playerSubtitleDelayStep = SettingKey("player.subtitleDelayStep", default: 0.1)
}

extension SettingKey where Value == PlayerHDRMode {
    static let playerHDRMode = SettingKey("player.hdrMode", default: PlayerHDRMode.auto)
}

extension SettingKey where Value == PlayerToneMapping {
    static let playerToneMapping = SettingKey("player.toneMapping", default: PlayerToneMapping.auto)
}

extension SettingKey where Value == PlayerBufferSize {
    static let playerBufferSize = SettingKey("player.bufferSize", default: PlayerBufferSize.auto)
}

extension SettingKey where Value == PlayerVideoQuality {
    static let playerVideoQuality = SettingKey("player.videoQuality", default: PlayerVideoQuality.balanced)
}

extension SettingKey where Value == PlayerSubtitleStyle {
    static let playerSubtitleStyle = SettingKey("player.subtitleStyle", default: PlayerSubtitleStyle())
}

extension SettingKey where Value == PlayerAspectMode {
    static let playerAspectMode = SettingKey("player.aspectMode", default: PlayerAspectMode.fit)
}

/// The audio and subtitle choice a viewer made for one show, so the next episode opens the same way.
struct PlayerShowPrefs: Codable, Hashable {
    var id: String
    var audioLang: String?
    var subtitleLang: String?
    var subtitlesOff: Bool?
}

extension SettingKey where Value == [PlayerShowPrefs] {
    /// Most recent last, capped so UserDefaults stays small.
    static let playerShowPrefs = SettingKey("player.showPrefs", default: [PlayerShowPrefs]())
}

enum PlayerSettingsOptions {
    static let seekSteps = [5, 10, 15, 30, 60]
    static let watchedThresholds = [50, 55, 60, 65, 70, 75, 80, 85, 90, 95, 100]
    static let nextEpisodeLeads = [-1, 0, 15, 30, 45, 60, 90]
    /// Waits for a stream that has not started yet; 0 is off.
    static let stallWaits = [0, 10, 20, 30, 45, 60]
    /// 0 is off.
    static let stallSwitchWaits = [0, 10, 15, 20, 30, 45, 60]
    static let skipButtonTimes = [5, 8, 10, 15, 30]
    static let stillWatchingCounts = [0, 2, 3, 4, 5]
    static let subtitleDelaySteps: [Double] = [0.05, 0.1, 0.25, 0.5, 1]
    static let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    static let subtitleSizes: [Double] = [20, 24, 28, 32, 36, 40, 48, 56]
    /// 0 is off.
    static let holdSpeeds: [Double] = [0, 1.5, 2, 2.5, 3]
    static let subtitleColors: [(hex: String, name: String)] = [
        ("#FFFFFF", "White"), ("#FFE94A", "Yellow"), ("#7CF2FF", "Cyan"), ("#8CFF8C", "Green"), ("#C8C8C8", "Grey"),
    ]
    static let subtitleBorderSizes: [Double] = [0, 1, 2, 3, 4]
    /// Percent of the picture height between the subtitles and the bottom edge.
    static let subtitleMargins: [Double] = [2, 5, 8, 10, 12, 14, 18, 25, 35, 50]

    static func seekStep(_ direction: Int) -> Double {
        let settings = AppSettings.shared
        let back = settings[.playerSeekBackStep]
        return Double(direction < 0 && back > 0 ? back : settings[.playerSeekStep])
    }

    /// Seconds before the end that count as the closing stretch (skip-pill-container.tsx `nextEpisodeLead`).
    static func nextEpisodeLead(setting: Int, duration: Double) -> Double {
        if setting == 0 { return 0 }
        if setting > 0 { return Double(setting) }
        return min(45, max(15, (duration * 0.04).rounded()))
    }

    static func watchedRatio(for request: PlaybackRequest) -> Double {
        let anime = request.item.map { $0.type == .anime || $0.isAnimeID } ?? false
        let percent = AppSettings.shared[anime ? .playerAnimeWatchedThreshold : .playerWatchedThreshold]
        return Double(min(100, max(50, percent))) / 100
    }
}
