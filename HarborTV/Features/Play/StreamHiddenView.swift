import SwiftUI

/// Every source the picker left out, with the reason for each. Opened from the end of the picker's list.
struct StreamHiddenView: View {
    let model: StreamPickerModel
    @State private var asking: StreamRejection?
    /// Studio: what "Play anyway" chose, started once the question has gone so the player can open.
    @State private var chosen: RankedStream?
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Studio.on ? 0 : 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Hidden sources").font(.harborTitle).foregroundStyle(theme.ink)
                    Text(subtitle).font(.harborBody).foregroundStyle(theme.inkMuted)
                }
                .padding(.bottom, Studio.on ? 20 : 12)
                if let failure = model.failure {
                    PlayPickerBanner(symbol: "exclamationmark.triangle.fill", message: failure.message, isError: true) {
                        Button("Dismiss") { model.dismissFailure() }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
                    }
                }
                section("Fake or mismatched", note: "Harbor checks names, sizes and dates. It can be wrong now and then.",
                        model.collection.hiddenAsFake)
                section("Hidden by your settings", note: "You can change these in Settings, Streams.", model.collection.hiddenBySettings)
                if model.collection.hiddenAsFake.isEmpty && model.collection.hiddenBySettings.isEmpty {
                    StatusView(symbol: "eye", title: "Nothing is hidden")
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 60)
        }
        .background(theme.canvas.ignoresSafeArea())
        .onDisappear { model.cancelResolve() }
        .alert(asking?.hiddenReason.title ?? "", isPresented: Binding(get: { asking != nil && !Studio.on }, set: { if !$0 { asking = nil } }), presenting: asking) { entry in
            if entry.canPlayAnyway, let stream = entry.stream {
                Button("Play anyway") { model.select(stream) }
            }
            Button(entry.canPlayAnyway ? "Cancel" : "OK", role: .cancel) {}
        } message: { entry in
            Text("\(entry.hiddenReason.detail)\n\n\(entry.displayName)")
        }
        .fullScreenCover(item: Binding(get: { Studio.on ? asking : nil }, set: { asking = $0 }), onDismiss: playChosen) { entry in
            StudioDialog(title: entry.hiddenReason.title, message: "\(entry.hiddenReason.detail)\n\n\(entry.displayName)") {
                HStack(spacing: 18) {
                    if entry.canPlayAnyway, let stream = entry.stream {
                        Button("Play anyway") { chosen = stream; asking = nil }.buttonStyle(.studio(.primary))
                    }
                    Button(entry.canPlayAnyway ? "Cancel" : "OK") { asking = nil }.buttonStyle(.studio())
                }
            }
            .presentationBackground(.clear)
        }
    }

    private func playChosen() {
        guard let stream = chosen else { return }
        chosen = nil
        model.select(stream)
    }

    private var subtitle: String {
        [model.item.title, model.episode?.code].compactMap { $0 }.joined(separator: ", ")
    }

    @ViewBuilder
    private func section(_ title: String, note: String, _ entries: [StreamRejection]) -> some View {
        if !entries.isEmpty {
            let studio = Studio.on
            HStack(alignment: studio ? .firstTextBaseline : .center, spacing: 12) {
                Text(title).font(studio ? .studio(Studio.bodySize, .semibold) : .harborRowTitle).foregroundStyle(theme.ink)
                Text(String(entries.count)).font(studio ? .studio(Studio.metaSize) : .harborRowTitle).foregroundStyle(studio ? theme.inkMuted : theme.inkSubtle)
            }
            .padding(.top, studio ? 36 : 20)
            Text(note).font(.harborCaption).foregroundStyle(theme.inkMuted).padding(.top, studio ? 6 : 0).padding(.bottom, studio ? 14 : 0)
            // One reason after the other, so the same kind of mistake reads as a group.
            let sorted = entries.sorted { $0.hiddenReason.title < $1.hiddenReason.title }
            ForEach(sorted, id: \.self) { entry in
                Button { asking = entry } label: {
                    StreamHiddenRowLabel(entry: entry, opening: model.resolvingID == entry.id ? model.resolvingCaption ?? "Opening" : nil)
                }
                .buttonStyle(ListRowButtonStyle())
                .playListRow(isFirst: entry == sorted.first)
            }
        }
    }
}

private struct StreamHiddenRowLabel: View {
    let entry: StreamRejection
    let opening: String?
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    private var muted: Color { focused ? theme.canvas.opacity(0.7) : theme.inkMuted }
    private var facts: String {
        var parts = [entry.addonName]
        if entry.facts.resolution != .sd { parts.append(entry.facts.resolution.rawValue) }
        if let size = entry.facts.size, size > 0 { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .binary)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 32) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.hiddenReason.title).font(.harborLabel).lineLimit(1)
                Text(entry.hiddenReason.detail).font(.harborCaption).foregroundStyle(muted).lineLimit(2)
            }
            .frame(width: 620, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.displayName).font(.harborCaption).lineLimit(2).truncationMode(.middle)
                Text(opening ?? facts).font(.harborTiny).foregroundStyle(muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if opening != nil { PlayerRowSpinner() }
        }
    }
}
