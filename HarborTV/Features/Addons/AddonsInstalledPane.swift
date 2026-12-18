import SwiftUI

/// Installed addons in the order they are asked for catalogs and streams, with reorder, on/off and remove.
struct AddonsInstalledPane: View {
    let showDiscover: () -> Void
    @State private var store = AddonStore.shared
    @State private var model = AddonsRoomModel.shared
    @State private var settings = AppSettings.shared
    @State private var refreshing = false
    @State private var removal: InstalledAddon?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let showAdult = settings[.showAdult]
        let all = store.addons
        let visible = all.filter { showAdult || !AddonSummary(addon: $0).isAdult }
        let hidden = all.count - visible.count

        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            toolbar(count: all.count)
            if visible.isEmpty {
                StatusView(symbol: "puzzlepiece.extension", title: "No addons installed yet",
                           message: "Addons bring catalogs, streams and subtitles. Pick some in Discover, or add one by its manifest URL.",
                           actionTitle: "Open Discover", action: showDiscover)
            } else {
                Group {
                    if Studio.on {
                        StudioGroup { rows(visible) }
                    } else {
                        LazyVStack(spacing: 14) { rows(visible) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
            }
            footnotes(hidden: hidden)
        }
        .confirmsStep("Remove \(removal?.manifest.name ?? "addon")?", message: AddonsRoomModel.removalNote,
                  isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            if let addon = removal { Task { await model.remove(addon) } }
        }
    }

    private func rows(_ visible: [InstalledAddon]) -> some View {
        ForEach(Array(visible.enumerated()), id: \.element.id) { index, addon in
            row(addon, position: index, in: visible)
        }
    }

    private func toolbar(count: Int) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                // The chosen tab already says it in Studio.
                if !Studio.on { Text("Installed").font(.harborRowTitle).foregroundStyle(theme.ink) }
                Text("Addons are asked in this order. Move the ones you trust most to the top.")
                    .font(.harborCaption).foregroundStyle(theme.addonHintInk)
            }
            Spacer(minLength: 20)
            Button {
                Task {
                    refreshing = true
                    await store.refreshManifests()
                    refreshing = false
                    model.announce("Addon manifests refreshed.")
                }
            } label: {
                if refreshing {
                    HStack(spacing: 12) { ProgressView(); Text("Refreshing") }
                } else {
                    Label("Refresh manifests", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            .disabled(refreshing || count == 0)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private func row(_ addon: InstalledAddon, position: Int, in visible: [InstalledAddon]) -> some View {
        let summary = AddonSummary(addon: addon)
        let enabled = store.isEnabled(addon)
        let isProtected = addon.flags?.protected == true
        return HStack(spacing: 14) {
            Button {
                navigate(.addon(addon.transportUrl))
            } label: {
                AddonInstalledRowLabel(summary: summary, position: position + 1, enabled: enabled, isProtected: isProtected)
            }
            .buttonStyle(ListRowButtonStyle())
            .contextMenu {
                Button { move(addon, by: -1, in: visible) } label: { Label("Move up", systemImage: "arrow.up") }
                    .disabled(position == 0)
                Button { move(addon, by: 1, in: visible) } label: { Label("Move down", systemImage: "arrow.down") }
                    .disabled(position == visible.count - 1)
                Button { moveToTop(addon) } label: { Label("Move to top", systemImage: "arrow.up.to.line") }
                    .disabled(position == 0)
                Button { store.setEnabled(addon, !enabled) } label: {
                    Label(enabled ? "Turn off" : "Turn on", systemImage: enabled ? "pause.circle" : "play.circle")
                }
                if !isProtected {
                    Button(role: .destructive) { removal = addon } label: { Label("Remove", systemImage: "trash") }
                }
            }

            iconButton("arrow.up", label: "Move \(summary.name) up", disabled: position == 0) { move(addon, by: -1, in: visible) }
            iconButton("arrow.down", label: "Move \(summary.name) down", disabled: position == visible.count - 1) { move(addon, by: 1, in: visible) }
            iconButton(enabled ? "power" : "power.circle", label: enabled ? "Turn \(summary.name) off" : "Turn \(summary.name) on") {
                store.setEnabled(addon, !enabled)
            }
            if Studio.on {
                iconButton(isProtected ? "lock" : "trash", label: isProtected ? "\(summary.name) cannot be removed" : "Remove \(summary.name)",
                           disabled: isProtected) { removal = addon }
            } else {
                Button { removal = addon } label: {
                    Image(systemName: isProtected ? "lock.fill" : "trash").frame(width: 30, height: 30)
                }
                .buttonStyle(HarborButtonStyle(.destructive, compact: true))
                .disabled(isProtected)
                .accessibilityLabel(isProtected ? "\(summary.name) cannot be removed" : "Remove \(summary.name)")
            }
        }
        .padding(.trailing, Studio.on ? 16 : 0)
    }

    @ViewBuilder
    private func iconButton(_ symbol: String, label: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        if Studio.on {
            StudioIconButton(symbol: symbol, label: label, size: 54, action: action).disabled(disabled)
        } else {
            Button(action: action) {
                Image(systemName: symbol).frame(width: 30, height: 30)
            }
            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            .disabled(disabled)
            .accessibilityLabel(label)
        }
    }

    /// Positions are those of the visible list; hidden (adult) addons keep their place around the move.
    private func move(_ addon: InstalledAddon, by offset: Int, in visible: [InstalledAddon]) {
        guard let index = visible.firstIndex(where: { $0.id == addon.id }) else { return }
        let target = index + offset
        guard visible.indices.contains(target),
              let source = store.addons.firstIndex(where: { $0.id == addon.id }),
              let destination = store.addons.firstIndex(where: { $0.id == visible[target].id }) else { return }
        withAnimation(settings[.reduceMotion] ? nil : Studio.on ? .studio() : .spring(response: 0.3, dampingFraction: 0.85)) {
            store.move(fromOffsets: IndexSet(integer: source), toOffset: offset > 0 ? destination + 1 : destination)
        }
    }

    private func moveToTop(_ addon: InstalledAddon) {
        guard let source = store.addons.firstIndex(where: { $0.id == addon.id }) else { return }
        store.move(fromOffsets: IndexSet(integer: source), toOffset: 0)
    }

    @ViewBuilder
    private func footnotes(hidden: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if hidden > 0 {
                Text(hidden == 1 ? "1 adult addon is hidden. Turn on Adult under Browse to manage it."
                     : "\(hidden) adult addons are hidden. Turn on Adult under Browse to manage them.")
            }
            if !store.pendingManifestURLs.isEmpty {
                Text(store.pendingManifestURLs.count == 1
                     ? "1 addon is not answering right now and is left out until its manifest loads. Refresh manifests to retry."
                     : "\(store.pendingManifestURLs.count) addons are not answering right now and are left out until their manifests load. Refresh manifests to retry.")
            }
            Text("Hold the remote's select button on an addon for more actions.")
        }
        .font(.harborCaption)
        .foregroundStyle(theme.addonHintInk)
        .padding(.horizontal, Metrics.gutter)
    }
}

/// Logo, name, version, what the addon provides and its marks, inside a list row.
struct AddonInstalledRowLabel: View {
    let summary: AddonSummary
    let position: Int
    let enabled: Bool
    let isProtected: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 22) {
            Text("\(position)")
                .font(.harborLabel).monospacedDigit()
                .foregroundStyle(focused ? theme.canvas.opacity(0.6) : theme.addonHintInk)
                .frame(width: 44, alignment: .trailing)
            AddonLogoView(addon: summary, size: Studio.on ? 60 : 72).opacity(enabled ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text(summary.name).font(.harborLabel).fontWeight(Studio.on ? .semibold : .bold).lineLimit(1)
                    if let version = summary.version?.nilIfEmpty {
                        Text("v\(version)").font(.harborTiny).foregroundStyle(focused ? theme.canvas.opacity(0.65) : theme.addonHintInk)
                    }
                }
                Text(enabled ? provides : "Off · catalogs and streams hidden")
                    .font(.harborCaption).lineLimit(1)
                    .foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkMuted)
            }
            Spacer(minLength: 16)
            HStack(spacing: 10) {
                if summary.isOfficial { mark("Official", "checkmark.seal.fill") }
                if isProtected { mark("Protected", "lock.fill") }
                if summary.isAdult { mark("18+", nil) }
                if !enabled { mark("Off", "pause.fill") }
            }
        }
        .opacity(enabled || focused ? 1 : 0.75)
    }

    private var provides: String {
        let labels = summary.providesLabels
        let kinds = summary.typeLabels.prefix(4).joined(separator: ", ")
        if labels.isEmpty { return kinds.isEmpty ? summary.host : kinds }
        return kinds.isEmpty ? labels.joined(separator: " · ") : labels.joined(separator: " · ") + (Studio.on ? " · " : "  —  ") + kinds
    }

    private func mark(_ text: String, _ symbol: String?) -> some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 15, weight: Studio.on ? .semibold : .bold)) }
            Text(text).font(.harborTiny)
        }
        .foregroundStyle(focused ? theme.canvas.opacity(0.8) : theme.inkMuted)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background((focused ? theme.canvas : theme.ink).opacity(0.12), in: Capsule(style: .continuous))
    }
}
