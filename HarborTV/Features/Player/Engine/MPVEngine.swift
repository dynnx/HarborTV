import Foundation
import QuartzCore
import UIKit
import Libmpv

/// The libmpv player: the same engine as desktop Harbor, drawing into a CAMetalLayer through MoltenVK.
///
/// Threading: commands run on a private serial queue so a slow core never blocks the UI; one dedicated
/// thread waits for mpv events, publishes them to the main actor and is the only place the handle is
/// destroyed. No wakeup callback is installed, so libmpv never calls into freed Swift objects.
final class MPVEngine: PlayerEngine, @unchecked Sendable {
    let state = PlayerEngineState()
    var onEvent: ((PlayerEngineEvent) -> Void)?
    var videoLayer: CALayer { layer }

    private let layer: PlayerMetalLayer
    private let core: MPVCore

    init() {
        let layer = PlayerMetalLayer()
        layer.frame = UIScreen.main.bounds
        layer.contentsScale = UIScreen.main.nativeScale
        layer.framebufferOnly = true
        layer.backgroundColor = UIColor.black.cgColor
        self.layer = layer
        core = MPVCore(layer: layer)
        // The software render context has to be freed before libmpv itself (MPVEngine+FrameOutput.swift).
        core.beforeDestroy = { [frameOutput] in frameOutput.invalidate() }
    }

    deinit { core.shutdown() }

    /// Software-rendered frames for picture in picture (MPVEngine+FrameOutput.swift).
    let frameOutput = MPVFrameOutput()

    /// What smart picture changed (MPVEngine+Picture.swift).
    let pictureMemory = MPVPictureMemory()

    /// Runs `body` on the command queue with the live handle; dropped once shutdown has begun.
    func performOnCore(_ body: @escaping (OpaquePointer) -> Void) { core.perform(body) }

    // MARK: Lifecycle

