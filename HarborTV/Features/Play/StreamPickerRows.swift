import SwiftUI

enum PlayPickerFocus: Hashable {
    case row(String)
    case autoPrimary
    case autoSecondary
    case emptyAction
}

enum PlayPickerFormat {
    /// "43:10", "1:02:33"
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// The facts of a stream as short badges, leaving out what its title line already says.
    static func badges(for stream: RankedStream, configured: [DebridService]) -> [String] {
        let facts = stream.facts
        var out: [String] = [facts.resolution.rawValue]
        if let hdr = facts.hdr { out.append(hdr.displayName) }
        if facts.source != .other { out.append(facts.source.rawValue) }
        if facts.videoCodec != .other { out.append(facts.videoCodec.rawValue) }
        if facts.audio.codec != .other {
            out.append([facts.audio.codec.rawValue, facts.audio.channelLayout].compactMap { $0 }.joined(separator: " "))
        } else if let layout = facts.audio.channelLayout {
            out.append(layout)
        }
        if let edition = facts.edition?.nilIfEmpty { out.append(edition.capitalized) }
        if !facts.languages.isEmpty {
            let shown = facts.languages.prefix(2).joined(separator: ", ")
            out.append(facts.languages.count > 2 ? "\(shown) +\(facts.languages.count - 2)" : shown)
        }
        if let size = facts.size { out.append(StreamFormat.bytes(size)) }
        if stream.isTorrent, let seeders = facts.seeders { out.append(seeders == 1 ? "1 seed" : "\(seeders) seeds") }
        out.append(stream.isTorrent ? "Torrent" : "Direct link")
        let title = stream.titleLine.lowercased()
        var seen: Set<String> = []
        return out.filter { !title.contains($0.lowercased()) && seen.insert($0).inserted }
    }

    /// "Real-Debrid" when a configured service holds the torrent, "Instant" for other instant streams.
    static func cachedLabel(for stream: RankedStream, configured: [DebridService]) -> String? {
        guard stream.isCached else { return nil }
        guard stream.isTorrent else { return "Instant" }
        let holders = configured.filter { stream.facts.cached[$0] == true || stream.facts.cacheVerified.contains($0) }
        return holders.first.map { "Cached on \($0.name)" } ?? "Cached"
    }
}

/// A small non-interactive capsule.
struct PlayBadge: View {
    let text: String
    var symbol: String? = nil
    var emphasized = false
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 15, weight: .bold)) }
            Text(text).font(.harborTiny).lineLimit(1)
        }
        .foregroundStyle(focused ? theme.canvas : (emphasized ? theme.accent : theme.inkMuted))
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background((focused ? theme.canvas.opacity(0.14) : (emphasized ? theme.accentSoft : theme.raised.opacity(0.9))),
                    in: Capsule(style: .continuous))
    }
}

/// One stream in the picker.
struct PlayStreamRow: View {
    let stream: RankedStream
    let model: StreamPickerModel
    var focus: FocusState<PlayPickerFocus?>.Binding
    let onRemedy: (String) -> Void

    var body: some View {
        let playable = stream.playability.isPlayable
        Button {
            if !playable, let reason = stream.playability.reason, let remedy = StreamPickerModel.remedy(for: reason) {
                onRemedy(remedy.section)
            } else {
                model.select(stream)
            }
        } label: {
            PlayStreamRowLabel(stream: stream,
                               configured: model.feed?.preferences.activeDebrids ?? [],
                               isResolving: model.resolvingID == stream.id,
                               resolvingCaption: model.resolvingCaption,
                               hasFailed: model.failedIDs.contains(stream.id),
                               playedLast: model.wasPlayedLast(stream))
        }
        .buttonStyle(ListRowButtonStyle(selected: stream.isBestPick))
        .focused(focus, equals: .row(stream.id))
    }
}

private struct PlayStreamRowLabel: View {
    let stream: RankedStream
    let configured: [DebridService]
    let isResolving: Bool
    let resolvingCaption: String?
    let hasFailed: Bool
    let playedLast: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    private var secondary: Color { focused ? theme.canvas.opacity(0.72) : theme.inkMuted }

