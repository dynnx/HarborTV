import SwiftUI
import Observation
import UIKit

/// One Multiview tile: a channel and the engine playing it.
@MainActor
@Observable
final class LiveMultiviewTile: Identifiable {
    enum Status: Equatable {
        case empty
        /// Has a channel, waiting for its turn to start.
        case waiting
        case loading
        case playing
        case retrying
        case offline(String)
    }

    let id: Int
    var channel: IPTVChannel?
    var status: Status = .empty
    /// The engine's Metal layer, once the engine exists.
    var layer: CALayer?
    @ObservationIgnored var engine: PlayerEngine?
    @ObservationIgnored var attempts = 0
    @ObservationIgnored var generation = 0
    @ObservationIgnored var loadedAt = Date.distantPast
    /// Where the picture was when it last moved, for telling a frozen stream from a playing one.
    @ObservationIgnored var lastPosition = -1.0
    @ObservationIgnored var movedAt = Date.distantPast
    @ObservationIgnored var pending: Task<Void, Never>?

    init(id: Int) { self.id = id }
}

/// Up to four channels at once, each in its own libmpv instance.
///
/// Why this is safe with the player's engine: every `MPVEngine` owns its handle, command queue, event thread and
/// Metal layer, and shares no state with other instances, so several can run side by side. What costs is memory
/// and decode load, so this model keeps them in check:
/// - at most four tiles, two on devices with less than about 3 GB of memory (Apple TV HD);
/// - tiles start one after another, the next only once the previous shows a picture (or gives up);
/// - every tile uses the live profile (small demuxer cache, bilinear scaling), the performance preset, stereo
///   audio, and tone mapping instead of HDR output;
/// - only the focused tile is audible; a tile shown full screen pauses the others, which rejoin live afterwards;
/// - a failing stream is retried twice (2.5 s, then 6 s, as upstream) and then left offline;
/// - a picture that has not moved for a while is opened again, and when memory runs low the last silent tile goes;
/// - video output is dropped when the app goes to the background and every engine is shut down on close.
@MainActor
@Observable
final class LiveMultiviewModel {
    static let hardLimit = 4
    static let retryDelays: [Double] = [2.5, 6]
    static let maxAutoRetries = 2
    /// A tile holds the start slot at most this long before the next one may begin.
    static let startSlotTimeout: Double = 8
    /// No picture after this long counts as a failed attempt.
    static let firstFrameTimeout: Double = 30
    /// A playing tile whose picture has not moved for this long is opened again.
    static let stallTimeout: Double = 12

    /// Tiles this device can run.
    static var maxTiles: Int {
        ProcessInfo.processInfo.physicalMemory < 2_600_000_000 ? 2 : hardLimit
    }

    let engineAvailable: Bool
    private(set) var tiles: [LiveMultiviewTile] = (0..<LiveMultiviewModel.hardLimit).map { LiveMultiviewTile(id: $0) }
    private(set) var layout = 2
    private(set) var audioIndex = 0
    private(set) var zoomed: Int?
    private(set) var arrangement = LiveMultiviewArrangement.auto
    private(set) var quality = LiveMultiviewQuality.best
    /// The tile that is large in the layouts that have one, and its part of the width.
    private(set) var largeIndex = 0
    private(set) var largeShare = SettingKey<Double>.liveMultiviewLargeShare.defaultValue
    /// No tile has sound.
    private(set) var allMuted = false
    /// Something the viewer should know, shown for a few seconds.
    private(set) var notice: String?
    /// The room the tiles have, told by the view.
    var area = CGSize.zero

    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    @ObservationIgnored private var queue: [Int] = []
    @ObservationIgnored private var starting: Int?
    @ObservationIgnored private var slotTimer: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var opened = false
    @ObservationIgnored private var suspended = false

    init() {
        // Mirrors `PlayerEngineFactory.make()`, which returns nil in a build without the playback engine.
        #if canImport(Libmpv)
        engineAvailable = true
        #else
        engineAvailable = false
        #endif
    }

