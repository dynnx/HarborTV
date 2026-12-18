import SwiftUI

/// The TV guide: channels down the left, time across the top, a "now" line, and programme blocks sized by
/// duration. The cursor moves block to block; only the rows and the time span on screen are ever built.
struct LiveGuideView: View {
    @State private var store = IPTVStore.shared
    @State private var guide = IPTVEPGStore.shared
    @State private var clock = LiveClock.shared
    @State private var model = LiveGuideModel()
    @State private var settings = AppSettings.shared
    @State private var gridFocused = false
    @State private var detail: LiveGuideSelection?
    @State private var notice: String?
    @State private var opened = false

    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    init() {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveGuideDetailPanel(channel: model.channel, cell: model.focusedCell, now: clock.now, notice: notice)
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 36)
                .frame(height: 226, alignment: .topLeading)
            controls
            if Studio.on, store.channels.isEmpty, store.isLoading {
                LiveRowsSkeleton(caption: "Loading your playlist", height: LiveGuideModel.rowHeight - 12)
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.top, 12)
                Spacer(minLength: 0)
            } else if model.channels.isEmpty {
                StatusView(symbol: "calendar.badge.exclamationmark", title: "No channels to show",
                           message: store.channels.isEmpty ? "Add a playlist in Live TV to fill the guide." : "This filter has no channels.",
                           actionTitle: store.channels.isEmpty ? nil : "Show all channels") { model.setFilter(.all) }
                Spacer(minLength: 0)
            } else {
                GeometryReader { geo in
                    grid(size: geo.size)
                        .overlay(
                            LiveRemotePad(canMove: { model.canMove($0) }, move: { notice = nil; model.move($0) },
                                          onSelect: select, onHoldSelect: showDetail, onPlayPause: watchChannel, onFocusChange: { gridFocused = $0 })
                        )
                        .onChange(of: geo.size, initial: true) { _, size in layout(size) }
                }
                .padding(.leading, Metrics.gutter)
                .ignoresSafeArea(edges: [.trailing, .bottom])
            }
        }
        .ignoresSafeArea(edges: .top)
        .liveClockActive()
        .onAppear {
            guard !opened else { return }
            opened = true
            store.start()
            model.open()
        }
        .onChange(of: store.guideOrder.count) { _, _ in model.reloadChannels(keeping: model.channel) }
        .onChange(of: store.favorites.count) { _, _ in if model.filter == .favorites { model.reloadChannels(keeping: model.channel) } }
        .onChange(of: guide.indexes.count) { _, _ in model.updateRange() }
        .liveSheet(item: $detail) { selection in
            LiveProgrammeSheet(selection: selection, scope: model.scope) { detail = nil }
                .environment(\.theme, theme)
        }
    }

    private func layout(_ size: CGSize) {
        model.laneWidth = max(300, size.width - LiveGuideModel.columnWidth)
        model.rowsVisible = max(1, Int((size.height - LiveGuideModel.rulerHeight) / LiveGuideModel.rowHeight))
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    Chip(title: "Now", symbol: "dot.radiowaves.left.and.right") { model.goNow() }
                    Chip(title: "3 hours", symbol: "chevron.left") { model.jump(by: -LiveGuideModel.jump) }
                    Chip(title: "3 hours", symbol: "chevron.right") { model.jump(by: LiveGuideModel.jump) }
                    if model.days.count > 1 {
                        Rectangle().fill(theme.edge).frame(width: 2, height: 30).padding(.horizontal, 6)
                        ForEach(model.days, id: \.self) { day in
                            Chip(title: LiveFormat.day(day, now: clock.now), selected: day == model.anchorDay) { model.jump(toDay: day) }
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 14)
            }
            .frame(height: 84)
            .scrollClipDisabled()
            .focusSection()
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    Chip(title: "All channels", selected: model.filter == .all) { model.setFilter(.all) }
                    if !store.favorites.isEmpty {
                        Chip(title: "Favorites", symbol: "star.fill", selected: model.filter == .favorites) { model.setFilter(.favorites) }
                    }
                    ForEach(store.groups) { group in
                        Chip(title: group.displayName, selected: model.filter == .group(group.name)) { model.setFilter(.group(group.name)) }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 14)
            }
            .frame(height: 84)
            .scrollClipDisabled()
            .focusSection()
        }
        .padding(.bottom, 8)
    }

    // MARK: Grid

    private func grid(size: CGSize) -> some View {
        let last = min(model.channels.count, model.firstRow + model.rowsVisible + 1)
        let rows = Array(model.firstRow..<max(model.firstRow, last))
        let viewStart = model.viewStart, viewEnd = model.viewEnd
        let nowX = CGFloat(clock.now.timeIntervalSince(viewStart)) * LiveGuideModel.pointsPerSecond
        let reduceMotion = settings[.reduceMotion]
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("\(model.row + 1) of \(model.channels.count.formatted())")
                    .font(.harborTiny).monospacedDigit().foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
                    .frame(width: LiveGuideModel.columnWidth, height: LiveGuideModel.rulerHeight, alignment: .leading)
                LiveGuideRuler(viewStart: viewStart, viewEnd: viewEnd, now: clock.now)
                    .frame(width: model.laneWidth, height: LiveGuideModel.rulerHeight, alignment: .topLeading)
                    .clipped()
            }
            ForEach(rows, id: \.self) { index in
                let channel = model.channels[index]
                HStack(spacing: 0) {
                    LiveGuideChannelCell(channel: channel, number: store.number(for: channel), favorite: store.isFavorite(channel),
                                         current: index == model.row, focused: index == model.row && gridFocused)
                        .frame(width: LiveGuideModel.columnWidth, height: LiveGuideModel.rowHeight)
                    LiveGuideLane(channel: channel, cells: model.cells(for: channel, from: viewStart, to: viewEnd), viewStart: viewStart, viewEnd: viewEnd,
                                  now: clock.now, cursor: index == model.row ? model.anchor : nil, focused: gridFocused,
                                  hasGuide: guide.hasGuide(for: channel), catchup: IPTVCatchup.isAvailable(for: channel))
                        .frame(width: model.laneWidth, height: LiveGuideModel.rowHeight, alignment: .topLeading)
                        .clipped()
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: viewStart)
                }
                .overlay(alignment: .bottom) { if Studio.on { Rectangle().fill(theme.edgeSoft).frame(height: 1) } }
                .id(channel.id)
            }
            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if nowX >= 0, nowX <= model.laneWidth {
                Rectangle()
                    .fill(Studio.on ? theme.ink.opacity(0.85) : theme.danger)
                    .frame(width: Studio.on ? 2 : 3, height: size.height - LiveGuideModel.rulerHeight + 10)
                    .offset(x: LiveGuideModel.columnWidth + nowX - 1.5, y: LiveGuideModel.rulerHeight - 10)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
    }

    // MARK: Actions

    /// Select: watch what is on now, replay what has aired when the channel keeps an archive, otherwise show details.
    private func select() {
        guard let channel = model.channel, let cell = model.focusedCell else { return }
        let now = Date()
        guard let programme = cell.programme else {
            if cell.start <= now, now < cell.end { watchChannel() } else { detail = LiveGuideSelection(channel: channel, programme: nil, cell: cell) }
            return
        }
        if programme.isLive(at: now) {
            watchChannel()
        } else if programme.end <= now, IPTVPlayback.canCatchUp(channel: channel, programme: programme, now: now) {
            if !LivePlaybackCoordinator.playCatchup(programme, on: channel) {
                notice = "The provider gave no replay address for this programme."
            }
        } else {
            detail = LiveGuideSelection(channel: channel, programme: programme, cell: cell)
        }
    }

    /// Reminders and recording live in the details, also for what is on now.
    private func showDetail() {
        guard let channel = model.channel, let cell = model.focusedCell else { return }
        detail = LiveGuideSelection(channel: channel, programme: cell.programme, cell: cell)
    }

    private func watchChannel() {
        guard let channel = model.channel else { return }
        if !LivePlaybackCoordinator.play(channel, in: model.scope) { notice = "This channel has no playable address." }
    }
}

