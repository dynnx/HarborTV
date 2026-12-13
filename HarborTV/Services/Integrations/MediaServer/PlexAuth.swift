import Foundation

/// The code the TV shows while the user links at plex.tv/link.
struct PlexLinkCode: Hashable {
    var id: Int
    /// Four characters, typed at `linkURL`.
    var code: String
    var expiresAt: Date
    var linkURL: String { "plex.tv/link" }
}

/// A Plex server the linked account can reach, with the best address found for it.
struct PlexServerCandidate: Hashable, Identifiable {
    var id: String
    var name: String
    var owned: Bool
    var available: Bool
    /// Addresses to try, best first (direct LAN, direct remote, relay).
    var origins: [String]
    var token: String
}

/// plex.tv account linking. Upstream opens app.plex.tv in a browser with a "strong" PIN; a TV has no browser,
/// so this uses Plex's short-code variant of the same endpoint, entered at plex.tv/link.
enum PlexAuth {
    static let origin = "https://plex.tv"

    static func requestCode() async throws -> PlexLinkCode {
        let json = try await MediaServerTransport.request(origin, "/api/v2/pins", method: "POST", headers: PlexClient.headers(token: nil))
        guard let id = json["id"]?.int, let code = json["code"]?.string else { throw HTTP.Failure.decoding("Plex PIN") }
        let expires = IntegrationDates.parse(json["expiresAt"]?.string)
            ?? Date().addingTimeInterval(json["expiresIn"]?.double ?? 5 * 60)
        return PlexLinkCode(id: id, code: code.uppercased(), expiresAt: expires)
    }

    /// The account token once the code has been entered, nil while waiting.
    static func poll(_ code: PlexLinkCode) async throws -> String? {
        let json = try await MediaServerTransport.request(origin, "/api/v2/pins/\(code.id)", headers: PlexClient.headers(token: nil))
        return json["authToken"]?.string?.nilIfEmpty
    }

    /// Servers of the linked account. Each carries its own access token.
    static func servers(accountToken: String) async throws -> [PlexServerCandidate] {
        let json = try await MediaServerTransport.request(origin, "/api/v2/resources?includeHttps=1&includeRelay=1",
                                                          headers: PlexClient.headers(token: accountToken))
        return (json.array ?? []).compactMap { resource in
            guard resource["provides"]?.string?.split(separator: ",").contains("server") == true,
                  let token = resource["accessToken"]?.string?.nilIfEmpty else { return nil }
            // Direct before relay, local before remote.
            let connections = (resource["connections"]?.array ?? []).sorted { a, b in
                let ar = a["relay"]?.bool ?? false, br = b["relay"]?.bool ?? false
                if ar != br { return !ar }
                return (a["local"]?.bool ?? false) && !(b["local"]?.bool ?? false)
            }
            var origins: [String] = []
            for entry in connections {
                if let uri = entry["uri"]?.string?.nilIfEmpty { origins.append(uri) }
                else if let address = entry["address"]?.string, let port = entry["port"]?.int {
                    origins.append("\(entry["protocol"]?.string ?? "http")://\(address):\(port)")
                }
            }
            guard !origins.isEmpty else { return nil }
            let name = resource["name"]?.string ?? "Plex"
            return PlexServerCandidate(id: resource["clientIdentifier"]?.string ?? "\(name):\(origins[0])", name: name,
                                       owned: resource["owned"]?.bool ?? true, available: resource["presence"]?.bool ?? true,
                                       origins: origins, token: token)
        }
    }

    /// The first address of a candidate that answers, with the server's friendly name.
    static func reachableOrigin(_ candidate: PlexServerCandidate) async -> (origin: String, name: String)? {
        for raw in candidate.origins {
            guard let origin = try? MediaServerTransport.normalizeOrigin(raw),
                  let name = try? await PlexClient.serverName(origin: origin, token: candidate.token) else { continue }
            return (origin, name)
        }
        return nil
    }
}
