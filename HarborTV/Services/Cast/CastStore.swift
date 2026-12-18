import Foundation
import Network
import Observation

/// Finds Chromecast and Google TV, Roku and DLNA devices on the local network and plays a direct stream URL on one of them.
///
/// Discovery is off until the viewer turns it on (`discoveryEnabled`): the first search makes iOS ask for
/// local-network access. Only one cast runs at a time.
@Observable
@MainActor
final class CastStore {
    static let shared = CastStore()
    private static let enabledKey = "castDiscoveryEnabled"

    // MARK: Discovery state

    /// The viewer's opt-in. Off by default; turning it on is what triggers the local-network permission prompt.
    var discoveryEnabled: Bool {
        didSet {
            UserDefaults.standard.set(discoveryEnabled, forKey: Self.enabledKey)
            if discoveryEnabled {
                if watchers > 0 { startSearching() }
            } else {
                stopSearching()
                chromecasts = []
                upnp = [:]
                rebuildDevices()
            }
        }
    }
    private(set) var devices: [CastDevice] = []
    private(set) var isScanning = false
    /// Why discovery cannot work (permission denied, missing Info.plist entry).
    private(set) var discoveryProblem: String?

    // MARK: Session state

    /// The device a connection is being made to.
    private(set) var connectingID: String?
    /// The last failure, for the picker and the remote.
    var errorMessage: String?
    private(set) var activeDevice: CastDevice?
    private(set) var media: CastMedia?
    private(set) var playerState: CastPlayerState = .idle
    private(set) var position = 0.0
    private(set) var duration = 0.0

    var isCasting: Bool { activeDevice != nil }
    var isPaused: Bool { playerState == .paused }
    /// Roku's control protocol has no absolute seek, and live streams have nowhere to seek to.
    var canSeek: Bool {
        guard let device = activeDevice, let media else { return false }
        return device.kind != .roku && !media.isLive && duration > 0
    }

    @ObservationIgnored private var watchers = 0
    @ObservationIgnored private var scanLoop: Task<Void, Never>?
    @ObservationIgnored private let browser = ChromecastBrowser()
    @ObservationIgnored private var chromecasts: [CastDevice] = []
    /// DLNA and Roku devices with the time each last answered a search.
    @ObservationIgnored private var upnp: [String: (device: CastDevice, seen: Date)] = [:]

    @ObservationIgnored private var chromecast: ChromecastSession?
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var endHandler: ((Double) -> Void)?
    @ObservationIgnored private var hasPlayed = false
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var pollFailures = 0
    /// Consecutive polls that reported the receiver idle. Some TVs report STOPPED for a moment while seeking.
    @ObservationIgnored private var idleStreak = 0
    /// The furthest position reported while the stream was actually loaded; a stopped renderer reports zero.
    @ObservationIgnored private var lastPosition = 0.0
    /// While a seek settles, the receiver still reports the old position; ignore it until then.
    @ObservationIgnored private var holdPositionUntil = Date.distantPast
    /// Bumped for every new cast and every end, so late callbacks of an old session are ignored.
    @ObservationIgnored private var generation = 0

    private init() {
        discoveryEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        browser.onDevices = { [weak self] found in
            guard let self, self.discoveryEnabled else { return }
            self.chromecasts = found
            self.rebuildDevices()
        }
        browser.onProblem = { [weak self] problem in self?.discoveryProblem = problem }
    }

    // MARK: - Discovery

    /// Call when a device list comes on screen; pair with `endDiscovery()`. Does nothing until discovery is enabled.
    func beginDiscovery() {
        watchers += 1
        if discoveryEnabled { startSearching() }
    }

    func endDiscovery() {
        watchers = max(0, watchers - 1)
        if watchers == 0 { stopSearching() }
    }

    /// Runs one more search now.
    func refresh() {
        guard discoveryEnabled, watchers > 0 else { return }
        stopSearching()
        startSearching()
    }