struct LiveGuideSelection: Identifiable {
    let channel: IPTVChannel
    let programme: IPTVProgramme?
    let cell: LiveGuideCell
    var id: String { "\(channel.id)|\(cell.id)" }
}

// MARK: - Header panel

/// Details of the block under the cursor: title, time, state and description.
private struct LiveGuideDetailPanel: View {
    let channel: IPTVChannel?
    let cell: LiveGuideCell?
    let now: Date
    let notice: String?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            if let channel {
                LiveLogoTile(channel: channel, padding: 20)
                    .frame(width: 250, height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 10) {
                    if Studio.on {
                        Text(channel.name).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted).lineLimit(1)
                    } else {
                        Text(channel.name.uppercased()).font(.harborTiny).tracking(2).foregroundStyle(theme.accent).lineLimit(1)
                    }
                    Text(cell?.programme?.title ?? "No listing for this time")
                        .font(Studio.on ? .studioTitle(40) : .system(size: 44, weight: .bold)).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                    HStack(spacing: 16) {
                        if let cell {
                            Text(timeText(cell)).font(.harborLabel).foregroundStyle(theme.inkMuted)
                        }
                        stateBadge
                        if let programme = cell?.programme { LiveProgrammeMarks(programme: programme, channel: channel) }
                        if let category = cell?.programme?.category, !category.isEmpty {
                            Text(category).font(.harborLabel).foregroundStyle(quiet).lineLimit(1)
                        }
                    }
                    if let notice {
                        Text(notice).font(.harborCaption).foregroundStyle(theme.danger).lineLimit(2)
                    } else if let summary = cell?.programme?.summary, !summary.isEmpty {
                        Text(summary).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2).lineSpacing(3)
                    }
                    if notice == nil, cell != nil {
                        Text("Hold Select to record or set a reminder").font(.harborTiny).foregroundStyle(quiet)
                    }
                }
                Spacer(minLength: 0)
            } else {
                Text("TV guide").font(.harborTitle).foregroundStyle(theme.ink)
            }
        }
    }

    private var quiet: Color { Studio.on ? theme.inkMuted : theme.inkSubtle }

    private func timeText(_ cell: LiveGuideCell) -> String {
        let start = cell.programme?.start ?? cell.start, end = cell.programme?.end ?? cell.end
        let span = "\(LiveFormat.time(start)) – \(LiveFormat.time(end))"
        return Calendar.current.isDate(start, inSameDayAs: now) ? span : "\(LiveFormat.day(start, now: now)) · \(span)"
    }

    @ViewBuilder
    private var stateBadge: some View {
        if let cell, let channel {
            let start = cell.programme?.start ?? cell.start, end = cell.programme?.end ?? cell.end
            if start <= now, now < end {
                badge(cell.programme.map { "Live · \(LiveFormat.minutesLeft($0, now: now))" } ?? "On now", symbol: "play.fill", tint: theme.danger)
            } else if end <= now {
                if let programme = cell.programme, IPTVPlayback.canCatchUp(channel: channel, programme: programme, now: now) {
                    badge("Replay available", symbol: "clock.arrow.circlepath", tint: Studio.on ? theme.ink : theme.accent)
                } else {
                    badge("Aired", symbol: "checkmark", tint: quiet)
                }
            } else {
                badge("Upcoming", symbol: "clock", tint: quiet)
            }
        }
    }

    private func badge(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol).font(.harborCaption).foregroundStyle(tint)
    }
}

