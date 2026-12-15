import AVFoundation
import MediaPlayer

/// Gives libmpv playback a Now Playing session tvOS accepts. A real Apple TV only treats an app as playing, and only
/// shows it on nearby iPhones, when an AVPlayer in a Now Playing session plays (Apple's own players and AVKit apps go
/// this way); libmpv is not an AVPlayer. So a silent AVPlayer runs beside mpv, following its play and pause, and the
/// session carries Harbor's real title, position and buttons.
@MainActor
final class VideoNowPlayingSession {
    let session: MPNowPlayingSession
    private let player: AVQueuePlayer
    private var looper: AVPlayerLooper?

    var infoCenter: MPNowPlayingInfoCenter { session.nowPlayingInfoCenter }
    var commandCenter: MPRemoteCommandCenter { session.remoteCommandCenter }

    init() {
        player = AVQueuePlayer()
        // Full volume: the file is pure silence, and a muted player doesn't count as playing on a real Apple TV.
        player.volume = 1
        player.isMuted = false
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        if let url = Self.silence() {
            let item = AVPlayerItem(url: url)
            looper = AVPlayerLooper(player: player, templateItem: item)
        }
        session = MPNowPlayingSession(players: [player])
        session.automaticallyPublishesNowPlayingInfo = false
    }

    /// Follows mpv: the silent player runs while the video moves.
    func follow(moving: Bool) {
        if moving {
            if player.timeControlStatus == .paused { player.play() }
        } else if player.rate != 0 {
            player.pause()
        }
        guard moving, !session.isActive else { return }
        #if DEBUG
        print("[NowPlaying] AV session: asking to become active")
        #endif
        session.becomeActiveIfPossible { active in
            #if DEBUG
            print("[NowPlaying] AV session active: \(active)")
            #endif
        }
    }

    #if DEBUG
    var debugState: String {
        "status=\(player.timeControlStatus.rawValue) rate=\(player.rate) item=\(player.currentItem?.status.rawValue ?? -1) err=\(player.currentItem?.error?.localizedDescription ?? "-")"
    }
    #endif

    func stop() {
        player.pause()
        player.removeAllItems()
        looper = nil
    }

    /// Two seconds of 48 kHz silence (the rate the TV already runs at), written once to the temporary folder.
    private static func silence() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("harbor-silence-48k.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let rate = 48000, seconds = 2
        let samples = rate * seconds
        var data = Data()
        func put32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); put32(UInt32(36 + samples * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put32(16); put16(1); put16(1)
        put32(UInt32(rate)); put32(UInt32(rate * 2)); put16(2); put16(16)
        data.append(contentsOf: Array("data".utf8)); put32(UInt32(samples * 2))
        data.append(Data(count: samples * 2))
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}