    var activeTiles: [LiveMultiviewTile] { Array(tiles.prefix(layout)) }
    var layouts: [Int] { [2, 3, 4].filter { $0 <= Self.maxTiles } }
    var hasLargeTile: Bool { LiveMultiviewGeometry.hasLarge(arrangement, count: layout) }
    private var shareRange: ClosedRange<Double> { LiveMultiviewGeometry.shareRange(count: layout, in: area) }
    private var shownShare: Double { min(max(largeShare, shareRange.lowerBound), shareRange.upperBound) }
    var canGrowLarge: Bool { hasLargeTile && shownShare < shareRange.upperBound - 0.001 }
    var canShrinkLarge: Bool { hasLargeTile && shownShare > shareRange.lowerBound + 0.001 }
    var hasOfflineTile: Bool { activeTiles.contains { if case .offline = $0.status { return true } else { return false } } }

    /// Any tile showing a picture or on its way to one. Offline tiles do not count, so a dead wall can go to the screen saver.
    var isWatching: Bool {
        activeTiles.contains { [.loading, .playing, .retrying].contains($0.status) }
    }

    // MARK: Lifecycle

    func open() {
        guard !opened, engineAvailable else { return }
        opened = true
        let settings = AppSettings.shared
        layout = LiveMultiviewLineup.shownTiles
        arrangement = settings[.liveMultiviewArrangement]
        quality = settings[.liveMultiviewQuality]
        largeShare = settings[.liveMultiviewLargeShare]
        largeIndex = min(layout - 1, max(0, settings[.liveMultiviewLargeTile]))
        let store = IPTVStore.shared
        for (index, id) in LiveMultiviewLineup.channelIDs.prefix(Self.hardLimit).enumerated() {
            if let channel = store.channel(id: id) {
                tiles[index].channel = channel
                tiles[index].status = .waiting
            }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSuspended(true) }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSuspended(false) }
        })
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shedTile() }
        })
        for index in 0..<layout where tiles[index].channel != nil { enqueue(index) }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.reopenFrozenTiles()
            }
        }
    }

    func close() {
        guard opened else { return }
        opened = false
        persist()
        LiveMultiviewLineup.multiviewClosed()
        watchdog?.cancel()
        noticeTimer?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        slotTimer?.cancel()
        queue = []
        starting = nil
        zoomed = nil
        for tile in tiles { stop(tile, status: tile.channel == nil ? .empty : .waiting) }
    }

    private func persist() {
        AppSettings.shared[.liveMultiviewLayout] = layout
        LiveMultiviewLineup.channelIDs = tiles.map { $0.channel?.id ?? "" }
    }

    // MARK: Look and sound

    func setArrangement(_ value: LiveMultiviewArrangement) {
        arrangement = value
        AppSettings.shared[.liveMultiviewArrangement] = value
    }

    /// Makes `index` the large tile, switching to the layout with one when the current one has none.
    func makeLarge(_ index: Int) {
        guard index < layout else { return }
        largeIndex = index
        AppSettings.shared[.liveMultiviewLargeTile] = index
        if !hasLargeTile { setArrangement(.focus) }
    }

    /// One step larger (+1) or smaller (-1).
    func resizeLarge(_ direction: Int) {
        largeShare = min(max(shownShare + Double(direction) * LiveMultiviewGeometry.shareStep, shareRange.lowerBound), shareRange.upperBound)
        AppSettings.shared[.liveMultiviewLargeShare] = largeShare
    }

    /// Channels with several qualities are opened again in the new one.
    func setQuality(_ value: LiveMultiviewQuality) {
        guard value != quality else { return }
        quality = value
        AppSettings.shared[.liveMultiviewQuality] = value
        for tile in activeTiles where tile.channel != nil && (zoomed == nil || zoomed == tile.id) {
            tile.attempts = 0
            tile.status = .waiting
            enqueue(tile.id)
        }
    }

    func toggleMute() {
        allMuted.toggle()
        applySound()
    }

    private func applySound() {
        for tile in tiles { tile.engine?.setMuted(allMuted || tile.id != audioIndex) }
    }

    private func show(notice text: String) {
        notice = text
        noticeTimer?.cancel()
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    /// Memory is running out: one picture fewer is better than the whole app being closed.
    private func shedTile() {
        guard zoomed == nil, let tile = activeTiles.last(where: { $0.engine != nil && $0.id != audioIndex }) else { return }
        queue.removeAll { $0 == tile.id }
        stop(tile, status: .offline("Stopped to free memory"))
        show(notice: "The Apple TV is low on memory, so one channel was stopped.")
    }

    private func reopenFrozenTiles() {
        guard opened, !suspended else { return }
        let now = Date()
        for tile in activeTiles where tile.status == .playing && (zoomed == nil || zoomed == tile.id) {
            guard let position = tile.engine?.state.position else { continue }
            if position != tile.lastPosition {
                tile.lastPosition = position
                tile.movedAt = now
            } else if now.timeIntervalSince(tile.movedAt) > Self.stallTimeout {
                failed(tile)
            }
        }
    }

    /// Metal work in the background gets the process killed, so every engine drops its video output first.
    private func setSuspended(_ value: Bool) {
        guard value != suspended else { return }
        suspended = value
        if value {
            for tile in tiles {
                tile.engine?.setPaused(true)
                tile.engine?.setVideoSuspended(true)
            }
        } else {
            for tile in tiles {
                tile.engine?.setVideoSuspended(false)
                tile.movedAt = Date()
            }
            // A paused live stream is stale: rejoin at the live edge, one tile at a time.
            for index in 0..<layout where tiles[index].channel != nil && (zoomed == nil || zoomed == index) { enqueue(index) }
        }
    }

    // MARK: Tiles

    func setLayout(_ count: Int) {
        let next = min(Self.maxTiles, max(2, count))
        guard next != layout else { return }
        if let zoomed, zoomed >= next { self.zoomed = nil }
        layout = next
        for index in next..<Self.hardLimit {
            queue.removeAll { $0 == index }
            stop(tiles[index], status: tiles[index].channel == nil ? .empty : .waiting)
        }
        if audioIndex >= next { setAudio(0) }
        if largeIndex >= next { largeIndex = 0 }
        for index in 0..<next where tiles[index].channel != nil && tiles[index].engine == nil { enqueue(index) }
        persist()
    }

    func assign(_ channel: IPTVChannel, to index: Int) {
        guard tiles.indices.contains(index) else { return }
        let tile = tiles[index]
        tile.channel = channel
        tile.attempts = 0
        tile.status = .waiting
        persist()
        enqueue(index, front: true)
    }

    func clear(_ index: Int) {
        guard tiles.indices.contains(index) else { return }
        queue.removeAll { $0 == index }
        tiles[index].channel = nil
        stop(tiles[index], status: .empty)
        if zoomed == index { unzoom() }
        persist()
    }

    /// Manual retry: resets the automatic retry budget.
    func reload(_ index: Int) {
        guard tiles.indices.contains(index), tiles[index].channel != nil else { return }
        tiles[index].attempts = 0
        tiles[index].status = .waiting
        enqueue(index, front: true)
    }

    /// Only one tile is audible.
    func setAudio(_ index: Int) {
        guard index < layout else { return }
        audioIndex = index
        applySound()
    }

    func zoom(_ index: Int) {
        guard index < layout, tiles[index].channel != nil, zoomed != index else { return }
        zoomed = index
        setAudio(index)
        for tile in activeTiles where tile.id != index {
            queue.removeAll { $0 == tile.id }
            tile.pending?.cancel()
            tile.engine?.setPaused(true)
        }
    }

    func unzoom() {
        guard let index = zoomed else { return }
        zoomed = nil
        for tile in activeTiles where tile.id != index && tile.channel != nil {
            tile.attempts = 0
            tile.status = .waiting
            enqueue(tile.id)
        }
    }

    private func stop(_ tile: LiveMultiviewTile, status: LiveMultiviewTile.Status) {
        tile.pending?.cancel()
        tile.pending = nil
        tile.generation += 1
        tile.engine?.onEvent = nil
        tile.engine?.shutdown()
        tile.engine = nil
        tile.layer = nil
        tile.status = status
        if starting == tile.id { releaseSlot() }
    }

    // MARK: Sequential start

    private func enqueue(_ index: Int, front: Bool = false) {
        queue.removeAll { $0 == index }
        if front { queue.insert(index, at: 0) } else { queue.append(index) }
        pump()
    }

    private func pump() {
        guard opened, !suspended, starting == nil, !queue.isEmpty else { return }
        let index = queue.removeFirst()
        guard index < layout, tiles[index].channel != nil, zoomed == nil || zoomed == index else {
            pump()
            return
        }
        starting = index
        begin(tiles[index])
        slotTimer?.cancel()
        slotTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.startSlotTimeout))
            guard !Task.isCancelled, let self, self.starting == index else { return }
            self.releaseSlot()
        }
    }

    private func releaseSlot() {
        slotTimer?.cancel()
        starting = nil
        pump()
    }

    private func begin(_ tile: LiveMultiviewTile) {
        guard let channel = tile.channel else { return }
        guard let url = IPTVPlayback.url(channel.url) else {
            tile.status = .offline("This channel has no playable address.")
            if starting == tile.id { releaseSlot() }
            return
        }
        tile.pending?.cancel()
        tile.generation += 1
        let generation = tile.generation
        if tile.engine == nil {
            guard let engine = PlayerEngineFactory.make() else {
                tile.status = .offline("The player engine is not available.")
                if starting == tile.id { releaseSlot() }
                return
            }
            var config = PlayerEngineConfig()
            config.hardwareDecoding = AppSettings.shared[.playerHardwareDecoding]
            config.hdrOutput = false
            config.audioPassthrough = false
            config.stereoDownmix = true
            config.quality = .performance
            config.buffer = .small
            engine.onEvent = { [weak self, weak tile] event in
                MainActor.assumeIsolated {
                    guard let self, let tile else { return }
                    self.handle(event, tile: tile)
                }
            }
            engine.start(config)
            tile.engine = engine
            tile.layer = engine.videoLayer
        }
        tile.status = .loading
        tile.loadedAt = Date()
        tile.engine?.setMuted(allMuted || tile.id != audioIndex)
        if let engine = tile.engine { LiveEngineOptions.setHLSBitrate(quality.hlsBitrate, on: engine) }
        tile.engine?.load(PlayerLoadOptions(url: url, headers: IPTVPlayback.headers(for: channel), startAt: nil, isLive: true))
        tile.engine?.setPaused(false)
        tile.pending = Task { [weak self, weak tile] in
            try? await Task.sleep(for: .seconds(Self.firstFrameTimeout))
            guard !Task.isCancelled, let self, let tile, tile.generation == generation, tile.status == .loading else { return }
            self.failed(tile)
        }
    }

    private func handle(_ event: PlayerEngineEvent, tile: LiveMultiviewTile) {
        switch event {
        case .fileLoaded, .subtitleAddFailed:
            break
        case .playbackRestart:
            tile.pending?.cancel()
            tile.attempts = 0
            tile.status = .playing
            tile.lastPosition = -1
            tile.movedAt = Date()
            if starting == tile.id { releaseSlot() }
        case .ended(let reason, _):
            // Swapping channels ends the previous file with "stopped"; a late error from it is ignored too.
            guard reason == .eof || reason == .error || reason == .unknown, Date().timeIntervalSince(tile.loadedAt) > 0.5 else { return }
            failed(tile)
        case .engineFailed(let message):
            stop(tile, status: .offline(message))
        }
    }

    /// Upstream's tile recovery: two automatic retries with a short backoff, then "Stream offline".
    private func failed(_ tile: LiveMultiviewTile) {
        tile.pending?.cancel()
        if starting == tile.id { releaseSlot() }
        guard tile.channel != nil, tile.id < layout, zoomed == nil || zoomed == tile.id else { return }
        guard tile.attempts < Self.maxAutoRetries else {
            tile.status = .offline("Stream offline")
            return
        }
        let delay = Self.retryDelays[min(tile.attempts, Self.retryDelays.count - 1)]
        tile.attempts += 1
        tile.status = .retrying
        let generation = tile.generation
        let index = tile.id
        tile.pending = Task { [weak self, weak tile] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let tile, tile.generation == generation else { return }
            self.enqueue(index)
        }
    }
}
