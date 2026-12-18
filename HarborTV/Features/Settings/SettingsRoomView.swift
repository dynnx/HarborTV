import SwiftUI
import Observation

/// The Settings room: every section as a row showing its current state; a click pushes the section.
struct SettingsRoomView: View {
    var body: some View {
        SettingsLockGate { SettingsOverview() }
    }
}

/// A settings section as a pushed screen (`Destinations.settings`). No id, or one nobody owns, shows the overview.
struct SettingsSectionView: View {
    let section: String?

    init(section: String? = nil) { self.section = section }

    var body: some View {
        SettingsLockGate {
            if let section, let entry = SettingsCatalog.entry(id: Self.canonical(section)) {
                SettingsPage(title: entry.title) { entry.view() }
            } else {
                SettingsOverview()
            }
        }
    }

    /// Other features link with a few spellings of the same place.
    static func canonical(_ id: String) -> String {
        switch id.lowercased() {
        case "apikeys", "api-keys", "tmdb", "metadata": return "keys"
        case "stremio": return "account"
        case "trakt", "simkl", "servers", "trackers": return "integrations"
        case "theme", "themes": return "appearance"
        case "language", "region": return "languages"
        case "iptv": return "live"
        case "kids": return "parental"
        default: return id.lowercased()
        }
    }
}

private struct SettingsOverview: View {
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @FocusState private var focus: String?
    private let columns = [GridItem(.flexible(), spacing: 22), GridItem(.flexible(), spacing: 22)]

    var body: some View {
        let sections = SettingsCatalog.sections()
        let profile = AppSettings.shared.activeProfile
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Studio.on ? 44 : 30) {
                if Studio.on {
                    StudioPageHeader(title: "Settings", subtitle: "Everything here is saved for \(profile.name).") {
                        SettingsProfileAvatar(profile: profile, size: 72)
                    }
                    .padding(.horizontal, -Metrics.gutter)
                } else {
                    HStack(alignment: .center, spacing: 28) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Settings").font(.harborTitle).foregroundStyle(theme.ink)
                            Text("Everything here is saved for \(profile.name).").font(.harborBody).foregroundStyle(theme.inkMuted)
                        }
                        Spacer()
                        SettingsProfileAvatar(profile: profile, size: 84)
                    }
                }
                ForEach(SettingsSectionGroup.allCases) { group in
                    let rows = sections.filter { $0.group == group }
                    if !rows.isEmpty {
                        VStack(alignment: .leading, spacing: Studio.on ? 16 : 12) {
                            if Studio.on {
                                Text(group.title).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(theme.ink)
                                    .padding(.leading, 8).accessibilityAddTraits(.isHeader)
                            } else {
                                Text(group.title.uppercased()).font(.harborTiny).tracking(2).foregroundStyle(theme.inkSubtle).padding(.leading, 6)
                            }
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                                ForEach(rows) { entry in
                                    Button { navigate(.settingsSection(entry.id)) } label: {
                                        ListRowLabel(symbol: Studio.on ? entry.symbol.replacingOccurrences(of: ".fill", with: "") : entry.symbol, title: entry.title, value: entry.summary(), showsChevron: true)
                                    }
                                    .buttonStyle(ListRowButtonStyle())
                                    .focused($focus, equals: entry.id)
                                }
                            }
                        }
                        .focusSection()
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .defaultFocus($focus, sections.first?.id)
    }
}

// MARK: - Kid profile lock

/// Whether Settings is open to the active profile. A kid profile, and one that locks Settings, needs the PIN once per visit.
@MainActor
@Observable
final class SettingsLock {
    static let shared = SettingsLock()
    private var unlockedProfileID: String?

    private init() {}

    /// The PIN that guards parental actions: the active profile's own, else the first adult profile's that has one.
    static var parentPIN: String {
        let settings = AppSettings.shared
        if let own = settings.activeProfile.pin.nilIfEmpty { return own }
        return settings.profiles.first { !$0.isKid && !$0.pin.isEmpty }?.pin ?? ""
    }

    var isLocked: Bool {
        let settings = AppSettings.shared
        let wanted = settings.activeProfile.isKid || (settings[.lockSettings] && !settings.activeProfile.pin.isEmpty)
        return wanted && !Self.parentPIN.isEmpty && unlockedProfileID != settings.activeProfileID
    }

    func unlock() { unlockedProfileID = AppSettings.shared.activeProfileID }
    func lock() { unlockedProfileID = nil }
}

private struct SettingsLockGate<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.theme) private var theme
    @State private var askingPIN = false

    var body: some View {
        if SettingsLock.shared.isLocked {
            VStack(spacing: 26) {
                StatusView(symbol: "lock.fill", title: "Settings are locked",
                           message: AppSettings.shared.activeProfile.isKid ? "This is a kid profile. A grown-up can open Settings with their PIN."
                               : "Enter the PIN of \(AppSettings.shared.activeProfile.name) to open Settings.")
                HStack(spacing: 24) {
                    Button("Enter PIN") { askingPIN = true }.buttonStyle(HarborButtonStyle(.primary))
                    Button("Switch profile") {
                        NotificationCenter.default.post(name: .harborShowProfilePicker, object: nil)
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .fullScreenCover(isPresented: $askingPIN) {
                SettingsPinPad(title: AppSettings.shared.activeProfile.isKid ? "Parent PIN" : "Enter the PIN", subtitle: "Enter the PIN to open Settings", expected: SettingsLock.parentPIN,
                               onComplete: { _ in askingPIN = false; SettingsLock.shared.unlock() },
                               onCancel: { askingPIN = false })
                    .settingsCoverChrome(theme)
            }
        } else {
            content()
        }
    }
}
