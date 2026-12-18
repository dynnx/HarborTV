import Foundation
import Darwin

/// SSDP (UPnP discovery) over a plain UDP socket, as desktop's `ssdp_search` in `dlna.rs` / `roku.rs`.
///
/// iOS only lets an app send to the multicast group 239.255.255.250 when it carries the
/// `com.apple.developer.networking.multicast` entitlement. Without it the multicast M-SEARCH is silently dropped
/// (it does work in the simulator), so every search here also sends the same M-SEARCH as unicast to each address
/// of the Wi-Fi subnet. UPnP 1.1 devices answer a unicast M-SEARCH on port 1900, and unicast needs no entitlement.
enum SSDP {
    struct Reply: Sendable {
        var st: String
        var usn: String
        var location: String
        /// IPv4 address the reply came from.
        var sender: String

        /// The UPnP UUID in the USN (desktop's `parse_uuid_from_usn`), else the location.
        var deviceID: String {
            guard let start = usn.lowercased().range(of: "uuid:") else { return location }
            let offset = usn.distance(from: usn.startIndex, to: start.upperBound)
            let tail = usn[usn.index(usn.startIndex, offsetBy: offset)...]
            if let end = tail.range(of: "::") { return String(tail[..<end.lowerBound]) }
            return String(tail)
        }
    }

    /// Desktop's `SSDP_STS`, plus Roku's.
    static let rendererTargets = [
        "urn:schemas-upnp-org:device:MediaRenderer:1",
        "urn:schemas-upnp-org:device:MediaRenderer:2",
        "urn:schemas-upnp-org:device:MediaRenderer:3",
        "urn:schemas-upnp-org:service:AVTransport:1",
        "urn:dial-multiscreen-org:service:dial:1",
        "ssdp:all",
    ]
    static let rokuTarget = "roku:ecp"
    /// Search targets sent to each address of the subnet. Kept short: this is a few hundred packets per target.
    private static let sweepTargets = ["urn:schemas-upnp-org:device:MediaRenderer:1", "urn:schemas-upnp-org:service:AVTransport:1", rokuTarget]

    private static func mSearch(_ st: String) -> [UInt8] {
        Array("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: \(st)\r\nUSER-AGENT: Harbor/1.0 UPnP/1.0\r\n\r\n".utf8)
    }