    func start(_ config: PlayerEngineConfig) {
        buffer = config.buffer
        core.queue.async { [core, weak self] in
            guard !core.isClosing, !core.hasHandle, let layer = core.layer else { return }
            PlayerAudioSession.activate()
            guard let handle = mpv_create() else {
                self?.emit(.engineFailed("The player engine could not be created."))
                return
            }
            MPVEngine.configure(handle, config: config, layer: layer)
            let status = mpv_initialize(handle)
            guard status >= 0 else {
                mpv_terminate_destroy(handle)
                self?.emit(.engineFailed("The player engine failed to start (\(String(cString: mpv_error_string(status))))."))
                return
            }
            for (index, property) in MPVObserved.all.enumerated() {
                mpv_observe_property(handle, UInt64(index + 1), property.name, property.format)
            }
            #if DEBUG
            mpv_request_log_messages(handle, ProcessInfo.processInfo.environment["HARBOR_MPV_LOG"] ?? "error")
            #else
            mpv_request_log_messages(handle, "error")
            #endif
            core.adopt(handle)
            let thread = Thread { [core, weak self] in MPVEngine.eventLoop(core: core, handle: handle, engine: { self }) }
            thread.name = "harbor.mpv.events"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    func shutdown() { core.shutdown() }

    private static func configure(_ handle: OpaquePointer, config: PlayerEngineConfig, layer: PlayerMetalLayer) {
        func opt(_ name: String, _ value: String) { mpv_set_option_string(handle, name, value) }

        // mpv reads the layer pointer out of an int64 option; the core keeps the layer alive for as long as mpv does.
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &wid)
        opt("vo", "gpu-next")
        opt("gpu-api", "vulkan")
        opt("gpu-context", "moltenvk")
        opt("hwdec", config.hardwareDecoding ? "videotoolbox" : "no")
        opt("video-rotate", "no")
        opt("background-color", "#000000")

        opt("terminal", "no")
        opt("config", "no")
        opt("idle", "yes")
        opt("ytdl", "no")
        opt("osc", "no")
        opt("osd-level", "0")
        opt("input-default-bindings", "no")
        opt("input-vo-keyboard", "no")
        opt("load-stats-overlay", "no")
        opt("load-osd-console", "no")
        opt("load-auto-profiles", "no")
        opt("load-scripts", "no")
        opt("cache-on-disk", "no")
        opt("force-window", "no")

        opt("audio-channels", config.stereoDownmix ? "stereo" : "auto")
        if config.audioPassthrough && !config.stereoDownmix { opt("audio-spdif", "ac3,eac3") }
        opt("audio-client-name", "Harbor")
        // The Audio panel can make a quiet film louder.
        opt("volume-max", "150")
        #if DEBUG
        if let ao = ProcessInfo.processInfo.environment["HARBOR_MPV_AO"] { opt("ao", ao) }
        // `HARBOR_SILENT=1`: for tests on a Mac that somebody is using.
        if ProcessInfo.processInfo.environment["HARBOR_SILENT"] != nil { opt("volume", "0"); opt("mute", "yes"); opt("ao", "null") }
        #endif

        // Harbor applies the viewer's language choice itself, so mpv must not pick subtitles on its own.
        opt("sub-auto", "no")
        opt("sid", "no")
        opt("secondary-sid", "no")
        opt("sub-font-provider", "auto")
        opt("sub-ass-shaper", "complex")
        opt("embeddedfonts", "yes")

        if config.hdrOutput {
            // Must be set before initialisation: the swapchain colour space cannot change reliably at runtime.
            opt("target-colorspace-hint", "yes")
        } else {
            opt("target-colorspace-hint", "no")
            opt("tone-mapping", config.toneMapping.mpvName)
            opt("gamut-mapping-mode", "perceptual")
            opt("hdr-compute-peak", "yes")
            opt("hdr-contrast-recovery", "0.30")
            opt("hdr-peak-percentile", "99.995")
            opt("dither-depth", "auto")
            opt("target-trc", "bt.1886")
            opt("target-prim", "bt.709")
        }
        for (name, value) in config.quality.options { opt(name, value) }
    }

    // MARK: Loading

    func load(_ options: PlayerLoadOptions) {
        let buffer = buffer
        core.perform { handle in
            func set(_ name: String, _ value: String) { mpv_set_property_string(handle, name, value) }

            var userAgent = "VLC/3.0.20 LibVLC/3.0.20"
            var fields: [String] = []
            var referrer = ""
            for (key, value) in options.headers {
                switch key.lowercased() {
                case "user-agent": userAgent = value
                case "referer", "referrer": referrer = value
                default:
                    // The option is a comma-separated list: an unescaped comma would split one header in two.
                    fields.append("\(key): \(value)".replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ",", with: "\\,"))
                }
            }
            set("user-agent", userAgent)
            set("referrer", referrer)
            set("http-header-fields", fields.joined(separator: ","))

            set("cache", "yes")
            set("cache-pause", "yes")
            set("cache-pause-initial", "no")
            if options.isLive {
                set("cache-secs", "30")
                set("demuxer-max-bytes", "64MiB")
                set("demuxer-max-back-bytes", "16MiB")
                set("demuxer-readahead-secs", "20")
                // A live server that went quiet is asked again soon: waiting longer only empties the buffer.
                set("network-timeout", "10")
                set("stream-lavf-o", "reconnect=1,reconnect_delay_max=5,reconnect_on_network_error=1")
                set("demuxer-lavf-o", "http_seekable=0,http_persistent=0")
                set("stream-buffer-size", "16MiB")
                for (name, value) in MPVEngine.liveScalers { set(name, value) }
                set("keep-open", "no")
            } else {
                let high = options.highBitrate
                set("cache-secs", high ? "45" : "30")
                set("cache-pause-wait", high ? "2" : "1")
                set("demuxer-max-bytes", high ? "256MiB" : "128MiB")
                set("demuxer-max-back-bytes", high ? "64MiB" : "32MiB")
                set("demuxer-readahead-secs", high ? "45" : "30")
                set("network-timeout", MPVEngine.isLocalNetwork(options.url) ? "600" : "60")
                // No reconnect_streamed: on AES-128 HLS every segment ends in a normal EOF that ffmpeg would retry.
                // YouTube's video servers refuse open-ended requests (403) and only serve bounded byte ranges, about 1 MB for
                // audio (the cap is seconds of media, so a low-bitrate file gets less).
                let chunked = (options.url.host ?? "").hasSuffix("googlevideo.com") ? ",request_size=1048576" : ""
                set("stream-lavf-o", "reconnect=1,reconnect_on_network_error=1,reconnect_on_http_error=429,reconnect_delay_max=10,reconnect_delay_total_max=60" + chunked)
                set("demuxer-lavf-o", "")
                set("stream-buffer-size", high ? "32MiB" : "16MiB")
                // Hold the last frame at the end so the Up Next card has something to sit on.
                set("keep-open", "yes")
                if buffer != .auto {
                    // A manual buffer size applies from the first byte, including its wait before the first frame.
                    MPVEngine.apply(buffer.profile, to: handle)
                    set("cache-pause-initial", buffer.profile.pauseWaitSecs > 0 ? "yes" : "no")
                }
            }

            if let start = options.startAt, start > 0, !options.isLive {
                set("start", String(format: "%.3f", start))
            } else {
                set("start", "none")
            }
            set("sid", "no")
            set("secondary-sid", "no")
            set("aid", "auto")
            // Audiobook files often hold their cover as a picture track; the player shows its own.
            set("vid", options.parts.isEmpty ? "auto" : "no")
            set("pause", "no")
            MPVEngine.command(handle, ["loadfile", MPVEngine.target(options), "replace"])
        }
    }

