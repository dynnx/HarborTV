import Foundation

extension SettingKey where Value == String {
    /// The viewer's public Letterboxd name. Empty means the lists are not shown.
    static let letterboxdName = SettingKey("letterboxd.username", default: "")
}

/// A person's public Letterboxd lists, read through Stremboxd as on the Mac. No password: only what the profile shows everyone.
enum Letterboxd {
    static let pageSize = 100
    private static let base = "https://api.stremboxd.com"

    enum List: String, CaseIterable, Identifiable {
        case watchlist = "letterboxd-watchlist", liked = "letterboxd-liked-films"
        var id: String { rawValue }
        var title: String { self == .watchlist ? "Watchlist" : "Liked films" }
    }

    /// "letterboxd.com/name/" and "@name" are both fine to type.
    static func cleaned(_ text: String) -> String {
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^(https?://)?(www\\.)?letterboxd\\.com/", with: "", options: [.regularExpression, .caseInsensitive])
        let name = path.split(separator: "/").first.map(String.init) ?? ""
        return name.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    private static func address(_ name: String) throws -> String {
        let config: [String: Any] = ["u": name, "c": ["watchlist": true, "popular": false, "top250": false, "likedFilms": true],
                                     "l": [String](), "r": false]
        let data = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
        let segment = data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(base)/\(segment)"
    }

    static func films(_ list: List, name: String, skip: Int = 0) async throws -> [MediaItem] {
        let tail = skip > 0 ? "/skip=\(skip)" : ""
        let answer = try await HTTP.json(JSONValue.self, "\(address(name))/catalog/movie/\(list.rawValue)\(tail).json", ttl: 900, timeout: 25)
        return (answer["metas"]?.array ?? []).compactMap { StremioMetaMapping.item($0, fallbackType: "movie", sourceAddon: nil) }
    }
}
