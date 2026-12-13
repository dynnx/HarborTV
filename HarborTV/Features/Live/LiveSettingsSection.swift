import SwiftUI

/// The Settings room's "live" section: playlists, then Live TV preferences. Self-contained; embed it in a ScrollView.
struct LiveSettingsSection: View {
    @State private var store = IPTVStore.shared
    @State private var settings = AppSettings.shared
    @State private var confirmingHistory = false
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    init() {}

    /// Whole and half hours either side of zero, enough for any provider's timezone slip.
    private static let offsets: [Double] = stride(from: -12.0, through: 12.0, by: 0.5).map { $0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            block("Playlists") {
                LiveSourcesList()
            }
            block("Playback") {
                PickerRow(symbol: "antenna.radiowaves.left.and.right", title: "Xtream stream format",
                          detail: "MPEG-TS starts fastest. HLS copes better with unstable connections. Applies after the next refresh.",
                          options: ["ts", "m3u8"], selection: settings.binding(.iptvLiveContainer)) { $0 == "ts" ? "MPEG-TS" : "HLS" }
            }
            block("TV guide") {
                PickerRow(symbol: "clock.arrow.2.circlepath", title: "Guide time offset",
                          detail: "Shift every listing when your provider's guide is off by a timezone.",
                          options: Self.offsets, selection: settings.binding(.iptvEPGOffsetHours)) { Self.offsetLabel($0) }
                Button {
                    store.refreshGuides(force: true)
                } label: {
                    ListRowLabel(symbol: "calendar.badge.clock", title: "Refresh guide data", detail: "Guides refresh on their own every few hours.")
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(!store.hasPlaylists)
            }
            block("Channels") {
                if !store.countries.isEmpty {
                    Text("Countries found in your playlists. Pick some to show only their groups as rails in Live TV.")
                        .font(.harborCaption).foregroundStyle(theme.inkMuted)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 14) {
                            Chip(title: "All", selected: store.selectedCountries.isEmpty) { store.clearCountries() }
                            ForEach(store.countries) { country in
                                Chip(title: "\(country.name)  \(country.count.formatted())", selected: store.selectedCountries.contains(country.code)) {
                                    store.toggleCountry(country.code)
                                }
                            }
                        }
                        .padding(.vertical, 14)
                    }
                    .scrollClipDisabled()
                    .padding(.vertical, -6)
                    .focusSection()
                }
                Button {
                    store.resetGroups()
                } label: {
                    ListRowLabel(symbol: "eye", title: "Show hidden groups and unpin all",
                                 detail: "Long-press a group chip or a channel in Live TV to hide or pin its group.",
                                 value: groupSummary)
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(store.hiddenGroups.isEmpty && store.pinnedGroups.isEmpty)
                Button {
                    confirmingHistory = true
                } label: {
                    ListRowLabel(symbol: "clock.badge.xmark", title: "Clear watch history",
                                 detail: "Empties Recently watched and Most watched. Favorites and pins stay.",
                                 value: store.stats.isEmpty ? "Empty" : LiveFormat.count(store.stats.count, "channel"))
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(store.stats.isEmpty)
            }
        }
        .task { store.start() }
        .alert("Clear Live TV watch history?", isPresented: $confirmingHistory) {
            Button("Clear", role: .destructive) { store.clearHistory() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var groupSummary: String {
        var parts: [String] = []
        if !store.hiddenGroups.isEmpty { parts.append("\(store.hiddenGroups.count) hidden") }
        if !store.pinnedGroups.isEmpty { parts.append("\(store.pinnedGroups.count) pinned") }
        return parts.isEmpty ? "None" : parts.joined(separator: ", ")
    }

    private static func offsetLabel(_ hours: Double) -> String {
        if hours == 0 { return "None" }
        let text = hours == hours.rounded() ? String(Int(abs(hours))) : String(format: "%.1f", abs(hours))
        return "\(hours > 0 ? "+" : "−")\(text) h"
    }

    private func block<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title.uppercased()).font(.harborTiny).tracking(2).foregroundStyle(theme.inkSubtle)
            content()
        }
    }
}