    /// The file to load: the URL itself, or an mpv edit list that plays a separate sound track with the video.
    /// Each part carries its byte length (`%n%`), so the URLs need no escaping.
    private static func target(_ options: PlayerLoadOptions) -> String {
        if options.parts.count > 1 {
            // Lengths are given, so only the file being heard is opened.
            return "edl://" + options.parts.map { part in
                let link = part.url.absoluteString, title = part.title
                return "%\(link.utf8.count)%\(link),start=0,length=\(String(format: "%.3f", part.duration)),title=%\(title.utf8.count)%\(title)"
            }.joined(separator: ";")
        }
        guard let audio = options.audioURL else { return options.url.absoluteString }
        func part(_ url: URL) -> String {
            let text = url.absoluteString
            return "!no_clip;!no_chapters;%\(text.utf8.count)%\(text)"
        }
        return "edl://" + part(options.url) + ";!new_stream;" + part(audio)
    }

    func applySteadyBuffer() {
        let buffer = buffer
        core.perform { MPVEngine.apply(buffer.profile, to: $0) }
    }

    /// Main thread only: the cache profile from the engine config.
    private var buffer: PlayerBufferSize = .auto

    private static func apply(_ profile: PlayerBufferSize.Profile, to handle: OpaquePointer) {
        func set(_ name: String, _ value: String) { mpv_set_property_string(handle, name, value) }
        set("cache-secs", String(profile.cacheSecs))
        set("demuxer-max-bytes", String(profile.maxBytes))
        set("demuxer-max-back-bytes", String(profile.maxBackBytes))
        set("demuxer-readahead-secs", String(profile.readaheadSecs))
        set("cache-pause-wait", String(Swift.max(1, profile.pauseWaitSecs)))
    }

    private static let liveScalers: [(String, String)] = [
        ("scale", "bilinear"), ("dscale", "bilinear"), ("cscale", "bilinear"), ("dither", "no"), ("deband", "no"),
        ("correct-downscaling", "no"), ("linear-downscaling", "no"), ("sigmoid-upscaling", "no"),
        ("hdr-compute-peak", "no"), ("interpolation", "no"),
    ]

    private static func isLocalNetwork(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == "localhost" || host.hasSuffix(".local") || host.hasPrefix("127.") || host.hasPrefix("10.") || host.hasPrefix("192.168.") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 172 && (16...31).contains(parts[1])
    }

    // MARK: Transport

    func setPaused(_ paused: Bool) { setProperty("pause", paused ? "yes" : "no") }

    func seek(to seconds: Double, exact: Bool) {
        let target = String(format: "%.3f", Swift.max(0, seconds))
        core.perform { MPVEngine.command($0, ["seek", target, exact ? "absolute+exact" : "absolute+keyframes"]) }
    }

    func seek(by seconds: Double, exact: Bool) {
        let delta = String(format: "%.3f", seconds)
        core.perform { MPVEngine.command($0, ["seek", delta, exact ? "relative+exact" : "relative+keyframes"]) }
    }

    func setSpeed(_ speed: Double) { setProperty("speed", String(format: "%.2f", Swift.min(4, Swift.max(0.25, speed)))) }
    func setVolume(_ volume: Double) { setProperty("volume", String(format: "%.0f", Swift.min(150, Swift.max(0, volume)))) }
    func setMuted(_ muted: Bool) { setProperty("mute", muted ? "yes" : "no") }

    // MARK: Tracks

    func selectAudio(_ id: Int?) { setProperty("aid", id.map(String.init) ?? "no") }
    func selectSubtitle(_ id: Int?) { setProperty("sid", id.map(String.init) ?? "no") }
    func selectSecondarySubtitle(_ id: Int?) { setProperty("secondary-sid", id.map(String.init) ?? "no") }
    func setSubtitlesHidden(_ hidden: Bool) {
        setProperty("sub-visibility", hidden ? "no" : "yes")
        setProperty("secondary-sub-visibility", hidden ? "no" : "yes")
    }
    func stepSubtitle(_ direction: Int) {
        core.perform { MPVEngine.command($0, ["sub-seek", String(direction), "primary"]) }
    }
    func setSubtitleDelay(_ seconds: Double) { setProperty("sub-delay", String(format: "%.3f", seconds)) }
    func setAudioDelay(_ seconds: Double) { setProperty("audio-delay", String(format: "%.3f", seconds)) }

