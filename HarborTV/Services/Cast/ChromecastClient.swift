import Foundation
import Network

// Chromecast without the Google Cast SDK: Bonjour discovery plus the CASTV2 wire protocol, which is a TLS
// socket carrying length-prefixed protobuf `CastMessage`s whose payloads are JSON. Desktop Harbor does the same
// through the `rust_cast` crate (`src-tauri/src/cast.rs`).

// MARK: - Wire format

/// `CastMessage` from Chromium's `cast_channel.proto`, encoded and decoded by hand: seven fields, two wire types.
///
///     1 protocol_version (varint, 0 = CASTV2_1_0)   2 source_id (string)      3 destination_id (string)
///     4 namespace (string)                          5 payload_type (varint, 0 = STRING, 1 = BINARY)
///     6 payload_utf8 (string)                       7 payload_binary (bytes)
struct CastMessage {
    var source: String
    var destination: String
    var namespace: String
    var payload: String

    /// The message with its 4-byte big-endian length prefix, ready for the socket.
    func framed() -> Data {
        var body = Data()
        body.append(0x08); Self.putVarint(0, into: &body)              // protocol_version = CASTV2_1_0
        Self.putString(source, field: 2, into: &body)
        Self.putString(destination, field: 3, into: &body)
        Self.putString(namespace, field: 4, into: &body)
        body.append(0x28); Self.putVarint(0, into: &body)              // payload_type = STRING
        Self.putString(payload, field: 6, into: &body)
        var out = Data()
        let length = UInt32(body.count)
        out.append(contentsOf: [UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)])
        out.append(body)
        return out
    }

    /// Decodes one message body (without the length prefix). Nil when the bytes are not a valid message.
    init?(body: Data) {
        let bytes = [UInt8](body)
        var index = 0
        var source = "", destination = "", namespace = "", payload = ""
        func varint() -> UInt64? {
            var value: UInt64 = 0, shift: UInt64 = 0
            while index < bytes.count, shift < 64 {
                let byte = bytes[index]; index += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while index < bytes.count {
            guard let key = varint() else { return nil }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard varint() != nil else { return nil }
            case 1:
                index += 8
            case 5:
                index += 4
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - index) else { return nil }
                let end = index + Int(length)
                if (2...6).contains(field) {
                    let text = String(decoding: bytes[index..<end], as: UTF8.self)
                    switch field {
                    case 2: source = text
                    case 3: destination = text
                    case 4: namespace = text
                    case 6: payload = text
                    default: break
                    }
                }
                index = end
            default:
                return nil
            }
            guard index <= bytes.count else { return nil }
        }
        self.init(source: source, destination: destination, namespace: namespace, payload: payload)
    }

    init(source: String, destination: String, namespace: String, payload: String) {
        self.source = source
        self.destination = destination
        self.namespace = namespace
        self.payload = payload
    }

    private static func putVarint(_ value: UInt64, into data: inout Data) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        data.append(UInt8(v))
    }

    private static func putString(_ text: String, field: UInt8, into data: inout Data) {
        let utf8 = Data(text.utf8)
        data.append(field << 3 | 2)
        putVarint(UInt64(utf8.count), into: &data)
        data.append(utf8)
    }
}

// MARK: - Session

/// One connection to one Chromecast: connect, launch the receiver app, load a stream and control it.
/// Everything runs on the main queue; the traffic is a handful of small JSON messages a second.
@MainActor
final class ChromecastSession {
    /// Google's Default Media Receiver. Desktop launches its own registered receiver (`120F754D`) for video
    /// because that one is built to play Harbor's converted HLS stream; a direct URL plays in the stock receiver,
    /// which desktop also uses for audio.
    nonisolated static let defaultMediaReceiver = "CC1AD845"

