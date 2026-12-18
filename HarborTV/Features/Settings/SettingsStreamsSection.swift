import SwiftUI

enum SettingsStreamLabels {
    static func filter(_ level: StreamFilterLevel) -> String {
        switch level {
        case .strict: return "Strict"
        case .balanced: return "Balanced"
        case .off: return "Off"
        }
    }

    static func sort(_ mode: StreamSortMode) -> String {
        switch mode {
        case .addon: return "By addon"
        case .harbor: return "Best first"
        }
    }

    static func mode(_ mode: StreamTransportMode) -> String {
        switch mode {
        case .both: return "Everything"
        case .addons: return "Direct and debrid only"
        case .p2p: return "Torrents only"
        }
    }

    static func seasonPacks(_ mode: StreamSeasonPackMode) -> String {
        switch mode {
        case .allow: return "Allow"
        case .preferEpisodes: return "Prefer single episodes"
        case .hide: return "Hide"
        }
    }

    /// Stored values of the quality settings: `StreamResolution` raw values, "" for no bound.
    static let minQualities = [""] + [StreamResolution.p480, .p720, .p1080, .uhd].map(\.rawValue)
    static let maxQualities = [""] + [StreamResolution.p1080, .p720, .p480].map(\.rawValue)
    static let countdowns = [0, 1, 2, 3, 5, 10]

    static let timeouts = [15, 30, 45, 60, 90]
    /// GB, 0 for no limit.
    static let sizes: [Double] = [0, 2, 4, 8, 15, 25, 40, 60, 80, 100]
    static let bandwidths: [Double] = [0, 5, 10, 15, 25, 40, 60, 100, 250]
}

/// How stream results are filtered, ordered and limited.
struct SettingsStreamsSection: View {
    @Environment(\.navigate) private var navigate
    private var settings: AppSettings { .shared }

    private var timeoutOptions: [Int] {
        Array(Set(SettingsStreamLabels.timeouts + [max(8, min(120, settings[.streamAddonTimeoutSec]))])).sorted()
    }
    private var bandwidthOptions: [Double] {
        Array(Set(SettingsStreamLabels.bandwidths + [max(0, settings[.streamBandwidthMbps])])).sorted()
    }

    private var sizeOptions: [Double] {
        Array(Set(SettingsStreamLabels.sizes + [max(0, settings[.streamMaxSizeGB])])).sorted()
    }

    private var countdownOptions: [Int] {
        Array(Set(SettingsStreamLabels.countdowns + [max(0, min(10, settings[.playAutoCountdownSec]))])).sorted()
    }

    /// Picking a floor above the ceiling (or a ceiling below the floor) clears the other bound.
    private func qualityBinding(_ key: SettingKey<String>, other: SettingKey<String>, isFloor: Bool) -> Binding<String> {
        Binding(get: { AppSettings.shared[key] }, set: { value in
            AppSettings.shared[key] = value
            guard let chosen = StreamResolution(rawValue: value),
                  let opposite = StreamResolution(rawValue: AppSettings.shared[other]) else { return }
            let conflicts = isFloor ? chosen.rank > opposite.rank : chosen.rank < opposite.rank
            if conflicts { AppSettings.shared[other] = "" }
        })
    }

