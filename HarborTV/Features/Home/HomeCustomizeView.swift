import SwiftUI

/// Reorder, rename, number and hide Home's rows, and switch between Harbor's Home and Classic Stremio mode.
/// Pushed from the bottom of Home; also usable as a Settings section.
struct HomeCustomizeView: View {
    @State private var model = HomeModel.shared
    @Environment(\.theme) private var theme
    @State private var renaming: HomeRowSpec?
    @State private var newName = ""

    private let inSettings: Bool
    private var gutter: CGFloat { inSettings ? 0 : Metrics.gutter }

    /// Inside Settings the page already has a title and its own margins.
    init(inSettings: Bool = false) { self.inSettings = inSettings && Studio.on }

    var body: some View {
        let rows = Studio.on ? model.pageSpecs : model.arrangedSpecs
        let hint = rows.isEmpty ? "There are no rows to arrange yet." : "Select a row to move, rename, number or hide it."

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if !inSettings {
                    RoomTitle(title: "Customize Home", subtitle: "Choose what Home shows and in which order.")
                        .padding(.bottom, 16)
                }

                if Studio.on {
                    VStack(alignment: .leading, spacing: 48) {
                        StudioGroup { toggles }
                        if rows.isEmpty {
                            StudioGroup("Rows") {
                                Text(hint).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(24)
                            }
                        } else {
                            let places = places(rows)
                            StudioGroup("Rows", footer: hint) {
                                ForEach(Array(places.enumerated()), id: \.element.id) { index, place in
                                    if place.isStreaming {
                                        streamingMenu(at: index, of: places)
                                    } else {
                                        rowMenu(place.rows[0], at: index, of: rows, moving: { movePlace(index, to: $0, places) }, last: places.count - 1)
                                    }
                                }
                            }
                            if let services = places.first(where: \.isStreaming)?.rows {
                                StudioGroup("Streaming", footer: "The services in the Streaming row, in the order of their tabs.") {
                                    ForEach(Array(services.enumerated()), id: \.element.id) { index, spec in
                                        rowMenu(spec, at: index, of: services, moving: { moveService(spec.id, to: $0, services, places) }, last: services.count - 1)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, gutter)
                } else {
                    Group {
                        toggles
                    }
                    .padding(.horizontal, Metrics.gutter)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Rows").font(.harborRowTitle).foregroundStyle(theme.ink)
                        Text(hint)
                            .font(.harborCaption).foregroundStyle(theme.inkMuted)
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.top, 26)
                    .padding(.bottom, 6)

                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, spec in
                        rowMenu(spec, at: index, of: rows)
                        .padding(.horizontal, Metrics.gutter)
                    }
                }

                Button("Reset all rows") {
                    HomeLayout.reset()
                    model.layoutChanged()
                }
                .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                .padding(.horizontal, gutter)
                .padding(.top, 24)
            }
            .frame(maxWidth: 1280, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, inSettings ? 0 : 50)
            .padding(.bottom, 80)
        }
        .task { model.start() }
        .alert("Rename row", isPresented: Binding(get: { renaming != nil && !Studio.on }, set: { if !$0 { renaming = nil } }), presenting: renaming) { spec in
            TextField(spec.title, text: $newName)
            Button("Save") { HomeLayout.rename(spec.id, to: newName) }
            if HomeLayout.name(spec.id) != nil { Button("Use \"\(spec.title)\"") { HomeLayout.rename(spec.id, to: "") } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Leave it empty for Harbor's own name.")
        }
        .fullScreenCover(item: Binding(get: { Studio.on ? renaming : nil }, set: { renaming = $0 })) { spec in
            renameDialog(spec).presentationBackground(.clear)
        }
    }

    private func renameDialog(_ spec: HomeRowSpec) -> some View {
        StudioDialog(title: "Rename row", message: "Leave it empty for Harbor's own name.") {
            TextField(spec.title, text: $newName).padding(.bottom, 12)
            HStack(spacing: 16) {
                Button("Save") { rename(spec, to: newName) }.buttonStyle(.studio(.primary))
                if HomeLayout.name(spec.id) != nil {
                    Button("Use \"\(spec.title)\"") { rename(spec, to: "") }.buttonStyle(.studio(.secondary))
                }
                Button("Cancel") { renaming = nil }.buttonStyle(.studio(.quiet))
            }
        }
    }

    private func rename(_ spec: HomeRowSpec, to name: String) {
        HomeLayout.rename(spec.id, to: name)
        renaming = nil
    }

    @ViewBuilder
    private var toggles: some View {
        let settings = AppSettings.shared
        ToggleRow(symbol: "square.stack.3d.up", title: "Classic Stremio mode",
                  detail: "Only Continue Watching and the catalogs of your installed addons.",
                  isOn: Binding(get: { settings[.homeClassicMode] }, set: { settings[.homeClassicMode] = $0; model.rebuild() }))
        ToggleRow(symbol: "play.circle", title: "Continue watching", isOn: shown(HomeRowID.continueWatching))
        ToggleRow(symbol: "book", title: "Continue reading", detail: "Manga you have open in Harbor or on AniList.",
                  isOn: shown(HomeRowID.continueReading))
        if Studio.on {
            newEpisodesSwitch
            ToggleRow(symbol: "calendar", title: "Coming up", detail: "What shows you follow have in the next two weeks.",
                      isOn: shown(HomeRowID.comingUp))
        }
        if ParentalGate.allows(room: .sports) {
            ToggleRow(symbol: "sportscourt", title: "Your games", detail: "Live and coming games of the teams and sports you picked.",
                      isOn: shown(HomeRowID.sports))
        }
        if !model.isClassic {
            ToggleRow(symbol: "list.number", title: "Top 10", detail: "What everyone is watching today, with numbers.",
                      isOn: shown(HomeRowID.top10))
            ToggleRow(symbol: "square.on.square", title: "Addon rows that repeat Harbor's",
                      detail: "Keep addon catalogs named like a row Harbor already builds.",
                      isOn: Binding(get: { settings[.homeShowAllAddonRows] }, set: { settings[.homeShowAllAddonRows] = $0; model.rebuild() }))
        }
        if !Studio.on { newEpisodesSwitch }
        if ParentalGate.allows(room: .manga) {
            ToggleRow(symbol: "book.pages", title: "New chapters", detail: "New chapters of manga you read or follow.",
                      isOn: shown(HomeRowID.newChapters))
        }
    }

    private var newEpisodesSwitch: some View {
        ToggleRow(symbol: "sparkles.tv", title: Studio.on ? "New releases" : "New for you",
                  detail: "New episodes of shows you are watching.", isOn: shown(HomeRowID.newEpisodes))
    }

    // MARK: Streaming

    /// A row of Studio's Home as drawn: the streaming services together make one, at the place of the first one shown.
    private struct Place: Identifiable {
        var rows: [HomeRowSpec]
        var isStreaming = false
        var id: String { isStreaming ? "streaming" : rows[0].id }
    }

    private func places(_ rows: [HomeRowSpec]) -> [Place] {
        let services = rows.filter { HomeRowID.isService($0.id) }
        let first = services.first { !HomeLayout.isHidden($0.id) } ?? services.first
        return rows.compactMap { spec in
            if !HomeRowID.isService(spec.id) { return Place(rows: [spec]) }
            return spec.id == first?.id ? Place(rows: services, isStreaming: true) : nil
        }
    }

    private func movePlace(_ from: Int, to index: Int, _ places: [Place]) {
        var list = places
        list.insert(list.remove(at: from), at: index)
        HomeLayout.save(list.flatMap(\.rows).map(\.id))
        model.layoutChanged()
    }

    private func moveService(_ id: String, to index: Int, _ services: [HomeRowSpec], _ places: [Place]) {
        var order = services
        guard let from = order.firstIndex(where: { $0.id == id }) else { return }
        order.insert(order.remove(at: from), at: index)
        HomeLayout.save(places.flatMap { $0.isStreaming ? order : $0.rows }.map(\.id))
        model.layoutChanged()
    }

    private func streamingMenu(at index: Int, of places: [Place]) -> some View {
        let shown = places[index].rows.filter { !HomeLayout.isHidden($0.id) }.map { HomeLayout.name($0.id) ?? $0.title }
        return Menu {
            moves(index, last: places.count - 1) { movePlace(index, to: $0, places) }
        } label: {
            ListRowLabel(symbol: shown.isEmpty ? "eye.slash" : "line.3.horizontal", title: "Streaming",
                         detail: shown.isEmpty ? "Every service is hidden" : shown.joined(separator: ", "),
                         value: shown.isEmpty ? "Hidden" : "\(index + 1)", showsChevron: true)
                .modifier(HiddenRowDim(on: shown.isEmpty))
        }
        .buttonStyle(ListRowButtonStyle())
    }

    @ViewBuilder
    private func moves(_ index: Int, last: Int, _ move: @escaping (Int) -> Void) -> some View {
        if index > 0 {
            Button { move(index - 1) } label: { Label("Move up", systemImage: "arrow.up") }
            Button { move(0) } label: { Label("Move to top", systemImage: "arrow.up.to.line") }
        }
        if index < last {
            Button { move(index + 1) } label: { Label("Move down", systemImage: "arrow.down") }
            Button { move(last) } label: { Label("Move to bottom", systemImage: "arrow.down.to.line") }
        }
    }

    // MARK: Rows

    /// `moving` and `last` are given where the list drawn is not simply `rows`.
    private func rowMenu(_ spec: HomeRowSpec, at index: Int, of rows: [HomeRowSpec], moving: ((Int) -> Void)? = nil, last: Int? = nil) -> some View {
        let isHidden = HomeLayout.hidden.contains(spec.id)
        let ids = rows.map(\.id)
        return Menu {
            moves(index, last: last ?? rows.count - 1, moving ?? { move(spec.id, to: $0, ids) })
            Button { newName = HomeLayout.name(spec.id) ?? ""; renaming = spec } label: { Label("Rename", systemImage: "pencil") }
            if !HomeRowID.own.contains(spec.id) {
                Button {
                    HomeLayout.setNumbered(spec.id, !model.isNumbered(spec))
                    model.layoutChanged()
                } label: {
                    Label(model.isNumbered(spec) ? "Show without numbers" : "Show as a numbered Top 10", systemImage: "list.number")
                }
            }
            Button {
                HomeLayout.setHidden(spec.id, !isHidden)
                model.layoutChanged()
                model.refreshNewEpisodes()
            } label: {
                Label(isHidden ? "Show on Home" : "Hide from Home", systemImage: isHidden ? "eye" : "eye.slash")
            }
        } label: {
            ListRowLabel(symbol: isHidden ? "eye.slash" : "line.3.horizontal", title: HomeLayout.name(spec.id) ?? spec.title,
                         detail: HomeLayout.name(spec.id) == nil ? spec.subtitle : spec.title,
                         value: isHidden ? "Hidden" : "\(index + 1)", showsChevron: true)
                .modifier(HiddenRowDim(on: isHidden && Studio.on))
        }
        .buttonStyle(ListRowButtonStyle())
        .opacity(isHidden && !Studio.on ? 0.6 : 1)
    }

    private func shown(_ id: String) -> Binding<Bool> {
        Binding(get: { !HomeLayout.isHidden(id) }, set: { HomeLayout.setHidden(id, !$0); model.layoutChanged(); model.refreshNewEpisodes() })
    }

    private func move(_ id: String, to index: Int, _ ids: [String]) {
        HomeLayout.move(id, to: index, among: ids)
        model.layoutChanged()
    }
}

/// A hidden row is dim, except while it is selected: grey text on the light highlight could not be read.
private struct HiddenRowDim: ViewModifier {
    let on: Bool
    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View { content.opacity(on && !isFocused ? 0.6 : 1) }
}
