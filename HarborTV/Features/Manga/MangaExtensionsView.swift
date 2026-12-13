import SwiftUI

extension Route {
    static var mangaExtensions: Route { Route(id: "manga-extensions") { MangaExtensionsView() } }
    static func mangaExtension(_ id: String) -> Route { Route(id: "manga-extension:\(id)") { MangaExtensionDetail(id: id) } }
    static func mangaSource(_ source: MangaSource) -> Route { Route(id: "manga-source:\(source.id)") { MangaSourceBrowseView(source: source) } }
}

/// Extensions found at a link, waiting for the viewer to choose: typed here or sent from the phone.
@MainActor
@Observable
final class MangaExtensionInbox {
    static let shared = MangaExtensionInbox()
    var found: [MangaExtensionManifest] = []
}

/// Installed Seanime manga extensions, the recommended ones, and adding more from a link.
struct MangaExtensionsView: View {
    @State private var link = ""
    private var inbox: MangaExtensionInbox { .shared }
    @State private var isLooking = false
    @State private var isChecking = false
    @State private var busy: Set<String> = []
    @State private var errors: [String: String] = [:]
    @State private var failure: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var picks: MangaRecommendations { .shared }

    var body: some View {
        let installed = MangaExtensions.installed
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 44) {
                RoomTitle(title: "Extensions", subtitle: "Manga sources made for Seanime, by other people. Each runs on its own: it can load web pages, but it can't see your accounts or your home network.")
                if MangaExtensions.isBlocked {
                    StatusView(symbol: "lock", title: "Extensions are off in a kid profile", message: "Harbor can't check what they show.")
                } else {
                    if !installed.isEmpty { self.installed(installed) }
                    if !picks.missing.isEmpty { recommended }
                    add
                    if !inbox.found.isEmpty { results }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task { await MangaExtensions.checkForUpdates() }
    }

    private func installed(_ list: [MangaExtension]) -> some View {
        section("Added") {
            ForEach(list) { item in
                HStack(spacing: 16) {
                    Button { navigate(.mangaExtension(item.id)) } label: {
                        row(item.manifest, detail: item.needsSetup ? "Needs setting up" : !item.isEnabled ? "Off" : about(item.manifest), chevron: true)
                    }
                    .buttonStyle(ListRowButtonStyle())
                    if item.update != nil {
                        Button(busy.contains(item.id) ? "Updating…" : "Update") { install(item.manifest) }
                            .buttonStyle(HarborButtonStyle(.secondary, compact: true)).disabled(busy.contains(item.id))
                    }
                }
                problem(errors[item.id])
            }
            Button {
                isChecking = true
                Task { await MangaExtensions.checkForUpdates(force: true); isChecking = false }
            } label: { ListRowLabel(symbol: "arrow.clockwise", title: isChecking ? "Checking…" : "Check for updates") }
                .buttonStyle(ListRowButtonStyle()).disabled(isChecking)
        }
    }

    private var recommended: some View {
        section("Recommended") {
            Text("The community extensions that worked best when tried for Harbor. They load chapters from unofficial sites, which can change or go down.")
                .font(.harborCaption).foregroundStyle(theme.inkMuted)
            ForEach(picks.missing) { pick in
                Button { Task { await picks.add(pick) } } label: {
                    HStack(spacing: 22) {
                        MangaExtensionIcon(url: pick.icon)
                        ListRowLabel(title: pick.name, detail: "\(pick.pitch) \(pick.languages).", value: picks.adding.contains(pick.id) ? "Adding…" : "Add")
                    }
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(picks.adding.contains(pick.id))
                problem(picks.failures[pick.id])
            }
        }
    }

    private var add: some View {
        section("Add from a link") {
            PhoneTextField(title: "https://example.com/manifest.json", text: $link, prompt: "Link to a manga extension") { _ in look() }
                .onSubmit(look)
            HStack(spacing: 24) {
                Button(isLooking ? "Looking…" : "Continue", action: look)
                    .buttonStyle(HarborButtonStyle(.primary))
                    .disabled(isLooking || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Text("The link to a Seanime manga extension's manifest, or to a list of them. Nothing is added until you choose it.")
                    .font(.harborCaption).foregroundStyle(theme.inkSubtle)
            }
            problem(failure)
        }
    }

    private var results: some View {
        section(inbox.found.count == 1 ? "Manga extension" : "\(inbox.found.count) manga extensions") {
            ForEach(inbox.found) { manifest in
                let held = MangaExtensions.installed.first { $0.id == manifest.id }
                Button {
                    if held == nil { install(manifest) } else { navigate(.mangaExtension(manifest.id)) }
                } label: {
                    row(manifest, detail: [about(manifest), manifest.description?.nilIfEmpty].compactMap { $0 }.joined(separator: ". "),
                        value: busy.contains(manifest.id) ? "Adding…" : held == nil ? "Add" : held?.needsSetup == true ? "Set up" : "Added")
                }
                .buttonStyle(ListRowButtonStyle())
                .disabled(busy.contains(manifest.id))
                problem(errors[manifest.id])
            }
        }
    }

    @ViewBuilder private func problem(_ text: String?) -> some View {
        if let text { SettingsOutcomeLine(outcome: .failed(text)) }
    }

    private func about(_ manifest: MangaExtensionManifest) -> String {
        [manifest.author?.nilIfEmpty.map { "by " + $0 }, manifest.languageName, manifest.version.nilIfEmpty.map { "v" + $0 }].compactMap { $0 }.joined(separator: " · ")
    }

    private func row(_ manifest: MangaExtensionManifest, detail: String, value: String? = nil, chevron: Bool = false) -> some View {
        HStack(spacing: 22) {
            MangaExtensionIcon(url: manifest.icon)
            ListRowLabel(title: manifest.name, detail: detail, value: value, showsChevron: chevron)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.harborRowTitle).foregroundStyle(theme.ink)
            content()
        }
        .frame(maxWidth: 1300, alignment: .leading)
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private func look() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isLooking, !text.isEmpty else { return }
        isLooking = true
        failure = nil
        inbox.found = []
        Task {
            do { inbox.found = try await MangaExtensions.lookUp(text) } catch { failure = error.localizedDescription }
            isLooking = false
        }
    }

    private func install(_ manifest: MangaExtensionManifest) {
        guard busy.insert(manifest.id).inserted else { return }
        errors[manifest.id] = nil
        Task {
            do { try await MangaExtensions.install(manifest) } catch { errors[manifest.id] = error.localizedDescription }
            busy.remove(manifest.id)
        }
    }
}

struct MangaExtensionIcon: View {
    let url: String?
    @Environment(\.theme) private var theme

    var body: some View {
        RemoteImage(url: url.flatMap(URL.init(string:)), maxPixel: 128, contentMode: .fit) {
            Image(systemName: "puzzlepiece.extension").font(.system(size: 26)).foregroundStyle(theme.inkMuted)
        }
        .frame(width: 56, height: 56)
        .background(theme.elevated)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// One extension: who made it, its own settings, and removal.
struct MangaExtensionDetail: View {
    let id: String
    @State private var values: [String: String] = [:]
    @State private var confirmRemove = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        if let item = MangaExtensions.installed.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 24) {
                        MangaExtensionIcon(url: item.manifest.icon)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.manifest.name).font(.harborTitle).foregroundStyle(theme.ink)
                            Text("by \(item.manifest.author?.nilIfEmpty ?? "an unknown author") · v\(item.manifest.version)").font(.harborCaption).foregroundStyle(theme.inkMuted)
                        }
                    }
                    ForEach([item.manifest.description, item.manifest.notes].compactMap { $0?.nilIfEmpty }, id: \.self) {
                        Text($0).font(.harborLabel).foregroundStyle(theme.inkMuted)
                    }
                    ToggleRow(symbol: "power", title: "Use this extension", isOn: Binding(get: { item.isEnabled }, set: { MangaExtensions.setEnabled(id, $0) }))
                    if let fields = item.manifest.userConfig?.fields, !fields.isEmpty {
                        Text("Settings").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.top, 20)
                        Text("These are given to the extension, so only enter what its author asks for.").font(.harborCaption).foregroundStyle(theme.inkSubtle)
                        ForEach(fields) { field($0) }
                        Button("Save settings") { MangaExtensions.setValues(id, values) }
                            .buttonStyle(HarborButtonStyle(.primary)).disabled(values == item.preferences)
                    }
                    if let site = item.manifest.website, site.hasPrefix("http") {
                        Button { navigate(.webLink(item.manifest.name, "Scan this with your phone to open the extension's website.", url: site)) } label: {
                            ListRowLabel(symbol: "qrcode", title: "Website", showsChevron: true)
                        }
                        .buttonStyle(ListRowButtonStyle())
                    }
                    Button { confirmRemove = true } label: {
                        ListRowLabel(symbol: "trash", title: "Remove extension", detail: "The titles you follow and your reading history stay.")
                    }
                    .buttonStyle(ListRowButtonStyle())
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { if values.isEmpty { values = item.preferences } }
            .confirmationDialog("Remove \(item.manifest.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { dismiss(); MangaExtensions.remove(id) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    @ViewBuilder
    private func field(_ field: MangaExtensionManifest.Field) -> some View {
        let value = Binding(get: { values[field.name] ?? field.default }, set: { values[field.name] = $0 })
        switch field.type {
        case "switch":
            ToggleRow(title: field.label, isOn: Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = $0 ? "true" : "false" }))
        case "select":
            PickerRow(title: field.label, options: field.options.map(\.value), selection: value) { code in
                field.options.first { $0.value == code }?.label ?? (code.isEmpty ? "Choose" : code)
            }
        default:
            Text(field.label).font(.harborCaption).foregroundStyle(theme.inkMuted)
            PhoneTextField(title: field.default.isEmpty ? "Not set" : field.default, text: value, prompt: field.label)
        }
    }
}

