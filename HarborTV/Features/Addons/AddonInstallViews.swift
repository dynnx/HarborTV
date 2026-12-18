import SwiftUI

extension AddonsRoomModel {
    static var removalNote: String {
        StremioAccount.shared.isSignedIn
            ? "It is also removed from your Stremio account, so it disappears from your other devices."
            : "Its catalogs, streams and subtitles stop showing up. You can install it again at any time."
    }

    /// Install from something a person typed or scanned. Refuses a link that still needs configuring, because
    /// installing an unconfigured manifest gives an addon that answers nothing.
    func installTyped(_ input: String) async -> String? {
        let url: String
        do {
            url = try StremioAddonURL.manifestURL(from: input)
            let fetched = try await AddonStore.fetchManifest(url)
            if fetched.manifest.behaviorHints?.configurationRequired == true {
                return "\(fetched.manifest.name) has to be set up first. Finish its configure page on a phone, then use the personalised link it gives you."
            }
        } catch {
            return error.localizedDescription
        }
        return await install(manifestURL: url)
    }
}

/// "Add by URL": one text field for a manifest URL or a stremio:// link.
struct AddonURLEntryView: View {
    var prefill = ""
    @State private var text = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var model = AddonsRoomModel.shared
    @FocusState private var fieldFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    static func route(prefill: String = "") -> Route {
        Route(id: "addons-add-by-url:\(prefill)") { AddonURLEntryView(prefill: prefill) }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Add by URL").font(.harborTitle).foregroundStyle(theme.ink)
                    Text("Enter an addon's manifest link. A stremio:// link or the address of its configure page works too.")
                        .font(.harborBody).foregroundStyle(theme.inkMuted)
                }
                TextField("https://example.com/manifest.json", text: $text)
                    .font(.harborLabel)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($fieldFocused)
                    .onSubmit { Task { await install() } }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.harborLabel).foregroundStyle(theme.danger).lineLimit(4)
                }
                HStack(spacing: 18) {
                    Button {
                        Task { await install() }
                    } label: {
                        if busy { HStack(spacing: 12) { ProgressView(); Text("Checking the addon") } } else { Text("Install") }
                    }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .disabled(busy || text.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") { dismiss() }.buttonStyle(HarborButtonStyle(.ghost))
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .focusSection()

            VStack(alignment: .leading, spacing: 22) {
                AddonHelpLine(symbol: "iphone", title: "Type it on your iPhone",
                              text: "When the keyboard opens, your iPhone offers to type for this Apple TV. Paste the link there instead of spelling it out.")
                AddonHelpLine(symbol: "link", title: "What works",
                              text: "https://…/manifest.json, stremio://…/manifest.json, or an addon address ending in /configure.")
                AddonHelpLine(symbol: "arrow.triangle.2.circlepath", title: "Even easier",
                              text: "Install the addon in any Stremio app on your account, then press Sync from account in the Addons room.")
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(30)
            .background(theme.addonPanelFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 70)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .defaultFocus($fieldFocused, true)
        .onAppear { if text.isEmpty { text = prefill } }
    }

    private func install() async {
        guard !busy else { return }
        busy = true
        failure = nil
        let problem = await model.installTyped(text)
        busy = false
        if let problem { failure = problem } else { dismiss() }
    }
}

struct AddonHelpLine: View {
    let symbol: String
    let title: String
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            Image(systemName: symbol).font(.system(size: 32, weight: Studio.on ? .regular : .medium)).foregroundStyle(theme.addonSymbolInk).frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.harborLabel).fontWeight(Studio.on ? .semibold : .bold).foregroundStyle(theme.ink)
                Text(text).font(.harborCaption).foregroundStyle(theme.inkMuted).lineSpacing(3)
            }
        }
    }
}

/// Confirmation for an install that arrived as a link: shows what the addon is before anything is added.
struct AddonInstallConfirmView: View {
    let pending: AddonPendingInstall
    /// Called after the cover closes, to open the addon's page (used when it needs setting up first).
    let openDetails: (AddonSummary) -> Void

