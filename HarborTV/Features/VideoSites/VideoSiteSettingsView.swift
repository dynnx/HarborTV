import SwiftUI

extension Route {
    static func videoSiteSettings(_ id: String) -> Route { Route(id: "video-site-settings:\(id)") { VideoSiteSettingsView(id: id) } }
}

/// The one question before a site is added: who made it, what it may contact, and whether its signature fits.
struct VideoSiteOfferView: View {
    let offer: ForeignSite.Offer
    @State private var isAdding = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        let site = offer.site, isUpdate = offer.installedVersion != nil
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 24) {
                    MangaExtensionIcon(url: site.icon)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(isUpdate ? "Update \(site.name)?" : "Add \(site.name)?").font(.harborTitle).foregroundStyle(theme.ink)
                        if let about = site.about?.nilIfEmpty { Text(about).font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(3) }
                    }
                }
                // With more addresses than fit, the top has to be reachable from the buttons.
                .focusable(site.reaches.count + offer.newAddresses.count > 30)
                if Studio.on { StudioGroup { facts(site) } } else { facts(site) }
                if offer.runsFetchedCode {
                    Text("It can run code it gets from those addresses. That code stays locked in with the site.").font(.harborLabel).foregroundStyle(theme.inkMuted)
                }
                Text("Harbor did not make this and has not checked it. Only go on if you trust the people behind it. Signing in does not work here, so you see what anyone can see without an account.")
                    .font(.harborLabel).foregroundStyle(theme.inkMuted)
                if let failure { SettingsOutcomeLine(outcome: .failed(failure)) }
                HStack(spacing: 24) {
                    Button(isAdding ? "Checking…" : isUpdate ? "Update" : "Add", action: add).buttonStyle(HarborButtonStyle(.primary)).disabled(isAdding)
                    Button("Cancel") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary))
                }
                .padding(.top, 10)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 1300, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(80)
        }
        .background(theme.canvas.ignoresSafeArea())
    }

    @ViewBuilder
    private func facts(_ site: ForeignSite) -> some View {
        fact("Made by", site.author?.nilIfEmpty ?? "It does not say")
        fact("Comes from", site.address)
        fact("Signature", site.isSigned ? "It is signed, and the signature fits." : "It is not signed, so Harbor can't tell if someone changed it.")
        if !offer.newAddresses.isEmpty { fact("New addresses it may contact", offer.newAddresses.joined(separator: ", ")) }
        fact("Addresses it may contact", site.reaches.isEmpty ? "None" : site.reaches.joined(separator: ", "))
    }

    @ViewBuilder
    private func fact(_ name: String, _ value: String) -> some View {
        let lines = VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
            Text(value).font(.harborLabel).foregroundStyle(theme.ink)
        }
        if Studio.on { lines.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 16) } else { lines }
    }

    private func add() {
        isAdding = true
        failure = nil
        Task {
            do { try await VideoSites.add(offer); dismiss() } catch { failure = error.localizedDescription }
            isAdding = false
        }
    }
}

