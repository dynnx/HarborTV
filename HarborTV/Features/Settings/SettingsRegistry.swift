import SwiftUI

/// A settings section contributed by another feature (player, music, live TV, home …).
struct SettingsExtraSection: Identifiable {
    let id: String
    let title: String
    let symbol: String
    /// Position among all sections. Built-in sections use 10…420 (see `SettingsCatalog`).
    let order: Int
    let view: () -> AnyView

    init(id: String, title: String, symbol: String, order: Int, view: @escaping () -> AnyView) {
        self.id = id; self.title = title; self.symbol = symbol; self.order = order; self.view = view
    }

    init<V: View>(id: String, title: String, symbol: String, order: Int, @ViewBuilder content: @escaping () -> V) {
        self.init(id: id, title: title, symbol: symbol, order: order, view: { AnyView(content()) })
    }
}

/// Where features plug their settings into the Settings room without the room importing them.
/// An extra section whose id matches a built-in one ("player", "live", "home", "addons" …) replaces it.
enum SettingsRegistry {
    static var extraSections: [SettingsExtraSection] = []

    static func register(_ section: SettingsExtraSection) {
        extraSections.removeAll { $0.id == section.id }
        extraSections.append(section)
    }

    static func register<V: View>(id: String, title: String, symbol: String, order: Int, @ViewBuilder content: @escaping () -> V) {
        register(SettingsExtraSection(id: id, title: title, symbol: symbol, order: order, content: content))
    }
}

/// One row of the Settings room after built-in and registered sections are merged.
struct SettingsSectionEntry: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let order: Int
    /// The current state shown on the row ("Signed out", "3 profiles").
    var summary: () -> String? = { nil }
    let view: () -> AnyView

    var group: SettingsSectionGroup { SettingsSectionGroup(order: order) }
}

enum SettingsSectionGroup: Int, CaseIterable, Identifiable {
    case you, sources, watching, look, system

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .you: return "You"
        case .sources: return "Sources"
        case .watching: return "Watching"
        case .look: return "Look"
        case .system: return "System"
        }
    }

    init(order: Int) {
        switch order {
        case ..<100: self = .you
        case ..<200: self = .sources
        case ..<300: self = .watching
        case ..<400: self = .look
        default: self = .system
        }
    }
}

/// The section list: built-in sections, with registered ones merged in by id and order.
@MainActor
enum SettingsCatalog {
    static func sections() -> [SettingsSectionEntry] {
        var byID: [String: SettingsSectionEntry] = [:]
        var order: [String] = []
        for entry in builtIn {
            byID[entry.id] = entry
            order.append(entry.id)
        }
        for extra in SettingsRegistry.extraSections {
            if byID[extra.id] == nil { order.append(extra.id) }
            let summary = byID[extra.id]?.summary ?? { nil }
            byID[extra.id] = SettingsSectionEntry(id: extra.id, title: extra.title, symbol: extra.symbol, order: extra.order,
                                                  summary: summary, view: extra.view)
        }
        return order.compactMap { byID[$0] }.sorted { $0.order < $1.order }
    }

    static func entry(id: String) -> SettingsSectionEntry? {
        sections().first { $0.id == id }
    }

    private static func entry<V: View>(_ id: String, _ title: String, _ symbol: String, _ order: Int,
                                       summary: @escaping () -> String? = { nil }, @ViewBuilder _ view: @escaping () -> V) -> SettingsSectionEntry {
        SettingsSectionEntry(id: id, title: title, symbol: symbol, order: order, summary: summary, view: { AnyView(view()) })
    }

    private static func pending(_ id: String, _ title: String, _ symbol: String, _ order: Int, _ message: String) -> SettingsSectionEntry {
        entry(id, title, symbol, order) { SettingsPendingSection(symbol: symbol, title: title, message: message) }
    }