    @State private var state: Loadable<AddonSummary> = .loading
    @State private var busy = false
    @State private var failure: String?
    @State private var model = AddonsRoomModel.shared
    @State private var settings = AppSettings.shared
    @FocusState private var primaryFocused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            theme.background
            switch state {
            case .idle, .loading:
                LoadingView(caption: "Reading the addon")
            case .failed(let message):
                VStack(spacing: 10) {
                    StatusView(symbol: "exclamationmark.triangle", title: "This addon link did not work", message: message,
                               actionTitle: "Try again") { Task { await load() } }
                    Button("Close") { close() }.buttonStyle(HarborButtonStyle(.ghost))
                }
            case .loaded(let addon):
                content(addon)
            }
        }
        .task(id: pending.id) { await load() }
    }

    private func content(_ addon: AddonSummary) -> some View {
        let blockedAdult = addon.isAdult && !settings[.showAdult]
        let alreadyInstalled = AddonStore.shared.isInstalled(manifestURL: addon.manifestURL)
        return VStack(spacing: 28) {
            AddonEyebrow(text: "Install addon")
            AddonLogoView(addon: addon, size: Studio.on ? 140 : 170)
            VStack(spacing: 10) {
                Text(addon.name).font(.harborTitle).foregroundStyle(theme.ink).multilineTextAlignment(.center)
                Text([addon.version.map { "v\($0)" }, addon.host, addon.providesLabels.joined(separator: " · ").nilIfEmpty]
                    .compactMap { $0 }.joined(separator: Studio.on ? " · " : "   ·   "))
                    .font(.harborLabel).foregroundStyle(theme.inkMuted)
                if let description = addon.description {
                    Text(description).font(.harborBody).foregroundStyle(theme.inkMuted)
                        .multilineTextAlignment(.center).lineLimit(4).frame(maxWidth: 1000)
                }
            }
            Group {
                if blockedAdult {
                    Text("This is an adult addon. Adult addons are hidden on this profile.")
                } else if addon.requiresConfiguration {
                    Text("This link is not set up yet. The addon has to be configured on a phone before it can be installed.")
                } else if alreadyInstalled {
                    Text("Already installed. Installing again refreshes it.")
                } else {
                    Text("Only install addons from sources you trust. An addon can see what you browse and play through it.")
                }
            }
            .font(.harborCaption).foregroundStyle(theme.addonHintInk).multilineTextAlignment(.center).frame(maxWidth: 900)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").font(.harborLabel).foregroundStyle(theme.danger)
            }
            HStack(spacing: 18) {
                if blockedAdult {
                    Button("Close") { close() }.buttonStyle(HarborButtonStyle(.primary)).focused($primaryFocused)
                } else if addon.requiresConfiguration {
                    Button {
                        close()
                        openDetails(addon)
                    } label: { Label("Set up on a phone", systemImage: "qrcode") }
                    .buttonStyle(HarborButtonStyle(.primary)).focused($primaryFocused)
                    Button("Cancel") { close() }.buttonStyle(HarborButtonStyle(.ghost))
                } else {
                    Button {
                        Task { await install(addon) }
                    } label: {
                        if busy { HStack(spacing: 12) { ProgressView(); Text("Installing") } } else { Text("Install") }
                    }
                    .buttonStyle(HarborButtonStyle(.primary)).focused($primaryFocused).disabled(busy)
                    Button("Cancel") { close() }.buttonStyle(HarborButtonStyle(.ghost)).disabled(busy)
                }
            }
            .padding(.top, 8)
        }
        .padding(80)
        .defaultFocus($primaryFocused, true)
    }

    private func load() async {
        state = .loading
        do {
            let fetched = try await AddonStore.fetchManifest(pending.manifestURL)
            let base = AddonSummary(manifestURL: pending.manifestURL, manifest: fetched.manifest)
            state = .loaded(base.enriched(with: model.listed(manifestID: base.manifestID)))
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func install(_ addon: AddonSummary) async {
        busy = true
        failure = nil
        let problem = await model.install(manifestURL: addon.manifestURL)
        busy = false
        if let problem { failure = problem } else { close() }
    }

    private func close() {
        if model.pendingInstall?.id == pending.id { model.pendingInstall = nil }
    }
}

// MARK: - Configuration on a TV

/// How to get a configurable addon onto an Apple TV, which has no web view: set it up on a phone, then either
/// sync it from the Stremio account or enter the personalised link.
struct AddonConfigurePanel: View {
    let addon: AddonSummary
    /// Called once the configured addon is installed here.
    var onInstalled: (() -> Void)? = nil

    @State private var store = AddonStore.shared
    @State private var model = AddonsRoomModel.shared
    @State private var syncing = false
    @State private var installingDefault = false
    @State private var status: String?
    @State private var statusIsError = false
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let account = StremioAccount.shared
        let installed = store.installedCopy(of: addon)
        HStack(alignment: .top, spacing: 56) {
            VStack(spacing: 14) {
                QRCodeView(string: addon.configureURL, size: 300)
                Text("Scan with your phone's camera").font(.harborCaption).foregroundStyle(theme.inkMuted)
                Text(addon.host).font(.harborTiny).foregroundStyle(theme.addonHintInk).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(installed == nil ? "Set up \(addon.name) on your phone" : "Change \(addon.name)'s settings on your phone")
                        .font(.harborRowTitle).foregroundStyle(theme.ink)
                    Text("This addon has its own settings page, and an Apple TV cannot open web pages. It takes a minute on a phone.")
                        .font(.harborLabel).foregroundStyle(theme.inkMuted)
                }
                step(1, "Scan the code", "The addon's settings page opens on your phone. Pick your options there.")
                if account.isSignedIn {
                    step(2, "Tap Install on that page and choose Stremio",
                         "Use a Stremio app signed in as \(account.email ?? "your account"). That saves the addon to your account.")
                    step(3, "Press Sync from account here", "The addon arrives with your settings. Nothing to type.")
                } else {
                    step(2, "Copy the install link from that page", "Most pages have a Copy link button next to Install.")
                    step(3, "Choose Add by URL here and paste it", "Your iPhone can type on the Apple TV when the keyboard opens. Or sign in to Stremio and sync instead.")
                }
                HStack(spacing: 16) {
                    if account.isSignedIn {
                        Button {
                            Task { await sync(previous: installed?.transportUrl) }
                        } label: {
                            if syncing { HStack(spacing: 12) { ProgressView(); Text("Checking your account") } }
                            else { Label("Sync from account", systemImage: "arrow.down.circle.fill") }
                        }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .disabled(syncing)
                        Button { navigate(AddonURLEntryView.route()) } label: { Label("Add by URL", systemImage: "link") }
                            .buttonStyle(HarborButtonStyle(.secondary))
                    } else {
                        Button { navigate(AddonURLEntryView.route()) } label: { Label("Add by URL", systemImage: "link") }
                            .buttonStyle(HarborButtonStyle(.primary))
                        Button { navigate(.settings("account")) } label: { Label("Sign in to Stremio", systemImage: "person.crop.circle.badge.plus") }
                            .buttonStyle(HarborButtonStyle(.secondary))
                    }
                    if installed == nil, !addon.requiresConfiguration {
                        Button {
                            Task { await installDefault() }
                        } label: {
                            if installingDefault { HStack(spacing: 12) { ProgressView(); Text("Installing") } } else { Text("Install with defaults") }
                        }
                        .buttonStyle(HarborButtonStyle(.ghost))
                        .disabled(installingDefault)
                    }
                }
                .padding(.top, 6)
                if let status {
                    Label(status, systemImage: statusIsError ? "info.circle.fill" : "checkmark.circle.fill")
                        .font(.harborLabel).foregroundStyle(statusIsError ? theme.inkMuted : theme.addonGoodInk).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(40)
        .background(theme.surface.opacity(Studio.on ? 1 : 0.75), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(theme.edgeSoft, lineWidth: Studio.on ? 0 : 1))
        .focusSection()
    }

    private func step(_ number: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 18) {
            AddonStepNumber(number: number)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.harborLabel).fontWeight(Studio.on ? .semibold : .bold).foregroundStyle(theme.ink)
                Text(text).font(.harborCaption).foregroundStyle(theme.inkMuted)
            }
        }
    }

    private func sync(previous: String?) async {
        syncing = true
        defer { syncing = false }
        _ = await model.syncFromAccount()
        let copy = store.installedCopy(of: addon)
        if let copy, copy.transportUrl != previous {
            statusIsError = false
            status = "\(copy.manifest.name) is installed with your settings."
            model.announce("\(copy.manifest.name) arrived from your Stremio account.")
            onInstalled?()
        } else if copy != nil {
            statusIsError = true
            status = "Your account still has the same version. Tap Install on the settings page first, then sync again."
        } else {
            statusIsError = true
            status = "Not in your account yet. Finish on your phone (Install, then open in Stremio) and sync again."
        }
    }

    private func installDefault() async {
        installingDefault = true
        let problem = await model.install(manifestURL: addon.manifestURL)
        installingDefault = false
        if let problem {
            statusIsError = true
            status = problem
        } else {
            onInstalled?()
        }
    }
}