/// One added site: its own settings, what it may contact, updating and removal.
struct VideoSiteSettingsView: View {
    let id: String
    @State private var fields: [ForeignSite.Field] = []
    @State private var typed: [String: String] = [:]
    @State private var offer: ForeignSite.Offer?
    @State private var isUpdating = false
    @State private var failure: String?
    @State private var confirmRemove = false
    /// Set by the Studio dialog; the site goes once the dialog is closed.
    @State private var removes = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        if let site = VideoSites.site(id) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Studio.on ? 32 : 16) {
                    HStack(spacing: 24) {
                        MangaExtensionIcon(url: site.icon)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(site.name).font(.harborTitle).foregroundStyle(theme.ink)
                            Text("by \(site.author?.nilIfEmpty ?? "an unknown author") · v\(site.version) · \(site.isSigned ? "signed" : "not signed")").font(.harborCaption).foregroundStyle(theme.inkMuted)
                        }
                    }
                    if let about = site.about?.nilIfEmpty { Text(about).font(.harborLabel).foregroundStyle(theme.inkMuted) }
                    if site.usesSignIn || site.usesCaptcha {
                        Text("Harbor can't sign in to this site, or do its \"are you a person\" checks. Some things on it may not open.").font(.harborLabel).foregroundStyle(theme.inkMuted)
                    }
                    if Studio.on { groups(site) } else { rows(site) }
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: site.version) { do { fields = try await VideoSites.file(of: site).fields } catch { if !Task.isCancelled { failure = error.localizedDescription } } }
            .fullScreenCover(item: $offer) { VideoSiteOfferView(offer: $0).environment(\.theme, theme) }
            .confirmationDialog("Remove \(site.name)?", isPresented: Binding(get: { confirmRemove && !Studio.on }, set: { confirmRemove = $0 }), titleVisibility: .visible) {
                Button("Remove", role: .destructive) { dismiss(); VideoSites.remove(id) }
                Button("Cancel", role: .cancel) {}
            }
            .fullScreenCover(isPresented: Binding(get: { confirmRemove && Studio.on }, set: { confirmRemove = $0 }), onDismiss: {
                if removes { dismiss(); VideoSites.remove(id) }
            }) {
                StudioDialog(title: "Remove \(site.name)?") {
                    Button("Remove", role: .destructive) { removes = true; confirmRemove = false }.buttonStyle(.studio(.danger))
                    Button("Cancel") { confirmRemove = false }.buttonStyle(.studio())
                }
                .environment(\.theme, theme)
                .presentationBackground(.clear)
            }
        }
    }

    private func shown(_ site: ForeignSite) -> [ForeignSite.Field] { fields.filter { $0.needs.map { value($0, site) == "true" } ?? true } }

    @ViewBuilder
    private func rows(_ site: ForeignSite) -> some View {
        ToggleRow(symbol: "power", title: "Use this site", isOn: Binding(get: { site.isOn }, set: { VideoSites.setOn(id, $0) }))
        if let version = site.update {
            Button(action: update) { ListRowLabel(symbol: "arrow.down.circle", title: isUpdating ? "Updating…" : "Update to v\(version)") }
                .buttonStyle(ListRowButtonStyle()).disabled(isUpdating)
        }
        if let failure { SettingsOutcomeLine(outcome: .failed(failure)) }
        if !fields.isEmpty {
            Text("Settings").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.top, 20)
            Text("These are the site's own. Ones about signing in do nothing here.").font(.harborCaption).foregroundStyle(theme.inkSubtle)
            ForEach(shown(site)) { field($0, site) }
        }
        Text("It may contact: " + site.reaches.joined(separator: ", ")).font(.harborCaption).foregroundStyle(theme.inkSubtle).padding(.top, 20)
        Text("Added from \(site.address)").font(.harborCaption).foregroundStyle(theme.inkSubtle)
        if let page = site.website, page.hasPrefix("http") {
            Button { navigate(.webLink(site.name, "Scan this with your phone to open the site.", url: page)) } label: { ListRowLabel(symbol: "qrcode", title: "Website", showsChevron: true) }
                .buttonStyle(ListRowButtonStyle())
        }
        Button { confirmRemove = true } label: { ListRowLabel(symbol: "trash", title: "Remove site") }.buttonStyle(ListRowButtonStyle())
    }

    /// The same rows as `rows`, in cards. A heading among the site's settings starts a new card.
    @ViewBuilder
    private func groups(_ site: ForeignSite) -> some View {
        StudioGroup {
            ToggleRow(symbol: "power", title: "Use this site", isOn: Binding(get: { site.isOn }, set: { VideoSites.setOn(id, $0) }))
            if let version = site.update {
                Button(action: update) { ListRowLabel(symbol: "arrow.down.circle", title: isUpdating ? "Updating…" : "Update to v\(version)") }
                    .buttonStyle(ListRowButtonStyle()).disabled(isUpdating)
            }
            if let failure { SettingsOutcomeLine(outcome: .failed(failure)) }
        }
        let parts = Self.parts(shown(site))
        ForEach(parts.indices, id: \.self) { index in
            let part = parts[index]
            if part.fields.isEmpty {
                if let heading = part.heading { VStack(alignment: .leading, spacing: 6) { field(heading, site) }.padding(.leading, 8) }
            } else {
                StudioGroup(part.heading?.name ?? "Settings", footer: footer(part.heading, isLast: index == parts.count - 1)) {
                    ForEach(part.fields, id: \.key) { field($0, site) }
                }
            }
        }
        StudioGroup(footer: "It may contact: \(site.reaches.joined(separator: ", "))\nAdded from \(site.address)") {
            if let page = site.website, page.hasPrefix("http") {
                Button { navigate(.webLink(site.name, "Scan this with your phone to open the site.", url: page)) } label: { ListRowLabel(symbol: "qrcode", title: "Website", showsChevron: true) }
                    .buttonStyle(ListRowButtonStyle())
            }
            Button { confirmRemove = true } label: { ListRowLabel(symbol: "trash", title: "Remove site") }.buttonStyle(ListRowButtonStyle())
        }
    }

    private static func parts(_ fields: [ForeignSite.Field]) -> [(heading: ForeignSite.Field?, fields: [ForeignSite.Field])] {
        var out: [(heading: ForeignSite.Field?, fields: [ForeignSite.Field])] = []
        for one in fields {
            if one.kind == .heading { out.append((one, [])) } else if out.isEmpty { out.append((nil, [one])) } else { out[out.count - 1].fields.append(one) }
        }
        return out
    }

    private func footer(_ heading: ForeignSite.Field?, isLast: Bool) -> String? {
        let own = [heading?.about, heading?.warning].compactMap { $0?.nilIfEmpty }.joined(separator: " ")
        return [own, isLast ? "These are the site's own. Ones about signing in do nothing here." : ""].filter { !$0.isEmpty }.joined(separator: "\n").nilIfEmpty
    }

    private func value(_ key: String, _ site: ForeignSite) -> String { site.settings[key] ?? fields.first { $0.key == key }?.fallback ?? "" }

    private func update() {
        isUpdating = true
        failure = nil
        Task {
            do { offer = try await VideoSites.update(id) } catch { failure = error.localizedDescription }
            isUpdating = false
        }
    }

    @ViewBuilder
    private func field(_ field: ForeignSite.Field, _ site: ForeignSite) -> some View {
        let held = value(field.key, site), detail = [field.about, field.warning].compactMap { $0?.nilIfEmpty }.joined(separator: " ").nilIfEmpty
        switch field.kind {
        case .heading:
            Text(field.name).font(.harborLabel).foregroundStyle(theme.ink).padding(.top, 14)
            if let detail { Text(detail).font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle) }
        case .toggle:
            ToggleRow(title: field.name, detail: detail, isOn: Binding(get: { held == "true" }, set: { VideoSites.set(id, field.key, $0 ? "true" : "false") }))
        case .choice:
            PickerRow(title: field.name, detail: detail, options: field.options.indices.map(String.init), selection: Binding(get: { held }, set: { VideoSites.set(id, field.key, $0) })) { code in
                Int(code).flatMap { field.options.indices.contains($0) ? field.options[$0] : nil } ?? "Choose"
            }
        case .text where Studio.on:
            VStack(alignment: .leading, spacing: 10) {
                Text(field.name).font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.ink)
                if let detail { Text(detail).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted) }
                textField(field, held)
            }
            .padding(.horizontal, 24).padding(.vertical, 18)
        case .text:
            Text([field.name, detail].compactMap { $0 }.joined(separator: ". ")).font(.harborCaption).foregroundStyle(theme.inkMuted)
            textField(field, held)
        }
    }

    private func textField(_ field: ForeignSite.Field, _ held: String) -> some View {
        PhoneTextField(title: field.fallback.nilIfEmpty ?? "Not set", text: Binding(get: { typed[field.key] ?? held }, set: { typed[field.key] = $0 }), prompt: field.name) { VideoSites.set(id, field.key, $0) }
            .onSubmit { if let text = typed[field.key] { VideoSites.set(id, field.key, text) } }
    }
}