    var body: some View {
        let filters = settings[.streamCustomFilters]
        SettingsStack {
            SettingsHeading("Pressing Play")
            PickerRow(symbol: "play.circle", title: "When I press Play",
                      detail: settings[.playMode].detail,
                      options: PlayMode.allCases, selection: settings.binding(.playMode)) { $0.title }
            PickerRow(symbol: "timer", title: "Countdown before it starts",
                      detail: "How long the best source waits so you can cancel and choose yourself",
                      options: countdownOptions, selection: settings.binding(.playAutoCountdownSec)) { $0 == 0 ? "None" : "\($0) s" }
            ToggleRow(symbol: "arrow.triangle.2.circlepath", title: "Keep the same source between episodes",
                      detail: "The next episode plays from the release the last one used, when it is offered",
                      isOn: settings.binding(.playKeepSource))

            SettingsHeading("Results")
            PickerRow(symbol: "line.3.horizontal.decrease.circle", title: "Wrong-title filter",
                      detail: "Strict drops results whose title, year or episode does not match. Balanced only drops fakes and trailers.",
                      options: StreamFilterLevel.allCases, selection: settings.binding(.streamFilterLevel), label: SettingsStreamLabels.filter)
            ToggleRow(symbol: "film.stack", title: "Hide cinema recordings",
                      detail: "Leaves out films that were filmed or copied in a cinema",
                      isOn: settings.binding(.streamHideCinemaRecordings))
            PickerRow(symbol: "arrow.up.arrow.down", title: "Order",
                      detail: "By addon keeps each addon's own order. Best first ranks every result by quality.",
                      options: [StreamSortMode.addon, .harbor], selection: settings.binding(.streamSort), label: SettingsStreamLabels.sort)
            PickerRow(symbol: "point.3.connected.trianglepath.dotted", title: "Kinds of streams",
                      options: StreamTransportMode.allCases, selection: settings.binding(.streamMode), label: SettingsStreamLabels.mode)
            ToggleRow(symbol: "globe", title: "Only my audio languages",
                      detail: "Hide streams that name other languages only. Streams that name none stay.",
                      isOn: settings.binding(.streamRequirePreferredLanguage))
            ToggleRow(symbol: "nosign", title: "Never play torrents", isOn: settings.binding(.streamTorrentsDisabled))

            SettingsNote("Everything a rule leaves out is listed at the end of a title's streams, with the reason.")

            SettingsHeading("Quality")
            PickerRow(symbol: "arrow.down.to.line", title: "Minimum quality", detail: "Hides lower resolutions",
                      options: SettingsStreamLabels.minQualities,
                      selection: qualityBinding(.streamMinQuality, other: .streamMaxQuality, isFloor: true)) { $0.isEmpty ? "No minimum" : $0 }
            PickerRow(symbol: "arrow.up.to.line", title: "Maximum quality", detail: "Hides higher resolutions",
                      options: SettingsStreamLabels.maxQualities,
                      selection: qualityBinding(.streamMaxQuality, other: .streamMinQuality, isFloor: false)) { $0.isEmpty ? "No limit" : $0 }
            PickerRow(symbol: "internaldrive", title: "Largest file", detail: "Hides bigger files. Season packs are not counted, because only one episode plays.",
                      options: sizeOptions, selection: settings.binding(.streamMaxSizeGB)) { $0 <= 0 ? "Any size" : "\($0.formatted()) GB" }
            ToggleRow(symbol: "sun.max", title: "Prefer HDR",
                      detail: "Puts HDR above SDR of the same resolution. Counts when the order is Best first.",
                      isOn: settings.binding(.streamPreferHDR))
            ToggleRow(symbol: "bolt.fill", title: "Cached and direct only",
                      detail: "Hides torrents that no debrid service has ready",
                      isOn: settings.binding(.streamCachedOnly))
            PickerRow(symbol: "shippingbox", title: "Season packs",
                      detail: "Whole-season torrents offered for one episode. Prefer single episodes lists them last and keeps Play off them.",
                      options: StreamSeasonPackMode.allCases, selection: settings.binding(.streamSeasonPacks),
                      label: SettingsStreamLabels.seasonPacks)
            SettingsNote("Quality, cached-only and season-pack rules also decide what Play starts on its own. A rule that would leave nothing to play is ignored for that title.")

            SettingsHeading("Addons")
            SettingsLinkRow(symbol: "list.number", title: "Addon priority",
                            detail: "Results from addons higher in this list come first",
                            value: settings[.streamPriority].isEmpty ? "Addon order" : "\(settings[.streamPriority].count) ranked") {
                SettingsOrderedPickScreen.route(
                    id: "stream-priority", title: "Addon priority",
                    subtitle: "Ranked addons come first, best on top. Addons you leave out follow in their installed order.",
                    options: priorityOptions, selection: priorityBinding)
            }
            PickerRow(symbol: "hourglass", title: "Wait for a slow addon",
                      detail: "How long one addon may take before its results are left out",
                      options: timeoutOptions, selection: settings.binding(.streamAddonTimeoutSec)) { "\($0) seconds" }

            SettingsHeading("Limits")
            PickerRow(symbol: "speedometer", title: "Connection speed",
                      detail: "Streams too heavy for this speed are ranked lower",
                      options: bandwidthOptions, selection: settings.binding(.streamBandwidthMbps)) { $0 <= 0 ? "No limit" : "\($0.formatted()) Mbps" }
            PickerRow(symbol: "slider.horizontal.3", title: "Active filter",
                      detail: "Only streams that match the filter are listed. If nothing matches, everything is shown.",
                      options: [""] + filters.map(\.id), selection: settings.binding(.streamActiveFilterID)) { id in
                filters.first { $0.id == id }?.name ?? "None"
            }
            ForEach(filters) { filter in
                SettingsLinkRow(symbol: "line.3.horizontal.decrease", title: filter.name, value: filter.summary) {
                    SettingsStreamFilterEditor.route(filter.id)
                }
            }
            SettingsActionRow(symbol: "plus", title: "New filter", detail: "Resolution, source, HDR, cached only, size") { addFilter() }
        }
    }

    private var priorityOptions: [SettingsOption] {
        var options: [SettingsOption] = []
        for addon in AddonStore.shared.addons where (addon.manifest.resources ?? []).contains(where: { $0.name == "stream" }) {
            let key = StreamPriorityEntry.key(for: addon)
            if !options.contains(where: { $0.id == key }) { options.append(SettingsOption(id: key, name: addon.manifest.name)) }
        }
        for entry in settings[.streamPriority] where !options.contains(where: { $0.id == entry.key }) {
            options.append(SettingsOption(id: entry.key, name: entry.name, detail: "Not installed"))
        }
        return options
    }