    var body: some View {
        let playable = stream.playability.isPlayable
        HStack(alignment: .center, spacing: 24) {
            Text(stream.tier.label)
                .font(.harborCaption).fontWeight(.bold).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 132)
                .padding(.vertical, 10)
                .background((focused ? theme.canvas.opacity(0.14) : theme.raised), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text(stream.titleLine).font(.harborLabel).fontWeight(.semibold).lineLimit(1)
                    if stream.isBestPick { PlayBadge(text: "Best pick", symbol: "star.fill", emphasized: true) }
                    if playedLast { PlayBadge(text: "Played last", symbol: "clock.arrow.circlepath") }
                }
                HStack(spacing: 8) {
                    if let cached = PlayPickerFormat.cachedLabel(for: stream, configured: configured) {
                        PlayBadge(text: cached, symbol: "bolt.fill", emphasized: true)
                    }
                    ForEach(PlayPickerFormat.badges(for: stream, configured: configured), id: \.self) { PlayBadge(text: $0) }
                }
                footnote(playable: playable)
            }
            .opacity(playable ? 1 : 0.5)

            Spacer(minLength: 12)
            if isResolving {
                ProgressView()
            } else {
                Image(systemName: playable ? "play.fill" : "lock.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkSubtle)
            }
        }
    }

    @ViewBuilder
    private func footnote(playable: Bool) -> some View {
        if isResolving, let resolvingCaption {
            Text(resolvingCaption).font(.harborCaption).foregroundStyle(secondary).lineLimit(1)
        } else if hasFailed {
            Label("Unavailable, try another", systemImage: "exclamationmark.triangle.fill")
                .font(.harborCaption).foregroundStyle(focused ? theme.canvas : theme.danger).lineLimit(1)
        } else if !playable, let reason = stream.playability.reason {
            let remedy = StreamPickerModel.remedy(for: reason)
            Label(remedy.map { "\(reason). Select to \($0.label.prefix(1).lowercased() + $0.label.dropFirst())." } ?? reason,
                  systemImage: "exclamationmark.circle")
                .font(.harborCaption).foregroundStyle(secondary).lineLimit(2)
        } else {
            Text([stream.addon.name, stream.facts.releaseGroup, stream.filename].compactMap { $0?.nilIfEmpty }.joined(separator: " · "))
                .font(.harborCaption).foregroundStyle(secondary).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// A copy of the title on one of the user's media servers.
struct PlayServerRow: View {
    let copy: MediaServerCopy
    let model: StreamPickerModel
    var focus: FocusState<PlayPickerFocus?>.Binding

    var body: some View {
        let id = StreamPickerModel.rowID(copy)
        Button { model.select(copy) } label: {
            PlayServerRowLabel(copy: copy, isResolving: model.resolvingID == id, resolvingCaption: model.resolvingCaption,
                               hasFailed: model.failedIDs.contains(id))
        }
        .buttonStyle(ListRowButtonStyle())
        .focused(focus, equals: .row(id))
    }
}

private struct PlayServerRowLabel: View {
    let copy: MediaServerCopy
    let isResolving: Bool
    let resolvingCaption: String?
    let hasFailed: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 24) {
            Image(systemName: "server.rack")
                .font(.system(size: 30, weight: .medium))
                .frame(width: 132)
                .padding(.vertical, 8)
                .background((focused ? theme.canvas.opacity(0.14) : theme.raised), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text(copy.title.nilIfEmpty ?? copy.connection.name).font(.harborLabel).fontWeight(.semibold).lineLimit(1)
                    PlayBadge(text: copy.willDirectPlay ? "Direct play" : "Transcode", symbol: "bolt.fill", emphasized: true)
                }
                Group {
                    if isResolving, let resolvingCaption {
                        Text(resolvingCaption)
                    } else if hasFailed {
                        Text("Unavailable, try another")
                    } else {
                        Text(copy.detail)
                    }
                }
                .font(.harborCaption).lineLimit(1)
                .foregroundStyle(focused ? theme.canvas.opacity(0.72) : (hasFailed ? theme.danger : theme.inkMuted))
            }
            Spacer(minLength: 12)
            if isResolving {
                ProgressView()
            } else {
                Image(systemName: "play.fill").font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkSubtle)
            }
        }
    }
}

