import Foundation
import Security

/// Tokens, pairing codes and the comparisons that guard them.
enum PhoneLinkSecurity {
    /// 128 random bits, URL-safe (22 characters).
    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max, using: &generator) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Four digits, shown on the TV and typed once on the phone.
    static func randomPairingCode() -> String {
        var generator = SystemRandomNumberGenerator()
        return String(format: "%04d", Int.random(in: 0...9999, using: &generator))
    }

    /// Compares without stopping at the first difference, so response timing does not reveal how much of a guess was right.
    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        // Always walk the full length of the secret (`b`), whatever the guess looks like.
        for i in y.indices {
            diff |= y[i] ^ (i < x.count ? x[i] : 0xff)
        }
        return diff == 0 && x.count == y.count
    }

    /// True for addresses a phone on the same home network can have (private ranges, link-local, loopback).
    static func isLocalPeer(ipv4 octets: [UInt8]) -> Bool {
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, let b): return (16...31).contains(b)
        default: return false
        }
    }
}

/// Finds this device's address on the home network.
enum PhoneLinkLAN {
    /// The IPv4 address of the first active en* interface (Wi-Fi or Ethernet), preferring en0 then en1 and
    /// routable private addresses over link-local ones.
    static func ipv4Address() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var found: [(name: String, address: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let sa = entry.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found.append((name, String(cString: host)))
        }

        func rank(_ item: (name: String, address: String)) -> Int {
            var score = item.address.hasPrefix("169.254.") ? 100 : 0
            switch item.name {
            case "en0": score += 0
            case "en1": score += 1
            default: score += 2
            }
            return score
        }
        return found.min { rank($0) < rank($1) }?.address
    }
}