    private var priorityBinding: Binding<[String]> {
        let names = Dictionary(priorityOptions.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return Binding(get: { AppSettings.shared[.streamPriority].map(\.key) }, set: { keys in
            AppSettings.shared[.streamPriority] = keys.map { StreamPriorityEntry(key: $0, name: names[$0] ?? $0) }
        })
    }

    private func addFilter() {
        var filters = settings[.streamCustomFilters]
        var number = filters.count + 1
        while filters.contains(where: { $0.name == "Filter \(number)" }) { number += 1 }
        let filter = StreamCustomFilter(name: "Filter \(number)")
        filters.append(filter)
        settings[.streamCustomFilters] = filters
        navigate(SettingsStreamFilterEditor.route(filter.id))
    }
}

/// Edits one saved stream filter. Every change is saved at once.
struct SettingsStreamFilterEditor: View {
    let filterID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    static func route(_ id: String) -> Route {
        Route(id: "settings-stream-filter:\(id)") { SettingsStreamFilterEditor(filterID: id) }
    }

    private var filter: StreamCustomFilter? { settings[.streamCustomFilters].first { $0.id == filterID } }

    private func update(_ change: (inout StreamCustomFilter) -> Void) {
        var filters = settings[.streamCustomFilters]
        guard let index = filters.firstIndex(where: { $0.id == filterID }) else { return }
        change(&filters[index])
        settings[.streamCustomFilters] = filters
    }

    private func field<V>(_ path: WritableKeyPath<StreamCustomFilter, V>, default fallback: V) -> Binding<V> {
        Binding(get: { filter?[keyPath: path] ?? fallback }, set: { value in update { $0[keyPath: path] = value } })
    }

    var body: some View {
        if let filter {
            let active = settings[.streamActiveFilterID] == filterID
            SettingsPage(title: filter.name, subtitle: filter.isEmpty ? "Matches every stream until you narrow it." : filter.summary) { SettingsStack(spacing: 14) {
                SettingsField(label: "Name", placeholder: "Filter name", text: Binding(
                    get: { filter.name },
                    set: { value in
                        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty { update { $0.name = name } }
                    }))
                ToggleRow(symbol: "checkmark.circle", title: "Use this filter", isOn: Binding(
                    get: { active }, set: { settings[.streamActiveFilterID] = $0 ? filterID : "" }))

                SettingsHeading("Resolution")
                chips(StreamResolution.allCases, path: \.resolution) { $0.rawValue }
                SettingsHeading("Source")
                chips(StreamSourceKind.allCases.filter { $0 != .other }, path: \.source) { $0.rawValue }
                SettingsHeading("Video")
                chips(StreamVideoCodec.allCases.filter { $0 != .other }, path: \.codec) { $0.rawValue }
                SettingsHeading("Audio")
                chips(StreamAudioCodec.allCases.filter { $0 != .other }, path: \.audio) { $0.rawValue }
                SettingsNote("Nothing selected in a group means anything goes.")

                SettingsHeading("More")
                ToggleRow(symbol: "sun.max", title: "HDR only", isOn: field(\.requireHDR, default: false))
                ToggleRow(symbol: "bolt.fill", title: "Cached on debrid only", isOn: field(\.cachedOnly, default: false))
                PickerRow(symbol: "internaldrive", title: "Largest file", options: [0.0, 2, 5, 10, 20, 40, 60, 80, 100],
                          selection: Binding(get: { filter.maxSizeGB ?? 0 }, set: { value in update { $0.maxSizeGB = value > 0 ? value : nil } })) {
                    $0 <= 0 ? "Any size" : "\($0.formatted()) GB"
                }
                PickerRow(symbol: "person.3", title: "Fewest seeders", options: [0, 1, 5, 10, 25, 50, 100],
                          selection: Binding(get: { filter.minSeeders ?? 0 }, set: { value in update { $0.minSeeders = value > 0 ? value : nil } })) {
                    $0 <= 0 ? "Any" : "\($0)+"
                }

                SettingsHeading("Remove")
                Button {
                    if active { settings[.streamActiveFilterID] = "" }
                    settings[.streamCustomFilters] = settings[.streamCustomFilters].filter { $0.id != filterID }
                    dismiss()
                } label: {
                    ListRowLabel(symbol: "trash", title: "Delete this filter")
                }
                .buttonStyle(ListRowButtonStyle())
            } }
        } else {
            StatusView(symbol: "line.3.horizontal.decrease", title: "This filter was deleted")
        }
    }

    private func chips<Option: Hashable>(_ options: [Option], path: WritableKeyPath<StreamCustomFilter, [Option]>,
                                         label: @escaping (Option) -> String) -> some View {
        let chosen = filter?[keyPath: path] ?? []
        return ScrollView(.horizontal) {
            HStack(spacing: 14) {
                ForEach(options, id: \.self) { option in
                    Chip(title: label(option), symbol: chosen.contains(option) ? "checkmark" : nil, selected: chosen.contains(option)) {
                        update { filter in
                            if let index = filter[keyPath: path].firstIndex(of: option) {
                                filter[keyPath: path].remove(at: index)
                            } else {
                                filter[keyPath: path].append(option)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 10)
        }
        .scrollClipDisabled()
        .focusSection()
        .settingsBlock()
    }
}
