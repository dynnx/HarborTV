import SwiftUI

/// Sends a backup to the phone, and takes one back. Both only work while this screen is open.
struct SettingsBackupScreen: View {
    @State private var desk = BackupDesk.shared
    @State private var code = ""
    @State private var outcome: SettingsCheckOutcome?
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if Studio.on {
                    SettingsTitle("Backup and restore", subtitle: "Profiles, settings, lists, themes, sports teams and manga, in one file on your phone.")
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Backup and restore").font(.harborTitle).foregroundStyle(theme.ink)
                        Text("Profiles, settings, lists, themes, sports teams and manga, in one file on your phone.").font(.harborBody).foregroundStyle(theme.inkMuted)
                    }
                }
                PhoneLinkPanel(title: "Open this on your phone", message: "Scan the code, then choose Save a backup or Restore one. Your phone must be on the same Wi-Fi as this Apple TV.")
                ToggleRow(symbol: "key", title: "Include addons, API keys and channel lists",
                          detail: "They are locked with a code. Without it nobody can read them.",
                          isOn: Binding(get: { desk.code != nil }, set: { desk.code = $0 ? HarborBackup.newCode() : nil }))
                if let code = desk.code {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(code).font(.system(size: 44, weight: .semibold, design: .monospaced)).foregroundStyle(theme.ink)
                        Text("Write this code down before you save. You need it to restore, and Harbor does not keep it.")
                            .font(.harborCaption).foregroundStyle(theme.inkMuted)
                    }
                    .settingsPanel()
                }
                if let outcome { SettingsOutcomeLine(outcome: outcome) }
                SettingsNote("Sign-ins and PINs are never in a backup. Restoring replaces the settings the file has and leaves the rest alone.")
            }
            .frame(maxWidth: 1300, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, Studio.on ? 40 : 60).padding(.bottom, Studio.on ? 80 : 60)
        }
        .onAppear { desk.code = nil; desk.isOpen = true }
        .onDisappear { desk.isOpen = false }
        .alert("Restore this backup?", isPresented: Binding(get: { desk.waiting != nil }, set: { if !$0 { desk.waiting = nil } }), presenting: desk.waiting) { backup in
            if backup.locked != nil {
                TextField("Code", text: $code)
                Button("Restore everything") { restore(backup, code: code) }
                Button("Restore without keys") { restore(backup, code: nil) }
            } else {
                Button("Restore") { restore(backup, code: nil) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { backup in
            Text("From \(backup.summary). It replaces the settings you have now.\(backup.locked == nil ? "" : " Type its code to bring addons, keys and channel lists back too.")")
        }
    }

    private func restore(_ backup: HarborBackup, code: String?) {
        var backup = backup
        self.code = ""
        do {
            if let code { try backup.unlock(code) }
            try backup.apply()
            outcome = .ok("Restored. Rooms that are already open pick up the rest the next time Harbor starts.")
        } catch { outcome = .failed(error.localizedDescription) }
    }
}