// MARK: - Grid pieces

private struct LiveGuideRuler: View {
    let viewStart: Date
    let viewEnd: Date
    let now: Date
    @Environment(\.theme) private var theme

    var body: some View {
        let first = LiveGuideModel.floorToSlot(viewStart)
        let count = Int(viewEnd.timeIntervalSince(first) / LiveGuideModel.slot) + 1
        ZStack(alignment: .topLeading) {
            ForEach(0..<max(0, count), id: \.self) { index in
                let tick = first.addingTimeInterval(Double(index) * LiveGuideModel.slot)
                let x = CGFloat(tick.timeIntervalSince(viewStart)) * LiveGuideModel.pointsPerSecond
                let onHour = Int(tick.timeIntervalSince1970) % 3600 == 0
                if Studio.on {
                    Text(LiveFormat.time(tick)).font(.studio(20, onHour ? .semibold : .regular)).monospacedDigit()
                        .foregroundStyle(onHour ? theme.ink : theme.inkMuted)
                        .fixedSize()
                        .offset(x: x + 14, y: 12)
                } else {
                    HStack(spacing: 10) {
                        Rectangle().fill(theme.edge).frame(width: 2, height: onHour ? 26 : 16)
                        Text(LiveFormat.time(tick)).font(.harborTiny).monospacedDigit().foregroundStyle(onHour ? theme.inkMuted : theme.inkSubtle)
                    }
                    .fixedSize()
                    .offset(x: x, y: 10)
                }
            }
            let nowX = CGFloat(now.timeIntervalSince(viewStart)) * LiveGuideModel.pointsPerSecond
            if now >= viewStart, now <= viewEnd {
                if Studio.on {
                    Text(LiveFormat.time(now))
                        .font(.studio(19, .semibold)).monospacedDigit().foregroundStyle(theme.canvas)
                        .padding(.horizontal, 14).frame(height: 34)
                        .background(theme.ink, in: Capsule())
                        .fixedSize()
                        .offset(x: max(0, nowX - 50), y: 8)
                } else {
                    Text(LiveFormat.time(now))
                        .font(.harborTiny).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(theme.danger, in: Capsule())
                        .fixedSize()
                        .offset(x: max(0, nowX - 40), y: 8)
                }
            }
        }
    }
}

