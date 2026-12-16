import Foundation

// MARK: - Parsed facts

enum StreamResolution: String, Codable, Hashable, CaseIterable, Sendable {
    case uhd = "4K", p1080 = "1080p", p720 = "720p", p480 = "480p", sd = "SD"
    /// Higher is sharper.
    var rank: Int {
        switch self { case .uhd: return 4; case .p1080: return 3; case .p720: return 2; case .p480: return 1; case .sd: return 0 }
    }
}

enum StreamHDR: String, Codable, Hashable, CaseIterable, Sendable {
    case hdr10 = "HDR10", hdr10Plus = "HDR10+", dolbyVision = "DV", dolbyVisionHDR10 = "DV+HDR10", hlg = "HLG"
    var isDolbyVision: Bool { self == .dolbyVision || self == .dolbyVisionHDR10 }
    /// The label upstream shows on a stream row.
    var displayName: String { isDolbyVision ? "Dolby Vision" : rawValue }
}

enum StreamVideoCodec: String, Codable, Hashable, CaseIterable, Sendable {
    case hevc = "HEVC", avc = "AVC", av1 = "AV1", vp9 = "VP9", mpeg2 = "MPEG2", other = "Other"
}

enum StreamAudioCodec: String, Codable, Hashable, CaseIterable, Sendable {
    case atmos = "Atmos", trueHD = "TrueHD", dtsHDMA = "DTS-HD MA", dts = "DTS", ddPlus = "DD+", ac3 = "AC3"
    case aac = "AAC", opus = "Opus", flac = "FLAC", other = "Other"
}

enum StreamSourceKind: String, Codable, Hashable, CaseIterable, Sendable {
    case bluRay = "BluRay", remux = "REMUX", webDL = "WEB-DL", webRip = "WEBRip", bdRip = "BDRip", hdRip = "HDRip"
    case dvdRip = "DVDRip", hdtv = "HDTV", cam = "CAM", ts = "TS", hdts = "HDTS", tc = "TC", scr = "SCR", other = "Other"
    /// Recorded in a cinema.
    var isTheater: Bool { self == .cam || self == .ts || self == .hdts || self == .tc }
}

enum StreamContainer: String, Codable, Hashable, Sendable {
    case mkv, mp4, m4v, avi, webm, mov, ts, wmv
}

/// Quality groups shown as a strip in the stream picker, best first.
enum StreamTier: String, Codable, Hashable, CaseIterable, Sendable {
    case uhdDV = "4K_DV", uhdHDR = "4K_HDR", uhd = "4K", p1080HDR = "1080p_HDR", p1080 = "1080p", p720 = "720p", sd = "SD"
    /// Cinema recordings and screeners, whatever resolution they claim.
    case rough = "ROUGH"

    var label: String {
        switch self {
        case .uhdDV: return "4K DV"
        case .uhdHDR: return "4K HDR"
        case .uhd: return "4K"
        case .p1080HDR: return "1080p HDR"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .sd: return "SD"
        case .rough: return "CAM"
        }
    }
    var order: Int { StreamTier.allCases.firstIndex(of: self) ?? 0 }
}

/// The debrid services Harbor resolves torrents through. Raw values are upstream's slugs.
enum DebridService: String, Codable, Hashable, CaseIterable, Identifiable, Sendable {
    case realDebrid = "rd", torBox = "tb", allDebrid = "ad", premiumize = "pm", debridLink = "dl"
    var id: String { rawValue }
    var name: String {
        switch self {
        case .realDebrid: return "Real-Debrid"
        case .torBox: return "TorBox"
        case .allDebrid: return "AllDebrid"
        case .premiumize: return "Premiumize"
        case .debridLink: return "Debrid-Link"
        }
    }
    /// The tag addons print for a cached torrent: "RD+".
    var cachedTag: String { rawValue.uppercased() + "+" }
}