/// "Want these?" in the Manga room, until the recommended sources are added or turned down.
struct MangaRecommendedCard: View {
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    private var picks: MangaRecommendations { .shared }

    var body: some View {
        let missing = picks.missing
        if !MangaExtensions.isBlocked, !picks.isDismissed, !missing.isEmpty {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Add recommended sources?").font(.harborRowTitle).foregroundStyle(theme.ink)
                    Text("These community extensions had the most complete and fastest chapters of the ones tried for Harbor.")
                        .font(.harborLabel).foregroundStyle(theme.inkMuted)
                }
                HStack(alignment: .top, spacing: 40) {
                    ForEach(missing) { pick in
                        HStack(alignment: .top, spacing: 18) {
                            MangaExtensionIcon(url: pick.icon)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pick.name).font(.harborLabel).foregroundStyle(theme.ink)
                                Text(pick.pitch).font(.harborCaption).foregroundStyle(theme.inkMuted)
                                Text(picks.failures[pick.id] ?? pick.languages).font(.harborTiny)
                                    .foregroundStyle(picks.failures[pick.id] == nil ? theme.inkSubtle : theme.danger)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                HStack(spacing: 20) {
                    Button(picks.adding.isEmpty ? (missing.count == 1 ? "Add" : "Add all \(missing.count)") : "Adding…") { Task { await picks.addAll() } }
                        .buttonStyle(HarborButtonStyle(.primary, compact: true))
                        .disabled(!picks.adding.isEmpty)
                    Button("Choose") { navigate(.mangaExtensions) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    Button("Not now") { picks.isDismissed = true }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
                }
                .focusSection()
            }
            .padding(36)
            .background(theme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, Metrics.gutter)
            .focusSection()
        }
    }
}

/// One source's own lists: MangaDex's sections and genres, or a Suwayomi server's extensions and categories.
struct MangaSourceBrowseView: View {
    let source: MangaSource
    @State private var tags: [MangaTag] = []
    @State private var selected: MangaTag?
    @State private var items: [MangaSummary] = []
    @State private var page = 0
    @State private var canPage = false
    @State private var isLoading = false
    @State private var error: String?
    @State private var attempt = 0
    @State private var loaded: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                RoomTitle(title: source.name, subtitle: selected?.name ?? "Popular")
                if !tags.isEmpty { chips }
                if !items.isEmpty {
                    MangaGrid(items: items.map(MangaItem.title)) { item in
                        if canPage, !isLoading, items.suffix(8).contains(where: { MangaItem.title($0).id == item.id }) { Task { await load(page + 1) } }
                    }
                    if isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                } else if let error {
                    StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: error, actionTitle: "Try again") { attempt += 1 }
                } else if isLoading || loaded == nil {
                    RowSkeleton()
                } else {
                    StatusView(symbol: "books.vertical", title: "Nothing here yet", message: "This source has no titles to show in your reading language.")
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task { if tags.isEmpty { tags = await MangaCatalog.tags(source).filter { $0.id != popularTag } } }
        .task(id: "\(selected?.id ?? "")#\(attempt)") {
            let key = "\(selected?.id ?? "")#\(attempt)"
            guard loaded != key else { return }
            items = []
            error = nil
            await load(1)
            if !Task.isCancelled { loaded = key }
        }
    }

    /// MangaDex pages its popular list; a server merges its extensions into one.
    private var popularTag: String? { source.kind == .mangaDex ? MangaID.qualify(source.id, "md:popular") : nil }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                Chip(title: "Popular", symbol: "flame", selected: selected == nil) { selected = nil }
                ForEach(tags) { tag in
                    Chip(title: tag.name, symbol: tag.group == "Categories" ? "folder" : nil, selected: selected == tag) { selected = tag }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }

    private func load(_ number: Int) async {
        let tag = selected?.id
        isLoading = true
        defer { if tag == selected?.id { isLoading = false } }
        do {
            let next: MangaCatalog.Page
            if let id = tag ?? popularTag { next = try await MangaCatalog.browse(tag: id, page: number) }
            else { next = .init(items: try await MangaCatalog.popular(source), hasNext: false) }
            guard tag == selected?.id, !Task.isCancelled else { return }
            let held = Set(items.map(\.id)), fresh = next.items.filter { !held.contains($0.id) }
            items += fresh
            page = number
            canPage = next.hasNext && !fresh.isEmpty
        } catch {
            guard tag == selected?.id, !Task.isCancelled else { return }
            if items.isEmpty { self.error = error.localizedDescription } else { canPage = false }
        }
    }
}
