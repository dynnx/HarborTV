import Foundation
import Observation
import QuartzCore

/// One audio, subtitle or video track of the open file.
struct PlayerTrack: Identifiable, Hashable {
    enum Kind: String { case video, audio, sub }
    /// mpv's track id, unique per kind.
    var id: Int
    var kind: Kind
    var title: String?
    var lang: String?
    var codec: String?
    var isDefault = false
    var isForced = false
    var isHearingImpaired = false
    var isExternal = false
    var isSelected = false
    /// The URL an external subtitle was added from.
    var externalFilename: String?
    var channelCount: Int?
    var channels: String?
    var width: Int?
    var height: Int?
    var bitrate: Int?
    /// FFmpeg's number of the stream in its file.
    var ffIndex: Int?

    /// Bitmap subtitles (PGS, VobSub, DVB) cannot be restyled.
    var isImageSubtitle: Bool {
        guard let codec = codec?.lowercased() else { return false }
        return codec.contains("pgs") || codec.contains("dvd") || codec.contains("dvb") || codec.contains("xsub")
    }
    var isStyledSubtitle: Bool {
        guard let codec = codec?.lowercased() else { return false }
        return codec == "ass" || codec == "ssa"
    }
}

struct PlayerChapter: Hashable {
    var title: String
    var start: Double
}

struct PlayerVideoParams: Equatable {
    var width = 0
    var height = 0
    var sigPeak = 0.0
    var primaries = ""
    var gamma = ""
    var pixelFormat = ""

    var isHDR: Bool { gamma == "pq" || gamma == "hlg" || sigPeak > 1.01 }
    var dynamicRangeLabel: String {
        switch gamma {
        case "pq": return "HDR10"
        case "hlg": return "HLG"
        default: return sigPeak > 1.01 ? "HDR" : "SDR"
        }
    }
}

enum PlayerEndReason: String { case eof, stopped, quit, error, redirect, unknown }

enum PlayerEngineEvent {
    /// Tracks and chapters are known; playback is about to begin.
    case fileLoaded
    /// First frame after a load or a seek.
    case playbackRestart
    case ended(PlayerEndReason, message: String?)
    case subtitleAddFailed(url: String)
    /// libmpv could not be created or initialised.
    case engineFailed(String)
}

enum PlayerAspectMode: String, Codable, CaseIterable, Identifiable {
    case fit, fill, stretch, wide, classic
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fit: return "Fit"
        case .fill: return "Fill (crop)"
        case .stretch: return "Stretch"
        case .wide: return "Force 16:9"
        case .classic: return "Force 4:3"
        }
    }
}

enum PlayerHDRMode: String, Codable, CaseIterable, Identifiable {
    /// HDR output when the display supports it, tone mapping otherwise.
    case auto
    /// Always tone map HDR to SDR.
    case sdr
    var id: String { rawValue }
    var label: String { self == .auto ? "Automatic" : "Tone map to SDR" }
}

/// How HDR highlights are fitted into a screen that shows SDR (the desktop's tone-mapping curves).
enum PlayerToneMapping: String, Codable, CaseIterable, Identifiable {
    case auto, bt2390, bt2446a, hable, mobius, reinhard, clip
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatic"
        case .bt2390: return "Reference"
        case .bt2446a: return "Broadcast"
        case .hable: return "Filmic"
        case .mobius: return "Balanced"
        case .reinhard: return "Soft"
        case .clip: return "Cut off highlights"
        }
    }
    var mpvName: String {
        switch self {
        case .auto: return "spline"
        case .bt2390: return "bt.2390"
        case .bt2446a: return "bt.2446a"
        default: return rawValue
        }
    }
}

enum PlayerVideoQuality: String, Codable, CaseIterable, Identifiable {
    case balanced, performance, quality
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Harbor's scaler presets (mpv-tuning.ts).
    var options: [(String, String)] {
        switch self {
        case .balanced: return []
        case .performance:
            return [("scale", "bilinear"), ("cscale", "bilinear"), ("dscale", "bilinear"), ("dither", "no"), ("deband", "no"),
                    ("vd-lavc-fast", "yes"), ("interpolation", "no"), ("hdr-compute-peak", "no")]
        case .quality:
            return [("scale", "ewa_lanczossharp"), ("cscale", "ewa_lanczossharp"), ("dscale", "mitchell"), ("deband", "yes"),
                    ("deband-iterations", "2"), ("dither-depth", "auto"), ("correct-downscaling", "yes"),
                    ("linear-downscaling", "yes"), ("sigmoid-upscaling", "yes"), ("hdr-compute-peak", "yes")]
        }
    }
}

/// Demuxer cache sizes, ported from Harbor's buffer profiles and capped by the device's memory.
enum PlayerBufferSize: String, Codable, CaseIterable, Identifiable {
    case auto, small, medium, large, max
    var id: String { rawValue }
    var label: String { self == .auto ? "Automatic" : rawValue.capitalized }

    struct Profile {
        var cacheSecs: Int
        var readaheadSecs: Int
        var maxBytes: Int
        var maxBackBytes: Int
        var pauseWaitSecs: Int
    }