struct StreamAudioInfo: Codable, Hashable, Sendable {
    var codec: StreamAudioCodec = .other
    /// Speaker count: 2, 6 (5.1), 7 (6.1), 8 (7.1).
    var channels: Int = 2
    var bitDepth: Int?
    /// The format Atmos travels in (TrueHD or Dolby Digital Plus), when the text names it.
    var carrier: StreamAudioCodec?

    var channelLayout: String? {
        switch channels {
        case 8: return "7.1"
        case 7: return "6.1"
        case 6: return "5.1"
        default: return nil
        }
    }
}

/// Everything `StreamParser` reads out of one offer's text.
struct ParsedStreamFacts: Codable, Hashable, Sendable {
    var parsedTitle = ""
    var episodeTitle: String?
    var resolution: StreamResolution = .sd
    var hdr: StreamHDR?
    var videoCodec: StreamVideoCodec = .other
    var source: StreamSourceKind = .other
    var audio = StreamAudioInfo()
    /// English language names ("English", "Spanish (Latin America)"); "Multi" leads when several are present.
    var languages: [String] = []
    /// Bytes.
    var size: Int64?
    var seeders: Int?
    /// What the addon's text says about each debrid service: true = cached, false = explicitly not cached.
    var cached: [DebridService: Bool] = [:]
    /// Services whose own API confirmed the torrent is cached.
    var cacheVerified: Set<DebridService> = []
    var container: StreamContainer?
    var releaseGroup: String?
    var releaseGroupNormalized: String?
    var remux = false
    /// "EXTENDED", "IMAX", "DIRECTORS CUT", …
    var edition: String?
    var year: Int?
    var yearRange: [Int]?
    var season: Int?
    var episode: Int?
    var episodeEnd: Int?
    var seasonPack = false
    var discIndex: Int?
    var repackIteration = 0
    var proper = false
    var hardcoded = false
    /// CRC32 from an anime file name, upper case.
    var animeHash: String?
    var scamScore = 0
    /// The line of the offer that looks most like a release name.
    var filenameLine = ""
}

// MARK: - Ranked output

struct StreamScoreReason: Codable, Hashable, Sendable {
    var signal: String
    var delta: Double
}

/// The addon an offer came from.
struct StreamAddonRef: Codable, Hashable, Sendable {
    /// Manifest id.
    var id: String
    var name: String
    var transportUrl: String
    var logo: String?
    /// Position in the user's addon order (or their stream priority list); lower is preferred.
    var priority: Int
    /// The addon ranks its own results (AIOStreams), so its order is kept.
    var ranksOwnResults: Bool = false
}

enum StreamPlayability: Hashable, Sendable {
    case playable
    /// Cannot play on Apple TV; `reason` is ready to show next to the dimmed row.
    case unsupported(reason: String)

    var isPlayable: Bool { if case .playable = self { return true } else { return false } }
    var reason: String? { if case .unsupported(let reason) = self { return reason } else { return nil } }
}

/// One stream after the parse, trust, score and rank stages.
struct RankedStream: Identifiable, Hashable, Sendable {
    /// Stable across re-ranks of the same collection.
    var id: String
    var offer: StreamOffer
    var facts: ParsedStreamFacts
    var score: Double
    var reasons: [StreamScoreReason]
    var tier: StreamTier
    /// "4K · Dolby Vision · REMUX · Atmos 7.1"
    var titleLine: String
    /// "Torrentio · 58.2 GB · HEVC · 412 seeds · RD+"
    var detailLine: String
    var addon: StreamAddonRef
    /// Position in the addon's own answer.
    var addonReturnIndex: Int
    /// Plays instantly: a direct link, or a torrent cached on one of the user's debrid services.
    var isCached: Bool
    var isBestPick = false
    var playability: StreamPlayability = .playable

