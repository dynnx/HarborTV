import SwiftUI

/// A channel's page: what is on, what is coming and, for channels with an archive, what can be replayed.
struct LiveChannelDetailView: View {
    enum Section: String { case upcoming, earlier }

    let channel: IPTVChannel
    var scope: LiveChannelScope = .all
    var initialSection: Section = .upcoming

    @State private var store = IPTVStore.shared
    @State private var guide = IPTVEPGStore.shared
    @State private var clock = LiveClock.shared
    @State private var recordings = LiveRecordingScheduler.shared
    @State private var section: Section = .upcoming
    @State private var detail: LiveGuideSelection?
    @State private var notice: String?
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.navigate) private var navigate
    @FocusState private var watchFocused: Bool

    private static let upcomingSpan: TimeInterval = 24 * 60 * 60
    private static let rowCap = 80

    private var hasArchive: Bool { IPTVCatchup.isAvailable(for: channel) }

    private var upcoming: [IPTVProgramme] {
        Array(guide.programmes(for: channel, from: clock.now, to: clock.now.addingTimeInterval(Self.upcomingSpan)).prefix(Self.rowCap))
    }

    /// Aired programmes the archive still covers, newest first.
    private var earlier: [IPTVProgramme] {
        let days = IPTVCatchup.archiveDays(channel) ?? 1
        let from = clock.now.addingTimeInterval(-max(1, days) * 86_400)
        return guide.programmes(for: channel, from: from, to: clock.now)
            .filter { $0.end <= clock.now && IPTVPlayback.canCatchUp(channel: channel, programme: $0, now: clock.now) }
            .suffix(Self.rowCap).reversed()
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Studio.on ? 44 : 36) {
                header
                if hasArchive, Studio.on {
                    StudioTabs(options: [(.upcoming, "On now and next"), (.earlier, "Catch-up")], selection: $section)
                } else if hasArchive {
                    HStack(spacing: 16) {
                        Chip(title: "On now and next", selected: section == .upcoming) { section = .upcoming }
                        Chip(title: "Catch-up", symbol: "clock.arrow.circlepath", selected: section == .earlier) { section = .earlier }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
                schedule
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .liveClockActive()
        .defaultFocus($watchFocused, true)
        .onAppear { section = hasArchive ? initialSection : .upcoming }
        .liveSheet(item: $detail) { selection in
            LiveProgrammeSheet(selection: selection, scope: scope) { detail = nil }.environment(\.theme, theme)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 44) {
            LiveLogoTile(channel: channel, padding: 34)
                .frame(width: 360, height: 202)
                .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
            VStack(alignment: .leading, spacing: 16) {
                Text(channel.name).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2)
                Text(facts.joined(separator: "  ·  ")).font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(1)
                if let notice {
                    Text(notice).font(.harborCaption).foregroundStyle(theme.danger)
                }
                HStack(spacing: 18) {
                    Button {
                        if !LivePlaybackCoordinator.play(channel, in: scope) { notice = "This channel has no playable address." }
                    } label: {
                        Label("Watch live", systemImage: "play.fill")
                    }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .focused($watchFocused)
                    Button {
                        store.toggleFavorite(channel)
                    } label: {
                        Label(store.isFavorite(channel) ? "Favorited" : "Favorite", systemImage: store.isFavorite(channel) ? "star.fill" : "star")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    Button {
                        store.togglePin(channel)
                    } label: {
                        Label(store.isPinned(channel) ? "Pinned" : "Pin", systemImage: store.isPinned(channel) ? "pin.fill" : "pin")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    if let job = recordings.job(for: channel) {
                        Button { job.stop() } label: { Label("Stop recording", systemImage: "stop.circle.fill") }
                            .buttonStyle(HarborButtonStyle(.destructive))
                    } else {
                        Menu {
                            ForEach(LiveRecordingChoice.all(for: channel, openEnded: false, now: clock.now)) { choice in
                                Button(choice.title) {
                                    guard let until = choice.until else { return }
                                    notice = LiveRecordingScheduler.shared.recordNow(channel, programme: choice.programme, until: until)
                                }
                            }
                        } label: {
                            Label("Record", systemImage: "record.circle")
                        }
                        .buttonStyle(HarborButtonStyle(.secondary))
                    }
                    Menu {
                        Button { LiveMultiviewLineup.addTelling(channel) } label: { Label("Add to Multiview", systemImage: "rectangle.split.2x2") }
                        Button { navigate(.liveGuideMatch(channel)) } label: { Label("Fix the guide", systemImage: "calendar.badge.exclamationmark") }
                        if channel.group != nil {
                            Button(role: .destructive) {
                                store.toggleGroupHidden(channel.groupName)
                                dismiss()
                            } label: {
                                Label("Hide group", systemImage: "eye.slash")
                            }
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                    .buttonStyle(HarborButtonStyle(.ghost))
                }
                .padding(.top, 6)
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var facts: [String] {
        var parts: [String] = []
        if let number = store.number(for: channel) { parts.append("Channel \(number)") }
        if channel.group != nil { parts.append(IPTVCountry.stripPrefix(channel.groupName)) }
        if let playlist = store.playlist(for: channel) { parts.append(playlist.name) }
        if hasArchive {
            if let days = IPTVCatchup.archiveDays(channel), days >= 1 { parts.append("\(Int(days))-day catch-up") } else { parts.append("Catch-up") }
        }
        let plays = store.playCount(channel.id)
        if plays > 0 { parts.append("Watched \(LiveFormat.count(plays, "time"))") }
        return parts
    }

    @ViewBuilder
    private var schedule: some View {
        let rows = section == .earlier ? earlier : upcoming
        if rows.isEmpty {
            StatusView(symbol: section == .earlier ? "clock.arrow.circlepath" : "calendar.badge.exclamationmark",
                       title: section == .earlier ? "Nothing to replay yet" : "No guide for this channel",
                       message: section == .earlier
                           ? "Programmes appear here once they have aired and the provider's archive holds them."
                           : (guide.isLoading(channel.playlistID) ? "The guide is still loading."
                              : "If the playlist has a guide, this channel may have another name in it: choose More, Fix the guide. Otherwise add a guide address in Sources."))
        } else {
            Group {
                if Studio.on {
                    StudioGroup { ForEach(rows) { row($0) } }
                } else {
                    VStack(alignment: .leading, spacing: 10) { ForEach(rows) { row($0) } }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .focusSection()
        }
    }

    private func row(_ programme: IPTVProgramme) -> some View {
        let live = programme.isLive(at: clock.now)
        let replayable = !live && programme.end <= clock.now
        return Button {
            if live {
                if !LivePlaybackCoordinator.play(channel, in: scope) { notice = "This channel has no playable address." }
            } else if replayable {
                if !LivePlaybackCoordinator.playCatchup(programme, on: channel) { notice = "The provider gave no replay address for that programme." }
            } else {
                detail = LiveGuideSelection(channel: channel, programme: programme, cell: LiveGuideCell(start: programme.start, end: programme.end, programme: programme))
            }
        } label: {
            LiveProgrammeRowLabel(programme: programme, channel: channel, live: live, replayable: replayable, expanded: live, now: clock.now)
        }
        .buttonStyle(ListRowButtonStyle(selected: live))
        .contextMenu { if !replayable { LiveProgrammeActions(programme: programme, channel: channel) } }
    }
}

/// A list on its way, with a line that says which.
struct LiveRowsSkeleton: View {
    let caption: String
    var rows = 6
    var height: CGFloat = 80
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(caption).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted).padding(.bottom, 10)
            ForEach(0..<rows, id: \.self) { _ in StudioSkeleton().frame(height: height) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// A dialog over the dimmed page in Studio, a sheet in the classic look.
    @ViewBuilder
    func liveSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        if Studio.on {
            fullScreenCover(item: item) { content($0).presentationBackground(.clear) }
        } else {
            sheet(item: item, content: content)
        }
    }
}

struct LiveProgrammeRowLabel: View {
    let programme: IPTVProgramme
    let channel: IPTVChannel
    let live: Bool
    let replayable: Bool
    let expanded: Bool
    let now: Date
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        let quiet = focused ? theme.canvas.opacity(0.7) : theme.inkMuted
        HStack(alignment: .top, spacing: 26) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LiveFormat.time(programme.start)).font(.harborLabel).monospacedDigit()
                Text(LiveFormat.day(programme.start, now: now)).font(.harborTiny).foregroundStyle(quiet)
            }
            .frame(width: 150, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text(programme.title).font(.harborLabel).lineLimit(1)
                    if live, Studio.on {
                        Text("Live").font(.studio(Studio.metaSize, .semibold)).foregroundStyle(theme.danger)
                    } else if live {
                        Text("LIVE").font(.harborTiny).padding(.horizontal, 8).padding(.vertical, 2)
                            .background(theme.danger, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    if !replayable { LiveProgrammeMarks(programme: programme, channel: channel, tint: focused ? theme.canvas : nil) }
                }
                if let summary = programme.summary, !summary.isEmpty {
                    Text(summary).font(.harborCaption).foregroundStyle(quiet).lineLimit(expanded ? 5 : 1)
                }
                if live {
                    ProgressView(value: programme.progress(at: now)).tint(focused ? theme.canvas : (Studio.on ? theme.ink : theme.accent)).frame(maxWidth: 520)
                }
            }
            Spacer(minLength: 20)
            VStack(alignment: .trailing, spacing: 2) {
                Text(live ? LiveFormat.minutesLeft(programme, now: now) : "\(max(1, Int(programme.duration / 60))) min")
                    .font(.harborCaption).foregroundStyle(quiet)
                if replayable {
                    Label("Replay", systemImage: "clock.arrow.circlepath").font(.harborTiny).foregroundStyle(quiet)
                } else if let category = programme.category, !category.isEmpty {
                    Text(category).font(.harborTiny).foregroundStyle(quiet).lineLimit(1)
                }
            }
        }
    }
}