    private static let mib = 1024 * 1024
    private static var physicalMemory: Int { Int(clamping: ProcessInfo.processInfo.physicalMemory) }

    var profile: Profile {
        let mib = Self.mib
        let base: Profile
        switch self {
        case .auto:
            // 1/16 of RAM clamped to 256 MiB…1 GiB, three quarters of it ahead of the playhead.
            let total = min(1024 * mib, Swift.max(256 * mib, Self.physicalMemory / 16))
            let ahead = total * 3 / 4
            return Profile(cacheSecs: 300, readaheadSecs: 300, maxBytes: ahead, maxBackBytes: total - ahead, pauseWaitSecs: 1)
        case .small: base = Profile(cacheSecs: 60, readaheadSecs: 20, maxBytes: 150 * mib, maxBackBytes: 32 * mib, pauseWaitSecs: 0)
        case .medium: base = Profile(cacheSecs: 300, readaheadSecs: 120, maxBytes: 512 * mib, maxBackBytes: 64 * mib, pauseWaitSecs: 4)
        case .large: base = Profile(cacheSecs: 600, readaheadSecs: 600, maxBytes: 1024 * mib, maxBackBytes: 128 * mib, pauseWaitSecs: 10)
        case .max: base = Profile(cacheSecs: 1800, readaheadSecs: 1800, maxBytes: 2048 * mib, maxBackBytes: 256 * mib, pauseWaitSecs: 20)
        }
        // Manual sizes may use at most 1/8 of RAM and never more than 2 GiB.
        let cap = min(2048 * mib, Swift.max(256 * mib, Self.physicalMemory / 8))
        let total = base.maxBytes + base.maxBackBytes
        guard total > cap else { return base }
        let ahead = Swift.max(1, base.maxBytes * cap / total)
        var capped = base
        capped.maxBytes = ahead
        capped.maxBackBytes = Swift.max(0, cap - ahead)
        return capped
    }
}

/// How subtitles are drawn. Mirrors Harbor's subtitle style settings.
struct PlayerSubtitleStyle: Codable, Hashable {
    enum Look: String, Codable, CaseIterable { case shadow, outline, box }
    /// What to do with the styling baked into ASS subtitles.
    enum ASSOverride: String, Codable, CaseIterable {
        case no, scale, force
        var label: String {
            switch self {
            case .no: return "Keep styled subtitles as authored"
            case .scale: return "Resize styled subtitles"
            case .force: return "Override styled subtitles"
            }
        }
    }

    var look: Look = .shadow
    /// Font size on Harbor's 32-point baseline.
    var fontSize: Double = 32
    var fontColor = "#FFFFFF"
    var borderColor = "#000000"
    var borderSize: Double = 0
    /// Distance from the bottom edge, in percent of the picture height.
    var marginY: Double = 8
    var assOverride: ASSOverride = .no
    var bold = false
    var boxColor = "#000000"
    var boxOpacity: Double = 0.6
    var opacity: Double = 1
    var hideSDH = false
}

struct PlayerSubtitlePreset: Identifiable, Hashable {
    var id: String
    var name: String
    var apply: (inout PlayerSubtitleStyle) -> Void

    static func == (a: PlayerSubtitlePreset, b: PlayerSubtitlePreset) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Harbor's seed presets, plus two looks that read well from a sofa.
    static let all: [PlayerSubtitlePreset] = [
        PlayerSubtitlePreset(id: "english", name: "Soft shadow") {
            $0.look = .shadow; $0.fontSize = 28; $0.fontColor = "#FFFFFF"; $0.borderColor = "#000000"; $0.borderSize = 0
            $0.marginY = 10; $0.assOverride = .scale; $0.bold = false
        },
        PlayerSubtitlePreset(id: "foreign", name: "Large outline") {
            $0.look = .outline; $0.fontSize = 40; $0.fontColor = "#FFFFFF"; $0.borderColor = "#000000"; $0.borderSize = 2
            $0.marginY = 14; $0.assOverride = .scale; $0.bold = false
        },
        PlayerSubtitlePreset(id: "box", name: "Boxed") {
            $0.look = .box; $0.fontSize = 32; $0.fontColor = "#FFFFFF"; $0.borderSize = 0; $0.boxColor = "#000000"
            $0.boxOpacity = 0.6; $0.marginY = 12; $0.assOverride = .force; $0.bold = false
        },
        PlayerSubtitlePreset(id: "yellow", name: "Classic yellow") {
            $0.look = .outline; $0.fontSize = 34; $0.fontColor = "#FFE94A"; $0.borderColor = "#000000"; $0.borderSize = 2
            $0.marginY = 12; $0.assOverride = .force; $0.bold = true
        },
    ]
}

struct PlayerEngineConfig {
    var hardwareDecoding = true
    /// Pass HDR through to the display instead of tone mapping it.
    var hdrOutput = false
    var toneMapping: PlayerToneMapping = .auto
    var audioPassthrough = false
    var stereoDownmix = false
    var quality: PlayerVideoQuality = .balanced
    var buffer: PlayerBufferSize = .auto
}

