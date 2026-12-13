import Foundation
import Network

/// The TCP side of the phone link: accepts connections from the home network, reads one HTTP request from each,
/// asks `responder` for the answer, writes it and closes. Runs on its own queue; nothing here touches the main actor.
final class PhoneLinkListener: @unchecked Sendable {
    typealias Responder = @Sendable (PhoneLinkHTTPRequest) async -> PhoneLinkHTTPResponse

    enum Event: Sendable {
        case ready(port: UInt16)
        /// Advertised over Bonjour under this name, which is the Apple TV's own name.
        case registered(name: String)
        case failed(String)
    }

    /// Listening alone never raises the system's local-network permission prompt, and without that permission inbound
    /// connections are dropped. Advertising over Bonjour does raise it, but is only legal when Info.plist lists the
    /// service under NSBonjourServices, so advertise only when the app declares it.
    static let bonjourType = "_harbor-link._tcp"
    private static let declaresBonjourService: Bool = {
        let declared = Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String] ?? []
        return declared.contains { $0 == bonjourType || $0 == bonjourType + "." }
    }()
    private static let readTimeout: TimeInterval = 10

    private let queue = DispatchQueue(label: "harbor.phonelink.listener")
    private let responder: Responder
    private let onEvent: @Sendable (Event) -> Void
    private let maxConnections: Int
    private let advertises: Bool
    private var txtRecord: [String: String]
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: PhoneLinkConnection] = [:]

    /// - Parameter advertises: publish the Bonjour service (with `txtRecord`). Only one listener should at a time.
    init(advertises: Bool = true, txtRecord: [String: String] = [:], maxConnections: Int = 24,
         responder: @escaping Responder, onEvent: @escaping @Sendable (Event) -> Void) {
        self.advertises = advertises
        self.txtRecord = txtRecord
        self.maxConnections = maxConnections
        self.responder = responder
        self.onEvent = onEvent
    }

    /// Starts listening on `preferredPort` when it is still free (so a phone page that is already open keeps working
    /// after the server restarts), otherwise on any free port.
    func start(preferredPort: UInt16? = nil) {
        queue.async { [self] in
            if let preferredPort, let port = NWEndpoint.Port(rawValue: preferredPort), open(on: port, fallback: true) { return }
            _ = open(on: .any, fallback: false)
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.stateUpdateHandler = nil
            listener?.cancel()
            listener = nil
            for connection in connections.values { connection.close() }
            connections.removeAll()
        }
    }

    /// Replaces the Bonjour TXT record while listening.
    func updateTXTRecord(_ record: [String: String]) {
        queue.async { [self] in
            guard record != txtRecord else { return }
            txtRecord = record
            if advertises, Self.declaresBonjourService { listener?.service = service }
        }
    }

    private var service: NWListener.Service {
        txtRecord.isEmpty ? NWListener.Service(type: Self.bonjourType)
            : NWListener.Service(type: Self.bonjourType, txtRecord: NWTXTRecord(txtRecord))
    }

    private func open(on port: NWEndpoint.Port, fallback: Bool) -> Bool {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        guard let created = try? NWListener(using: parameters, on: port) else {
            if !fallback { onEvent(.failed("Could not open a port on this network.")) }
            return false
        }
        if advertises, Self.declaresBonjourService {
            created.service = service
            created.serviceRegistrationUpdateHandler = { [weak self] change in
                if case .add(.service(let name, _, _, _)) = change { self?.onEvent(.registered(name: name)) }
            }
        }
        created.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        created.stateUpdateHandler = { [weak self, weak created] state in
            guard let self, let created, self.listener === created else { return }
            switch state {
            case .ready:
                if let port = created.port?.rawValue { self.onEvent(.ready(port: port)) }
            case .failed(let error):
                created.cancel()
                self.listener = nil
                if fallback {
                    // The remembered port was taken in the meantime; any free one will do.
                    _ = self.open(on: .any, fallback: false)
                } else {
                    self.onEvent(.failed(Self.describe(error)))
                }
            case .waiting(let error):
                self.onEvent(.failed(Self.describe(error)))
            default:
                break
            }
        }
        listener = created
        created.start(queue: queue)
        return true
    }

    private static func describe(_ error: NWError) -> String {
        if case .posix(let code) = error, code == .EPERM || code == .EACCES {
            return "Harbor is not allowed to use the local network. Allow it in Settings, Apps, Harbor."
        }
        if case .dns = error { return "Harbor is not allowed to use the local network. Allow it in Settings, Apps, Harbor." }
        return "The local network is not available right now."
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < maxConnections, Self.isLocal(connection.endpoint) else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        let handler = PhoneLinkConnection(connection: connection, queue: queue, responder: responder) { [weak self] in
            self?.connections.removeValue(forKey: id)
        }
        connections[id] = handler
        handler.start(timeout: Self.readTimeout)
    }

    /// Only peers with a private, link-local or loopback IPv4 address are served; anything routed in from outside is dropped.
    private static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address):
            return PhoneLinkSecurity.isLocalPeer(ipv4: [UInt8](address.rawValue))
        case .ipv6(let address):
            // An IPv4 peer can surface as an IPv4-mapped IPv6 address (::ffff:a.b.c.d).
            let raw = [UInt8](address.rawValue)
            guard raw.count == 16, raw[0..<10].allSatisfy({ $0 == 0 }), raw[10] == 0xff, raw[11] == 0xff else { return false }
            return PhoneLinkSecurity.isLocalPeer(ipv4: Array(raw[12..<16]))
        default:
            return false
        }
    }
}

