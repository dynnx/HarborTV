import SwiftUI

/// The Stremio sign-in form, used by Settings and onboarding.
struct SettingsStremioSignInForm: View {
    var onSignedIn: () -> Void = {}
    @Environment(\.theme) private var theme
    @State private var email = ""
    @State private var password = ""
    @State private var failure: String?

    var body: some View {
        let account = StremioAccount.shared
        VStack(alignment: .leading, spacing: 18) {
            SettingsField(label: "Email", placeholder: "you@example.com", text: $email, contentType: .emailAddress, keyboard: .emailAddress)
            SettingsField(label: "Password", placeholder: "Stremio password", text: $password, secure: true, contentType: .password)
            Button(account.isWorking ? "Signing in…" : "Sign in") { signIn() }
                .buttonStyle(HarborButtonStyle(.primary))
                .disabled(account.isWorking || email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                .padding(.top, 6)
            if let failure { SettingsOutcomeLine(outcome: .failed(failure)) }
        }
    }

    private func signIn() {
        failure = nil
        let email = email, password = password
        Task {
            do {
                try await StremioAccount.shared.signIn(email: email, password: password)
                self.password = ""
                onSignedIn()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// What a Stremio account adds, as three short lines.
struct SettingsStremioBenefits: View {
    @Environment(\.theme) private var theme
    private static let lines: [(String, String)] = [
        ("puzzlepiece.extension.fill", "Your addons, in the order you arranged them"),
        ("books.vertical.fill", "Your library and watchlist"),
        ("play.circle.fill", "Continue Watching, kept in step with your other devices"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Self.lines, id: \.1) { symbol, text in
                HStack(spacing: 16) {
                    Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(Studio.on ? theme.inkMuted : theme.accent).frame(width: 40)
                    Text(text).font(.harborLabel).foregroundStyle(theme.ink)
                }
            }
        }
    }
}

/// Stremio account: sign in, what is synced, sync now, sign out.
struct SettingsAccountSection: View {
    @Environment(\.theme) private var theme
    @State private var confirmSignOut = false
    @State private var addonNote: String?
    @State private var libraryNote: String?
    @State private var syncingLibrary = false

    var body: some View {
        let account = StremioAccount.shared
        SettingsStack {
            if let user = account.user {
                HStack(spacing: 24) {
                    RemoteImage(url: account.avatarURL, maxPixel: 200) {
                        Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(theme.inkSubtle)
                    }
                    .frame(width: 96, height: 96).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(user.fullname?.nilIfEmpty ?? "Signed in").font(.harborRowTitle).foregroundStyle(theme.ink)
                        Text(user.email).font(.harborBody).foregroundStyle(theme.inkMuted)
                    }
                }
                .padding(.bottom, 10)
                .settingsBlock()

                SettingsHeading("Sync")
                SettingsActionRow(symbol: "puzzlepiece.extension", title: "Sync addons now",
                                  detail: addonNote ?? "\(AddonStore.shared.addons.count) addons on this profile",
                                  busy: AddonStore.shared.isSyncing) { syncAddons() }
                SettingsActionRow(symbol: "books.vertical", title: "Sync library now",
                                  detail: libraryNote ?? "\(LibraryStore.shared.items.count) titles in the library",
                                  busy: syncingLibrary) { syncLibrary() }
                SettingsNote("Addons and the library also sync on their own when Harbor opens and after every change.")

                SettingsHeading("Account")
                Button { confirmSignOut = true } label: {
                    ListRowLabel(symbol: "rectangle.portrait.and.arrow.right", title: "Sign out",
                                 detail: "Addons from the account and the library copy leave this profile")
                }
                .buttonStyle(ListRowButtonStyle())
                .alert("Sign out of Stremio?", isPresented: $confirmSignOut) {
                    Button("Sign out", role: .destructive) { account.signOut() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your account keeps everything. This profile goes back to the default addons.")
                }
            } else {
                HStack(alignment: .top, spacing: 70) {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Sign in with your Stremio account to bring everything with you.")
                            .font(.harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                        SettingsStremioSignInForm()
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    VStack(alignment: .leading, spacing: 22) {
                        SettingsStremioBenefits()
                        SettingsNote("No account yet? Create one for free at stremio.com on a phone or computer. Harbor works without one too: add addons from the Addons room.")
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                    .settingsPanel()
                }
                .settingsBlock()
            }
        }
    }

    private func syncAddons() {
        addonNote = nil
        Task {
            await AddonStore.shared.sync()
            addonNote = "Up to date: \(AddonStore.shared.addons.count) addons"
        }
    }

    private func syncLibrary() {
        libraryNote = nil
        syncingLibrary = true
        Task {
            await LibraryStore.shared.refresh(force: true)
            syncingLibrary = false
            if let problem = LibraryStore.shared.lastSyncError {
                libraryNote = "Could not sync: \(problem)"
            } else {
                libraryNote = "Up to date: \(LibraryStore.shared.items.count) titles"
            }
        }
    }
}
