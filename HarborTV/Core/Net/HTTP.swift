import Foundation
import CryptoKit

/// Harbor's one outbound HTTP path (the tvOS counterpart of `safeFetch`).
/// GET responses can be cached on disk with a time-to-live; a stale copy is served when the network fails.
enum HTTP {
    enum Failure: LocalizedError {
        case badURL(String)
        case status(Int, String)
        case decoding(String)

        var errorDescription: String? {
            switch self {
            case .badURL(let s): return "Bad URL: \(s)"
            case .status(let code, let host): return "\(host) answered \(code)"
            case .decoding(let what): return "Unexpected response (\(what))"
            }
        }
        var statusCode: Int? { if case .status(let c, _) = self { return c } else { return nil } }
    }

    static let userAgent = "Harbor/1.0.4 (tvOS)"

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        return URLSession(configuration: config)
    }()

    private static let decoder: JSONDecoder = JSONDecoder()

    // MARK: Requests

    /// GET `url`. With `ttl` > 0 a cached copy younger than `ttl` seconds is returned without touching the network.
    static func data(_ url: URL, headers: [String: String] = [:], ttl: TimeInterval = 0, timeout: TimeInterval? = nil) async throws -> Data {
        let key = cacheKey(url, headers)
        if ttl > 0, let hit = DiskCache.http.read(key, maxAge: ttl) { return hit }
        var request = URLRequest(url: url)
        if let timeout { request.timeoutInterval = timeout }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, response) = try await session.data(for: request)
            try check(response, url)
            if ttl > 0 { DiskCache.http.write(key, data) }
            return data
        } catch {
            if ttl > 0, !(error is CancellationError), (error as? URLError)?.code != .cancelled,
               let stale = DiskCache.http.read(key, maxAge: .infinity) { return stale }
            throw error
        }
    }

    static func data(_ urlString: String, headers: [String: String] = [:], ttl: TimeInterval = 0, timeout: TimeInterval? = nil) async throws -> Data {
        guard let url = URL(string: urlString) else { throw Failure.badURL(urlString) }
        return try await data(url, headers: headers, ttl: ttl, timeout: timeout)
    }

    /// GET and decode JSON.
    static func json<T: Decodable>(_ type: T.Type = T.self, _ urlString: String, headers: [String: String] = [:], ttl: TimeInterval = 0, timeout: TimeInterval? = nil) async throws -> T {
        let data = try await data(urlString, headers: headers, ttl: ttl, timeout: timeout)
        return try decode(type, data, urlString)
    }

    static func text(_ urlString: String, headers: [String: String] = [:], ttl: TimeInterval = 0, timeout: TimeInterval? = nil) async throws -> String {
        let data = try await data(urlString, headers: headers, ttl: ttl, timeout: timeout)
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    /// Send a body (POST by default). `json` is encoded as the body when given; `form` is sent url-encoded.
    static func send(_ urlString: String, method: String = "POST", headers: [String: String] = [:],
                     json: Encodable? = nil, form: [String: String]? = nil, body: Data? = nil,
                     timeout: TimeInterval? = nil) async throws -> Data {
        guard let url = URL(string: urlString) else { throw Failure.badURL(urlString) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        if let json {
            request.httpBody = try JSONEncoder().encode(AnyEncodable(json))
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let form {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            request.httpBody = form.map { "\($0.key.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
                .joined(separator: "&").data(using: .utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else if let body {
            request.httpBody = body
        }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: request)
        try check(response, url)
        return data
    }

    /// Send a body and decode the JSON answer.
    static func sendJSON<T: Decodable>(_ type: T.Type = T.self, _ urlString: String, method: String = "POST",
                                       headers: [String: String] = [:], json: Encodable? = nil,
                                       form: [String: String]? = nil, timeout: TimeInterval? = nil) async throws -> T {
        let data = try await send(urlString, method: method, headers: headers, json: json, form: form, timeout: timeout)
        return try decode(type, data, urlString)
    }

    // MARK: Internals

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data, _ what: String = "") throws -> T {
        do { return try decoder.decode(type, from: data) }
        catch { throw Failure.decoding("\(URL(string: what)?.host ?? what): \(error)") }
    }

    private static func check(_ response: URLResponse, _ url: URL) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else { throw Failure.status(http.statusCode, url.host ?? "server") }
    }

    private static func cacheKey(_ url: URL, _ headers: [String: String]) -> String {
        var raw = url.absoluteString
        if let auth = headers["Authorization"] { raw += "|" + auth }
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ value: Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

/// A folder of files under Caches. tvOS may purge it under storage pressure, so nothing here is the only copy of anything precious.
final class DiskCache: @unchecked Sendable {
    static let http = DiskCache(name: "http")
    /// Feature data: playlists, EPG, library mirrors, computed rows.
    static let data = DiskCache(name: "data")

    let directory: URL

    init(name: String) {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("harbor-\(name)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func file(_ key: String) -> URL {
        let safe = key.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return directory.appendingPathComponent(safe)
    }

    func read(_ key: String, maxAge: TimeInterval = .infinity) -> Data? {
        let url = file(key)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date else { return nil }
        if maxAge != .infinity, Date().timeIntervalSince(modified) > maxAge { return nil }
        return try? Data(contentsOf: url)
    }

    func write(_ key: String, _ data: Data) {
        try? data.write(to: file(key), options: .atomic)
    }

    func remove(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }

    func load<T: Decodable>(_ type: T.Type = T.self, _ key: String, maxAge: TimeInterval = .infinity) -> T? {
        guard let data = read(key, maxAge: maxAge) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func save<T: Encodable>(_ key: String, _ value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        write(key, data)
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func removeAll(except keep: (String) -> Bool) {
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where !keep(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    var sizeInBytes: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