/// "Torrentio  ·  24" / spinner / "none" / "failed" for one addon.
struct PlayAddonStatusChip: View {
    let status: StreamAddonStatus
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            switch status.state {
            case .loading:
                ProgressView().scaleEffect(0.6).frame(width: 22, height: 22)
            case .ok:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent)
            case .empty:
                Image(systemName: "minus.circle").foregroundStyle(theme.inkSubtle)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.danger)
            }
            Text(status.name).foregroundStyle(theme.ink).lineLimit(1)
            Spacer(minLength: 8)
            Text(detail).foregroundStyle(theme.inkMuted).lineLimit(1)
        }
        .font(.harborTiny)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var detail: String {
        switch status.state {
        case .loading: return "Loading"
        case .ok(let count): return count == 1 ? "1 stream" : "\(count) streams"
        case .empty: return "Nothing"
        case .failed(let failure): return failure.message
        }
    }
}

/// The card shown while auto-play is deciding or counting down.
struct PlayAutoCard: View {
    let model: StreamPickerModel
    var focus: FocusState<PlayPickerFocus?>.Binding
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 26) {
            switch model.auto {
            case .off:
                EmptyView()
            case .searching:
                ProgressView().scaleEffect(1.5).padding(.bottom, 6)
                Text("Finding the best source").font(.harborRowTitle).foregroundStyle(theme.ink)
                Text(model.summaryLine).font(.harborLabel).foregroundStyle(theme.inkMuted)
                Button("Choose manually") { model.cancelAuto() }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .focused(focus, equals: .autoSecondary)
            case .starting(let target, _):
                let remaining = model.countdownRemaining
                Text(remaining > 0 ? "Playing in \(remaining)" : "Starting")
                    .font(.harborTitle).foregroundStyle(theme.ink).monospacedDigit()
                    .contentTransition(.numericText())
                VStack(spacing: 8) {
                    Text(target.title).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1)
                    Text(target.detail).font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(2).multilineTextAlignment(.center)
                }
                HStack(spacing: 24) {
                    Button { model.playNow() } label: { Label("Play now", systemImage: "play.fill") }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused(focus, equals: .autoPrimary)
                    Button("Choose manually") { model.cancelAuto() }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .focused(focus, equals: .autoSecondary)
                }
            case .exhausted(let tried):
                Image(systemName: "exclamationmark.triangle").font(.system(size: 64, weight: .light)).foregroundStyle(theme.inkSubtle)
                Text("We could not find a working stream").font(.harborRowTitle).foregroundStyle(theme.ink)
                Text("Harbor tried \(tried) sources for \(model.item.title) and none of them played. Usually a debrid key has expired or nothing has this title cached.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted).multilineTextAlignment(.center)
                Button("Browse sources") { model.browseManually() }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .focused(focus, equals: .autoSecondary)
            }
        }
        .padding(56)
        .frame(maxWidth: 900)
        .background(theme.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(theme.edgeSoft, lineWidth: 1))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
    }
}

/// An inline message above the list: a failed pick, an unplayable pick, a notice.
struct PlayPickerBanner<Actions: View>: View {
    let symbol: String
    let message: String
    var isError = false
    @ViewBuilder var actions: () -> Actions
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(message, systemImage: symbol)
                .font(.harborLabel)
                .foregroundStyle(isError ? theme.danger : theme.ink)
                .lineLimit(3)
            HStack(spacing: 18) { actions() }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((isError ? theme.danger.opacity(0.12) : theme.surface.opacity(0.8)), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .focusSection()
    }
}