    private enum NS {
        static let connection = "urn:x-cast:com.google.cast.tp.connection"
        static let heartbeat = "urn:x-cast:com.google.cast.tp.heartbeat"
        static let receiver = "urn:x-cast:com.google.cast.receiver"
        static let media = "urn:x-cast:com.google.cast.media"
    }
    private static let sender = "sender-0"
    private static let platform = "receiver-0"

    private let connection: NWConnection
    private var buffer = Data()
    private var nextRequestID = 1
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var heartbeat: Task<Void, Never>?
    private var lastHeard = Date()
    private var applications: [[String: Any]] = []
    private var transportID: String?
    private var sessionID: String?
    private var mediaSessionID: Int?
    private var closed = false

    /// Media status pushed by the receiver, or answering `requestStatus()`.
    var onStatus: ((CastStatus) -> Void)?
    /// The connection or the receiver app went away without `close()` being called. The text says why.
    var onClosed: ((String) -> Void)?

    init(endpoint: NWEndpoint) {
        let tls = NWProtocolTLS.Options()
        // A Chromecast presents a self-signed certificate generated on the device (its real identity is proven by
        // a separate device-auth challenge that senders may skip, as rust_cast's
        // `connect_without_host_verification` does). The certificate is therefore accepted, but only here: this
        // verify block belongs to this one connection's TLS options, and the connection below can only reach a
        // Bonjour-discovered `_googlecast._tcp` service over Wi-Fi or Ethernet. Nothing else in the app, and no
        // URLSession, is affected.
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in complete(true) }, .main)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 8
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.prohibitExpensivePaths = false
        connection = NWConnection(to: endpoint, using: parameters)
    }

    // MARK: Lifecycle

    /// Opens the socket, greets the platform receiver and starts the heartbeat (desktop's `connect_device_once`).
    func connect() async throws {
        // A TLS handshake that never completes would otherwise leave the caller waiting forever.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard let self, self.readyContinuation != nil else { return }
            self.fail(CastError("Couldn't reach the device. Check it's on the same Wi-Fi as this \(CastHere.name)."))
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            readyContinuation = continuation
            connection.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.stateChanged(state) }
            }
            connection.start(queue: .main)
        }
        receive()
        send(NS.connection, to: Self.platform, ["type": "CONNECT", "origin": [String: Any](), "userAgent": "Harbor"])
        send(NS.heartbeat, to: Self.platform, ["type": "PING"])
        lastHeard = Date()
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled, !self.closed else { return }
                if Date().timeIntervalSince(self.lastHeard) > 20 {
                    self.fail(CastError("The device stopped answering. It may have gone to sleep or left the Wi-Fi."))
                    return
                }
                self.send(NS.heartbeat, to: Self.platform, ["type": "PING"])
            }
        }
    }

    /// Launches the receiver app and opens a virtual connection to it (desktop's `launch_receiver_app`).
    func launch(appID: String = ChromecastSession.defaultMediaReceiver) async throws {
        let reply = try await request(NS.receiver, to: Self.platform, ["type": "LAUNCH", "appId": appID], timeout: 20)
        if let type = reply["type"] as? String, type != "RECEIVER_STATUS" {
            let reason = (reply["reason"] as? String).map { " (\($0))" } ?? ""
            throw CastError("The device could not start its media player\(reason). It may be an audio-only device, or busy with another app.")
        }
        // The first status after LAUNCH may still list the previous app; ask again until ours is up.
        let deadline = Date().addingTimeInterval(15)
        while true {
            if let app = applications.first(where: { $0["appId"] as? String == appID }),
               let transport = app["transportId"] as? String, !transport.isEmpty,
               let session = app["sessionId"] as? String, !session.isEmpty {
                transportID = transport
                sessionID = session
                break
            }
            guard Date() < deadline else { throw CastError("The device did not report its media player as started.") }
            try await Task.sleep(for: .milliseconds(300))
            _ = try? await request(NS.receiver, to: Self.platform, ["type": "GET_STATUS"], timeout: 3)
        }
        send(NS.connection, to: transportID ?? "", ["type": "CONNECT", "origin": [String: Any](), "userAgent": "Harbor"])
    }

    /// Sends LOAD and waits for the receiver's verdict.
    func load(url: URL, contentType: String, title: String, poster: URL?, position: Double, isLive: Bool) async throws {
        guard let transportID, let sessionID else { throw CastError("The media player is not running on the device.") }
        // Cast metadata types: 1 = movie, 3 = music track (desktop's `cast_media_metadata`).
        var metadata: [String: Any] = ["metadataType": CastMIME.isAudio(contentType) ? 3 : 1, "title": title]
        if let poster, poster.scheme?.hasPrefix("http") == true { metadata["images"] = [["url": poster.absoluteString]] }
        let media: [String: Any] = [
            "contentId": url.absoluteString,
            "contentType": contentType,
            "streamType": isLive ? "LIVE" : "BUFFERED",
            "metadata": metadata,
        ]
        var payload: [String: Any] = ["type": "LOAD", "sessionId": sessionID, "media": media, "autoplay": true]
        if !isLive, position > 0.5 { payload["currentTime"] = position }
        let reply = try await request(NS.media, to: transportID, payload, timeout: 30)
        switch reply["type"] as? String {
        case "MEDIA_STATUS":
            if let entry = (reply["status"] as? [[String: Any]])?.first, let id = entry["mediaSessionId"] as? Int {
                mediaSessionID = id
            }
        case "LOAD_FAILED":
            throw CastError("The Chromecast could not play this stream. It only plays formats it can decode itself (MP4 or WebM with H.264/VP9 and AAC, or HLS); MKV, HEVC, AC3 and DTS sources usually fail. It also fails when the source refuses a request from the TV.")
        case "LOAD_CANCELLED":
            throw CastError("The Chromecast cancelled loading the stream. Another app may have taken it over.")
        default:
            let reason = (reply["reason"] as? String).map { " (\($0))" } ?? ""
            throw CastError("The Chromecast rejected the stream\(reason).")
        }
    }

    func play() async throws { try await control("PLAY") }
    func pause() async throws { try await control("PAUSE") }

    func seek(to seconds: Double) async throws {
        try await control("SEEK", extra: ["currentTime": max(0, seconds)])
    }

    /// Asks for a fresh MEDIA_STATUS; the answer arrives through `onStatus`.
    func requestStatus() {
        guard let transportID, !closed else { return }
        var payload: [String: Any] = ["type": "GET_STATUS", "requestId": takeRequestID()]
        if let mediaSessionID { payload["mediaSessionId"] = mediaSessionID }
        send(NS.media, to: transportID, payload)
    }

    /// Stops the receiver app (the TV returns to its home screen) and closes the socket.
    func stopAndClose() async {
        onClosed = nil
        if !closed, let sessionID {
            _ = try? await request(NS.receiver, to: Self.platform, ["type": "STOP", "sessionId": sessionID], timeout: 4)
        }
        close()
    }

    /// Closes the socket and leaves whatever the receiver is doing alone.
    func close() {
        onClosed = nil
        onStatus = nil
        guard !closed else { return }
        if let transportID { send(NS.connection, to: transportID, ["type": "CLOSE"]) }
        send(NS.connection, to: Self.platform, ["type": "CLOSE"])
        shutDown(CastError("Disconnected."))
    }

    // MARK: Requests

    private func control(_ type: String, extra: [String: Any] = [:]) async throws {
        guard let transportID, let mediaSessionID else { throw CastError("Nothing is playing on the device.") }
        var payload = extra
        payload["type"] = type
        payload["mediaSessionId"] = mediaSessionID
        let reply = try await request(NS.media, to: transportID, payload, timeout: 8)
        if let kind = reply["type"] as? String, kind == "INVALID_REQUEST" || kind == "INVALID_PLAYER_STATE" {
            throw CastError("The Chromecast refused the command (\(reply["reason"] as? String ?? kind)).")
        }
    }

    private func takeRequestID() -> Int {
        defer { nextRequestID += 1 }
        return nextRequestID
    }

    /// Sends a request and waits for the message that echoes its `requestId`.
    private func request(_ namespace: String, to destination: String, _ payload: [String: Any],
                         timeout: Double) async throws -> [String: Any] {
        guard !closed else { throw CastError("The connection to the device is closed.") }
        let id = takeRequestID()
        var body = payload
        body["requestId"] = id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            self?.pending.removeValue(forKey: id)?.resume(throwing: CastError("The device did not answer in time."))
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: Any], Error>) in
            pending[id] = continuation
            send(namespace, to: destination, body)
        }
    }

    private func send(_ namespace: String, to destination: String, _ payload: [String: Any]) {
        guard !closed, let json = try? JSONSerialization.data(withJSONObject: payload) else { return }
        let message = CastMessage(source: Self.sender, destination: destination, namespace: namespace,
                                  payload: String(decoding: json, as: UTF8.self))
        connection.send(content: message.framed(), completion: .contentProcessed { [weak self] error in
            guard let error else { return }
            MainActor.assumeIsolated { self?.fail(CastError.humanized(error)) }
        })
    }

    // MARK: Socket

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            readyContinuation?.resume()
            readyContinuation = nil
        case .waiting(let error), .failed(let error):
            // `.waiting` would retry forever; for a device on the LAN it means "not reachable now".
            fail(CastError.humanized(error))
        case .cancelled:
            fail(CastError("Disconnected."))
        default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    self.drainFrames()
                }
                if let error {
                    self.fail(CastError.humanized(error))
                } else if isComplete {
                    self.fail(CastError("The device closed the connection. Another app or phone may have taken it over."))
                } else if !self.closed {
                    self.receive()
                }
            }
        }
    }

    private func drainFrames() {
        while buffer.count >= 4, !closed {
            let head = [UInt8](buffer.prefix(4))
            let length = Int(head[0]) << 24 | Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            // Cast messages are capped at 64 KiB; anything larger means the stream is out of step.
            guard length <= 1 << 20 else {
                fail(CastError("The device sent data Harbor could not read."))
                return
            }
            guard buffer.count >= 4 + length else { return }
            let body = Data(buffer.dropFirst(4).prefix(length))
            buffer = Data(buffer.dropFirst(4 + length))
            if let message = CastMessage(body: body) { handle(message) }
        }
    }

    private func handle(_ message: CastMessage) {
        lastHeard = Date()
        guard let json = try? JSONSerialization.jsonObject(with: Data(message.payload.utf8)) as? [String: Any] else { return }
        let type = json["type"] as? String ?? ""
        switch message.namespace {
        case NS.heartbeat:
            if type == "PING" { send(NS.heartbeat, to: message.source, ["type": "PONG"]) }
            return
        case NS.connection:
            // The receiver app, or the platform, closed our virtual connection.
            if type == "CLOSE" {
                if message.source == Self.platform {
                    fail(CastError("The device ended the cast session."))
                } else if message.source == transportID {
                    appEnded()
                }
            }
            return
        case NS.receiver:
            if type == "RECEIVER_STATUS" {
                applications = (json["status"] as? [String: Any])?["applications"] as? [[String: Any]] ?? []
                if let sessionID, !applications.contains(where: { $0["sessionId"] as? String == sessionID }) { appEnded() }
            }
        case NS.media:
            if type == "MEDIA_STATUS", let status = mediaStatus(json) { onStatus?(status) }
        default:
            break
        }
        if let id = json["requestId"] as? Int, id != 0, let continuation = pending.removeValue(forKey: id) {
            continuation.resume(returning: json)
        }
    }

    /// The entry of a MEDIA_STATUS that belongs to this session's media.
    private func mediaStatus(_ json: [String: Any]) -> CastStatus? {
        let entries = json["status"] as? [[String: Any]] ?? []
        guard let entry = entries.first(where: { mediaSessionID == nil || $0["mediaSessionId"] as? Int == mediaSessionID }) else {
            // No media session left: the receiver unloaded the stream. Before LOAD answered, an empty list is normal.
            return mediaSessionID == nil ? nil : CastStatus(state: .idle)
        }
        var status = CastStatus()
        status.state = CastPlayerState.normalize(entry["playerState"] as? String ?? "")
        status.position = (entry["currentTime"] as? NSNumber)?.doubleValue
        if let duration = ((entry["media"] as? [String: Any])?["duration"] as? NSNumber)?.doubleValue, duration.isFinite, duration > 0 {
            status.duration = duration
        }
        if status.state == .idle {
            switch entry["idleReason"] as? String {
            case "FINISHED": status.finished = true
            case "ERROR": status.failed = true
            default: break
            }
        }
        return status
    }

    private func appEnded() {
        guard !closed else { return }
        transportID = nil
        sessionID = nil
        let notify = onClosed
        close()
        notify?("Casting ended on the device.")
    }

    private func fail(_ error: CastError) {
        guard !closed else { return }
        let notify = onClosed
        shutDown(error)
        notify?(error.message)
    }

    private func shutDown(_ error: CastError) {
        guard !closed else { return }
        closed = true
        heartbeat?.cancel()
        heartbeat = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        readyContinuation?.resume(throwing: error)
        readyContinuation = nil
        let waiting = pending
        pending.removeAll()
        waiting.values.forEach { $0.resume(throwing: error) }
        onClosed = nil
        onStatus = nil
    }
}