/// One accepted connection: read a request, answer it, close.
private final class PhoneLinkConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let responder: PhoneLinkListener.Responder
    private let onClose: () -> Void
    private var buffer = Data()
    private var answered = false
    private var closed = false

    init(connection: NWConnection, queue: DispatchQueue, responder: @escaping PhoneLinkListener.Responder, onClose: @escaping () -> Void) {
        self.connection = connection
        self.queue = queue
        self.responder = responder
        self.onClose = onClose
    }

    func start(timeout: TimeInterval) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        receive()
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, !self.answered, !self.closed else { return }
            self.send(.text(408, "The request took too long to arrive."), drain: false)
        }
    }

    func close() {
        guard !closed else { return }
        connection.cancel()
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        onClose()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed, !self.answered else { return }
            if let data { self.buffer.append(data) }
            switch PhoneLinkHTTPParser.parse(self.buffer) {
            case .request(let request):
                self.answered = true
                self.buffer.removeAll()
                let responder = self.responder
                Task { [weak self] in
                    let response = await responder(request)
                    self?.queue.async { self?.send(response, drain: false, alreadyMarked: true) }
                }
            case .failure(let response):
                self.send(response, drain: true)
            case .incomplete:
                if isComplete || error != nil {
                    // The peer stopped sending before a full request arrived.
                    if self.buffer.isEmpty { self.close() } else { self.send(.text(400, "Incomplete request."), drain: false) }
                } else {
                    self.receive()
                }
            }
        }
    }

    private func send(_ response: PhoneLinkHTTPResponse, drain: Bool, alreadyMarked: Bool = false) {
        guard !closed, alreadyMarked || !answered else { return }
        answered = true
        buffer.removeAll()
        connection.send(content: response.serialized(), completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            if drain {
                self.drain(remaining: 512 * 1024)
                self.queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.close() }
            } else {
                self.connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                    self?.close()
                })
            }
        })
    }

    /// After refusing a request early (for example an oversized upload) the client may still be sending. Closing with
    /// unread bytes makes TCP reset the connection and the client can lose the error response, so swallow what is in
    /// flight for a moment before closing.
    private func drain(remaining: Int) {
        guard !closed, remaining > 0 else { close(); return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if isComplete || error != nil { self.close(); return }
            self.drain(remaining: remaining - (data?.count ?? 0))
        }
    }
}
