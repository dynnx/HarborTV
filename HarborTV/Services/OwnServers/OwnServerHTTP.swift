import Foundation

/// Requests to one server the person runs. They go to that server's address and nowhere else: links to other
/// places are refused and redirects that leave it are not followed, so a sign-in can't end up with a stranger.
final class OwnServerHTTP: Sendable {
    let base: URL
    private let guardian: Guardian

    /// Nothing is written to disk: answers and addresses can carry a key.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 25
        c.timeoutIntervalForResource = 1800
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.httpMaximumConnectionsPerHost = 6
        c.httpAdditionalHeaders = ["User-Agent": HTTP.userAgent]
        return URLSession(configuration: c)
    }()

    /// `login` answers servers that ask for a name and password their own way (digest) instead of taking them in a header.
    init(base: URL, login: URLCredential? = nil) {
        self.base = base
        guardian = Guardian(base: base, login: login)
    }

    // MARK: Addresses

    /// `path` starts with a slash and is added to the server's address, unless it already holds its sub-path.
    func url(_ path: String, _ query: [(String, String)] = []) -> URL? {
        var parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let root = base.path == "/" ? "" : base.path
        if !root.isEmpty, parts[0] != root, !parts[0].hasPrefix(root + "/") { parts[0] = root + parts[0] }
        var text = origin(of: base) + parts[0]
        var pairs = query.map { "\(Self.encode($0.0))=\(Self.encode($0.1))" }
        if parts.count > 1, !parts[1].isEmpty { pairs.insert(parts[1], at: 0) }
        if !pairs.isEmpty { text += "?" + pairs.joined(separator: "&") }
        return URL(string: text)
    }

    static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private func origin(of url: URL) -> String { Self.origin(url) }

    static func origin(_ url: URL) -> String {
        let scheme = (url.scheme ?? "http").lowercased(), host = (url.host ?? "").lowercased()
        let bracketed = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let port = url.port.flatMap { $0 == (scheme == "https" ? 443 : 80) ? nil : $0 }
        return "\(scheme)://\(bracketed)\(port.map { ":\($0)" } ?? "")"
    }

    /// The address as it may be asked for, or nil when it is somewhere else. A server behind a proxy often writes
    /// http links for its own https address; those are put right.
    func own(_ url: URL) -> URL? { guardian.own(url) }

    // MARK: Requests

    enum Body { case none, json([String: Any]), text(String, type: String) }

    func send(_ url: URL?, method: String = "GET", headers: [String: String] = [:], body: Body = .none,
              timeout: TimeInterval? = nil) async throws -> (data: Data, http: HTTPURLResponse) {
        guard let url else { throw OwnServerError.address }
        guard let url = own(url) else { throw OwnServerError.elsewhere }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        switch body {
        case .none: break
        case .json(let object):
            req.httpBody = try JSONSerialization.data(withJSONObject: object)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .text(let text, let type):
            req.httpBody = Data(text.utf8)
            req.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        if let timeout { req.timeoutInterval = timeout }
        do {
            let (data, response) = try await Self.session.data(for: req, delegate: guardian)
            guard let http = response as? HTTPURLResponse else { throw OwnServerError.odd }
            // A redirect that was not followed comes back as itself.
            if (300..<400).contains(http.statusCode), http.statusCode != 304 { throw OwnServerError.elsewhere }
            return (data, http)
        } catch { throw Self.plain(error) }
    }

    func json(_ url: URL?, method: String = "GET", headers: [String: String] = [:], body: Body = .none) async throws -> Any {
        let (data, http) = try await send(url, method: method, headers: headers, body: body)
        guard (200..<300).contains(http.statusCode) else { throw OwnServerError.status(http.statusCode) }
        if data.isEmpty { return [String: Any]() }
        guard let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { throw OwnServerError.odd }
        return json
    }

    /// Saves a file. `limit` is in bytes.
    func download(_ url: URL?, headers: [String: String], to file: URL, limit: Int64 = 2 << 30) async throws {
        guard let url, let url = own(url) else { throw OwnServerError.elsewhere }
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.timeoutInterval = 120
        do {
            let (temp, response) = try await Self.session.download(for: req, delegate: guardian)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard let http = response as? HTTPURLResponse else { throw OwnServerError.odd }
            if (300..<400).contains(http.statusCode) { throw OwnServerError.elsewhere }
            guard (200..<300).contains(http.statusCode) else { throw OwnServerError.status(http.statusCode) }
            let size = (try? FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? Int64) ?? 0
            guard size > 0 else { throw OwnServerError.odd }
            guard size <= limit else { throw OwnServerError(kind: .unsupported, message: "This file is too big to open here.") }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: temp, to: file)
        } catch { throw Self.plain(error) }
    }

    /// Errors in plain words, and never with an address in them.
    static func plain(_ error: Error) -> Error {
        if error is OwnServerError || error is CancellationError { return error }
        guard let e = error as? URLError else { return OwnServerError.odd }
        switch e.code {
        case .cancelled: return CancellationError()
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .secureConnectionFailed, .clientCertificateRejected: return OwnServerError.certificate
        case .notConnectedToInternet: return OwnServerError(kind: .unreachable, message: "This Apple TV isn't connected to a network.")
        case .badServerResponse, .cannotParseResponse: return OwnServerError.odd
        default: return OwnServerError.unreachable
        }
    }

    static func basic(_ user: String, _ password: String) -> String { "Basic " + Data("\(user):\(password)".utf8).base64EncodedString() }

    /// Keeps a request on the server it was meant for.
    private final class Guardian: NSObject, URLSessionTaskDelegate, Sendable {
        private let base: URL
        private let login: URLCredential?
        init(base: URL, login: URLCredential?) { self.base = base; self.login = login }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let space = challenge.protectionSpace
            guard let login, [NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodHTTPBasic].contains(space.authenticationMethod),
                  space.host.lowercased() == base.host?.lowercased(), challenge.previousFailureCount == 0 else { return completionHandler(.performDefaultHandling, nil) }
            completionHandler(.useCredential, login)
        }

        func own(_ url: URL) -> URL? {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.user == nil, url.password == nil,
                  let host = url.host?.lowercased(), host == base.host?.lowercased() else { return nil }
            if OwnServerHTTP.origin(url) == OwnServerHTTP.origin(base) { return url }
            // "http://books.example" written by a server reached at "https://books.example".
            guard url.port == nil || url.port == base.port, scheme == "http", base.scheme?.lowercased() == "https",
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            parts.scheme = "https"
            parts.port = base.port
            return parts.url
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let target = request.url.flatMap(own) else { return completionHandler(nil) }
            var next = request
            next.url = target
            // The system drops this on a redirect; here it stays with the same server.
            if let auth = task.originalRequest?.value(forHTTPHeaderField: "Authorization") { next.setValue(auth, forHTTPHeaderField: "Authorization") }
            completionHandler(next)
        }
    }
}

