import SwiftUI

/// Reorder, rename, number and hide Home's rows, and switch between Harbor's Home and Classic Stremio mode.
/// Pushed from the bottom of Home; also usable as a Settings section.
struct HomeCustomizeView: View {
    @State private var model = HomeModel.shared
    @Environment(\.theme) private var theme
    @State private var renaming: HomeRowSpec?
    @State private var newName = ""

    init() {}

    var body: some View {
        let settings = AppSettings.shared
        let rows = model.arrangedSpecs
        let hidden = HomeLayout.hidden
        let ids = rows.map(\.id)

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                RoomTitle(title: "Customize Home", subtitle: "Choose what Home shows and in which order.")
                    .padding(.bottom, 16)

                Group {
                    ToggleRow(symbol: "square.stack.3d.up", title: "Classic Stremio mode",
                              detail: "Only Continue Watching and the catalogs of your installed addons.",
                              isOn: Binding(get: { settings[.homeClassicMode] }, set: { settings[.homeClassicMode] = $0; model.rebuild() }))
                    ToggleRow(symbol: "play.circle", title: "Continue watching", isOn: shown(HomeRowID.continueWatching))
                    ToggleRow(symbol: "book", title: "Continue reading", detail: "Manga you have open in Harbor or on AniList.",
                              isOn: shown(HomeRowID.continueReading))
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
                    ToggleRow(symbol: "sparkles.tv", title: "New for you",
                              detail: "New episodes of shows you are watching.",
                              isOn: Binding(get: { settings[.homeNewEpisodes] }, set: { settings[.homeNewEpisodes] = $0; model.refreshNewEpisodes() }))
                    if ParentalGate.allows(room: .manga) {
                        ToggleRow(symbol: "book.pages", title: "New chapters", detail: "New chapters of manga you read or follow.",
                                  isOn: shown(HomeRowID.newChapters))
                    }
                }
                .padding(.horizontal, Metrics.gutter)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Rows").font(.harborRowTitle).foregroundStyle(theme.ink)
                    Text(rows.isEmpty ? "There are no rows to arrange yet." : "Select a row to move, rename, number or hide it.")
                        .font(.harborCaption).foregroundStyle(theme.inkMuted)
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 26)
                .padding(.bottom, 6)

                ForEach(Array(rows.enumerated()), id: \.element.id) { index, spec in
                    let isHidden = hidden.contains(spec.id)
                    Menu {
                        if index > 0 {
                            Button { move(spec.id, to: index - 1, ids) } label: { Label("Move up", systemImage: "arrow.up") }
                            Button { move(spec.id, to: 0, ids) } label: { Label("Move to top", systemImage: "arrow.up.to.line") }
                        }
                        if index < rows.count - 1 {
                            Button { move(spec.id, to: index + 1, ids) } label: { Label("Move down", systemImage: "arrow.down") }
                            Button { move(spec.id, to: rows.count - 1, ids) } label: { Label("Move to bottom", systemImage: "arrow.down.to.line") }
                        }
                        Button { newName = HomeLayout.name(spec.id) ?? ""; renaming = spec } label: { Label("Rename", systemImage: "pencil") }
                        Button {
                            HomeLayout.setNumbered(spec.id, !model.isNumbered(spec))
                            model.layoutChanged()
                        } label: {
                            Label(model.isNumbered(spec) ? "Show without numbers" : "Show as a numbered Top 10", systemImage: "list.number")
                        }
                        Button {
                            HomeLayout.setHidden(spec.id, !isHidden)
                            model.layoutChanged()
                        } label: {
                            Label(isHidden ? "Show on Home" : "Hide from Home", systemImage: isHidden ? "eye" : "eye.slash")
                        }
                    } label: {
                        ListRowLabel(symbol: isHidden ? "eye.slash" : "line.3.horizontal", title: HomeLayout.name(spec.id) ?? spec.title,
                                     detail: HomeLayout.name(spec.id) == nil ? spec.subtitle : spec.title,
                                     value: isHidden ? "Hidden" : "\(index + 1)", showsChevron: true)
                    }
                    .buttonStyle(ListRowButtonStyle())
                    .opacity(isHidden ? 0.6 : 1)
                    .padding(.horizontal, Metrics.gutter)
                }

                Button("Reset all rows") {
                    HomeLayout.reset()
                    model.layoutChanged()
                }
                .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 24)
            }
            .frame(maxWidth: 1280, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 50)
            .padding(.bottom, 80)
        }
        .task { model.start() }
        .alert("Rename row", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { spec in
            TextField(spec.title, text: $newName)
            Button("Save") { HomeLayout.rename(spec.id, to: newName) }
            if HomeLayout.name(spec.id) != nil { Button("Use \"\(spec.title)\"") { HomeLayout.rename(spec.id, to: "") } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Leave it empty for Harbor's own name.")
        }
    }

    private func shown(_ id: String) -> Binding<Bool> {
        Binding(get: { !HomeLayout.isHidden(id) }, set: { HomeLayout.setHidden(id, !$0); model.layoutChanged(); model.refreshNewEpisodes() })
    }

    private func move(_ id: String, to index: Int, _ ids: [String]) {
        HomeLayout.move(id, to: index, among: ids)
        model.layoutChanged()
    }
}
