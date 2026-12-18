import SwiftUI

/// The Settings room's "live" section: playlists, then Live TV preferences. Self-contained; embed it in a ScrollView.
struct LiveSettingsSection: View {
    @State private var store = IPTVStore.shared
    @State private var settings = AppSettings.shared
    @State private var guide = IPTVEPGStore.shared
    @State private var reminders = LiveReminders.shared
    @State private var recorder = LiveRecorder.shared
    @State private var scheduler = LiveRecordingScheduler.shared
    @State private var confirmingHistory = false
    @State private var confirmingCache = false
    @State private var confirmingMatches = false
    @State private var cacheBytes: Int64?
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    init() {}

    /// Whole and half hours either side of zero, enough for any provider's timezone slip.
    private static let offsets: [Double] = stride(from: -12.0, through: 12.0, by: 0.5).map { $0 }

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? 48 : 34) {
            block("Playlists", grouped: false) {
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
                Button {
                    confirmingMatches = true
                } label: {
                    ListRowLabel(symbol: "hand.point.up.left", title: "Forget guide matches you picked",
                                 detail: "To fix one channel, hold it in Live TV and choose Fix the guide.",
                                 value: guide.matches.isEmpty ? "None" : LiveFormat.count(guide.matches.count, "channel"))
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(guide.matches.isEmpty)
            }
            block("Reminders") {
                PickerRow(symbol: "bell", title: "Remind me", detail: "A message appears over the picture while Harbor is open, and again when the programme starts.",
                          options: [0, 2, 5, 10, 15], selection: settings.binding(.liveReminderLead)) { $0 == 0 ? "Only when it starts" : "\($0) minutes before" }
                link("bell.badge", "Your reminders", value: reminders.reminders.isEmpty && reminders.rules.isEmpty ? "None" : "\(reminders.reminders.count)", .liveReminders)
            }
            multiview
            recordings
            block("Channels") {
                ToggleRow(symbol: "newspaper", title: "News on the Live TV page",
                          detail: "Off keeps news rows away from the page. News channels are always in the guide, in search and in the group list.",
                          isOn: settings.binding(.liveShowNews))
                link("slider.horizontal.3", "Groups", detail: "Show, hide and pin groups, and put the pinned ones in order.", value: groupSummary, .liveGroups)
                link("star", "Order of favorites", value: store.favorites.isEmpty ? "None" : LiveFormat.count(store.favorites.count, "channel"), .liveFavoriteOrder)
                if !Studio.on, !store.countries.isEmpty { countries }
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
                Button {
                    confirmingCache = true
                } label: {
                    ListRowLabel(symbol: "arrow.triangle.2.circlepath", title: "Clear saved channel lists and guides",
                                 detail: "They are downloaded again. Playlists, favorites and recordings stay.",
                                 value: cacheBytes.map { LiveRecordingsView.size($0) })
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(!store.hasPlaylists)
            }
            // Chips don't fit in a card of rows, so they stand below it.
            if Studio.on, !store.countries.isEmpty {
                block("Countries", grouped: false) { countries }
            }
        }
        .task { store.start() }
        .task(id: "\(store.states.values.filter(\.isLoading).count)|\(guide.loading.count)") { cacheBytes = await store.cacheSize() }
        .alert("Clear saved channel lists and guides?", isPresented: $confirmingCache) {
            Button("Clear and download again") { store.clearCaches() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Forget every guide match you picked?", isPresented: $confirmingMatches) {
            Button("Forget", role: .destructive) { guide.clearMatches() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Harbor goes back to matching those channels by itself.")
        }
        .alert("Clear Live TV watch history?", isPresented: $confirmingHistory) {
            Button("Clear", role: .destructive) { store.clearHistory() }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var countries: some View {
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

    private var multiview: some View {
        block("Multiview") {
            PickerRow(symbol: "rectangle.split.2x2", title: "Channels at once",
                      detail: LiveMultiviewModel.maxTiles < LiveMultiviewModel.hardLimit ? "This Apple TV has room for two." : "More channels need a faster connection, and a provider that allows several streams.",
                      options: [2, 3, 4].filter { $0 <= LiveMultiviewModel.maxTiles }, selection: settings.binding(.liveMultiviewLayout)) { "\($0)" }
            PickerRow(symbol: "rectangle.3.group", title: "Layout", detail: "One large puts a channel of your choice beside smaller ones. Change its size in Multiview.",
                      options: LiveMultiviewArrangement.allCases, selection: settings.binding(.liveMultiviewArrangement)) { $0.label }
            PickerRow(symbol: "sparkles.tv", title: "Quality", detail: "For channels that offer several qualities. Balanced stays under 4 Mbit/s for each channel, Data saver under 1.5.",
                      options: LiveMultiviewQuality.allCases, selection: settings.binding(.liveMultiviewQuality)) { $0.label }
            ToggleRow(symbol: "rectangle.stack.badge.person.crop", title: "Remember the channels", detail: "Multiview opens with the channels you last watched there.",
                      isOn: Binding(get: { settings[.liveMultiviewRemember] }, set: { on in
                          if !on { LiveMultiviewLineup.forget() }
                          settings[.liveMultiviewRemember] = on
                      }))
        }
    }

    private var recordings: some View {
        block("Recording") {
            link("record.circle", "Recordings", detail: "Harbor has to be open to record. tvOS may delete recordings when storage runs low.",
                 value: recorder.recordings.isEmpty ? "None" : LiveRecordingsView.size(recorder.totalBytes), .liveRecordings)
            PickerRow(symbol: "arrow.left.to.line", title: "Start early", detail: "For planned recordings.", options: [0, 1, 2, 5, 10],
                      selection: settings.binding(.liveRecordingPadBefore), label: { Self.minutes($0) })
            PickerRow(symbol: "arrow.right.to.line", title: "End late", detail: "So the end is not missed when a programme runs over.", options: [0, 1, 2, 5, 10, 15, 30, 60],
                      selection: settings.binding(.liveRecordingPadAfter), label: { Self.minutes($0) })
            PickerRow(symbol: "externaldrive", title: "Most storage to use", detail: "When it is reached, the oldest recordings are deleted first. Ones marked Keep stay.",
                      options: [0, 5, 10, 20, 40, 80], selection: settings.binding(.liveRecordingLimitGB)) { $0 == 0 ? "No limit" : "\($0) GB" }
            PickerRow(symbol: "doc", title: "File type", detail: "Try MKV if a channel can't be recorded.", options: LiveRecordingFormat.allCases,
                      selection: settings.binding(.liveRecordingFormat)) { $0.label }
        }
    }

    private static func minutes(_ value: Int) -> String { value == 0 ? "On time" : LiveFormat.count(value, "minute") }

    private func link(_ symbol: String, _ title: String, detail: String? = nil, value: String? = nil, _ route: Route) -> some View {
        Button { navigate(route) } label: {
            ListRowLabel(symbol: symbol, title: title, detail: detail, value: value, showsChevron: true)
        }
        .buttonStyle(ListRowButtonStyle())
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

    /// `grouped`: the content is rows, which share one card in Studio.
    @ViewBuilder
    private func block<Content: View>(_ title: String, grouped: Bool = true, @ViewBuilder content: @escaping () -> Content) -> some View {
        if Studio.on {
            if grouped {
                StudioGroup(title, rows: content)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    Text(title).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(theme.ink).padding(.leading, 8).accessibilityAddTraits(.isHeader)
                    content()
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                Text(title.uppercased()).font(.harborTiny).tracking(2).foregroundStyle(theme.inkSubtle)
                content()
            }
        }
    }
}