    /// Blocking search; call it off the main thread. `isCancelled` is polled between receives.
    static func search(timeout: TimeInterval, isCancelled: () -> Bool = { false }) -> [Reply] {
        let interfaces = LocalNetwork.ipv4Interfaces()
        guard !interfaces.isEmpty else { return [] }
        var sockets: [Int32] = []
        defer { sockets.forEach { close($0) } }
        for iface in interfaces {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { continue }
            var local = sockaddr_in()
            local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            local.sin_family = sa_family_t(AF_INET)
            local.sin_addr = in_addr(s_addr: iface.address.bigEndian)
            let bound = withUnsafePointer(to: &local) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0 else { close(fd); continue }
            var ttl: UInt8 = 4
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
            // Binding alone does not choose the multicast interface.
            var ifAddr = in_addr(s_addr: iface.address.bigEndian)
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &ifAddr, socklen_t(MemoryLayout<in_addr>.size))
            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 0, tv_usec: 120_000)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            sockets.append(fd)
        }
        guard !sockets.isEmpty else { return [] }

        var found: [String: Reply] = [:]   // keyed by sender + st + location
        func drain() {
            var buffer = [UInt8](repeating: 0, count: 4096)
            for fd in sockets {
                while true {
                    var from = sockaddr_in()
                    var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let n = withUnsafeMutablePointer(to: &from) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, MSG_DONTWAIT, $0, &fromLen) }
                    }
                    guard n > 0 else { break }
                    let sender = LocalNetwork.string(UInt32(bigEndian: from.sin_addr.s_addr))
                    guard let reply = parse(String(decoding: buffer[0..<n], as: UTF8.self), sender: sender) else { continue }
                    found["\(sender)|\(reply.st)|\(reply.location)"] = reply
                }
            }
        }
        func send(_ payload: [UInt8], to address: UInt32, on fd: Int32) {
            var dest = sockaddr_in()
            dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dest.sin_family = sa_family_t(AF_INET)
            dest.sin_port = UInt16(1900).bigEndian
            dest.sin_addr = in_addr(s_addr: address.bigEndian)
            _ = withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, payload, payload.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        let multicast: UInt32 = (239 << 24) | (255 << 16) | (255 << 8) | 250
        let multicastPayloads = (rendererTargets + [rokuTarget]).map(mSearch)
        let sweepPayloads = sweepTargets.map(mSearch)
        // Desktop sends four multicast bursts 380 ms apart. The unicast sweep rides along with the first and third.
        for burst in 0..<4 {
            if isCancelled() { return Array(found.values) }
            for (index, fd) in sockets.enumerated() {
                multicastPayloads.forEach { send($0, to: multicast, on: fd) }
                guard burst == 0 || burst == 2 else { continue }
                var sent = 0
                for host in interfaces[index].sweepHosts {
                    sweepPayloads.forEach { send($0, to: host, on: fd) }
                    sent += 1
                    // Leave the socket buffer room, and pick up answers while sending.
                    if sent % 32 == 0 { usleep(4_000); drain() }
                }
            }
            let pause = Date().addingTimeInterval(0.38)
            while Date() < pause { drain(); usleep(40_000) }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !isCancelled() {
            drain()
            usleep(60_000)
        }
        return Array(found.values)
    }

    /// Desktop's `handle_ssdp_packet`: a reply (ST) or an announcement (NT) with a location and a USN.
    private static func parse(_ text: String, sender: String) -> Reply? {
        var headers: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if headers[key] == nil { headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) }
        }
        guard let location = headers["location"], let usn = headers["usn"] else { return nil }
        let st = (headers["st"] ?? headers["nt"] ?? "").lowercased()
        guard !st.isEmpty else { return nil }
        // Any machine on the network can answer an M-SEARCH. Only follow a location that points back at the
        // device that answered, so a forged reply cannot send Harbor's requests somewhere else.
        guard let url = URL(string: location), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host == sender else { return nil }
        return Reply(st: st, usn: usn, location: location, sender: sender)
    }

    /// Desktop's `is_renderer_st`.
    static func isRenderer(_ st: String) -> Bool {
        st.contains("mediarenderer") || st.contains("urn:dial-multiscreen-org:service:dial")
            || st.contains("avtransport") || st.contains("renderingcontrol")
    }
}

/// The phone's own LAN addresses.
enum LocalNetwork {
    struct Interface: Sendable {
        /// Host byte order.
        var address: UInt32
        var netmask: UInt32

        /// Every other host address of the subnet, capped at a /22 around this address so a large campus
        /// network does not turn one search into tens of thousands of packets.
        var sweepHosts: [UInt32] {
            var mask = netmask
            let floor: UInt32 = 0xFFFF_FC00
            if mask & floor != floor { mask = 0xFFFF_FF00 }
            let network = address & mask, broadcast = network | ~mask
            guard broadcast > network + 1 else { return [] }
            return ((network + 1)..<broadcast).filter { $0 != address }
        }
    }

    /// Wi-Fi and wired interfaces with a private IPv4 address. Cellular, VPN tunnels and loopback are left out.
    static func ipv4Interfaces() -> [Interface] {
        var out: [Interface] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let info = entry.pointee
            let flags = Int32(info.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, flags & IFF_POINTOPOINT == 0,
                  let addr = info.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET), let maskPtr = info.ifa_netmask else { continue }
            let name = String(cString: info.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            let address = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let netmask = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            guard isPrivate(address), !out.contains(where: { $0.address == address }) else { continue }
            out.append(Interface(address: address, netmask: netmask))
        }
        return out
    }

    static func isPrivate(_ a: UInt32) -> Bool {
        let b0 = a >> 24, b1 = (a >> 16) & 0xFF
        return b0 == 10 || (b0 == 172 && (16...31).contains(b1)) || (b0 == 192 && b1 == 168) || (b0 == 169 && b1 == 254)
    }

    static func string(_ a: UInt32) -> String {
        "\(a >> 24).\((a >> 16) & 0xFF).\((a >> 8) & 0xFF).\(a & 0xFF)"
    }
}
