import Foundation
import AVFoundation
import Observation

/// Harbor's music engine: a queue played through AVQueuePlayer. It lives for the whole app session, so music keeps
/// playing while the viewer browses other rooms; the tvOS Now Playing screen and the Siri Remote drive it through
/// `MusicNowPlayingBridge`.
@MainActor
@Observable
final class MusicPlayer {
    static let shared = MusicPlayer()

    enum Phase: Equatable { case idle, resolving, playing, paused, error }
    enum RepeatMode: String, CaseIterable { case off, all, one }

    private(set) var phase: Phase = .idle
    private(set) var queue: [MusicTrack] = []
    private(set) var index = -1
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isBuffering = false
    private(set) var errorMessage: String?
    private(set) var shuffle: Bool
    private(set) var repeatMode: RepeatMode
    /// Where the queue came from ("Top tracks", an album title …), shown on the Now Playing screen.
    private(set) var contextTitle: String?
    /// The source supplying the audio of the current track (differs from the listing source for catalog tracks).
    private(set) var audioSourceName: String?

    var current: MusicTrack? { queue.indices.contains(index) ? queue[index] : nil }
    var isActive: Bool { current != nil }
    var isPlaying: Bool { phase == .playing || phase == .resolving }
    var upNext: [MusicTrack] { index + 1 < queue.count ? Array(queue[(index + 1)...]) : [] }
    var hasNext: Bool { nextIndex(automatic: false) != nil }

    @ObservationIgnored private let player = AVQueuePlayer()
    @ObservationIgnored private var currentItem: AVPlayerItem?
    @ObservationIgnored private var preloaded: (item: AVPlayerItem, index: Int, key: String, stream: MusicStream)?
    @ObservationIgnored private var preloading = false
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var bufferingObservation: NSKeyValueObservation?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var unshuffled: [MusicTrack] = []
    @ObservationIgnored private var streams: [String: (stream: MusicStream, at: Date)] = [:]
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var lastToggle = Date.distantPast
    @ObservationIgnored private var sessionActive = false
    @ObservationIgnored private lazy var bridge = MusicNowPlayingBridge(player: self)