private struct LiveGuideChannelCell: View {
    let channel: IPTVChannel
    let number: String?
    let favorite: Bool
    let current: Bool
    let focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        HStack(spacing: 16) {
            LiveLogoTile(channel: channel, padding: 10)
                .frame(width: 100, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(channel.name).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.ink).lineLimit(number == nil ? 2 : 1)
                if let number { Text(number).font(.studio(19)).monospacedDigit().foregroundStyle(theme.inkMuted).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if favorite { Image(systemName: "star.fill").font(.system(size: 15)).foregroundStyle(theme.inkMuted).accessibilityLabel("Favorite") }
        }
        .padding(.leading, 10).padding(.trailing, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous)
                .fill(current ? (focused ? theme.raised : theme.surface) : .clear)
                .padding(.vertical, 6).padding(.trailing, 10)
        )
    }

    private var classic: some View {
        HStack(spacing: 14) {
            Text(number ?? "").font(.harborTiny).monospacedDigit().foregroundStyle(theme.inkSubtle).frame(width: 52, alignment: .trailing).lineLimit(1)
            RemoteImage(url: channel.logoURL, maxPixel: 160, contentMode: .fit) {
                Image(systemName: "tv").font(.system(size: 24)).foregroundStyle(theme.inkSubtle)
            }
            .frame(width: 70, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.name).font(.harborCaption).foregroundStyle(current ? theme.ink : theme.inkMuted).lineLimit(2)
            }
            Spacer(minLength: 0)
            if favorite { Image(systemName: "star.fill").font(.system(size: 14)).foregroundStyle(theme.accent) }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(current ? (focused ? theme.raised : theme.surface) : .clear)
                .padding(.vertical, 5).padding(.trailing, 8)
        )
    }
}

/// The blocks of one channel inside the visible span, positioned by time.
private struct LiveGuideLane: View {
    let channel: IPTVChannel
    let cells: [LiveGuideCell]
    let viewStart: Date
    let viewEnd: Date
    let now: Date
    /// The cursor's instant when this is the cursor's row.
    let cursor: Date?
    let focused: Bool
    let hasGuide: Bool
    let catchup: Bool
    @Environment(\.theme) private var theme

    private static let insetY: CGFloat = 6
    private static let gutter: CGFloat = 6
    /// Below this a block shows no text; below `fullWidth` it shows only the title (upstream's thresholds).
    private static let narrowWidth: CGFloat = 44
    private static let fullWidth: CGFloat = 150

