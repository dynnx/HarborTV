import SwiftUI
import Observation

/// Filtering for the "All channels" grid. The lineup can hold 50,000+ channels, so matching runs off the main
/// actor and the grid only ever builds one page of cards at a time.
@MainActor
@Observable
final class LiveChannelsModel {
    static let pageSize = 240
    static let favoritesKey = "\u{1}favorites"

    var query = "" { didSet { if query != oldValue { refresh(debounce: true) } } }
    /// A group name, `favoritesKey`, or nil for every channel.
    var group: String? { didSet { if group != oldValue { refresh() } } }
    /// Country code from `IPTVStore.countries`, or nil.
    var country: String? { didSet { if country != oldValue { refresh() } } }

    private(set) var matches: [IPTVChannel] = []
    private(set) var shown = 0
    private(set) var isFiltering = false
    @ObservationIgnored private var task: Task<Void, Never>?

    var visible: ArraySlice<IPTVChannel> { matches.prefix(shown) }
    var scope: LiveChannelScope {
        if group == Self.favoritesKey { return .favorites }
        if query.isEmpty, country == nil { return group.map(LiveChannelScope.group) ?? .all }
        return .list(id: "channels:\(group ?? "")|\(country ?? "")|\(query)", channels: matches)
    }

    func showMore() {
        if shown < matches.count { shown = min(matches.count, shown + Self.pageSize) }
    }

    func refresh(debounce: Bool = false) {
        task?.cancel()
        let store = IPTVStore.shared
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool: [IPTVChannel]
        if group == Self.favoritesKey { pool = store.favoriteChannels } else { pool = store.channels(inGroup: group) }
        let country = country
        if needle.isEmpty, country == nil {
            matches = pool
            shown = min(pool.count, Self.pageSize)
            isFiltering = false
            return
        }
        isFiltering = true
        task = Task { [weak self] in
            // Upstream waits 220 ms after the last keystroke before searching.
            if debounce { try? await Task.sleep(for: .milliseconds(220)) }
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { () -> [IPTVChannel] in
                var inCountry: [String: Bool] = [:]
                var out: [IPTVChannel] = []
                for (index, channel) in pool.enumerated() {
                    if index & 0x3ff == 0, Task.isCancelled { return [] }
                    if let country {
                        let key = channel.group ?? ""
                        let verdict = inCountry[key] ?? {
                            let value = IPTVCountry.detect(group: channel.group)?.code == country
                            inCountry[key] = value
                            return value
                        }()
                        if !verdict { continue }
                    }
                    if !needle.isEmpty, !IPTVText.matches("\(channel.name) \(channel.group ?? "")", needle: needle) { continue }
                    out.append(channel)
                }
                return out
            }.value
            guard let self, !Task.isCancelled else { return }
            self.matches = found
            self.shown = min(found.count, Self.pageSize)
            self.isFiltering = false
        }
    }
}

/// Every channel as a grid, with search, a group chip strip and a country filter.
struct LiveChannelsView: View {
    var group: String? = nil
    var favoritesOnly = false

    @State private var store = IPTVStore.shared
    @State private var model = LiveChannelsModel()
    @State private var prepared = false
    @Environment(\.theme) private var theme

    private let columns = [GridItem(.adaptive(minimum: LiveChannelCard.standardSize.width, maximum: LiveChannelCard.standardSize.width),
                                    spacing: Metrics.cardSpacing, alignment: .top)]

    private var title: String {
        if model.group == LiveChannelsModel.favoritesKey { return "Favorites" }
        return model.group.map(IPTVCountry.stripPrefix) ?? "All channels"
    }

    private var subtitle: String {
        if model.isFiltering { return "Searching" }
        return LiveFormat.count(model.matches.count, "channel")
    }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Studio.on ? 36 : 30) {
                HStack(alignment: .center, spacing: Studio.on ? 20 : 30) {
                    VStack(alignment: .leading, spacing: Studio.on ? 8 : 6) {
                        Text(title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(1)
                        Text(subtitle).font(Studio.on ? .studio(Studio.labelSize) : .harborLabel).foregroundStyle(theme.inkMuted)
                    }
                    Spacer(minLength: 20)
                    TextField("Search channels", text: $model.query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(width: 520)
                    if !store.countries.isEmpty {
                        countryMenu
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()

                groupChips

                if model.matches.isEmpty, !model.isFiltering {
                    StatusView(symbol: "magnifyingglass", title: "No channels match",
                               message: model.query.isEmpty ? "Nothing here with these filters." : "Nothing matches “\(model.query)” with these filters.",
                               actionTitle: "Clear filters") {
                        model.query = ""
                        model.country = nil
                        model.group = nil
                    }
                } else {
                    let scope = model.scope
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 44) {
                        ForEach(Array(model.visible.enumerated()), id: \.element.id) { index, channel in
                            LiveChannelCard(channel: channel, scope: scope)
                                .onAppear { if index >= model.shown - 12 { model.showMore() } }
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .liveClockActive()
        .onAppear {
            guard !prepared else { return }
            prepared = true
            model.group = favoritesOnly ? LiveChannelsModel.favoritesKey : group
            model.refresh()
        }
        .onChange(of: store.channels.count) { _, _ in model.refresh() }
    }

    private var countryMenu: some View {
        Menu {
            Button { model.country = nil } label: {
                if model.country == nil { Label("All countries", systemImage: "checkmark") } else { Text("All countries") }
            }
            ForEach(store.countries) { country in
                Button { model.country = country.code } label: {
                    let label = "\(country.name) (\(country.count.formatted()))"
                    if model.country == country.code { Label(label, systemImage: "checkmark") } else { Text(label) }
                }
            }
        } label: {
            let name = store.countries.first { $0.code == model.country }?.name ?? "All countries"
            if Studio.on { StudioMenuLabel(title: name) } else { Label(name, systemImage: "globe") }
        }
        .buttonStyle(HarborButtonStyle(.secondary, compact: true))
    }

    private var groupChips: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                Chip(title: "All", selected: model.group == nil) { model.group = nil }
                if !store.favorites.isEmpty {
                    Chip(title: "Favorites", symbol: "star.fill", selected: model.group == LiveChannelsModel.favoritesKey) {
                        model.group = LiveChannelsModel.favoritesKey
                    }
                }
                ForEach(store.groups) { group in
                    Chip(title: "\(group.displayName)  \(group.count.formatted())", symbol: group.isPinned ? "pin.fill" : nil,
                         selected: model.group == group.name) {
                        model.group = group.name
                    }
                    .contextMenu { LiveGroupMenu(group: group.name) }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
        .padding(.vertical, -20)
        .focusSection()
    }
}
