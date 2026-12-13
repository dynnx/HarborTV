import SwiftUI

/// Settings, iPhone Remote: turn it off, see which iPhones are paired and forget them.
struct RemoteSettingsSection: View {
    @State private var server = RemoteServer.shared
    @State private var settings = AppSettings.shared

    var body: some View {
        let devices = settings[.remoteDevices].sorted { $0.lastSeen > $1.lastSeen }
        ToggleRow(symbol: "iphone.gen3.radiowaves.left.and.right", title: "Control from iPhone",
                  detail: "Harbor on a paired iPhone can see what is playing here and control it. Both must be on the same network.",
                  isOn: Binding(get: { settings[.remoteEnabled] }, set: { settings[.remoteEnabled] = $0; server.refresh() }))
        if settings[.remoteEnabled] {
            SettingsInfoRow(symbol: "dot.radiowaves.left.and.right", title: "Shown on iPhone as", detail: status, value: server.deviceName)
        }
        SettingsHeading("Paired iPhones")
        if devices.isEmpty {
            SettingsInfoRow(symbol: "iphone.slash", title: "None yet",
                            detail: "In Harbor on the iPhone, choose this Apple TV and type the code that appears here.")
        }
        ForEach(devices) { device in
            SettingsActionRow(symbol: "iphone", title: device.name,
                              detail: "Last used \(device.lastSeen.formatted(date: .abbreviated, time: .shortened))", value: "Forget") {
                RemoteDevices.forget(device.id)
            }
        }
        if devices.count > 1 {
            SettingsActionRow(symbol: "trash", title: "Forget all iPhones") { RemoteDevices.forgetAll() }
        }
    }

    private var status: String? {
        switch server.phase {
        case .off, .starting: return "Starting…"
        case .listening: return nil
        case .failed(let reason): return reason
        }
    }
}
