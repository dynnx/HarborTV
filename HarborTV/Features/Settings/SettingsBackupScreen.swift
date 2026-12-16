import SwiftUI

/// Sends a backup to the phone, and takes one back. Both only work while this screen is open.
struct SettingsBackupScreen: View {
    @State private var desk = BackupDesk.shared
    @State private var outcome: SettingsCheckOutcome?
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Backup and restore").font(.harborTitle).foregroundStyle(theme.ink)
                    Text("Profiles, settings, lists, themes, sports teams and manga, in one file on your phone.").font(.harborBody).foregroundStyle(theme.inkMuted)
                }
                PhoneLinkPanel(title: "Open this on your phone", message: "Scan the code, then choose Save a backup or Restore one. Your phone must be on the same Wi-Fi as this Apple TV.")
                ToggleRow(symbol: "key", title: "Include addons, API keys and channel lists",
                          detail: "These can hold private keys and logins, so keep the file to yourself.", isOn: $desk.withKeys)
                if let outcome { SettingsOutcomeLine(outcome: outcome) }
                SettingsNote("Sign-ins and PINs are never in a backup. Restoring replaces the settings the file has and leaves the rest alone.")
            }
            .frame(maxWidth: 1300, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 60)
        }
        .onAppear { desk.withKeys = false; desk.isOpen = true }
        .onDisappear { desk.isOpen = false }
        .alert("Restore this backup?", isPresented: Binding(get: { desk.waiting != nil }, set: { if !$0 { desk.waiting = nil } }), presenting: desk.waiting) { backup in
            Button("Restore") {
                do {
                    try backup.apply()
                    outcome = .ok("Restored. Rooms that are already open pick up the rest the next time Harbor starts.")
                } catch { outcome = .failed(error.localizedDescription) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { backup in
            Text("From \(backup.summary). It replaces the settings you have now.")
        }
    }
}