    var body: some View {
        let focusedID = cursor.flatMap { at in cells.last { $0.start <= at }?.id ?? cells.first?.id }
        ZStack(alignment: .topLeading) {
            ForEach(cells) { cell in
                let start = max(cell.start, viewStart), end = min(cell.end, viewEnd)
                let x = CGFloat(start.timeIntervalSince(viewStart)) * LiveGuideModel.pointsPerSecond
                let width = max(8, CGFloat(end.timeIntervalSince(start)) * LiveGuideModel.pointsPerSecond - Self.gutter)
                block(cell, width: width, isCursor: cell.id == focusedID)
                    .frame(width: width, height: LiveGuideModel.rowHeight - Self.insetY * 2, alignment: .leading)
                    .offset(x: x, y: Self.insetY)
            }
        }
    }

    private func block(_ cell: LiveGuideCell, width: CGFloat, isCursor: Bool) -> some View {
        let live = cell.start <= now && now < cell.end
        let past = cell.end <= now
        let lit = isCursor && focused
        let studio = Studio.on
        let radius: CGFloat = 10
        let fill: Color = lit ? theme.ink : (isCursor ? theme.raised : (cell.programme == nil ? theme.surface.opacity(0.35)
                                                                         : (live ? theme.elevated : theme.surface)))
        let ink: Color = lit ? theme.canvas : (past && !isCursor ? (studio ? theme.inkMuted : theme.inkSubtle) : theme.ink)
        let quiet: Color = lit ? theme.canvas.opacity(0.7) : (studio ? theme.inkMuted : theme.inkSubtle)
        return ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill)
            if live, let programme = cell.programme, !lit {
                // How far through the programme, measured on the visible part of the block.
                GeometryReader { geo in
                    let shownStart = max(programme.start, viewStart)
                    let fraction = max(0, min(1, now.timeIntervalSince(shownStart) / max(1, min(programme.end, viewEnd).timeIntervalSince(shownStart))))
                    Rectangle().fill(studio ? theme.ink.opacity(0.8) : theme.accent).frame(width: geo.size.width * fraction, height: 4)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if width >= Self.narrowWidth {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        if past, catchup, cell.programme != nil, width >= Self.fullWidth {
                            Image(systemName: "clock.arrow.circlepath").font(.system(size: 16, weight: .semibold)).foregroundStyle(quiet)
                        }
                        Text(cell.programme?.title ?? (hasGuide ? "No listing" : "No guide data"))
                            .font(studio ? .studio(22, .medium) : .harborCaption).foregroundStyle(cell.programme == nil ? quiet : ink).lineLimit(1)
                        if !past, let programme = cell.programme { LiveProgrammeMarks(programme: programme, channel: channel, tint: lit ? theme.canvas : nil) }
                    }
                    if width >= Self.fullWidth, let programme = cell.programme {
                        Text(LiveFormat.span(programme)).font(.harborTiny).monospacedDigit().foregroundStyle(quiet).lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        // Over, and no way to watch it again.
        .opacity(studio && past && !catchup && !isCursor ? 0.6 : 1)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(lit ? theme.ink : (isCursor ? theme.edge : .clear), lineWidth: 2)
        )
    }
}

// MARK: - Programme details

/// Details of a programme that cannot be played yet (or any more), with a way to tune to its channel.
struct LiveProgrammeSheet: View {
    let selection: LiveGuideSelection
    let scope: LiveChannelScope
    let close: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var watchFocused: Bool

    var body: some View {
        if Studio.on {
            StudioDialog(width: 1340) { studio }.defaultFocus($watchFocused, true)
        } else {
            classic
        }
    }