    private static var builtIn: [SettingsSectionEntry] {
        let settings = AppSettings.shared
        return [
            entry("harbor", "Pier account", "person.badge.key.fill", 5,
                  summary: { CloudSync.shared.account?.login ?? "Sign in with GitHub" }) { SettingsHarborAccountSection() },
            entry("account", "Stremio account", "person.crop.circle", 10,
                  summary: { StremioAccount.shared.email ?? "Signed out" }) { SettingsAccountSection() },
            entry("profiles", "Profiles", "person.2.fill", 20,
                  summary: { settings.profiles.count == 1 ? settings.activeProfile.name : "\(settings.profiles.count) profiles" }) { SettingsProfilesSection() },
            entry("parental", "Parental controls", "figure.and.child.holdinghands", 30,
                  summary: { settings.activeProfile.isKid ? "Kid profile" : (settings[.showAdult] ? "Adult content shown" : "Adult content hidden") }) { SettingsParentalSection() },

            entry("addons", "Addons", "puzzlepiece.extension.fill", 110,
                  summary: { "\(AddonStore.shared.enabledAddons.count) on" }) { SettingsAddonsSection() },
            entry("keys", "API keys", "key.fill", 120,
                  summary: { settings[.tmdbKey].nilIfEmpty == nil ? "No TMDB key" : "TMDB connected" }) { SettingsKeysSection() },
            entry("debrid", "Debrid services", "bolt.horizontal.circle.fill", 130,
                  summary: {
                      let names = DebridAccounts.shared.configured.map(\.name)
                      return names.isEmpty ? "None" : names.joined(separator: ", ")
                  }) { SettingsDebridSection() },
            entry("streams", "Streams", "list.bullet.rectangle.fill", 140,
                  summary: { SettingsStreamLabels.sort(settings[.streamSort]) }) { SettingsStreamsSection() },
            entry("integrations", "Trakt, Simkl and servers", "arrow.triangle.2.circlepath", 150,
                  summary: {
                      var parts: [String] = []
                      if TraktService.shared.isConnected { parts.append("Trakt") }
                      if SimklService.shared.isConnected { parts.append("Simkl") }
                      parts += MediaServerStore.shared.connections.map(\.name)
                      return parts.isEmpty ? "Not connected" : parts.joined(separator: ", ")
                  }) { SettingsIntegrationsSection() },

            pending("player", "Player", "play.rectangle.fill", 210,
                    "Playback, skipping, video and audio options appear here once the player is part of this build."),
            entry("subtitles", "Subtitles", "captions.bubble.fill", 220,
                  summary: { SettingsLocaleData.summary(settings[.subtitleLanguages]) }) { SettingsSubtitlesSection() },
            entry("languages", "Languages and region", "globe", 230,
                  summary: { "\(SettingsLocaleData.languageName(settings[.metadataLanguage])) · \(SettingsLocaleData.regionName(settings[.region]))" }) { SettingsLanguagesSection() },
            pending("live", "Live TV", "dot.radiowaves.left.and.right", 240,
                    "Playlists, Xtream accounts and the TV guide are managed here once Live TV is part of this build."),

            entry("appearance", "Appearance", "paintpalette.fill", 310,
                  summary: { HarborTheme.named(settings[.themeID]).name }) { SettingsAppearanceSection() },
            pending("home", "Home screen", "house.fill", 320,
                    "Row order and what Home shows are arranged here once Home is part of this build."),

            entry("advanced", "Advanced", "wrench.and.screwdriver.fill", 410) { SettingsAdvancedSection() },
            entry("updates", "Updates", "arrow.down.circle.fill", 415,
                  summary: { "\(UpdateChecker.shared.channel.title) · \(UpdateChecker.shared.summary)" }) { SettingsUpdatesSection() },
            entry("about", "About", "info.circle.fill", 420, summary: { "Version \(SettingsAppInfo.version)" }) { SettingsAboutSection() },
        ]
    }
}

/// Shown for a section whose owner has not registered its view.
struct SettingsPendingSection: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        StatusView(symbol: symbol, title: "\(title) settings are not available", message: message)
            .frame(maxWidth: .infinity, minHeight: 520)
    }
}

enum SettingsAppInfo {
    /// The full version, beta suffix included ("1.3.0-beta.2"), from Info.plist `HarborVersion`.
    static var version: String { HarborVersion.current.description }
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String ?? "1"
    }
    static let upstreamURL = "https://github.com/HarborCommunity/Harbor"
    /// PIER Community on Discord. This invite never expires.
    static let discordURL = "https://discord.gg/XyCFpTjRcE"
}
