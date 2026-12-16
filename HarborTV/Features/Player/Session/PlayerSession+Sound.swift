import Foundation

/// Ready-made sound corrections (the desktop's audio profiles that this build's filters can do).
enum PlayerSoundProfile: String, Codable, CaseIterable, Identifiable {
    case flat, voice, bass, lessBass
    var id: String { rawValue }
    var label: String {
        switch self {
        case .flat: return "Original"
        case .voice: return "Clearer voices"
        case .bass: return "More bass"
        case .lessBass: return "Less bass"
        }
    }
    var detail: String {
        switch self {
        case .flat: return "The sound as it was mixed"
        case .voice: return "Lifts speech over music and effects"
        case .bass: return "For small speakers"
        case .lessBass: return "Kinder to the neighbours at night"
        }
    }
    var filter: String? {
        switch self {
        case .flat: return nil
        case .voice: return "lavfi=[equalizer=f=300:t=q:w=1:g=-3,equalizer=f=2800:t=q:w=1:g=5]"
        case .bass: return "lavfi=[equalizer=f=60:t=q:w=0.8:g=6,equalizer=f=140:t=q:w=1:g=3]"
        case .lessBass: return "lavfi=[equalizer=f=50:t=q:w=0.6:g=-12,equalizer=f=120:t=q:w=0.9:g=-6]"
        }
    }
}

extension SettingKey where Value == PlayerSoundProfile {
    static let playerSoundProfile = SettingKey("player.soundProfile", default: PlayerSoundProfile.flat)
}

extension SettingKey where Value == Double {
    /// Percent of the video's own volume; over 100 makes a quiet film louder.
    static let playerVolume = SettingKey("player.volume", default: 100.0)
}

extension PlayerSession {
    static let volumeRange = 0.0...150.0

    /// A new engine plays at full volume, unchanged.
    func applySound() {
        guard let engine else { return }
        let volume = AppSettings.shared[.playerVolume]
        if volume != 100 { engine.setVolume(volume) }
        if muted { engine.setMuted(true) }
        if audioDelay != 0 { engine.setAudioDelay(audioDelay) }
        if soundProfile != .flat { (engine as? MPVEngine)?.setSoundFilter(soundProfile.filter) }
    }

    func stepVolume(_ direction: Int) {
        let value = min(PlayerSession.volumeRange.upperBound, max(PlayerSession.volumeRange.lowerBound,
                                                                 (state.volume / 10).rounded() * 10 + Double(direction) * 10))
        AppSettings.shared[.playerVolume] = value
        engine?.setVolume(value)
        if muted, direction > 0 { setMuted(false) }
    }

    func resetVolume() {
        AppSettings.shared[.playerVolume] = 100
        engine?.setVolume(100)
    }

    func setMuted(_ on: Bool) {
        muted = on
        engine?.setMuted(on)
    }

    func stepAudioDelay(_ direction: Int) {
        let value = audioDelay + Double(direction) * 0.05
        audioDelay = abs(value) < 0.001 ? 0 : (value * 100).rounded() / 100
        engine?.setAudioDelay(audioDelay)
    }

    func resetAudioDelay() {
        audioDelay = 0
        engine?.setAudioDelay(0)
    }

    func setSoundProfile(_ profile: PlayerSoundProfile) {
        soundProfile = profile
        AppSettings.shared[.playerSoundProfile] = profile
        (engine as? MPVEngine)?.setSoundFilter(profile.filter)
    }
}