    func addSubtitle(url: String, title: String?, lang: String?, select: Bool) {
        core.perform { [core, weak self] handle in
            // Asynchronous: mpv downloads the file before the command returns, which must not stall the queue.
            let token = core.registerSubtitle(url)
            var args = ["sub-add", url, select ? "select" : "auto"]
            if let title, !title.isEmpty {
                args.append(title)
                if let lang, !lang.isEmpty { args.append(lang) }
            }
            let status = MPVEngine.withCArgs(args) { mpv_command_async(handle, token, $0) }
            if status < 0, let url = core.takeSubtitle(token) { self?.emit(.subtitleAddFailed(url: url)) }
        }
    }

    // MARK: Picture and subtitles

    func applySubtitleStyle(_ style: PlayerSubtitleStyle, styledTrack: Bool) {
        core.perform { handle in
            func set(_ name: String, _ value: String) { mpv_set_property_string(handle, name, value) }
            let opacity = Swift.min(1, Swift.max(0.1, style.opacity))
            let keepLook = style.assOverride == .no
            let margin = Swift.min(60, Swift.max(0, style.marginY))
            set("sub-filter-sdh", style.hideSDH ? "yes" : "no")
            set("sub-font-size", "32")
            set("sub-scale", String(format: "%.3f", Swift.min(4, Swift.max(0.4, style.fontSize / 32))))
            set("sub-color", MPVEngine.color(style.fontColor, opacity))
            set("sub-border-color", MPVEngine.color(style.borderColor, opacity))
            set("sub-bold", style.bold ? "yes" : "no")
            switch style.look {
            case .box:
                set("sub-border-style", "background-box")
                set("sub-back-color", MPVEngine.color(style.boxColor, Swift.min(1, Swift.max(0, style.boxOpacity)) * opacity))
                set("sub-border-size", String(format: "%.1f", Swift.max(1, style.borderSize)))
                set("sub-shadow-offset", "0")
            case .shadow:
                set("sub-border-style", "outline-and-shadow")
                set("sub-back-color", MPVEngine.color("#000000", opacity))
                set("sub-border-size", String(format: "%.1f", style.borderSize))
                set("sub-shadow-offset", "1.4")
            case .outline:
                set("sub-border-style", "outline-and-shadow")
                set("sub-back-color", "#00000000")
                set("sub-border-size", String(format: "%.1f", Swift.max(1, style.borderSize)))
                set("sub-shadow-offset", "0")
            }
            set("sub-ass-override", style.assOverride.rawValue)
            // Authored ASS keeps its own placement; everything else sits `margin` percent above the bottom edge.
            let reposition = !styledTrack || !keepLook
            let margins = styledTrack && !keepLook ? "yes" : "no"
            set("sub-ass-force-margins", margins)
            set("sub-use-margins", margins)
            set("sub-margin-y", "22")
            set("sub-pos", String(format: "%.1f", reposition ? 100 - margin : 100))
        }
    }

    func setAspect(_ mode: PlayerAspectMode) {
        core.perform { handle in
            func set(_ name: String, _ value: String) { mpv_set_property_string(handle, name, value) }
            set("keepaspect", mode == .stretch ? "no" : "yes")
            set("panscan", mode == .fill ? "1.0" : "0.0")
            switch mode {
            case .wide: set("video-aspect-override", "16:9")
            case .classic: set("video-aspect-override", "4:3")
            default: set("video-aspect-override", "no")
            }
        }
    }

    func setDeinterlace(_ on: Bool) { setProperty("deinterlace", on ? "yes" : "no") }

    func setABLoop(a: Double?, b: Double?) {
        setProperty("ab-loop-a", a.map { String(format: "%.3f", $0) } ?? "no")
        setProperty("ab-loop-b", b.map { String(format: "%.3f", $0) } ?? "no")
    }

    func setVideoSuspended(_ suspended: Bool) {
        // Synchronous: the video output must be gone before the system suspends the app, or Metal work in
        // the background gets the process killed.
        core.direct { mpv_set_property_string($0, "vid", suspended ? "no" : "auto") }
    }

    // MARK: Plumbing

    private func setProperty(_ name: String, _ value: String) {
        core.perform { mpv_set_property_string($0, name, value) }
    }