/// The configure panel as its own screen (Configure / Reconfigure on an addon's page).
struct AddonConfigureView: View {
    let addon: AddonSummary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    static func route(_ addon: AddonSummary) -> Route {
        Route(id: "addon-configure:\(addon.manifestURL)") { AddonConfigureView(addon: addon) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                HStack(spacing: 24) {
                    AddonLogoView(addon: addon, size: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        AddonEyebrow(text: "Configure")
                        Text(addon.name).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(1)
                    }
                }
                AddonConfigurePanel(addon: addon) { dismiss() }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 50)
            .padding(.bottom, 80)
        }
    }
}

// MARK: - Are you sure?

extension View {
    /// Asks before something goes away: the system alert in the classic look, a Studio dialog otherwise.
    func confirmsStep(_ title: String, message: String? = nil, yes: String = "Remove", no: String = "Cancel",
                  isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        modifier(ConfirmStep(title: title, message: message, yes: yes, no: no, isPresented: isPresented, perform: perform))
    }
}

private struct ConfirmStep: ViewModifier {
    let title: String
    let message: String?
    let yes: String
    let no: String
    @Binding var isPresented: Bool
    let perform: () -> Void
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let studio = Studio.on
        content
            .alert(title, isPresented: Binding(get: { isPresented && !studio }, set: { isPresented = $0 })) {
                Button(yes, role: .destructive, action: perform)
                Button(no, role: .cancel) {}
            } message: {
                if let message { Text(message) }
            }
            .fullScreenCover(isPresented: Binding(get: { isPresented && studio }, set: { isPresented = $0 })) {
                ConfirmDialog(title: title, message: message, yes: yes, no: no, isPresented: $isPresented, perform: perform)
                    .environment(\.theme, theme)
                    .presentationBackground(.clear)
            }
    }
}

private struct ConfirmDialog: View {
    /// State, so the words stay as they were while the dialog closes.
    @State var title: String
    @State var message: String?
    let yes: String
    let no: String
    @Binding var isPresented: Bool
    let perform: () -> Void
    @FocusState private var noFocused: Bool

    var body: some View {
        StudioDialog(title: title, message: message) {
            HStack(spacing: 18) {
                Button(no) { isPresented = false }.buttonStyle(.studio()).focused($noFocused)
                Button(yes, role: .destructive) {
                    perform()
                    isPresented = false
                }
                .buttonStyle(.studio(.danger))
            }
        }
        .defaultFocus($noFocused, true)
    }
}