    private func startSearching() {
        guard scanLoop == nil else { return }
        browser.start()
        scanLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.scan()
                try? await Task.sleep(for: .seconds(6))
            }
        }
    }

    private func stopSearching() {
        scanLoop?.cancel()
        scanLoop = nil
        browser.stop()
        isScanning = false
    }

    /// One SSDP search for DLNA renderers and Rokus.
    private func scan() async {
        isScanning = true
        let replies = await Task.detached(priority: .utility) { SSDP.search(timeout: 2.5) }.value
        async let renderers = DLNAClient.resolve(replies)
        async let rokus = RokuClient.resolve(replies)
        let found = await renderers + rokus
        guard discoveryEnabled else { return }
        let now = Date()
        for device in found { upnp[device.id] = (device, now) }
        // A device that misses a search or two is kept; TVs answer SSDP unreliably.
        upnp = upnp.filter { now.timeIntervalSince($0.value.seen) < 45 || $0.key == activeDevice?.id }
        rebuildDevices()
        isScanning = false
    }

    /// Desktop's `dedupe_by_host`: one entry per device, keeping the better protocol when a TV answers as several.
    private func rebuildDevices() {
        var byHost: [String: CastDevice] = [:]
        for device in upnp.values.map(\.device) {
            let host = device.host.split(separator: ":").first.map(String.init) ?? device.id
            if let existing = byHost[host], existing.kind.priority <= device.kind.priority { continue }
            byHost[host] = device
        }
        // A Chromecast is found by name, not address, so a TV that is both is matched on its name.
        let castNames = Set(chromecasts.map { $0.name.lowercased() })
        let others = byHost.values.filter { !castNames.contains($0.name.lowercased()) }
        devices = (chromecasts + others).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Casting

    /// Sends `media` to `device`. Returns true once the receiver accepted it; on failure `errorMessage` says why.
    /// `onEnded` runs once when this cast ends for any reason, with the last known position in seconds.
    @discardableResult
    func cast(_ media: CastMedia, to device: CastDevice, onEnded: ((Double) -> Void)? = nil) async -> Bool {
        guard connectingID == nil else { return false }
        errorMessage = nil
        if case .notCastable(let reason) = CastAbility.check(url: media.url, headers: media.headers) {
            errorMessage = reason
            return false
        }
        connectingID = device.id
        defer { connectingID = nil }
        if isCasting { await stop() }
        generation += 1
        let mine = generation

        do {
            // Ask the stream's server what it serves, with no headers, exactly as the TV will.
            let probe = await CastProbe.run(media.url)
            if let status = probe.status, status == 401 || status == 403 {
                let ability = CastAbility.check(url: media.url, headers: media.headers)
                throw CastError("The stream's server refused a plain request (HTTP \(status)), so it would refuse the TV as well. "
                    + (ability.headerExplanation ?? "Its link may have expired, or it only answers this \(CastHere.name). Try another source."))
            }
            switch device.kind {
            case .dlna:
                let mime = CastMIME.dlna(url: media.url, served: probe.contentType, isLive: media.isLive)
                do {
                    try await DLNAClient.load(device, media: media, mime: mime)
                    try finish(starting: device, media, generation: mine, onEnded: onEnded)
                } catch let error as CastError where error.message.contains("request failed") {
                    // Some receivers (EShare among them) restart their renderer on a new port after every stop,
                    // which leaves the control URL dead. Search again and retry on the fresh address.
                    await scan()
                    guard let fresh = upnp[device.id]?.device, fresh.controlURL != device.controlURL else { throw error }
                    try await DLNAClient.load(fresh, media: media, mime: mime)
                    try finish(starting: fresh, media, generation: mine, onEnded: onEnded)
                }
            case .roku:
                try await RokuClient.load(device, media: media, served: probe.contentType)
                try finish(starting: device, media, generation: mine, onEnded: onEnded)
            case .chromecast:
                guard let endpoint = device.endpoint else { throw CastError("This Chromecast is no longer on the network.") }
                let session = try await connectChromecast(endpoint)
                do {
                    try await session.launch()
                    try await session.load(url: media.url, contentType: CastMIME.chromecast(url: media.url, served: probe.contentType),
                                           title: media.title, poster: media.poster, position: media.position, isLive: media.isLive)
                    try finish(starting: device, media, generation: mine, onEnded: onEnded)
                } catch {
                    await session.stopAndClose()
                    throw error
                }
                chromecast = session
                session.onStatus = { [weak self] status in
                    guard let self, self.generation == mine else { return }
                    self.apply(status)
                }
                session.onClosed = { [weak self] reason in
                    guard let self, self.generation == mine else { return }
                    self.endSession(message: reason)
                }
            }
            #if os(iOS)
            Haptics.success()
            #endif
            return true
        } catch {
            if generation == mine { errorMessage = CastError.humanized(error).message }
            #if os(iOS)
            Haptics.warn()
            #endif
            return false
        }
    }

    /// Desktop's `connect_device`: one retry after half a second, since a sleeping device often drops the first try.
    private func connectChromecast(_ endpoint: NWEndpoint) async throws -> ChromecastSession {
        let first = ChromecastSession(endpoint: endpoint)
        do {
            try await first.connect()
            return first
        } catch {
            first.close()
            try await Task.sleep(for: .milliseconds(500))
            let second = ChromecastSession(endpoint: endpoint)
            do {
                try await second.connect()
                return second
            } catch {
                second.close()
                throw CastError.humanized(error)
            }
        }
    }

    private func finish(starting device: CastDevice, _ media: CastMedia, generation mine: Int, onEnded: ((Double) -> Void)?) throws {
        // The viewer started another cast, or stopped, while this one was loading.
        guard generation == mine else { throw CastError("Cancelled.") }
        activeDevice = device
        self.media = media
        playerState = .buffering
        position = media.isLive ? 0 : media.position
        duration = 0
        hasPlayed = false
        startedAt = Date()
        pollFailures = 0
        idleStreak = 0
        lastPosition = position
        endHandler = onEnded
        startPolling(generation: mine)
    }

    // MARK: - Remote control

    func togglePlayPause() {
        guard isCasting else { return }
        if playerState == .paused || playerState == .idle { play() } else { pause() }
    }

    func play() { command(optimistic: .playing) { device, cast in
        switch device.kind {
        case .dlna: try await DLNAClient.play(device)
        case .roku: try await RokuClient.togglePlayPause(device)
        case .chromecast: try await cast?.play()
        }
    } }

    func pause() { command(optimistic: .paused) { device, cast in
        switch device.kind {
        case .dlna: try await DLNAClient.pause(device)
        case .roku: try await RokuClient.togglePlayPause(device)
        case .chromecast: try await cast?.pause()
        }
    } }

    func seek(to seconds: Double) {
        guard canSeek else { return }
        let target = min(max(0, seconds), max(0, duration - 1))
        position = target
        lastPosition = target
        holdPositionUntil = Date().addingTimeInterval(2.5)
        command(optimistic: nil) { device, cast in
            switch device.kind {
            case .dlna: try await DLNAClient.seek(device, to: target)
            case .chromecast: try await cast?.seek(to: target)
            case .roku: break
            }
        }
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    /// Stops playback on the device and ends the cast.
    func stop() async {
        guard let device = activeDevice else { return }
        let session = chromecast
        chromecast = nil
        endSession(message: nil)
        switch device.kind {
        case .dlna: _ = try? await DLNAClient.stop(device)
        case .roku: _ = try? await RokuClient.stop(device)
        case .chromecast: await session?.stopAndClose()
        }
    }

    private func command(optimistic: CastPlayerState?, _ work: @escaping (CastDevice, ChromecastSession?) async throws -> Void) {
        guard let device = activeDevice else { return }
        // A Roku only has a play/pause toggle; sending it when the state already matches would flip it back.
        if device.kind == .roku, let optimistic, optimistic == playerState { return }
        let mine = generation
        let session = chromecast
        if let optimistic { playerState = optimistic }
        errorMessage = nil
        Task { @MainActor [weak self] in
            do {
                try await work(device, session)
            } catch {
                guard let self, self.generation == mine else { return }
                self.errorMessage = CastError.humanized(error).message
            }
        }
    }

    // MARK: - Status

    private func startPolling(generation mine: Int) {
        poller?.cancel()
        poller = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.generation == mine, let device = self.activeDevice else { return }
                switch device.kind {
                case .chromecast:
                    self.chromecast?.requestStatus()
                    self.checkStartup()
                case .dlna, .roku:
                    do {
                        let status = device.kind == .dlna ? try await DLNAClient.status(device) : try await RokuClient.status(device)
                        guard self.generation == mine else { return }
                        self.pollFailures = 0
                        self.apply(status)
                    } catch {
                        guard self.generation == mine else { return }
                        self.pollFailures += 1
                        if self.pollFailures >= 8 {
                            self.endSession(message: "Lost contact with \(device.name). It may have been switched off or left the Wi-Fi.")
                        }
                    }
                }
            }
        }
    }

    private func apply(_ status: CastStatus) {
        guard isCasting else { return }
        if let duration = status.duration { self.duration = duration }
        if let position = status.position, Date() >= holdPositionUntil {
            self.position = position
            if position > 0, status.state != .idle { lastPosition = position }
        }
        idleStreak = status.state == .idle && hasPlayed ? idleStreak + 1 : 0
        if let state = status.state {
            if state == .playing || state == .paused { hasPlayed = true }
            // Before the first frame a renderer reports STOPPED or NO_MEDIA_PRESENT; that is still "starting".
            playerState = (state == .idle && !hasPlayed) ? .buffering : state
        }
        if status.failed {
            endSession(message: "\(activeDevice?.name ?? "The device") could not play this stream. Its format may not be supported there, or the source refused the request from the TV.")
        } else if status.finished || idleStreak >= 2 {
            // Played to the end, or stopped from the TV's own remote.
            endSession(message: nil)
        } else {
            checkStartup()
        }
    }

    /// A receiver that accepted the stream but never starts it has usually failed to fetch or decode it.
    private func checkStartup() {
        guard isCasting, !hasPlayed, Date().timeIntervalSince(startedAt) > 45 else { return }
        let device = activeDevice
        let session = chromecast
        chromecast = nil
        endSession(message: "\(device?.name ?? "The device") accepted the stream but never started playing it. It may not support this format, or the source refused the request from the TV.")
        Task {
            guard let device else { return }
            switch device.kind {
            case .dlna: _ = try? await DLNAClient.stop(device)
            case .roku: _ = try? await RokuClient.stop(device)
            case .chromecast: await session?.stopAndClose()
            }
        }
    }

    /// Clears the session and tells the caller that started it. Does not talk to the device.
    private func endSession(message: String?) {
        guard isCasting else { return }
        generation += 1
        poller?.cancel()
        poller = nil
        chromecast?.close()
        chromecast = nil
        let last = lastPosition
        let handler = endHandler
        endHandler = nil
        activeDevice = nil
        media = nil
        playerState = .idle
        position = 0
        duration = 0
        if let message { errorMessage = message }
        handler?(last)
    }
}