    /// `setProperty` for this class's extensions in other files (MPVEngine+Recording.swift).
    func setStringProperty(_ name: String, _ value: String) { setProperty(name, value) }

    private func emit(_ event: PlayerEngineEvent) {
        DispatchQueue.main.async { [weak self] in self?.onEvent?(event) }
    }

    private func publish(_ change: @escaping (PlayerEngineState) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            change(self.state)
        }
    }

    @discardableResult
    private static func command(_ handle: OpaquePointer, _ args: [String]) -> Int32 {
        withCArgs(args) { mpv_command(handle, $0) }
    }

    private static func withCArgs<R>(_ args: [String], _ body: (UnsafeMutablePointer<UnsafePointer<CChar>?>) -> R) -> R {
        var cargs: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) }
        cargs.append(nil)
        defer { for pointer in cargs { free(UnsafeMutablePointer(mutating: pointer)) } }
        return cargs.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
    }

    /// "#RRGGBB" plus an opacity as mpv's "#AARRGGBB".
    private static func color(_ hex: String, _ opacity: Double) -> String {
        let rgb = hex.hasPrefix("#") && hex.count == 7 ? String(hex.dropFirst()).uppercased() : "FFFFFF"
        return String(format: "#%02X%@", Int((Swift.min(1, Swift.max(0, opacity)) * 255).rounded()), rgb)
    }

    // MARK: Events

    private static func eventLoop(core: MPVCore, handle: OpaquePointer, engine: () -> MPVEngine?) {
        var lastPosition = -1.0
        var lastCache = -1.0
        var lastCacheSpeedAt = 0.0
        var errors: [String] = []

        while !core.isClosing {
            guard let pointer = mpv_wait_event(handle, -1) else { continue }
            let event = pointer.pointee
            if event.event_id == MPV_EVENT_SHUTDOWN { break }
            guard let engine = engine() else { continue }

            switch event.event_id {
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let data = event.data else { break }
                let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
                let index = Int(event.reply_userdata) - 1
                guard MPVObserved.all.indices.contains(index) else { break }
                let value = MPVValue(property: property)
                switch MPVObserved.all[index].name {
                case "time-pos":
                    let position = value.double ?? 0
                    guard abs(position - lastPosition) >= 0.2 else { break }
                    lastPosition = position
                    engine.publish { $0.position = position }
                case "demuxer-cache-duration":
                    let seconds = value.double ?? 0
                    guard abs(seconds - lastCache) >= 0.5 else { break }
                    lastCache = seconds
                    engine.publish { $0.cacheDuration = seconds }
                case "cache-speed":
                    let now = CACurrentMediaTime()
                    guard now - lastCacheSpeedAt >= 1 else { break }
                    lastCacheSpeedAt = now
                    let speed = value.int ?? 0
                    engine.publish { $0.cacheSpeed = speed }
                default:
                    let apply = MPVObserved.all[index].apply
                    engine.publish { apply($0, value) }
                }

            case MPV_EVENT_START_FILE:
                errors.removeAll()
                lastPosition = -1
                lastCache = -1

            case MPV_EVENT_FILE_LOADED:
                // Read the tracks here so the session sees them together with the event, not a moment later.
                let tracks = MPVObserved.tracks(MPVValue(handle: handle, property: "track-list"))
                let chapters = MPVObserved.chapters(MPVValue(handle: handle, property: "chapter-list"))
                let duration = MPVValue(handle: handle, property: "duration").double ?? 0
                DispatchQueue.main.async { [weak engine] in
                    guard let engine else { return }
                    engine.state.tracks = tracks
                    engine.state.chapters = chapters
                    if duration > 0 { engine.state.duration = duration }
                    engine.onEvent?(.fileLoaded)
                }

            case MPV_EVENT_PLAYBACK_RESTART:
                lastPosition = -1
                let position = MPVValue(handle: handle, property: "time-pos").double
                DispatchQueue.main.async { [weak engine] in
                    guard let engine else { return }
                    if let position { engine.state.position = position }
                    engine.onEvent?(.playbackRestart)
                }

            case MPV_EVENT_END_FILE:
                guard let data = event.data else { break }
                let end = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                let reason: PlayerEndReason
                switch end.reason {
                case MPV_END_FILE_REASON_EOF: reason = .eof
                case MPV_END_FILE_REASON_STOP: reason = .stopped
                case MPV_END_FILE_REASON_QUIT: reason = .quit
                case MPV_END_FILE_REASON_ERROR: reason = .error
                case MPV_END_FILE_REASON_REDIRECT: reason = .redirect
                default: reason = .unknown
                }
                var message: String?
                if reason == .error {
                    let base = String(cString: mpv_error_string(end.error))
                    message = ([base] + errors.suffix(3)).joined(separator: "\n")
                }
                engine.emit(.ended(reason, message: message))

            case MPV_EVENT_LOG_MESSAGE:
                guard let data = event.data else { break }
                let log = data.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                guard let text = log.text else { break }
                let line = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
                #if DEBUG
                if ProcessInfo.processInfo.environment["HARBOR_MPV_LOG"] != nil { print("[mpv] \(line.prefix(300))") }
                #endif
                if !line.isEmpty, log.log_level.rawValue <= MPV_LOG_LEVEL_ERROR.rawValue {
                    errors.append(line)
                    if errors.count > 8 { errors.removeFirst(errors.count - 8) }
                }

            case MPV_EVENT_COMMAND_REPLY:
                if let url = core.takeSubtitle(event.reply_userdata), event.error < 0 {
                    engine.emit(.subtitleAddFailed(url: url))
                }

            default:
                break
            }
        }

        core.finish(handle)
    }
}

