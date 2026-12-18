import Foundation
import NowPlaying
import Observation
import UIKit

/// The playing video as a tvOS 27 Now Playing session. The session registers the player with the system directly,
/// which is what puts it in this Apple TV's Control Center and on the Lock Screen of nearby iPhones; the older
/// `MPNowPlayingInfoCenter` route left a real Apple TV showing nothing (the simulator showed it either way).
/// Used instead of that route on tvOS 27 and later, never together with it.
@available(tvOS 27.0, *)
@MainActor
final class VideoMediaSession {
    private let model: VideoMediaModel
    private var session: MediaSession<VideoMediaModel>?
    private var asked = false

    init() {
        model = VideoMediaModel()
    }

    func update(_ player: PlayerSession, hasNext: Bool) {
        model.refresh(player, hasNext: hasNext)
        if session == nil { session = MediaSession(model) }
        // Makes this the session that Harbor plays; asked once the video moves.
        guard !asked, let session, model.moving else { return }
        asked = true
        Task { @MainActor in
            do {
                try await session.requestToBecomeApplicationPrimary()
                #if DEBUG
                print("[NowPlaying] session is application primary: \(session.isApplicationPrimary)")
                #endif
            } catch {
                self.asked = false
                #if DEBUG
                print("[NowPlaying] session primary request failed: \(error)")
                #endif
            }
        }
    }

    /// Playback ended: the session goes away with its last reference.
    func end() {
        model.clear()
        session = nil
        asked = false
    }
}

/// What the system reads for the session: the title, where playback is, and the buttons it offers.
@available(tvOS 27.0, *)
@MainActor
@Observable
final class VideoMediaModel: MediaSessionRepresentable {
    let id = "harbor-video"
    private(set) var content: (any MediaContentRepresentable)?
    private(set) var playbackSnapshot: MediaPlaybackSnapshot?
    private(set) var commands: [MediaCommand] = []
    @ObservationIgnored private(set) var moving = false
    @ObservationIgnored private weak var player: PlayerSession?
    @ObservationIgnored private var shown: (item: String, seekable: Bool, next: Bool, step: Double)?

    func refresh(_ player: PlayerSession, hasNext: Bool) {
        self.player = player
        let state = player.state
        let request = player.request
        let live = player.isLive
        moving = player.phase == .playing && !state.paused && !state.pausedForCache && !state.eofReached

        let item = request.streamID ?? request.id.uuidString
        let step = Double(max(5, AppSettings.shared[.playerSeekStep]))
        let key = (item: item, seekable: player.isSeekable, next: hasNext, step: step)
        if shown?.item != item || (!live && content?.duration == nil && state.duration > 0) {
            content = Self.content(request, live: live, duration: state.duration)
        }
        if shown == nil || shown! != key {
            commands = Self.commands(seekable: player.isSeekable, hasNext: hasNext, step: step)
        }
        shown = key

        let buffering = player.phase == .opening || player.isReconnecting || state.pausedForCache
        let playback: MediaPlaybackSnapshot.PlaybackState = state.eofReached ? .stopped
            : buffering && !state.paused ? .buffering
            : state.paused ? .paused : .playing(rate: Float(state.speed))
        playbackSnapshot = MediaPlaybackSnapshot(state: playback, elapsedTime: live ? nil : state.position, timestamp: Date())
    }

    func clear() {
        player = nil
        moving = false
        shown = nil
        content = nil
        commands = []
        playbackSnapshot = MediaPlaybackSnapshot(state: .stopped)
    }

    // MARK: Building

    private static func content(_ request: PlaybackRequest, live: Bool, duration: Double) -> any MediaContentRepresentable {
        let id = request.streamID ?? request.id.uuidString
        let length: MediaDuration? = live ? .live : duration > 0 ? .finite(duration) : nil
        let picture = request.artwork ?? request.item?.poster ?? request.episode?.thumbnail ?? request.item?.backdrop
        let artwork = picture.map { url in
            Artwork(id: url.absoluteString) { size in
                let pixels = max(300, Int(max(size.width, size.height)))
                guard let image = await ImageLoader.shared.load(url, maxPixel: CGFloat(pixels)), let cg = image.cgImage else {
                    throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable
                }
                return try ArtworkRepresentation(cgImage: cg)
            }
        }
        if let episode = request.episode, !live {
            return TVShowContent(id: id, episodeTitle: request.subtitle ?? episode.title, showName: request.title,
                                 duration: length, artwork: artwork)
        }
        if request.item?.type.stremioType == "movie", !live {
            return MovieContent(id: id, title: request.title, duration: length, artwork: artwork)
        }
        return GenericContent(id: id, title: request.title, subtitle: request.subtitle, type: .video, duration: length,
                              artwork: artwork)
    }

    private static func commands(seekable: Bool, hasNext: Bool, step: Double) -> [MediaCommand] {
        var list: [MediaCommand] = [
            .play { await Self.run { VideoNowPlaying.playPause($0, to: false) } },
            .pause { await Self.run { VideoNowPlaying.playPause($0, to: true) } },
            .togglePlayPause { await Self.run { VideoNowPlaying.playPause($0, to: nil) } },
            .stop { await Self.run { $0.close() } },
        ]
        if seekable {
            list.append(.skipForward(preferredIntervals: [step]) { interval in await Self.run { $0.seek(by: interval) } })
            list.append(.skipBackward(preferredIntervals: [step]) { interval in await Self.run { $0.seek(by: -interval) } })
            list.append(.seekToPosition { position in await Self.run { $0.seek(to: position) } })
        }
        if hasNext {
            list.append(.next { await Self.run { _ = PlaybackMonitor.shared.playNext($0) } })
        }
        return list
    }

    /// Runs a command on the player now showing.
    private static func run(_ action: @escaping @MainActor (PlayerSession) -> Void) async {
        await MainActor.run {
            #if DEBUG
            print("[NowPlaying] session command arrived")
            #endif
            guard let player = VideoNowPlaying.shared.current else { return }
            action(player)
        }
    }
}