    var bingeGroup: String? { offer.behaviorHints?.bingeGroup }
    var filename: String? { offer.behaviorHints?.filename?.nilIfEmpty ?? facts.filenameLine.nilIfEmpty }
    var isTorrent: Bool { offer.infoHash != nil && (offer.url ?? "").isEmpty }
    /// The label written into `PlaybackRequest.sourceLabel`: "4K DV · Torrentio · 58.2 GB".
    var sourceLabel: String {
        var parts = [tier.label, addon.name]
        if let size = facts.size { parts.append(StreamFormat.bytes(size)) }
        return parts.joined(separator: " · ")
    }

    static func == (a: RankedStream, b: RankedStream) -> Bool {
        a.id == b.id && a.score == b.score && a.isCached == b.isCached && a.isBestPick == b.isBestPick
            && a.playability == b.playability && a.facts.cacheVerified == b.facts.cacheVerified
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct StreamRejection: Hashable, Sendable {
    var key: String
    var offer: StreamOffer
    var facts: ParsedStreamFacts
    var addonName: String
    /// Upstream's reason code, e.g. "title-mismatch", "episode-mismatch:3-vs-4", "trailer-or-extra", or one for a
    /// setting of the user's ("cam-hidden"). StreamHidden.swift puts them into words.
    var reason: String
    /// The stream as it would have been listed, for the viewer who wants to play it anyway.
    var stream: RankedStream?

    static func == (a: StreamRejection, b: StreamRejection) -> Bool { a.key == b.key && a.reason == b.reason }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

struct StreamAddonStatus: Identifiable, Hashable, Sendable {
    enum State: Hashable, Sendable {
        case loading
        case ok(count: Int)
        case empty
        case failed(StreamAddonFailure)
    }
    /// Transport URL.
    var id: String
    var name: String
    var logo: String?
    var state: State

    var isSettled: Bool { state != .loading }
}

enum StreamAddonFailure: String, Hashable, Sendable {
    case timeout, http, unreachable
    var message: String {
        switch self {
        case .timeout: return "Took too long to answer"
        case .http: return "Answered with an error"
        case .unreachable: return "Couldn't be reached"
        }
    }
}

/// A snapshot of the picker's contents. `StreamCollector` yields a new one each time an addon answers.
struct StreamCollection: Sendable {
    /// Ranked, after the user's stream preferences were applied.
    var streams: [RankedStream] = []
    /// The stream Play starts without asking.
    var best: RankedStream?
    /// The first stream of each tier, in ranked order.
    var byTier: [StreamTier: RankedStream] = [:]
    /// Streams the trust stage dropped, with the reason.
    var rejected: [StreamRejection] = []
    /// Trusted streams left out by the user's preferences (transport mode, language, custom filter).
    var hidden: [StreamRejection] = []
    var hiddenByPreferences: Int { hidden.count }
    /// A preference matched nothing and was ignored so the list is not empty.
    var preferenceFellBack = false
    var addons: [StreamAddonStatus] = []
    /// Every addon has answered and cache checks are done.
    var isComplete = false

    /// Tiers that have at least one stream, best first.
    var tiers: [StreamTier] { StreamTier.allCases.filter { byTier[$0] != nil } }
    var isLoading: Bool { !isComplete }
    var failedAddons: [StreamAddonStatus] { addons.filter { if case .failed = $0.state { return true } else { return false } } }
    func streams(in tier: StreamTier) -> [RankedStream] { streams.filter { $0.tier == tier } }
    func streams(from addonTransportUrl: String) -> [RankedStream] { streams.filter { $0.addon.transportUrl == addonTransportUrl } }
}

enum StreamFormat {
    /// "58.2 GB", "740 MB" (binary units, as upstream).
    static func bytes(_ value: Int64) -> String {
        let gib = Double(value) / 1_073_741_824
        if gib >= 1 { return String(format: gib >= 100 ? "%.0f GB" : "%.1f GB", gib) }
        let mib = Double(value) / 1_048_576
        return String(format: "%.0f MB", mib)
    }
}