// MARK: - Handle ownership

/// Owns the mpv handle and decides who may touch it. Outlives the engine until libmpv is fully torn down.
private final class MPVCore: @unchecked Sendable {
    let queue = DispatchQueue(label: "harbor.mpv.commands", qos: .userInitiated)
    /// The video layer, retained for as long as libmpv may draw into it.
    private(set) var layer: PlayerMetalLayer?
    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var closing = false
    private var subtitleRequests: [UInt64: String] = [:]
    private var nextToken: UInt64 = 1000
    /// Event thread, right before libmpv is destroyed. Set once, before the engine starts.
    var beforeDestroy: (() -> Void)?

    init(layer: PlayerMetalLayer) { self.layer = layer }

    var isClosing: Bool { lock.lock(); defer { lock.unlock() }; return closing }
    var hasHandle: Bool { lock.lock(); defer { lock.unlock() }; return handle != nil }

    func adopt(_ handle: OpaquePointer) {
        lock.lock()
        self.handle = handle
        let wake = closing
        lock.unlock()
        // Shut down while the engine was still starting: wake the event thread so it tears down at once.
        if wake { mpv_wakeup(handle) }
    }

    /// Runs `body` on the command queue with the live handle; dropped once shutdown has begun.
    func perform(_ body: @escaping (OpaquePointer) -> Void) {
        queue.async { [self] in
            lock.lock()
            let live = closing ? nil : handle
            lock.unlock()
            if let live { body(live) }
        }
    }

    /// Runs `body` on the caller's thread. Shutdown cannot begin while it runs.
    func direct(_ body: (OpaquePointer) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if !closing, let handle { body(handle) }
    }

    func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        guard !closing else { return }
        closing = true
        // The event thread is blocked in mpv_wait_event; this makes it return so it can destroy the handle.
        if let handle { mpv_wakeup(handle) }
    }

    /// Event thread only: waits for in-flight commands, then destroys libmpv.
    func finish(_ handle: OpaquePointer) {
        lock.lock()
        closing = true
        lock.unlock()
        // Commands already running were handed the handle before `closing` was set; let them drain.
        queue.sync {}
        lock.lock()
        self.handle = nil
        lock.unlock()
        beforeDestroy?()
        beforeDestroy = nil
        mpv_terminate_destroy(handle)
        // mpv no longer references the layer; hand our reference to the main thread so UIKit releases it there.
        let retained: Unmanaged<PlayerMetalLayer>? = {
            let layer = self.layer
            self.layer = nil
            return layer.map { Unmanaged.passRetained($0) }
        }()
        DispatchQueue.main.async { retained?.release() }
    }

    func registerSubtitle(_ url: String) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        nextToken += 1
        subtitleRequests[nextToken] = url
        return nextToken
    }

    func takeSubtitle(_ token: UInt64) -> String? {
        lock.lock(); defer { lock.unlock() }
        return subtitleRequests.removeValue(forKey: token)
    }
}

// MARK: - Values

