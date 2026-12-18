import SwiftUI

extension Route {
    static var liveReminders: Route { Route(id: "live-reminders") { LiveRemindersView() } }
}

/// Reminded programmes that are on now or start within a few hours, as a row. Draws nothing without any, so it can stand
/// at the top of a room.
struct LiveRemindersRow: View {
    /// How far ahead the row looks.
    var within: TimeInterval = 12 * 3600
    @State private var reminders = LiveReminders.shared
    @State private var clock = LiveClock.shared
    @Environment(\.navigate) private var navigate

    var body: some View {
        let soon = reminders.current.filter { $0.show.end > clock.now && $0.show.start.timeIntervalSince(clock.now) < within }
        Group {
            if !soon.isEmpty {
                VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
                    RowHeader(title: "Your reminders", subtitle: nil)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: Metrics.cardSpacing) {
                            ForEach(soon) { LiveReminderCard(reminder: $0, now: clock.now) }
                            SeeAllCard(size: LiveReminderCard.size) { navigate(.liveReminders) }
                        }
                        .padding(.horizontal, Metrics.gutter)
                        .padding(.vertical, 34)
                    }
                    .scrollClipDisabled()
                    .padding(.vertical, -34)
                }
                .focusSection()
            }
        }
        .liveClockActive()
    }
}

private struct LiveReminderCard: View {
    let reminder: LiveReminder
    let now: Date
    static let size = CGSize(width: 420, height: 168)

    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        let show = reminder.show
        let on = show.isOn(at: now)
        Button {
            if on { LivePlaybackCoordinator.play(show.liveChannel) } else { navigate(.liveChannel(show.liveChannel)) }
        } label: {
            HStack(spacing: 20) {
                LiveLogoTile(channel: show.liveChannel, padding: 12).frame(width: 130)
                VStack(alignment: .leading, spacing: 6) {
                    if Studio.on {
                        Text(on ? "On now" : LiveReminders.when(show, now: now)).font(.studio(20, .medium)).foregroundStyle(on ? theme.danger : theme.inkMuted).lineLimit(1)
                        Text(show.title).font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.ink).lineLimit(2)
                        Text(show.channel.name).font(.studio(20)).foregroundStyle(theme.inkMuted).lineLimit(1)
                    } else {
                        Text(on ? "ON NOW" : LiveReminders.when(show, now: now)).font(.harborTiny).foregroundStyle(on ? theme.danger : theme.accent).lineLimit(1)
                        Text(show.title).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(2)
                        Text(show.channel.name).font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 14)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .background(theme.surface)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu {
            Button { LivePlaybackCoordinator.play(show.liveChannel) } label: { Label("Watch the channel", systemImage: "play.fill") }
            Button(role: .destructive) { LiveReminders.shared.remove(reminder.id) } label: { Label("Remove reminder", systemImage: "bell.slash") }
        }
    }
}

/// Every reminder, with a way to take each back.
struct LiveRemindersView: View {
    @State private var reminders = LiveReminders.shared
    @State private var clock = LiveClock.shared
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: "Reminders", subtitle: "They appear over the picture while Harbor is open.")
                VStack(alignment: .leading, spacing: Studio.on ? 48 : 34) {
                    if reminders.reminders.isEmpty, reminders.rules.isEmpty {
                        StatusView(symbol: "bell", title: "No reminders", message: "Pick a programme in the guide and choose Remind me.",
                                   actionTitle: "Open the guide") { navigate(.liveGuide) }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    }
                    if !reminders.reminders.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(reminders.current) { reminder in
                                HStack(spacing: 14) {
                                    Button {
                                        if reminder.show.isOn(at: clock.now) { LivePlaybackCoordinator.play(reminder.show.liveChannel) }
                                        else { navigate(.liveChannel(reminder.show.liveChannel)) }
                                    } label: {
                                        ListRowLabel(symbol: reminder.ruleID == nil ? "bell.fill" : "repeat", title: reminder.show.title,
                                                     detail: "\(reminder.show.channel.name) · \(LiveFormat.day(reminder.show.start, now: clock.now)) \(LiveFormat.time(reminder.show.start)) – \(LiveFormat.time(reminder.show.end))",
                                                     value: LiveReminders.when(reminder.show, now: clock.now))
                                    }
                                    .buttonStyle(ListRowButtonStyle())
                                    Button("Remove") { reminders.remove(reminder.id) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
                                }
                            }
                        }
                        .focusSection()
                    }
                    if !reminders.rules.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Every time").font(Studio.on ? .studio(Studio.bodySize, .semibold) : .harborRowTitle).foregroundStyle(theme.ink)
                            ForEach(reminders.rules) { rule in
                                HStack(spacing: 14) {
                                    Button { navigate(.liveChannel(IPTVStore.shared.channel(id: rule.channel.id) ?? rule.channel.channel)) } label: {
                                        ListRowLabel(symbol: "repeat", title: rule.title, detail: rule.channel.name)
                                    }
                                    .buttonStyle(ListRowButtonStyle())
                                    Button("Remove") { reminders.removeRule(rule.id) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
                                }
                            }
                        }
                        .focusSection()
                    }
                }
                .padding(.horizontal, Metrics.gutter)
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .liveClockActive()
    }
}

/// Remind and record, once or every time, for one programme that has not ended. Used in menus and in the programme sheet.
struct LiveProgrammeActions: View {
    let programme: IPTVProgramme
    let channel: IPTVChannel

    var body: some View {
        let reminders = LiveReminders.shared, recordings = LiveRecordingScheduler.shared
        let now = Date()
        if programme.start > now {
            let on = reminders.has(programme, on: channel)
            Button { reminders.toggle(programme, on: channel) } label: {
                Label(on ? "Remove reminder" : "Remind me", systemImage: on ? "bell.slash" : "bell")
            }
        }
        if programme.end > now {
            let every = reminders.hasRule(programme.title, on: channel)
            Button { reminders.toggleRule(programme.title, on: channel) } label: {
                Label(every ? "Stop reminding every time" : "Remind me every time", systemImage: every ? "bell.slash" : "bell.badge")
            }
            let recording = recordings.has(programme, on: channel)
            Button { recordings.toggle(programme, on: channel) } label: {
                Label(recording ? (programme.start > now ? "Don't record" : "Stop recording") : "Record", systemImage: recording ? "record.circle.fill" : "record.circle")
            }
            let always = recordings.hasRule(programme.title, on: channel)
            Button { recordings.toggleRule(programme.title, on: channel) } label: {
                Label(always ? "Stop recording every time" : "Record every time", systemImage: "repeat")
            }
        }
    }
}

/// The small marks of a programme that will be recorded or reminded about.
struct LiveProgrammeMarks: View {
    let programme: IPTVProgramme
    let channel: IPTVChannel
    var tint: Color?
    @Environment(\.theme) private var theme

    var body: some View {
        if LiveRecordingScheduler.shared.has(programme, on: channel) {
            Image(systemName: "record.circle.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(tint ?? (Studio.on ? theme.danger : .red)).accessibilityLabel("Will be recorded")
        }
        if LiveReminders.shared.has(programme, on: channel) {
            Image(systemName: "bell.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(tint ?? (Studio.on ? theme.ink : .yellow)).accessibilityLabel("Reminder set")
        }
    }
}
