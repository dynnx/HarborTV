import Foundation
import Network
import Observation

// Moves what plays here to Harbor on another device at home. Same file in Harbor for iOS (Harbor/Core/Remote) and HarborTV
// (HarborTV/Services/Remote); keep the two in step. What differs is in HarborCastHost, next to it.
//
// It uses the link the iPhone remote uses: `_harbor-link._tcp`, /remote/v1, a four digit code once, then a token.

/// Harbor on another device, as found on the network.
struct HarborPeer: Identifiable, Equatable {
    var id: String
    var name: String
    /// "googletv", "mac" or "iphone"; an Apple TV was first and says nothing.
    var kind: String?
    var endpoint: NWEndpoint

    var brand: String {
        switch kind {
        case "googletv": "Google TV"
        case "mac": "Computer"
        case "iphone": "iPhone"
        default: "Apple TV"
        }
    }
    var symbol: String {
        switch kind {
        case "googletv": "tv"
        case "mac": "desktopcomputer"
        case "iphone": "iphone"
        default: "appletv"
        }
    }
}

/// What the other Harbor is told to play. Never an address, a source or a login: it looks the title up itself.
struct HarborCastTitle: Equatable {
    var type: String
    var id: String
    var name: String
    var poster: String?
    var videoId: String?
    var position: Double = 0

    /// Nil when another Harbor couldn't look the title up, as with a file or one addon's own id.
    init?(type: String, ids: [String?], name: String, poster: String?, season: Int?, episode: Int?, position: Double) {
        guard let id = ids.compactMap({ $0 }).first(where: Self.isKnown) else { return nil }
        let isAnime = Self.animePrefixes.contains { id.hasPrefix($0) }
        if episode == nil, !isAnime, type != "movie" { return nil }
        self.id = id
        self.name = name
        self.type = isAnime ? "anime" : episode == nil ? "movie" : "series"
        self.poster = Self.publicPicture(poster)
        videoId = episode.map { isAnime ? "\(id):\($0)" : "\(id):\(season ?? 1):\($0)" }
        self.position = position.isFinite ? max(0, position.rounded(.down)) : 0
    }

    private static let animePrefixes = ["kitsu:", "mal:", "anilist:", "anidb:"]

    private static func isKnown(_ id: String) -> Bool {
        id.range(of: #"^(tt\d+|tmdb:((movie|tv|series):)?\d+|(kitsu|mal|anilist|anidb):\d+)$"#, options: .regularExpression) != nil
    }

    private static let pictureHosts: Set<String> = [
        "image.tmdb.org", "images.metahub.space", "episodes.metahub.space", "live.metahub.space", "cdn.myanimelist.net",
        "s4.anilist.co", "media.kitsu.app", "media.kitsu.io", "artworks.thetvdb.com", "assets.fanart.tv", "i.ytimg.com",
    ]

    /// Rated posters and media servers put a key in the address, so only a plain one from a well-known host goes along.
    static func publicPicture(_ text: String?) -> String? {
        guard let text, var parts = URLComponents(string: text), parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host?.lowercased(), pictureHosts.contains(host) else { return nil }
        parts.scheme = "https"
        parts.query = nil
        parts.fragment = nil
        return parts.string
    }

    var body: [String: Any] {
        var out: [String: Any] = ["type": type, "id": id, "name": name]
        if let poster { out["poster"] = poster }
        if let videoId { out["videoId"] = videoId }
        if position > 0 { out["position"] = position }
        return out
    }
}

@Observable
@MainActor
final class HarborCast {
    static let shared = HarborCast()

    enum Stage: Equatable {
        case list
        case contacting(HarborPeer), code(HarborPeer), checking(HarborPeer), sending(HarborPeer)

        var peer: HarborPeer? {
            switch self {
            case .list: nil
            case .contacting(let peer), .code(let peer), .checking(let peer), .sending(let peer): peer
            }
        }
        var isBusy: Bool {
            switch self {
            case .list, .code: false
            default: true
            }
        }
    }

    /// The player that gives the title away.
    struct Job {
        /// Asked when it is sent, so the position is the one of that moment.
        var title: () -> HarborCastTitle?
        var pause: () -> Void
        var resume: () -> Void
        /// It plays over there now, so it ends here.
        var sent: (HarborPeer) -> Void
    }

    private(set) var peers: [HarborPeer] = []
    /// True for the first seconds of a search, before "nothing found" would be fair.
    private(set) var looking = false
    private(set) var stage = Stage.list
    var problem: String?

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var lookingTask: Task<Void, Never>?
    @ObservationIgnored private var job: Job?
    @ObservationIgnored private var address: (host: String, port: Int)?
    @ObservationIgnored private var turn = 0

    private init() {}

    // MARK: Finding

    /// From the list's `onAppear`.
    func begin() {
        stage = .list
        problem = nil
        turn += 1
        guard browser == nil else { return }
        looking = true
        lookingTask?.cancel()
        lookingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.looking = false
        }
        HarborCastHost.willUseNetwork()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_harbor-link._tcp", domain: nil), using: .tcp)
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .waiting, .failed:
                    self.looking = false
                    self.problem = HarborCastHost.blockedText
                    if case .failed = state { browser.cancel(); self.browser = nil }
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.take(results) }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    /// From the list's `onDisappear`. A title on its way still arrives.
    func end() {
        browser?.cancel()
        browser = nil
        lookingTask?.cancel()
        looking = false
        peers = []
        if !stage.isBusy { back() }
    }