// MARK: - Discovery

/// Browses `_googlecast._tcp` with Bonjour. Needs `_googlecast._tcp` listed under `NSBonjourServices`.
@MainActor
final class ChromecastBrowser {
    private var browser: NWBrowser?
    var onDevices: (([CastDevice]) -> Void)?
    /// A problem the viewer has to fix (local network access denied, missing Info.plist entry).
    var onProblem: ((String?) -> Void)?

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let devices = results.compactMap(Self.device)
            MainActor.assumeIsolated { self?.onDevices?(devices) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            let problem: String?
            switch state {
            case .waiting(let error), .failed(let error): problem = Self.describe(error)
            default: problem = nil
            }
            MainActor.assumeIsolated { self?.onProblem?(problem) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    nonisolated private static func device(_ result: NWBrowser.Result) -> CastDevice? {
        guard case .service(let serviceName, _, _, _) = result.endpoint else { return nil }
        var friendly: String?, model: String?, identifier: String?
        if case .bonjour(let txt) = result.metadata {
            // Desktop's `parse_friendly_name` / `parse_model`: "fn" is the name the owner gave it, "md" the model.
            friendly = txt["fn"] ?? txt["n"]
            model = txt["md"]
            identifier = txt["id"]
        }
        let name = friendly?.isEmpty == false ? friendly! : serviceName
        return CastDevice(id: "cc-\(identifier ?? serviceName)", name: name, model: model, kind: .chromecast,
                          endpoint: result.endpoint,
                          audioOnly: CastDevice.looksAudioOnly(name: name, model: model, kind: .chromecast))
    }

    nonisolated private static func describe(_ error: NWError) -> String {
        if case .dns(let code) = error {
            switch Int(code) {
            case -65570: // kDNSServiceErr_PolicyDenied
                return "Harbor is not allowed to look for devices. Turn on Local Network for Harbor in the Settings app under Privacy & Security."
            case -65555: // kDNSServiceErr_NoAuth
                return "This build cannot search for Chromecasts: _googlecast._tcp is missing from NSBonjourServices."
            default: break
            }
        }
        return "Could not search for Chromecasts (\(error.localizedDescription))."
    }
}