struct PlayerLoadOptions {
    var url: URL
    /// A separate sound track to play with `url`.
    var audioURL: URL?
    /// Files played one after another as a single one. When set, only their sound is used.
    var parts: [PlaybackPart] = []
    var headers: [String: String] = [:]
    var startAt: Double?
    var isLive = false
    /// 4K and remux sources get a bigger startup cache (startup-profile.ts).
    var highBitrate = false
}

/// What the engine reports, published on the main actor. Views read the fields they need.
@Observable
final class PlayerEngineState {
    var position = 0.0
    var duration = 0.0
    /// What the stream's own clock said at position 0; nil until it is known.
    var startTime: Double?
    var paused = false
    var pausedForCache = false
    /// 0…100 while mpv is refilling its cache.
    var cachePercent = 0
    /// Seconds of media buffered ahead of the playhead.
    var cacheDuration = 0.0
    var cacheSpeed = 0
    var eofReached = false
    var coreIdle = true
    var seeking = false
    var tracks: [PlayerTrack] = []
    var audioID: Int?
    var subtitleID: Int?
    var secondarySubtitleID: Int?
    /// The subtitle on screen now as plain text, also while it is hidden. Empty for picture subtitles.
    var subtitleText = ""
    var secondarySubtitleText = ""
    var subtitleStart: Double?
    var subtitleEnd: Double?
    var subtitleDelay = 0.0
    var audioDelay = 0.0
    var video: PlayerVideoParams?
    var hwdec = ""
    var videoCodec = ""
    var audioCodec = ""
    var videoBitrate = 0
    var audioBitrate = 0
    var audioChannels = ""
    var chapters: [PlayerChapter] = []
    var fps = 0.0
    var droppedFrames = 0
    var decoderDroppedFrames = 0
    var speed = 1.0
    var volume = 100.0
    var muted = false

    var audioTracks: [PlayerTrack] { tracks.filter { $0.kind == .audio } }
    var subtitleTracks: [PlayerTrack] { tracks.filter { $0.kind == .sub } }
    var hasVideo: Bool { (video?.width ?? 0) > 0 }
}

/// The playback engine as the session and the views see it. Every call returns at once; results arrive
/// through `state` and `onEvent` on the main actor.
protocol PlayerEngine: AnyObject {
    var state: PlayerEngineState { get }
    /// The Metal layer the video is drawn into. Add it to a view on the main thread.
    var videoLayer: CALayer { get }
    var onEvent: ((PlayerEngineEvent) -> Void)? { get set }

    func start(_ config: PlayerEngineConfig)
    func load(_ options: PlayerLoadOptions)
    /// Grow the cache from its startup size to the steady-state profile.
    func applySteadyBuffer()
    func setPaused(_ paused: Bool)
    func seek(to seconds: Double, exact: Bool)
    func seek(by seconds: Double, exact: Bool)
    func setSpeed(_ speed: Double)
    func setVolume(_ volume: Double)
    func setMuted(_ muted: Bool)
    func selectAudio(_ id: Int?)
    func selectSubtitle(_ id: Int?)
    func selectSecondarySubtitle(_ id: Int?)
    func addSubtitle(url: String, title: String?, lang: String?, select: Bool)
    /// Stops drawing subtitles while their text is still reported (Subling draws its own line).
    func setSubtitlesHidden(_ hidden: Bool)
    /// Jumps to the previous (-1) or next (1) subtitle line.
    func stepSubtitle(_ direction: Int)
    func setSubtitleDelay(_ seconds: Double)
    func setAudioDelay(_ seconds: Double)
    /// `styledTrack` is true while an ASS subtitle is selected, which keeps its authored placement unless overridden.
    func applySubtitleStyle(_ style: PlayerSubtitleStyle, styledTrack: Bool)
    func setAspect(_ mode: PlayerAspectMode)
    func setDeinterlace(_ on: Bool)
    /// Repeat the stretch between `a` and `b` (seconds). mpv loops only once both are set; nil clears a point.
    func setABLoop(a: Double?, b: Double?)
    /// Drop the video output while the app is in the background, and bring it back afterwards.
    func setVideoSuspended(_ suspended: Bool)
    /// Write the stream being read to `path` as it arrives (live recording); nil stops. See MPVEngine+Recording.swift.
    func setStreamRecord(_ path: String?)
    /// Stop playback and free libmpv. Safe to call more than once; the engine is unusable afterwards.
    func shutdown()
}

enum PlayerEngineFactory {
    /// The libmpv engine, or nil in a build without MPVKit.
    static func make() -> PlayerEngine? {
        #if canImport(Libmpv)
        return MPVEngine()
        #else
        return nil
        #endif
    }
}

/// CAMetalLayer that ignores MoltenVK's transient 1×1 drawable size, which otherwise causes flicker
/// and can leave the picture stuck at one pixel (mpv-player/mpv#13651).
final class PlayerMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue }
        }
    }
}