    private func take(_ results: Set<NWBrowser.Result>) {
        let own = HarborCastHost.deviceID
        var seen = Set<String>()
        peers = results.compactMap { result -> HarborPeer? in
            guard case .service(let service, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                  let id = record["id"], !id.isEmpty, id != own, seen.insert(id).inserted else { return nil }
            return HarborPeer(id: id, name: String((record["name"] ?? service).prefix(60)), kind: record["kind"], endpoint: result.endpoint)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func isPaired(_ peer: HarborPeer) -> Bool { HarborCastHost.token(for: peer.id) != nil }

    // MARK: Sending

    func pick(_ peer: HarborPeer, _ job: Job) {
        guard !stage.isBusy else { return }
        self.job = job
        problem = nil
        turn += 1
        let turn = turn
        stage = .contacting(peer)
        Task {
            guard let found = await Self.resolve(peer.endpoint) else { return fail(peer, .off, turn) }
            guard turn == self.turn else { return }
            address = found
            if let token = HarborCastHost.token(for: peer.id) { await send(peer, token, turn) } else { await askCode(peer, nil, turn) }
        }
    }

    func submit(code: String) {
        guard case .code(let peer) = stage, let address else { return }
        problem = nil
        turn += 1
        let turn = turn
        stage = .checking(peer)
        Task {
            var body: [String: Any] = ["deviceId": HarborCastHost.deviceID, "code": code]
            body["key"] = HarborCastHost.key(for: peer)
            let answer = await Self.post(address, "/pair/finish", body)
            // The other one knows this device now, so its token is worth keeping even if the list was closed.
            if answer.problem == nil, let token = answer.body["token"] as? String, !token.isEmpty {
                HarborCastHost.keep(token, for: peer, host: address.host, port: address.port, key: answer.body["key"] as? String)
                guard turn == self.turn else { return }
                return await send(peer, token, turn)
            }
            fail(peer, answer.problem ?? .off, turn)
        }
    }

    /// Back to the list.
    func back() {
        turn += 1
        stage = .list
        problem = nil
        job = nil
    }

    private func askCode(_ peer: HarborPeer, _ why: String?, _ turn: Int) async {
        guard let address else { return }
        let answer = await Self.post(address, "/pair/start", ["deviceId": HarborCastHost.deviceID, "deviceName": HarborCastHost.deviceName])
        guard turn == self.turn else { return }
        if let found = answer.problem { return fail(peer, found, turn) }
        stage = .code(peer)
        problem = why
    }

    private func send(_ peer: HarborPeer, _ token: String, _ turn: Int) async {
        guard let address, let job else { return }
        guard let title = job.title() else { return fail(peer, .told("“\(peer.name)” can't look this title up."), turn) }
        stage = .sending(peer)
        job.pause()
        let answer = await Self.post(address, "/open", title.body, token: token)
        guard turn == self.turn else { return }
        guard let found = answer.problem else {
            self.job = nil
            stage = .list
            return job.sent(peer)
        }
        job.resume()
        if found == .pair {
            // Forgotten over there.
            HarborCastHost.forget(peer.id)
            stage = .contacting(peer)
            return await askCode(peer, found.text(peer.name), turn)
        }
        fail(peer, found, turn)
    }

    private func fail(_ peer: HarborPeer, _ found: Problem, _ turn: Int) {
        guard turn == self.turn else { return }
        stage = found == .wrongCode ? .code(peer) : .list
        problem = found.text(peer.name)
    }

    // MARK: The calls

    enum Problem: Equatable {
        case off, pair, wrongCode, expired, busy, slowDown
        case told(String)

        func text(_ name: String) -> String {
            switch self {
            case .off: "\(name) isn't answering. Check that Harbor is open there."
            case .pair: "\(name) asks for a new code."
            case .wrongCode: "That code doesn't match."
            case .expired: "That code ran out. Choose \(name) again for a new one."
            case .busy: "Another device is being paired with \(name) right now. Try again in a moment."
            case .slowDown: "Too many tries. Wait a moment, then try again."
            case .told(let message): message
            }
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    /// A Harbor never redirects; following one would carry the token somewhere else.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private static func post(_ to: (host: String, port: Int), _ path: String, _ body: [String: Any],
                             token: String? = nil) async -> (body: [String: Any], problem: Problem?) {
        guard let url = URL(string: "http://\(to.host):\(to.port)/remote/v1\(path)"),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return ([:], .off) }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = data
        guard let (reply, response) = try? await session.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else {
            return ([:], .off)
        }
        let answer = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
        if (200..<300).contains(status) { return (answer, nil) }
        switch answer["error"] as? String {
        case "wrong-code": return (answer, .wrongCode)
        case "expired": return (answer, .expired)
        case "busy": return (answer, .busy)
        case "slow-down": return (answer, .slowDown)
        default: break
        }
        if status == 401 { return (answer, .pair) }
        let message = (answer["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200) ?? ""
        return (answer, message.isEmpty ? .off : .told(String(message)))
    }

    /// Opens a connection just to learn which address and port a Bonjour service lives at.
    private static func resolve(_ endpoint: NWEndpoint) async -> (host: String, port: Int)? {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let connection = NWConnection(to: endpoint, using: parameters)
        return await withCheckedContinuation { continuation in
            var done = false
            func finish(_ value: (host: String, port: Int)?) {
                guard !done else { return }
                done = true
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(.ipv4(let address), let port)? = connection.currentPath?.remoteEndpoint {
                        finish((address.rawValue.map(String.init).joined(separator: "."), Int(port.rawValue)))
                    } else { finish(nil) }
                case .failed, .cancelled: finish(nil)
                default: break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(nil) }
        }
    }
}