    private init() {
        shuffle = AppSettings.shared[.musicShuffle]
        repeatMode = RepeatMode(rawValue: AppSettings.shared[.musicRepeatMode]) ?? .off
        player.actionAtItemEnd = .advance
        player.allowsExternalPlayback = false

        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        bufferingObservation = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in self?.isBuffering = waiting }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.itemEnded(item) }
        }
        center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated {
                guard let self, item === self.currentItem else { return }
                self.fail(error ?? MusicFailure.message("Playback stopped unexpectedly"))
            }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated { if began, self?.phase == .playing { self?.pause() } }
        }
        center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        watchVideoPlayer()
    }

    // MARK: Starting playback

    /// Replace the queue with `tracks` and start at `startAt`.
    func play(_ tracks: [MusicTrack], startAt: Int = 0, context: String? = nil) {
        guard !tracks.isEmpty else { return }
        let origin = min(max(startAt, 0), tracks.count - 1)
        unshuffled = tracks
        contextTitle = context
        if shuffle {
            var rest = tracks
            let first = rest.remove(at: origin)
            queue = [first] + rest.shuffled()
            start(at: 0)
        } else {
            queue = tracks
            start(at: origin)
        }
    }

    func play(_ track: MusicTrack, context: String? = nil) { play([track], context: context) }

    /// Play `tracks` in random order regardless of the shuffle switch's previous state.
    func playShuffled(_ tracks: [MusicTrack], context: String? = nil) {
        guard !tracks.isEmpty else { return }
        setShuffle(true)
        play(tracks, startAt: Int.random(in: 0..<tracks.count), context: context)
    }

    /// Insert right after the current track.
    func playNext(_ tracks: [MusicTrack]) {
        guard !tracks.isEmpty else { return }
        guard isActive else { play(tracks); return }
        queue.insert(contentsOf: tracks, at: index + 1)
        unshuffled.append(contentsOf: tracks)
        dropPreload()
    }

    func addToQueue(_ tracks: [MusicTrack]) {
        guard !tracks.isEmpty else { return }
        guard isActive else { play(tracks); return }
        queue.append(contentsOf: tracks)
        unshuffled.append(contentsOf: tracks)
        dropPreload()
    }

    func jump(to position: Int) {
        guard queue.indices.contains(position) else { return }
        start(at: position)
    }

    func removeFromQueue(at position: Int) {
        guard queue.indices.contains(position), position != index else { return }
        let removed = queue.remove(at: position)
        if let original = unshuffled.firstIndex(where: { $0.sourceKey == removed.sourceKey }) { unshuffled.remove(at: original) }
        if position < index { index -= 1 }
        dropPreload()
    }

    func clearUpNext() {
        guard index + 1 < queue.count else { return }
        queue.removeSubrange((index + 1)...)
        unshuffled = queue
        dropPreload()
    }

    // MARK: Transport

    func togglePlayPause() {
        // The Siri Remote press can arrive both through the focus system and the remote command center.
        guard Date().timeIntervalSince(lastToggle) > 0.3 else { return }
        lastToggle = Date()
        if phase == .playing || phase == .resolving { pause() } else { resume() }
    }

    func resume() {
        guard isActive else { return }
        if ended || currentItem == nil || phase == .error { start(at: index); return }
        activateSession()
        player.play()
        phase = .playing
        bridge.refresh()
    }

    func pause() {
        guard isActive else { return }
        if phase == .resolving { generation += 1 }
        player.pause()
        if phase != .error { phase = .paused }
        bridge.refresh()
    }

    func next() {
        guard let target = nextIndex(automatic: false) else { return }
        start(at: target)
    }

    /// Restarts the song when more than five seconds in, otherwise goes back one.
    func previous() {
        guard isActive else { return }
        if currentTime > 5 || index == 0 { seek(to: 0) } else { start(at: index - 1) }
    }

    func seek(to seconds: Double) {
        guard currentItem != nil else { return }
        let target = max(0, duration > 0 ? min(seconds, max(duration - 1, 0)) : seconds)
        currentTime = target
        ended = false
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.bridge.refresh() }
        }
    }

    func seek(by delta: Double) { seek(to: currentTime + delta) }

    func setShuffle(_ on: Bool) {
        guard on != shuffle else { return }
        shuffle = on
        AppSettings.shared[.musicShuffle] = on
        if let playing = current {
            if on {
                unshuffled = queue
                queue = Array(queue[...index]) + queue[(index + 1)...].shuffled()
            } else if let original = unshuffled.firstIndex(where: { $0.sourceKey == playing.sourceKey }), unshuffled.count == queue.count {
                queue = unshuffled
                index = original
            }
            dropPreload()
        }
        bridge.refresh()
    }

    func toggleShuffle() { setShuffle(!shuffle) }

    func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        AppSettings.shared[.musicRepeatMode] = mode.rawValue
        dropPreload()
        bridge.refresh()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: setRepeat(.all)
        case .all: setRepeat(.one)
        case .one: setRepeat(.off)
        }
    }

    /// Stop and forget the queue; the mini player disappears.
    func stop() {
        generation += 1
        player.pause()
        player.removeAllItems()
        currentItem = nil
        preloaded = nil
        statusObservation = nil
        queue = []
        unshuffled = []
        index = -1
        currentTime = 0
        duration = 0
        phase = .idle
        errorMessage = nil
        contextTitle = nil
        audioSourceName = nil
        bridge.clear()
        if sessionActive {
            sessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: Engine

    private func nextIndex(automatic: Bool) -> Int? {
        guard isActive else { return nil }
        if automatic, repeatMode == .one { return index }
        if index + 1 < queue.count { return index + 1 }
        return repeatMode == .all && (queue.count > 1 || automatic) ? 0 : nil
    }

    private func start(at position: Int) {
        guard queue.indices.contains(position) else { return }
        generation += 1
        let token = generation
        let track = queue[position]
        index = position
        currentTime = 0
        duration = Double(track.durationSeconds)
        errorMessage = nil
        ended = false
        phase = .resolving
        audioSourceName = nil
        player.pause()
        player.removeAllItems()
        currentItem = nil
        preloaded = nil
        statusObservation = nil
        bridge.refresh()
        Task {
            do {
                let stream = try await self.stream(for: track)
                guard token == self.generation else { return }
                self.install(stream, track: track)
            } catch {
                guard token == self.generation else { return }
                self.fail(error)
            }
        }
    }

    /// Signed stream addresses expire, so a resolved stream is reused for ten minutes only (repeat one, quick skips back).
    private func stream(for track: MusicTrack) async throws -> MusicStream {
        if let cached = streams[track.sourceKey], Date().timeIntervalSince(cached.at) < 600 { return cached.stream }
        let stream = try await MusicSources.resolve(track)
        streams[track.sourceKey] = (stream, Date())
        if streams.count > 16, let oldest = streams.min(by: { $0.value.at < $1.value.at })?.key { streams.removeValue(forKey: oldest) }
        return stream
    }

    private func makeItem(_ stream: MusicStream) -> AVPlayerItem {
        var options: [String: Any] = [:]
        if !stream.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.headers }
        let item = AVPlayerItem(asset: AVURLAsset(url: stream.url, options: options))
        item.preferredForwardBufferDuration = 30
        return item
    }

    private func install(_ stream: MusicStream, track: MusicTrack) {
        let item = makeItem(stream)
        player.removeAllItems()
        player.insert(item, after: nil)
        adopt(item, stream: stream, track: track)
        activateSession()
        player.play()
        phase = .playing
        bridge.refresh()
    }

    /// Make `item` the current item: watch its status, record the play, publish metadata.
    private func adopt(_ item: AVPlayerItem, stream: MusicStream, track: MusicTrack) {
        currentItem = item
        audioSourceName = MusicSources.name(stream.track.connectorID)
        startedAt = Date()
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error
            let seconds = item.duration.seconds
            Task { @MainActor in
                guard let self, item === self.currentItem else { return }
                if status == .readyToPlay {
                    self.consecutiveFailures = 0
                    if seconds.isFinite, seconds > 0 { self.duration = seconds }
                    self.bridge.refresh()
                } else if status == .failed {
                    self.fail(error ?? MusicFailure.message("This stream could not be played"))
                }
            }
        }
        MusicLibraryStore.shared.recordPlay(track)
    }

    private func fail(_ error: Error) {
        let track = current
        // A stale signed address is the usual cause; never reuse it.
        if let track { streams.removeValue(forKey: track.sourceKey) }
        player.pause()
        player.removeAllItems()
        currentItem = nil
        preloaded = nil
        consecutiveFailures += 1
        errorMessage = error.localizedDescription
        phase = .error
        bridge.refresh()
        // Skip past an unplayable song, but stop after five in a row so a dead source does not burn through the queue.
        guard consecutiveFailures < 5, let target = nextIndex(automatic: false), target != index else { return }
        let token = generation
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard token == self.generation, self.phase == .error else { return }
            self.start(at: target)
        }
    }

    private func tick(_ seconds: Double) {
        guard currentItem != nil, player.currentItem === currentItem, seconds.isFinite, phase != .resolving else { return }
        currentTime = max(0, seconds)
        if let item = currentItem, item.status == .readyToPlay {
            let length = item.duration.seconds
            if length.isFinite, length > 0, abs(length - duration) > 0.5 { duration = length }
        }
        // Line up the next song shortly before this one ends so the hand-over is gapless.
        if phase == .playing, duration > 0, duration - currentTime < 30 { preloadNext() }
    }

    private func preloadNext() {
        guard preloaded == nil, !preloading, repeatMode != .one, let currentItem,
              let target = nextIndex(automatic: true), target != index else { return }
        let track = queue[target]
        let token = generation
        preloading = true
        Task {
            defer { self.preloading = false }
            guard let stream = try? await self.stream(for: track), token == self.generation, self.currentItem === currentItem,
                  self.queue.indices.contains(target), self.queue[target].sourceKey == track.sourceKey, self.preloaded == nil else { return }
            let item = self.makeItem(stream)
            guard self.player.canInsert(item, after: currentItem) else { return }
            self.player.insert(item, after: currentItem)
            self.preloaded = (item, target, track.sourceKey, stream)
        }
    }

    /// The queue changed: whatever was lined up may no longer be next.
    private func dropPreload() {
        if let preloaded { player.remove(preloaded.item) }
        preloaded = nil
    }

    private func itemEnded(_ item: AVPlayerItem?) {
        guard let item, item === currentItem, let finished = current else { return }
        let began = startedAt
        Task.detached(priority: .utility) { await MusicSubsonicSource.scrobble(finished, startedAt: began) }
        if repeatMode == .one { start(at: index); return }
        if let lined = preloaded, queue.indices.contains(lined.index), queue[lined.index].sourceKey == lined.key {
            // AVQueuePlayer has already advanced to the preloaded item; follow it.
            preloaded = nil
            index = lined.index
            currentTime = 0
            duration = Double(queue[lined.index].durationSeconds)
            errorMessage = nil
            adopt(lined.item, stream: lined.stream, track: queue[lined.index])
            if player.currentItem !== lined.item {
                player.removeAllItems()
                player.insert(lined.item, after: nil)
            }
            player.play()
            phase = .playing
            bridge.refresh()
            return
        }
        if let target = nextIndex(automatic: true) { start(at: target); return }
        // End of the queue: rest on the last song, ready to start over.
        ended = true
        currentItem = nil
        phase = .paused
        currentTime = 0
        bridge.refresh()
    }

    private func activateSession() {
        _ = bridge
        guard !sessionActive else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        sessionActive = true
    }

    /// The video player gave the system's Now Playing back: show the paused song there again, if there is one.
    func reclaimNowPlaying() {
        if current != nil { bridge.refresh() }
    }

    /// Music yields to video: when the full-screen player opens, pause and release the remote commands.
    private func watchVideoPlayer() {
        withObservationTracking {
            _ = PlayerPresenter.shared.current
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if PlayerPresenter.shared.current != nil, self.phase == .playing || self.phase == .resolving { self.pause() }
                self.bridge.refresh()
                self.watchVideoPlayer()
            }
        }
    }
}