    private var studio: some View {
        let channel = selection.channel
        return VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 30) {
                LiveLogoTile(channel: channel, padding: 20)
                    .frame(width: 220, height: 124)
                    .background(theme.raised)
                    .clipShape(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 8) {
                    Text(channel.name).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted).lineLimit(1)
                    Text(selection.programme?.title ?? "No listing for this time").font(.studioTitle(40)).foregroundStyle(theme.ink).lineLimit(2)
                    if let programme = selection.programme {
                        Text([LiveFormat.when(programme), "\(max(1, Int(programme.duration / 60))) min", programme.category?.nilIfEmpty]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted).lineLimit(1)
                    }
                }
            }
            if let programme = selection.programme {
                Text(programme.summary?.nilIfEmpty ?? "The guide has no description for this programme.")
                    .font(.studio(Studio.bodySize)).foregroundStyle(theme.ink.opacity(0.8)).lineSpacing(5).lineLimit(9)
                if programme.end <= Date(), !IPTVPlayback.canCatchUp(channel: channel, programme: programme) {
                    Text("This programme has aired and this channel has no catch-up archive for it.")
                        .font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
                }
            }
            HStack(spacing: 18) {
                Button(action: watch) { Label("Watch live", systemImage: "play.fill") }
                    .buttonStyle(.studio(.primary))
                    .focused($watchFocused)
                    .accessibilityLabel("Watch \(channel.name) now")
                Button { IPTVStore.shared.toggleFavorite(channel) } label: {
                    Label(IPTVStore.shared.isFavorite(channel) ? "Favorited" : "Favorite channel",
                          systemImage: IPTVStore.shared.isFavorite(channel) ? "star.fill" : "star")
                }
                .buttonStyle(.studio())
                Button("Close", action: close).buttonStyle(.studio(.quiet))
            }
            .focusSection()
            .padding(.top, 10)
            if let programme = selection.programme, programme.end > Date() {
                HStack(spacing: 16) { LiveProgrammeActions(programme: programme, channel: channel) }
                    .buttonStyle(.studio(size: .small))
                    .focusSection()
                Text("Reminders and recordings need Harbor to be open at the time.").font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
            }
        }
    }

    private func watch() {
        close()
        // Let the sheet finish closing; the player is presented from the window's root.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { LivePlaybackCoordinator.play(selection.channel, in: scope) }
    }

    private var classic: some View {
        let channel = selection.channel
        return VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 28) {
                LiveLogoTile(channel: channel, padding: 16)
                    .frame(width: 200, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 8) {
                    Text(channel.name.uppercased()).font(.harborTiny).tracking(2).foregroundStyle(theme.accent)
                    Text(selection.programme?.title ?? "No listing for this time").font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2)
                    if let programme = selection.programme {
                        Text(LiveFormat.when(programme) + "  ·  \(max(1, Int(programme.duration / 60))) min").font(.harborLabel).foregroundStyle(theme.inkMuted)
                    }
                }
            }
            if let programme = selection.programme {
                if let category = programme.category, !category.isEmpty {
                    Text(category).font(.harborLabel).foregroundStyle(theme.inkSubtle)
                }
                Text(programme.summary?.nilIfEmpty ?? "The guide has no description for this programme.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted).lineSpacing(5).lineLimit(9)
                if programme.end <= Date(), !IPTVPlayback.canCatchUp(channel: channel, programme: programme) {
                    Text("This programme has aired and this channel has no catch-up archive for it.").font(.harborCaption).foregroundStyle(theme.inkSubtle)
                }
            }
            HStack(spacing: 18) {
                Button(action: watch) {
                    Label("Watch \(channel.name) now", systemImage: "play.fill")
                }
                .buttonStyle(HarborButtonStyle(.primary))
                .focused($watchFocused)
                Button {
                    IPTVStore.shared.toggleFavorite(channel)
                } label: {
                    Label(IPTVStore.shared.isFavorite(channel) ? "Favorited" : "Favorite channel",
                          systemImage: IPTVStore.shared.isFavorite(channel) ? "star.fill" : "star")
                }
                .buttonStyle(HarborButtonStyle(.secondary))
                Button("Close", action: close).buttonStyle(HarborButtonStyle(.ghost))
            }
            .focusSection()
            .padding(.top, 8)
            if let programme = selection.programme, programme.end > Date() {
                HStack(spacing: 18) {
                    LiveProgrammeActions(programme: programme, channel: channel)
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .focusSection()
                Text("Reminders and recordings need Harbor to be open at the time.").font(.harborCaption).foregroundStyle(theme.inkSubtle)
            }
        }
        .padding(70)
        .frame(maxWidth: 1500, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
        .defaultFocus($watchFocused, true)
    }
}
