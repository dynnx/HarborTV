import Foundation

/// What the TV answers after the phone asked for something. Shown on the phone and on the TV panel.
struct PhoneLinkResult: Equatable, Sendable {
    let ok: Bool
    /// One short sentence for the viewer ("Installed Torrentio", "That link did not return a manifest").
    let message: String
    /// Optional name of the thing that was added (addon name, playlist name).
    var title: String? = nil
    /// Optional https artwork for it (addon logo).
    var imageURL: String? = nil

    static func success(_ message: String, title: String? = nil, imageURL: String? = nil) -> PhoneLinkResult {
        PhoneLinkResult(ok: true, message: message, title: title, imageURL: imageURL)
    }
    static func failure(_ message: String) -> PhoneLinkResult {
        PhoneLinkResult(ok: false, message: message)
    }

    var json: [String: Any] {
        var out: [String: Any] = ["ok": ok, "message": message]
        if let title { out["title"] = title }
        if let imageURL { out["image"] = imageURL }
        return out
    }
}

/// A Live TV playlist typed on the phone.
struct PhoneLinkPlaylist: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case m3u(url: String, epgURL: String?)
        case xtream(server: String, username: String, password: String)
    }
    let name: String
    let source: Source
}

/// The API keys the phone page offers. `id` is the `name` passed to `PhoneLinkHandlers.setKey`.
enum PhoneLinkKey: String, CaseIterable, Sendable {
    case tmdb, rpdb, omdb, fanart, mdblist
    case realDebrid = "realdebrid", torBox = "torbox", allDebrid = "alldebrid", premiumize, debridLink = "debridlink"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tmdb: return "TMDB"
        case .rpdb: return "RPDB"
        case .omdb: return "OMDb"
        case .fanart: return "Fanart.tv"
        case .mdblist: return "MDBList"
        case .realDebrid: return "Real-Debrid"
        case .torBox: return "TorBox"
        case .allDebrid: return "AllDebrid"
        case .premiumize: return "Premiumize"
        case .debridLink: return "Debrid-Link"
        }
    }

    var hint: String {
        switch self {
        case .tmdb: return "Artwork, cast, trailers and discovery"
        case .rpdb: return "Posters with ratings on them"
        case .omdb: return "Rotten Tomatoes and Metacritic scores"
        case .fanart: return "Logos and extra artwork"
        case .mdblist: return "Ratings from many sites"
        case .realDebrid, .torBox, .allDebrid, .premiumize, .debridLink: return "Debrid API key"
        }
    }

    var isDebrid: Bool {
        switch self {
        case .realDebrid, .torBox, .allDebrid, .premiumize, .debridLink: return true
        default: return false
        }
    }
}

/// The hooks the app wires at launch so the phone link can act without knowing the stores behind them.
/// Each runs on the main actor and returns the sentence shown to the viewer.
@MainActor
enum PhoneLinkHandlers {
    private static let unavailable = PhoneLinkResult.failure("This is not available on this TV yet.")

    /// A manifest, configure-page or stremio:// link to install.
    static var installAddon: @MainActor (String) async -> PhoneLinkResult = { _ in unavailable }
    /// A link to an extension or a video site, or to a list of them.
    static var installMangaExtension: @MainActor (String) async -> PhoneLinkResult = { _ in unavailable }
    /// `name` is a `PhoneLinkKey.id`; an empty value clears the key.
    static var setKey: @MainActor (_ name: String, _ value: String) async -> PhoneLinkResult = { _, _ in unavailable }
    static var addPlaylist: @MainActor (PhoneLinkPlaylist) async -> PhoneLinkResult = { _ in unavailable }
}

/// A TV text field waiting for the phone to type into it.
struct PhoneLinkTextRequest: Equatable, Sendable {
    let id: String
    let prompt: String
    let isSecure: Bool
}
