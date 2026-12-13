import SwiftUI

/// Installed addons: turn on and off, reorder, remove. Finding new ones happens in the Addons room.
struct SettingsAddonsSection: View {
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @State private var problem: String?

    var body: some View {
        let store = AddonStore.shared
        let addons = store.addons
        VStack(alignment: .leading, spacing: 12) {
            SettingsActionRow(symbol: "plus.circle", title: "Find more addons", detail: "Open the Addons room") {
                NotificationCenter.default.post(name: .harborOpenRoom, object: RoomID.addons.rawValue)
            }
            if StremioAccount.shared.isSignedIn {
                SettingsActionRow(symbol: "arrow.triangle.2.circlepath", title: "Sync from the Stremio account", busy: store.isSyncing) {
                    Task { await store.sync() }
                }
            } else {
                SettingsLinkRow(symbol: "person.crop.circle", title: "Sign in to bring your addons",
                                detail: "Addons installed on your Stremio account appear here") { .settingsSection("account") }
            }
            if let problem { SettingsOutcomeLine(outcome: .failed(problem)) }

            SettingsHeading("Installed, in order")
            ForEach(Array(addons.enumerated()), id: \.element.id) { index, addon in
                let enabled = store.isEnabled(addon)
                Menu {
                    Button { store.setEnabled(addon, !enabled) } label: {
                        Label(enabled ? "Turn off" : "Turn on", systemImage: enabled ? "pause.circle" : "play.circle")
                    }
                    Button { navigate(.addon(addon.transportUrl)) } label: { Label("Open its page", systemImage: "info.circle") }
                    if index > 0 {
                        Button { store.move(addon, to: index - 1) } label: { Label("Move up", systemImage: "arrow.up") }
                    }
                    if index < addons.count - 1 {
                        Button { store.move(addon, to: index + 1) } label: { Label("Move down", systemImage: "arrow.down") }
                    }
                    if addon.flags?.protected != true {
                        Button(role: .destructive) { remove(addon) } label: { Label("Remove", systemImage: "trash") }
                    }
                } label: {
                    ListRowLabel(symbol: "puzzlepiece.extension", title: addon.manifest.name, detail: provides(addon),
                                 value: enabled ? "On" : "Off", showsChevron: true)
                }
                .buttonStyle(ListRowButtonStyle())
            }
            SettingsNote("Order matters: catalogs appear on Home in this order, and streams are listed addon by addon unless Streams is set to best first.")
        }
    }

    private func provides(_ addon: InstalledAddon) -> String {
        let names = Set((addon.manifest.resources ?? []).map(\.name))
        var parts: [String] = []
        if names.contains("catalog") || !(addon.manifest.catalogs ?? []).isEmpty { parts.append("Catalogs") }
        if names.contains("meta") { parts.append("Metadata") }
        if names.contains("stream") { parts.append("Streams") }
        if names.contains("subtitles") { parts.append("Subtitles") }
        let host = URLComponents(string: addon.transportUrl)?.host ?? ""
        return (parts.isEmpty ? [host] : [parts.joined(separator: ", "), host]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func remove(_ addon: InstalledAddon) {
        problem = nil
        Task {
            do { try await AddonStore.shared.remove(addon) } catch { problem = error.localizedDescription }
        }
    }
}
