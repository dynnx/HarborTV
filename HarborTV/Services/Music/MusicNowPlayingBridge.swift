import Foundation
import MediaPlayer
import UIKit

/// Publishes the playing song to the system (tvOS Now Playing screen, Control Center, AirPlay receivers) and answers
/// the Siri Remote and other remotes through MPRemoteCommandCenter.
@MainActor
final class MusicNowPlayingBridge {
    private weak var player: MusicPlayer?
    private var artworkKey: String?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?

    init(player: MusicPlayer) {
        self.player = player
        register()
    }

    private func register() {
        let center = MPRemoteCommandCenter.shared()
        func handle(_ command: MPRemoteCommand, _ action: @escaping @MainActor (MusicPlayer, MPRemoteCommandEvent) -> Bool) {
            command.addTarget { [weak self] event in
                var result = MPRemoteCommandHandlerStatus.commandFailed
                let run: @MainActor () -> Void = {
                    // While a video is on screen the remote belongs to the video player.
                    guard let player = self?.player, player.isActive, !VideoNowPlaying.ownsSystem else {
                        result = .noActionableNowPlayingItem
                        return
                    }
                    result = action(player, event) ? .success : .commandFailed
                }
                if Thread.isMainThread { MainActor.assumeIsolated { run() } } else { DispatchQueue.main.sync { MainActor.assumeIsolated { run() } } }
                return result
            }
        }
        handle(center.playCommand) { player, _ in player.resume(); return true }
        handle(center.pauseCommand) { player, _ in player.pause(); return true }
        handle(center.togglePlayPauseCommand) { player, _ in player.togglePlayPause(); return true }
        handle(center.nextTrackCommand) { player, _ in player.next(); return true }
        handle(center.previousTrackCommand) { player, _ in player.previous(); return true }
        handle(center.changePlaybackPositionCommand) { player, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return false }
            player.seek(to: event.positionTime)
            return true
        }
        handle(center.changeShuffleModeCommand) { player, event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return false }
            player.setShuffle(event.shuffleType != .off)
            return true
        }
        handle(center.changeRepeatModeCommand) { player, event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return false }
            switch event.repeatType {
            case .off: player.setRepeat(.off)
            case .one: player.setRepeat(.one)
            default: player.setRepeat(.all)
            }
            return true
        }
        setEnabled(false)
    }

    private func setEnabled(_ enabled: Bool) {
        let center = MPRemoteCommandCenter.shared()
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.nextTrackCommand,
                        center.previousTrackCommand, center.changePlaybackPositionCommand, center.changeShuffleModeCommand,
                        center.changeRepeatModeCommand] {
            command.isEnabled = enabled
        }
    }

    /// Push the current song, position and rate to the system.
    func refresh() {
        guard let player, let track = player.current else { clear(); return }
        // The video player publishes its own title and commands; leave those alone until it lets go.
        guard !VideoNowPlaying.ownsSystem else { return }
        setEnabled(true)
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = player.hasNext
        center.changeShuffleModeCommand.currentShuffleType = player.shuffle ? .items : .off
        center.changeRepeatModeCommand.currentRepeatType = player.repeatMode == .one ? .one : (player.repeatMode == .all ? .all : .off)

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: player.phase == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: player.index,
            MPNowPlayingInfoPropertyPlaybackQueueCount: player.queue.count,
        ]
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if player.duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = player.duration }
        if artworkKey == track.artwork, let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        loadArtwork(for: track)
    }

    private func loadArtwork(for track: MusicTrack) {
        guard artworkKey != track.artwork else { return }
        artworkKey = track.artwork
        artwork = nil
        artworkTask?.cancel()
        guard let url = track.artworkURL else { return }
        let key = track.artwork
        artworkTask = Task { [weak self] in
            guard let image = await ImageLoader.shared.load(url, maxPixel: 1000), !Task.isCancelled, let self, self.artworkKey == key else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.refresh()
        }
    }

    func clear() {
        artworkTask?.cancel()
        artworkKey = nil
        artwork = nil
        guard !VideoNowPlaying.ownsSystem else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        setEnabled(false)
    }
}
