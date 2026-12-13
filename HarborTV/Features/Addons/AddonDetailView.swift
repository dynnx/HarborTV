import SwiftUI

/// An addon's page: what it is, what it provides, install / remove / configure, and similar addons.
/// Owner of `Destinations.addon`.
struct AddonDetailView: View {
    let manifestURL: String

    @State private var summary: AddonSummary?
    @State private var loadFailure: String?
    @State private var related: [AddonSummary] = []
    @State private var recommended: [AddonSummary] = []
    @State private var busy: Busy?
    @State private var failure: String?
    @State private var confirmsRemoval = false
    @State private var store = AddonStore.shared
    @State private var model = AddonsRoomModel.shared
    @State private var settings = AppSettings.shared
    @FocusState private var primaryFocused: Bool
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private enum Busy { case install, remove }

    init(manifestURL: String) {
        self.manifestURL = (try? StremioAddonURL.manifestURL(from: manifestURL)) ?? manifestURL
    }

    var body: some View {
        // One stable container, so the loading task survives the switch from spinner to page.
        ZStack {
            if let summary {
                if summary.isAdult, !settings[.showAdult] {
                    StatusView(symbol: "eye.slash", title: "Adult addons are hidden",
                               message: settings.activeProfile.isKid
                                   ? "This addon is not available on a kids profile."
                                   : "Turn on Adult under Addons > Browse (there is a quick age check) to see this addon.")
                        .frame(maxHeight: .infinity)
                } else {
                    page(summary)
                }
            } else if let loadFailure {
                StatusView(symbol: "exclamationmark.triangle", title: "This addon is not answering", message: loadFailure,
                           actionTitle: "Try again") { Task { await load() } }
                    .frame(maxHeight: .infinity)
            } else {
                LoadingView(caption: "Loading addon")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: manifestURL) { await load() }
    }

    // MARK: Page

    private func page(_ addon: AddonSummary) -> some View {
        let installed = store.installedCopy(of: addon)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                header(addon, installed: installed)
                if installed == nil, addon.requiresConfiguration {
                    AddonConfigurePanel(addon: addon).padding(.horizontal, Metrics.gutter)
                }
                facts(addon)
                catalogs(addon, installed: installed)
                if !related.isEmpty { AddonRail(title: "More like this", addons: related) }
                if !recommended.isEmpty { AddonRail(title: "Recommended for you", addons: recommended) }
            }
            .padding(.bottom, 90)
        }
        .ignoresSafeArea(edges: .top)
        .alert("Remove \(addon.name)?", isPresented: $confirmsRemoval) {
            Button("Remove", role: .destructive) { if let installed { Task { await remove(installed) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(StremioAccount.shared.isSignedIn
                 ? "It is also removed from your Stremio account, so it disappears from your other devices."
                 : "Its catalogs, streams and subtitles stop showing up. You can install it again at any time.")
        }
    }

    private func header(_ addon: AddonSummary, installed: InstalledAddon?) -> some View {
        ZStack(alignment: .bottomLeading) {
            HeroBackdrop(url: addon.background, height: 560)
            HStack(alignment: .bottom, spacing: 44) {
                AddonLogoView(addon: addon, size: 210)
                VStack(alignment: .leading, spacing: 14) {
                    Text(eyebrow(addon, installed: installed)).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                    Text(addon.name).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
                    HStack(spacing: 16) {
                        if let stars = addon.stars {
                            AddonStarsLabel(stars: stars, font: .harborLabel).foregroundStyle(theme.ink)
                        }
                        if let gained = addon.recentStars, gained > 0 {
                            AddonBadge(text: gained == 1 ? "Rising · +1 star in 24h" : "Rising · +\(gained) stars in 24h",
                                       symbol: "arrow.up.right", kind: .rising)
                        }
                        AddonBadgeRow(addon: addon)
                    }
                    if let description = addon.description {
                        Text(description).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(4).lineSpacing(4)
                            .frame(maxWidth: 1100, alignment: .leading)
                    }
                    actions(addon, installed: installed).padding(.top, 8)
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .font(.harborLabel).foregroundStyle(theme.danger).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 20)
        }
        .focusSection()
        .defaultFocus($primaryFocused, true)
    }

    private func eyebrow(_ addon: AddonSummary, installed: InstalledAddon?) -> String {
        let official = addon.isOfficial || installed?.flags?.official == true
        return "\(official ? "OFFICIAL" : "COMMUNITY") · \(AddonTaxonomy.label(AddonTaxonomy.category(of: addon)).uppercased())"
    }

    @ViewBuilder
    private func actions(_ addon: AddonSummary, installed: InstalledAddon?) -> some View {
        HStack(spacing: 16) {
            if busy == .install {
                Button {} label: { HStack(spacing: 12) { ProgressView(); Text("Installing") } }
                    .buttonStyle(HarborButtonStyle(.primary)).disabled(true)
            } else if busy == .remove {
                Button {} label: { HStack(spacing: 12) { ProgressView(); Text("Removing") } }
                    .buttonStyle(HarborButtonStyle(.secondary)).disabled(true)
            } else if let installed {
                let enabled = store.isEnabled(installed)
                Button {
                    store.setEnabled(installed, !enabled)
                } label: {
                    Label(enabled ? "Turn off" : "Turn on", systemImage: enabled ? "pause.circle" : "play.circle")
                }
                .buttonStyle(HarborButtonStyle(enabled ? .secondary : .primary))
                .focused($primaryFocused)
                if addon.isConfigurable {
                    Button { navigate(AddonConfigureView.route(addon)) } label: { Label("Reconfigure", systemImage: "slider.horizontal.3") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                }
                if installed.flags?.protected == true {
                    Label("Built in, cannot be removed", systemImage: "lock.fill")
                        .font(.harborCaption).foregroundStyle(theme.inkSubtle).padding(.leading, 8)
                } else {
                    Button { confirmsRemoval = true } label: { Label("Remove", systemImage: "trash") }
                        .buttonStyle(HarborButtonStyle(.destructive))
                }
            } else if addon.requiresConfiguration {
                Button { navigate(AddonURLEntryView.route()) } label: { Label("Add by URL", systemImage: "link") }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .focused($primaryFocused)
                Text("Needs setting up first. See below.").font(.harborCaption).foregroundStyle(theme.inkSubtle).padding(.leading, 8)
            } else {
                Button { Task { await install(addon) } } label: { Label("Install", systemImage: "plus.circle.fill") }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .focused($primaryFocused)
                if addon.isConfigurable {
                    Button { navigate(AddonConfigureView.route(addon)) } label: { Label("Configure first", systemImage: "slider.horizontal.3") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                }
            }
        }
    }

    private func facts(_ addon: AddonSummary) -> some View {
        var rows: [(String, String)] = []
        if let version = addon.version?.nilIfEmpty { rows.append(("Version", version)) }
        if !addon.providesLabels.isEmpty { rows.append(("Provides", addon.providesLabels.joined(separator: ", "))) }
        if !addon.typeLabels.isEmpty { rows.append(("Types", addon.typeLabels.joined(separator: ", "))) }
        if !addon.resources.isEmpty { rows.append(("Resources", addon.resources.map(AddonSummary.humanize).joined(separator: ", "))) }
        if !addon.idPrefixes.isEmpty {
            let extra = addon.idPrefixes.count > 3 ? " +\(addon.idPrefixes.count - 3)" : ""
            rows.append(("ID prefixes", addon.idPrefixes.prefix(3).joined(separator: ", ") + extra))
        }
        if !addon.catalogs.isEmpty { rows.append(("Catalogs", String(addon.catalogs.count))) }
        if addon.isP2P { rows.append(("P2P", "Yes")) }
        if !addon.categories.isEmpty { rows.append(("Listed under", addon.categories.map { AddonSummary.humanize($0.name) }.joined(separator: ", "))) }
        rows.append(("Source", addon.host))
        rows.append(("ID", addon.manifestID))
        let columns = [GridItem(.adaptive(minimum: 380, maximum: 420), spacing: 36, alignment: .topLeading)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 26) {
            ForEach(rows, id: \.0) { row in
                LabeledFact(label: row.0, value: row.1).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, Metrics.gutter)
    }

    /// The addon's catalogs. Those that need no input open as a grid, straight from the addon, installed or not.
    @ViewBuilder
    private func catalogs(_ addon: AddonSummary, installed: InstalledAddon?) -> some View {
        let entries = addon.catalogs.filter { $0.type.lowercased() != "addon_catalog" }
        let browsable = entries.filter { StremioAddonMatch.requiredExtras($0) != nil }.map(AddonCatalogTile.init)
        let inputOnly = entries.filter { StremioAddonMatch.requiredExtras($0) == nil }
        if !browsable.isEmpty {
            CardRow(title: "Catalogs", subtitle: installed == nil ? "Preview what this addon lists" : nil, items: browsable, id: \.key) { tile in
                TileCard(title: tile.title, subtitle: AddonSummary.humanize(tile.catalog.type), symbol: tile.symbol,
                         size: CGSize(width: 320, height: 180)) {
                    navigate(.grid(catalogGrid(tile, addon: addon, installed: installed)))
                }
            }
        }
        if !inputOnly.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(browsable.isEmpty ? "CATALOGS" : "SEARCH AND FILTER CATALOGS").font(.harborTiny).tracking(1.5).foregroundStyle(theme.inkSubtle)
                Text(inputOnly.prefix(12).map { "\($0.name ?? $0.id) (\($0.type))" }.joined(separator: " · ")
                     + (inputOnly.count > 12 ? " · +\(inputOnly.count - 12) more" : ""))
                    .font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(3)
            }
            .padding(.horizontal, Metrics.gutter)
        }
    }

    private func catalogGrid(_ tile: AddonCatalogTile, addon: AddonSummary, installed: InstalledAddon?) -> GridSpec {
        let source = installed ?? InstalledAddon(
            transportUrl: addon.manifestURL,
            manifest: AddonManifest(id: addon.manifestID, name: addon.name, version: addon.version, description: nil, logo: nil,
                                    background: nil, types: addon.types, idPrefixes: addon.idPrefixes,
                                    resources: addon.resources.map { AddonResource(name: $0) }, catalogs: addon.catalogs, behaviorHints: nil),
            flags: nil)
        let cursor = AddonCatalogCursor()
        let catalog = tile.catalog
        return GridSpec(id: "addon-catalog:\(addon.manifestURL):\(tile.key)", title: tile.title, subtitle: addon.name) { page in
            // The addon protocol pages by item offset, not page number.
            let skip = await cursor.offset(forPage: page)
            let items = try await AddonClient.catalog(addon: source, catalog: catalog, skip: skip)
            await cursor.record(page: page, count: items.count)
            return items
        }
    }

    // MARK: Data

    private func load() async {
        loadFailure = nil
        if summary == nil { summary = model.listed(manifestURL: manifestURL) }

        var base: AddonSummary?
        var problem: String?
        if let installed = store.addons.first(where: { $0.transportUrl == manifestURL }) {
            base = AddonSummary(addon: installed)
        } else {
            do {
                base = AddonSummary(manifestURL: manifestURL, manifest: try await AddonStore.fetchManifest(manifestURL).manifest)
            } catch {
                problem = error.localizedDescription
            }
        }
        guard !Task.isCancelled else { return }
        if let base {
            summary = base.enriched(with: model.listed(manifestID: base.manifestID))
            let record = await model.directoryRecord(manifestID: base.manifestID, name: base.name)
            guard !Task.isCancelled else { return }
            summary = base.enriched(with: record)
        } else if summary == nil {
            loadFailure = problem ?? "The addon's manifest could not be loaded."
            return
        }
        guard let target = summary else { return }
        let pool = await model.recommendationPool(for: target)
        guard !Task.isCancelled else { return }
        let alike = AddonRecommender.related(to: target, in: pool)
        related = alike
        recommended = AddonRecommender.recommended(for: target, in: pool, installed: store.addons.map(AddonSummary.init(addon:)),
                                                   excluding: Set(alike.map(\.manifestID)))
    }

    private func install(_ addon: AddonSummary) async {
        guard busy == nil else { return }
        busy = .install
        failure = await model.install(manifestURL: addon.manifestURL)
        busy = nil
    }

    private func remove(_ installed: InstalledAddon) async {
        guard busy == nil else { return }
        busy = .remove
        failure = await model.remove(installed)
        busy = nil
    }
}

/// One browsable catalog of an addon.
struct AddonCatalogTile {
    let catalog: AddonCatalog
    var key: String { "\(catalog.type)/\(catalog.id)" }
    var title: String { catalog.name?.nilIfEmpty ?? AddonSummary.humanize(catalog.id) }
    var symbol: String {
        switch catalog.type.lowercased() {
        case "movie": return "film"
        case "series": return "tv"
        case "anime": return "sparkle.tv"
        case "tv", "channel": return "dot.radiowaves.left.and.right"
        default: return "rectangle.stack"
        }
    }
}

/// Remembers how many items each loaded page of a catalog held, to turn page numbers into `skip` offsets.
actor AddonCatalogCursor {
    private var counts: [Int: Int] = [:]
    func offset(forPage page: Int) -> Int { counts.filter { $0.key < page }.values.reduce(0, +) }
    func record(page: Int, count: Int) { counts[page] = count }
}
