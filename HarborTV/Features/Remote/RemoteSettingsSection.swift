import SwiftUI

/// Settings, iPhone Remote: turn it off, see which iPhones are paired, what they share and forget them.
struct RemoteSettingsSection: View {
    @State private var server = RemoteServer.shared
    @State private var settings = AppSettings.shared

    var body: some View {
        let devices = settings[.remoteDevices].sorted { $0.lastSeen > $1.lastSeen }
        SettingsStack(spacing: 14) {
            ToggleRow(symbol: "iphone.gen3.radiowaves.left.and.right", title: "Control from iPhone",
                      detail: "Harbor on a paired iPhone can see what is playing here and control it. Both must be on the same network.",
                      isOn: Binding(get: { settings[.remoteEnabled] }, set: { settings[.remoteEnabled] = $0; server.refresh() }))
            if settings[.remoteEnabled] {
                SettingsInfoRow(symbol: "dot.radiowaves.left.and.right", title: "Shown on iPhone as", detail: status, value: server.deviceName)
            }
            if devices.isEmpty {
                SettingsHeading("Paired iPhones")
                SettingsInfoRow(symbol: "iphone.slash", title: "None yet",
                                detail: "In Harbor on the iPhone, choose this Apple TV and type the code that appears here.")
            }
            ForEach(devices) { device in
                SettingsHeading(device.name)
                ToggleRow(symbol: "arrow.triangle.2.circlepath", title: "Keep in sync", detail: synced(device),
                          isOn: Binding(get: { device.sync != false }, set: { on in RemoteDevices.update(device.id) { $0.sync = on } }))
                if device.sync != false {
                    if device.key != nil {
                        ToggleRow(symbol: "key", title: "Give it channel lists and keys",
                                  detail: "Only for an iPhone of your own. It can then use the logins saved here. They travel sealed.",
                                  isOn: Binding(get: { device.gives == true }, set: { on in RemoteDevices.update(device.id) { $0.gives = on } }))
                    } else {
                        SettingsInfoRow(symbol: "key", title: "Channel lists and keys",
                                        detail: "Pair this iPhone once more to share them with it.")
                    }
                }
                SettingsActionRow(symbol: "iphone", title: "Forget \(device.name)",
                                  detail: "Last used \(device.lastSeen.formatted(date: .abbreviated, time: .shortened))") {
                    RemoteDevices.forget(device.id)
                }
            }
            if devices.count > 1 {
                SettingsHeading("All iPhones")
                SettingsActionRow(symbol: "trash", title: "Forget all iPhones") { RemoteDevices.forgetAll() }
            }
        }
    }

    private func synced(_ device: RemoteDevice) -> String {
        if let profile = device.profile, profile != settings.activeProfileID, let other = settings.profiles.first(where: { $0.id == profile }) {
            return "It belongs to the profile \(other.name) and only shares things with that one."
        }
        return device.syncedAt.map { "Last synced \($0.formatted(date: .abbreviated, time: .shortened))" }
            ?? "Teams, channels, lists, reading choices and where you left off stay the same on both."
    }

    private var status: String? {
        switch server.phase {
        case .off, .starting: return "Starting…"
        case .listening: return nil
        case .failed(let reason): return reason
        }
    }
}