/// A property value copied out of libmpv's memory.
private indirect enum MPVValue {
    case none
    case string(String)
    case flag(Bool)
    case integer(Int64)
    case number(Double)
    case array([MPVValue])
    case map([String: MPVValue])

    init(node: mpv_node) {
        switch node.format {
        case MPV_FORMAT_STRING:
            if let text = node.u.string { self = .string(String(cString: text)) } else { self = .none }
        case MPV_FORMAT_FLAG:
            self = .flag(node.u.flag != 0)
        case MPV_FORMAT_INT64:
            self = .integer(node.u.int64)
        case MPV_FORMAT_DOUBLE:
            self = .number(node.u.double_)
        case MPV_FORMAT_NODE_ARRAY:
            guard let list = node.u.list?.pointee, let values = list.values else { self = .array([]); return }
            self = .array((0..<Int(list.num)).map { MPVValue(node: values[$0]) })
        case MPV_FORMAT_NODE_MAP:
            guard let list = node.u.list?.pointee, let values = list.values, let keys = list.keys else { self = .map([:]); return }
            var map: [String: MPVValue] = [:]
            for index in 0..<Int(list.num) {
                guard let key = keys[index] else { continue }
                map[String(cString: key)] = MPVValue(node: values[index])
            }
            self = .map(map)
        default:
            self = .none
        }
    }

    init(property: mpv_event_property) {
        guard let data = property.data else { self = .none; return }
        switch property.format {
        case MPV_FORMAT_DOUBLE: self = .number(data.assumingMemoryBound(to: Double.self).pointee)
        case MPV_FORMAT_FLAG: self = .flag(data.assumingMemoryBound(to: Int32.self).pointee != 0)
        case MPV_FORMAT_INT64: self = .integer(data.assumingMemoryBound(to: Int64.self).pointee)
        case MPV_FORMAT_STRING:
            self = data.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee.map { .string(String(cString: $0)) } ?? .none
        case MPV_FORMAT_NODE: self = MPVValue(node: data.assumingMemoryBound(to: mpv_node.self).pointee)
        default: self = .none
        }
    }

    /// Reads a property synchronously. Event thread only.
    init(handle: OpaquePointer, property: String) {
        var node = mpv_node()
        guard mpv_get_property(handle, property, MPV_FORMAT_NODE, &node) >= 0 else { self = .none; return }
        self = MPVValue(node: node)
        mpv_free_node_contents(&node)
    }

    var double: Double? {
        switch self {
        case .number(let value): return value
        case .integer(let value): return Double(value)
        default: return nil
        }
    }
    var int: Int? {
        switch self {
        case .integer(let value): return Int(value)
        case .number(let value): return value.isFinite ? Int(value) : nil
        default: return nil
        }
    }
    var bool: Bool { if case .flag(let value) = self { return value } else { return false } }
    var string: String? { if case .string(let value) = self { return value } else { return nil } }
    var list: [MPVValue] { if case .array(let values) = self { return values } else { return [] } }
    subscript(key: String) -> MPVValue { if case .map(let map) = self { return map[key] ?? .none } else { return .none } }
}

// MARK: - Observed properties

private struct MPVObserved {
    let name: String
    let format: mpv_format
    let apply: (PlayerEngineState, MPVValue) -> Void

    init(_ name: String, _ format: mpv_format, _ apply: @escaping (PlayerEngineState, MPVValue) -> Void) {
        self.name = name; self.format = format; self.apply = apply
    }

