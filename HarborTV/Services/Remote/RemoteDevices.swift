import CryptoKit
import Foundation

/// An iPhone allowed to control this Apple TV. Only a digest of its token is kept.
struct RemoteDevice: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var tokenDigest: String
    var pairedAt: Date
    var lastSeen: Date
    /// The profile it was paired with, or first kept in sync with. Its choices never reach another one.
    var profile: String?
    /// False when "Keep in sync" was switched off here.
    var sync: Bool?
    var syncedAt: Date?
    /// The phone's own key, shown while pairing. One without it can't exchange channel lists and keys.
    var key: String?
    /// True when it may be given the channel lists and keys kept here.
    var gives: Bool?
    /// Channel lists and keys were exchanged with it before.
    var met: Bool?
}

extension SettingKey where Value == Bool {
    static let remoteEnabled = SettingKey("remote.enabled", default: true, scope: .global)
}
extension SettingKey where Value == [RemoteDevice] {
    static let remoteDevices = SettingKey("remote.devices", default: [], scope: .global)
}
extension SettingKey where Value == String {
    /// Tells this Apple TV apart from others on the network.
    static let remoteID = SettingKey("remote.id", default: "", scope: .global)
}
extension SettingKey where Value == Int {
    static let remotePort = SettingKey("remote.port", default: 0, scope: .global)
}

/// The paired iPhones.
@MainActor
enum RemoteDevices {
    private static let limit = 10

    static var all: [RemoteDevice] { AppSettings.shared[.remoteDevices] }

    /// Pairs (or re-pairs) a device and returns its new token, which is not stored.
    static func add(id: String, name: String, profile: String? = nil, key: String? = nil) -> String {
        let token = PhoneLinkSecurity.randomToken() + PhoneLinkSecurity.randomToken()
        var devices = all.filter { $0.id != id }
        devices.append(RemoteDevice(id: id, name: name, tokenDigest: digest(token), pairedAt: Date(), lastSeen: Date(), profile: profile, key: key))
        if devices.count > limit {
            devices.sort { $0.lastSeen < $1.lastSeen }
            devices.removeFirst(devices.count - limit)
        }
        AppSettings.shared[.remoteDevices] = devices
        return token
    }

    static func device(token: String) -> RemoteDevice? {
        guard !token.isEmpty, token.count <= 256 else { return nil }
        let offered = digest(token)
        var match: RemoteDevice?
        for device in all where PhoneLinkSecurity.constantTimeEquals(offered, device.tokenDigest) { match = device }
        if let match, Date().timeIntervalSince(match.lastSeen) > 600 { touch(match.id) }
        return match
    }

    static func update(_ id: String, _ change: (inout RemoteDevice) -> Void) {
        var devices = all
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        change(&devices[index])
        if devices != all { AppSettings.shared[.remoteDevices] = devices }
    }

    static func forget(_ id: String) { AppSettings.shared[.remoteDevices] = all.filter { $0.id != id } }
    static func forgetAll() { AppSettings.shared[.remoteDevices] = [] }

    private static func touch(_ id: String) {
        update(id) { $0.lastSeen = Date() }
    }

    private static func digest(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
