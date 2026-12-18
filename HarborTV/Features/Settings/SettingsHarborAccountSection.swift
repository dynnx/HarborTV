import SwiftUI

/// The Harbor account: sign in with GitHub, and everything this person chose is the same on every device.
struct SettingsHarborAccountSection: View {
    @Environment(\.theme) private var theme
    @State private var confirmSignOut = false
    @State private var confirmLock = false
    @State private var passphrase = ""
    @State private var changing = false
    private var cloud: CloudSync { .shared }

    var body: some View {
        SettingsStack {
            if let code = cloud.code {
                SettingsDeviceCodePanel(service: "GitHub", code: code.user, address: code.address.absoluteString, qr: code.address.absoluteString) { cloud.cancelSignIn() }
            } else if let account = cloud.account {
                signedIn(account)
            } else {
                SettingsNote("Keeps your settings, themes and profiles the same on all your devices, saved privately on your own GitHub.")
                SettingsActionRow(symbol: "person.badge.key.fill", title: "Sign in with GitHub", detail: "You confirm with a code on your phone",
                                  busy: cloud.isStarting) { cloud.signIn() }
            }
            if let problem = cloud.problem { SettingsOutcomeLine(outcome: .failed(problem)) }
            SettingsNote("Keys, sign-ins, PINs and addons only go to GitHub locked with your sync passphrase. GitHub, and anyone without the passphrase, can't read them.")
        }
        .onChange(of: cloud.sealState) { _, state in
            if state == .ready { passphrase = ""; changing = false }
        }
    }

    @ViewBuilder
    private func signedIn(_ account: CloudAccount) -> some View {
        HStack(spacing: 24) {
            RemoteImage(url: account.pictureURL, maxPixel: 200) {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(theme.inkSubtle)
            }
            .frame(width: 96, height: 96).clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(account.login).font(.harborRowTitle).foregroundStyle(theme.ink)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(status).font(.harborBody).foregroundStyle(theme.inkMuted)
                }
            }
        }
        .padding(.bottom, 10)
        .settingsBlock()
        if cloud.needsSignIn {
            SettingsActionRow(symbol: "person.badge.key.fill", title: "Sign in again", detail: "GitHub signed this Apple TV out", busy: cloud.isStarting) { cloud.signIn() }
        } else {
            SettingsActionRow(symbol: "arrow.triangle.2.circlepath", title: "Sync now", busy: cloud.isSyncing) { cloud.sync(asked: true) }
            seal
        }
        ToggleRow(symbol: Studio.on ? "laptopcomputer.and.iphone" : "appletv.and.iphone", title: "Use the same theme on all devices", detail: "Follows the theme you pick on your other devices",
                  isOn: Binding(get: { ThemeStore.shared.followsOthers }, set: { ThemeStore.shared.followsOthers = $0 }))
        SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "Sign out", detail: "Everything on this Apple TV stays") { confirmSignOut = true }
            .alert("Sign out of GitHub?", isPresented: $confirmSignOut) {
                Button("Sign out", role: .destructive) { cloud.signOut() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Syncing stops. Everything on this Apple TV stays.") }
    }

    // MARK: The sync passphrase

    @ViewBuilder
    private var seal: some View {
        SettingsHeading("Sync passphrase")
        SettingsNote(Self.sealText(cloud.sealState, changing: changing))
        if cloud.sealState == .wrong && !cloud.isUnlocking {
            SettingsOutcomeLine(outcome: .failed("That passphrase doesn't open what is on GitHub. Nothing was changed."))
        }
        if cloud.sealState != .ready || changing {
            SettingsField(label: changing ? "New passphrase" : "Passphrase", text: $passphrase, secure: true, contentType: changing ? .newPassword : .password)
            if !passphrase.isEmpty && CloudSeal.normalized(passphrase).count < CloudSeal.shortest {
                SettingsNote("At least \(CloudSeal.shortest) characters.")
            }
            SettingsActionRow(symbol: changing ? "key.fill" : "lock.open.fill", title: changing ? "Change passphrase" : "Unlock", busy: cloud.isUnlocking) {
                guard CloudSeal.normalized(passphrase).count >= CloudSeal.shortest else { return }
                if changing { cloud.startOver(passphrase) } else { cloud.unlock(passphrase) }
            }
            if changing {
                SettingsActionRow(symbol: "xmark", title: "Cancel") { changing = false; passphrase = "" }
            }
        } else {
            SettingsActionRow(symbol: "key.fill", title: "Change passphrase", detail: "Your other devices will ask for the new one") { changing = true }
            SettingsActionRow(symbol: "lock.fill", title: "Lock", detail: "Keys and sign-ins stop syncing on this Apple TV") { confirmLock = true }
                .alert("Lock sync on this Apple TV?", isPresented: $confirmLock) {
                    Button("Lock", role: .destructive) { cloud.lock() }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Keys and sign-ins here stay, but stop syncing until the passphrase is entered again.") }
        }
    }

    static func sealText(_ state: CloudSync.SealState, changing: Bool) -> String {
        if changing { return "Your other devices will ask for the new one. Keys only kept under the old passphrase are replaced with what this Apple TV has." }
        switch state {
        case .locked: return "Enter your sync passphrase to bring keys and sign-ins: debrid and API keys, Trakt and other trackers, the PIN, addons and channel lists. If you haven't made one yet, what you type here becomes it."
        case .wrong: return "Enter your sync passphrase to bring keys and sign-ins."
        case .changed: return "The passphrase was changed on another device. Enter the new one to keep keys and sign-ins in sync."
        case .ready: return "Keys, sign-ins, the PIN and addons are kept in sync, locked with your passphrase."
        }
    }

    private var status: String {
        if cloud.needsSignIn { return "Signed out by GitHub" }
        if cloud.isSyncing { return "Syncing…" }
        guard let at = cloud.syncedAt else { return "Not synced yet" }
        return Date().timeIntervalSince(at) < 60 ? "Last synced just now" : "Last synced " + at.formatted(.relative(presentation: .named))
    }
}