    static let all: [MPVObserved] = [
        // Throttled in the event loop; `apply` is unused for the first three.
        MPVObserved("time-pos", MPV_FORMAT_DOUBLE) { $0.position = $1.double ?? 0 },
        MPVObserved("demuxer-cache-duration", MPV_FORMAT_DOUBLE) { $0.cacheDuration = $1.double ?? 0 },
        MPVObserved("cache-speed", MPV_FORMAT_INT64) { $0.cacheSpeed = $1.int ?? 0 },
        MPVObserved("duration", MPV_FORMAT_DOUBLE) { $0.duration = $1.double ?? 0 },
        MPVObserved("demuxer-start-time", MPV_FORMAT_DOUBLE) { $0.startTime = $1.double },
        MPVObserved("pause", MPV_FORMAT_FLAG) { $0.paused = $1.bool },
        MPVObserved("paused-for-cache", MPV_FORMAT_FLAG) { $0.pausedForCache = $1.bool },
        MPVObserved("cache-buffering-state", MPV_FORMAT_INT64) { $0.cachePercent = $1.int ?? 0 },
        MPVObserved("eof-reached", MPV_FORMAT_FLAG) { $0.eofReached = $1.bool },
        MPVObserved("core-idle", MPV_FORMAT_FLAG) { $0.coreIdle = $1.bool },
        MPVObserved("seeking", MPV_FORMAT_FLAG) { $0.seeking = $1.bool },
        MPVObserved("track-list", MPV_FORMAT_NODE) { $0.tracks = tracks($1) },
        MPVObserved("aid", MPV_FORMAT_NODE) { $0.audioID = $1.int },
        MPVObserved("sid", MPV_FORMAT_NODE) { $0.subtitleID = $1.int },
        MPVObserved("secondary-sid", MPV_FORMAT_NODE) { $0.secondarySubtitleID = $1.int },
        // The times come first: whoever reacts to the new text can read them.
        MPVObserved("sub-start", MPV_FORMAT_DOUBLE) { $0.subtitleStart = $1.double },
        MPVObserved("sub-end", MPV_FORMAT_DOUBLE) { $0.subtitleEnd = $1.double },
        MPVObserved("secondary-sub-text", MPV_FORMAT_STRING) { $0.secondarySubtitleText = $1.string ?? "" },
        MPVObserved("sub-text", MPV_FORMAT_STRING) { $0.subtitleText = $1.string ?? "" },
        MPVObserved("sub-delay", MPV_FORMAT_DOUBLE) { $0.subtitleDelay = $1.double ?? 0 },
        MPVObserved("audio-delay", MPV_FORMAT_DOUBLE) { $0.audioDelay = $1.double ?? 0 },
        MPVObserved("video-params", MPV_FORMAT_NODE) { state, value in
            guard let width = value["w"].int, let height = value["h"].int, width > 0 else { state.video = nil; return }
            state.video = PlayerVideoParams(width: width, height: height, sigPeak: value["sig-peak"].double ?? 0,
                                            primaries: value["primaries"].string ?? "", gamma: value["gamma"].string ?? "",
                                            pixelFormat: value["pixelformat"].string ?? "")
        },
        MPVObserved("hwdec-current", MPV_FORMAT_STRING) { $0.hwdec = $1.string ?? "" },
        MPVObserved("video-codec", MPV_FORMAT_STRING) { $0.videoCodec = $1.string ?? "" },
        MPVObserved("audio-codec-name", MPV_FORMAT_STRING) { $0.audioCodec = $1.string ?? "" },
        MPVObserved("video-bitrate", MPV_FORMAT_INT64) { $0.videoBitrate = $1.int ?? 0 },
        MPVObserved("audio-bitrate", MPV_FORMAT_INT64) { $0.audioBitrate = $1.int ?? 0 },
        MPVObserved("audio-params/hr-channels", MPV_FORMAT_STRING) { $0.audioChannels = $1.string ?? "" },
        MPVObserved("chapter-list", MPV_FORMAT_NODE) { $0.chapters = chapters($1) },
        MPVObserved("estimated-vf-fps", MPV_FORMAT_DOUBLE) { $0.fps = $1.double ?? 0 },
        MPVObserved("frame-drop-count", MPV_FORMAT_INT64) { $0.droppedFrames = $1.int ?? 0 },
        MPVObserved("decoder-frame-drop-count", MPV_FORMAT_INT64) { $0.decoderDroppedFrames = $1.int ?? 0 },
        MPVObserved("speed", MPV_FORMAT_DOUBLE) { $0.speed = $1.double ?? 1 },
        MPVObserved("volume", MPV_FORMAT_DOUBLE) { $0.volume = $1.double ?? 100 },
        MPVObserved("mute", MPV_FORMAT_FLAG) { $0.muted = $1.bool },
    ]

    static func tracks(_ value: MPVValue) -> [PlayerTrack] {
        value.list.compactMap { entry in
            guard let id = entry["id"].int, let kind = PlayerTrack.Kind(rawValue: entry["type"].string ?? "") else { return nil }
            var track = PlayerTrack(id: id, kind: kind)
            track.title = entry["title"].string
            track.lang = entry["lang"].string
            track.codec = entry["codec"].string
            track.isDefault = entry["default"].bool
            track.isForced = entry["forced"].bool
            track.isHearingImpaired = entry["hearing-impaired"].bool
            track.isExternal = entry["external"].bool
            track.isSelected = entry["selected"].bool
            track.externalFilename = entry["external-filename"].string
            track.channelCount = entry["demux-channel-count"].int
            track.channels = entry["demux-channels"].string
            track.width = entry["demux-w"].int
            track.height = entry["demux-h"].int
            track.bitrate = entry["demux-bitrate"].int
            track.ffIndex = entry["ff-index"].int
            return track
        }
    }

    static func chapters(_ value: MPVValue) -> [PlayerChapter] {
        value.list.compactMap { entry in
            guard let time = entry["time"].double else { return nil }
            return PlayerChapter(title: entry["title"].string ?? "", start: time)
        }
    }
}