/// Turns what somebody typed into the addresses worth trying.
enum OwnServerAddress {
    struct Parsed: Equatable { var candidates: [URL]; var user: String?; var password: String? }

    static func parse(_ raw: String, kind: OwnServerKind) -> Parsed? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        let typed = text.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil
        if !typed, text.contains("://") { return nil }
        guard var parts = URLComponents(string: typed ? text : "http://" + text), let host = parts.host, !host.isEmpty else { return nil }
        let user = parts.user?.nilIfEmpty, password = parts.password
        parts.user = nil; parts.password = nil; parts.fragment = nil
        if kind != .opds {
            parts.query = nil
            // Addresses copied from the browser end in a page of the server's own site.
            var path = parts.path
            for mark in ["/api", "/opds", "/login", "/libraries", "/library", "/home", "/dashboard", "/settings", "/preferences", "/config", "/series"] {
                if let r = path.range(of: mark + "(/.*)?$", options: .regularExpression) { path = String(path[..<r.lowerBound]) }
            }
            while path.hasSuffix("/") { path.removeLast() }
            parts.path = path
        }
        var out: [URL] = []
        func add(_ scheme: String, _ port: Int?) {
            var p = parts
            p.scheme = scheme; p.port = port
            if let url = p.url, !out.contains(url) { out.append(url) }
        }
        if typed {
            let scheme = parts.scheme?.lowercased() ?? "http"
            add(scheme, parts.port)
            if parts.port == nil, let port = kind.defaultPort { add(scheme, port) }
        } else {
            // Over the internet a sign-in only travels unencrypted when "http://" was typed.
            let order = isLocal(host) ? ["http", "https"] : ["https"]
            if isLocal(host), parts.port == nil, let port = kind.defaultPort { add("http", port) }
            for scheme in order { add(scheme, parts.port) }
        }
        return Parsed(candidates: out, user: user, password: password)
    }

    /// Home networks, where plain http is normal.
    static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h.contains(":") { return h == "::1" || h.hasPrefix("fe80") || h.hasPrefix("fc") || h.hasPrefix("fd") }
        if !h.contains(".") || [".local", ".lan", ".home", ".internal", ".home.arpa"].contains(where: h.hasSuffix) { return true }
        let n = h.split(separator: ".").map { Int($0) }
        guard n.count == 4, let a = n[0], let b = n[1], n[2] != nil, n[3] != nil else { return false }
        return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b)) || (a == 100 && (64...127).contains(b))
    }
}

/// Covers and pages on own servers are kept as "own://<server>/<path>", so neither the address nor a key is saved with a title.
enum OwnServerImage {
    static let scheme = "own"

    static func url(_ serverId: String, _ path: String) -> String { "\(scheme)://\(serverId)/\(encode(path))" }

    static func parse(_ url: URL) -> (serverId: String, path: String)? {
        guard url.scheme == scheme, let host = url.host, let path = decode(url.lastPathComponent) else { return nil }
        return (host, path)
    }

    static func encode(_ s: String) -> String { encode(Data(s.utf8)) }
    static func encode(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func decode(_ s: String) -> String? { data(s).flatMap { String(data: $0, encoding: .utf8) } }
    static func data(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }
}

/// Anything that can fetch a file or picture from its own server by path.
protocol OwnServerFiles: Sendable {
    /// The bytes behind a path that `OwnServerImage` carries.
    func file(_ path: String) async throws -> Data
}
