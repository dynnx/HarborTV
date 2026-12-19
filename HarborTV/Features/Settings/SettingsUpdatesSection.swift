import SwiftUI

/// Settings → Updates: the channel, this version and "Check now". The Apple TV cannot install an update by itself,
/// so a found update is shown with a QR code of its release page (`UpdateNoticeView`).
struct SettingsUpdatesSection: View {
    @State private var updates = UpdateChecker.shared

    var body: some View {
        let channel = Binding(get: { updates.channel.rawValue }, set: { updates.channel = UpdateChannel(rawValue: $0) ?? .public })
        SettingsStack {
            SettingsLinkRow(symbol: "arrow.triangle.branch", title: "Channel", detail: updates.channel.detail, value: updates.channel.title) {
                SettingsChoiceScreen.route(id: "update-channel", title: "Update channel",
                                           subtitle: "Beta gets new versions first and more often. Public gets only tested releases.",
                                           options: UpdateChannel.allCases.map { SettingsOption(id: $0.rawValue, name: $0.title, detail: $0.detail) },
                                           selection: channel)
            }
            SettingsInfoRow(symbol: "info.circle", title: "This version", value: updates.current.description)
            if let found = updates.found {
                SettingsActionRow(symbol: "arrow.down.circle.fill", title: "Pier \(found.version?.description ?? found.tag) is ready",
                                  detail: "See what's new and how to get it") { updates.showFound() }
            }
            SettingsActionRow(symbol: "arrow.clockwise", title: "Check now", detail: statusLine, busy: updates.status == .checking) {
                Task { await updates.check(manual: true) }
            }
            SettingsNote("Pier looks on GitHub for a new version when it opens, at most every 6 hours. The Apple TV can't install it by itself: scan the code it shows with your phone, then install it again with Sideloadly or atvloadly, or run install.sh again on your Mac.")
        }
    }

    private var statusLine: String {
        switch updates.status {
        case .failed(let message): return message
        case .checking: return "Looking on GitHub…"
        default:
            guard let last = updates.lastCheck else { return "Not checked yet" }
            let when = last.formatted(.relative(presentation: .named))
            return updates.found == nil ? "Up to date · checked \(when)" : "Checked \(when)"
        }
    }
}

/// A newer Harbor: version, notes and a QR code of the release page to open on a phone.
struct UpdateNoticeView: View {
    let release: UpdateRelease
    @Environment(\.theme) private var theme
    @FocusState private var laterFocused: Bool
    private var updates: UpdateChecker { .shared }

    var body: some View {
        ZStack {
            theme.background
            HStack(alignment: .center, spacing: 90) {
                VStack(alignment: .leading, spacing: 22) {
                    if Studio.on {
                        Text(release.isBeta ? "Beta update" : "Update").font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted)
                    } else {
                        Text(release.isBeta ? "BETA UPDATE" : "UPDATE").font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Pier \(release.version?.description ?? release.tag)").font(.harborTitle).foregroundStyle(theme.ink)
                        Text(subtitle).font(.harborLabel).foregroundStyle(theme.inkMuted)
                    }
                    if !release.notes.isEmpty {
                        Text(notes).font(Studio.on ? .studio(Studio.labelSize) : .harborBody).foregroundStyle(theme.inkMuted)
                            .lineLimit(10).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Scan the code with your phone to open the release, then install \(release.asset?.lastPathComponent ?? UpdateFeed.assetName) with Sideloadly or atvloadly, or run install.sh again on your Mac.")
                        .font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle).fixedSize(horizontal: false, vertical: true)
                    Button("Later") { updates.close() }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused($laterFocused)
                        .padding(.top, 10)
                }
                .frame(maxWidth: 1000, alignment: .leading)
                VStack(spacing: 14) {
                    QRCodeView(string: release.page.absoluteString, size: 320)
                    Text("Release page").font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
                }
                .settingsPanel()
            }
            .padding(.horizontal, Metrics.gutter)
        }
        .defaultFocus($laterFocused, true)
    }

    private var subtitle: String {
        var parts = ["You have \(updates.current)"]
        if let date = release.published { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: "   ·   ")
    }

    private var notes: AttributedString {
        (try? AttributedString(markdown: release.notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(release.notes)
    }
}

extension View {
    /// Checks for a newer Harbor when the rooms appear and when the app comes back (at most every 6 hours), and shows
    /// the notice when one is found. Never over the player or on a kid profile.
    func harborUpdateNotice() -> some View { modifier(UpdateNoticeModifier()) }
}

private struct UpdateNoticeModifier: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let updates = UpdateChecker.shared
        content
            .fullScreenCover(item: Binding(get: { PlayerPresenter.shared.current == nil && !AppSettings.shared.activeProfile.isKid ? updates.offer : nil },
                                           set: { if $0 == nil, updates.offer != nil { updates.close() } })) { release in
                UpdateNoticeView(release: release).settingsCoverChrome(theme)
            }
            .task { await checkIfDue() }
            .onChange(of: phase) { _, phase in if phase == .active { Task { await checkIfDue() } } }
    }

    private func checkIfDue() async {
        #if DEBUG
        // Screenshot and test runs (`HARBOR_TEST_*`) stay quiet unless a feed is given with `-debugUpdatesFeed`.
        if UserDefaults.standard.string(forKey: "debugUpdatesFeed") == nil,
           ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("HARBOR_TEST") }) { return }
        #endif
        await UpdateChecker.shared.checkIfDue()
    }
}
