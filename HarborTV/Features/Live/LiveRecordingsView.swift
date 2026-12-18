import SwiftUI

extension Route {
    static var liveRecordings: Route { Route(id: "live-recordings") { LiveRecordingsView() } }
    static func liveRenameRecording(_ recording: LiveRecorder.Recording) -> Route {
        Route(id: "live-recording-name:\(recording.id)") { LiveRenameRecordingView(recording: recording) }
    }
}

/// What is being recorded, what is planned, and the finished recordings.
struct LiveRecordingsView: View {
    @State private var recorder = LiveRecorder.shared
    @State private var scheduler = LiveRecordingScheduler.shared
    @State private var settings = AppSettings.shared
    @State private var deleting: LiveRecorder.Recording?
    @State private var confirmingDeleteAll = false
    @State private var stopping: LiveRecordingJob?
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    private var nothingPlanned: Bool { scheduler.jobs.isEmpty && scheduler.upcoming.isEmpty && scheduler.rules.isEmpty && !recorder.isRecording }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: "Recordings", subtitle: summary)
                VStack(alignment: .leading, spacing: Studio.on ? 48 : 34) {
                    Text("Harbor records while it is open and the Apple TV is awake. tvOS keeps recordings as temporary files and may delete them when storage runs low, even ones you chose to keep.")
                        .font(.harborCaption).foregroundStyle(theme.inkMuted).frame(maxWidth: 1300, alignment: .leading)
                    active
                    planned
                    rules
                    finished
                }
                .padding(.horizontal, Metrics.gutter)
            }
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .onAppear { recorder.refresh() }
        .alert("Delete this recording?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let deleting { recorder.delete(deleting) }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("\u{201C}\(deleting?.displayTitle ?? "Recording")\u{201D} will be removed from this Apple TV.")
        }
        .alert("Delete all recordings?", isPresented: $confirmingDeleteAll) {
            Button("Delete all", role: .destructive) { recorder.deleteAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Recordings marked Keep stay. This can't be undone.")
        }
        .alert("Stop recording?", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } })) {
            Button("Stop and save") {
                stopping?.stop()
                stopping = nil
            }
            Button("Keep recording", role: .cancel) { stopping = nil }
        } message: {
            Text("What has been recorded so far is kept.")
        }
    }

    private var summary: String? {
        var parts: [String] = []
        if !recorder.recordings.isEmpty {
            parts.append("\(LiveFormat.count(recorder.recordings.count, "recording")), \(Self.size(recorder.totalBytes))")
        }
        if let free = LiveRecorder.freeSpace { parts.append("\(Self.size(free)) free") }
        let limit = settings[.liveRecordingLimitGB]
        if limit > 0 { parts.append("limit \(limit) GB") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Studio.on ? .studio(Studio.bodySize, .semibold) : .harborRowTitle).foregroundStyle(theme.ink)
            content()
        }
        .focusSection()
    }

    // MARK: Now and later

    @ViewBuilder
    private var active: some View {
        if recorder.isRecording || !scheduler.jobs.isEmpty {
            section("Recording now") {
                if recorder.isRecording {
                    HStack(spacing: 14) {
                        Button {
                            if let url = recorder.currentURL { watch(url, title: recorder.currentTitle, channel: recorder.channel?.name) }
                        } label: {
                            ListRowLabel(symbol: "record.circle.fill", title: recorder.currentTitle,
                                         detail: progress(recorder.channel?.name, recorder.elapsed, until: recorder.until), value: Self.size(recorder.currentBytes))
                        }
                        .buttonStyle(ListRowButtonStyle())
                        Button("Stop") { recorder.stop() }.buttonStyle(HarborButtonStyle(.destructive, compact: true))
                    }
                }
                ForEach(scheduler.jobs) { job in
                    HStack(spacing: 14) {
                        Button {
                            if let name = job.fileName {
                                watch(LiveRecorder.directory.appendingPathComponent(name), title: job.plan.show.title, channel: job.plan.show.channel.name)
                            }
                        } label: {
                            ListRowLabel(symbol: "record.circle.fill", title: job.plan.show.title,
                                         detail: job.state == .reconnecting ? "The channel stopped answering. Trying again."
                                             : progress(job.plan.show.channel.name, job.elapsed, until: job.plan.finish),
                                         value: Self.size(job.bytes))
                        }
                        .buttonStyle(ListRowButtonStyle())
                        Button("Stop") { stopping = job }.buttonStyle(HarborButtonStyle(.destructive, compact: true))
                    }
                }
                Text("Select one to watch it from the start while it records.").font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
            }
        }
    }

    private func progress(_ channel: String?, _ elapsed: Double, until: Date?) -> String {
        [channel, "\(PlayerTimeFormat.clock(elapsed)) recorded", until.map { "until \(LiveFormat.time($0))" }].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var planned: some View {
        let plans = scheduler.upcoming
        if !plans.isEmpty {
            section("Coming up") {
                ForEach(plans) { plan in
                    HStack(spacing: 14) {
                        Button {
                            navigate(.liveChannel(plan.show.liveChannel))
                        } label: {
                            ListRowLabel(symbol: plan.ruleID == nil ? "clock" : "repeat", title: plan.show.title,
                                         detail: "\(plan.show.channel.name) · \(LiveFormat.day(plan.show.start)) \(LiveFormat.time(plan.show.start)) – \(LiveFormat.time(plan.show.end))")
                        }
                        .buttonStyle(ListRowButtonStyle())
                        Button(plan.ruleID == nil ? "Don't record" : "Skip this one") { scheduler.remove(plan.id) }
                            .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var rules: some View {
        if !scheduler.rules.isEmpty {
            section("Recorded every time") {
                ForEach(scheduler.rules) { rule in
                    HStack(spacing: 14) {
                        Button {
                            navigate(.liveChannel(IPTVStore.shared.channel(id: rule.channel.id) ?? rule.channel.channel))
                        } label: {
                            ListRowLabel(symbol: "repeat", title: rule.title, detail: rule.channel.name)
                        }
                        .buttonStyle(ListRowButtonStyle())
                        Button("Stop recording it") { scheduler.removeRule(rule.id) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    }
                }
            }
        }
    }

    // MARK: Finished

    @ViewBuilder
    private var finished: some View {
        if recorder.recordings.isEmpty {
            StatusView(symbol: "record.circle", title: nothingPlanned ? "No recordings" : "Nothing recorded yet",
                       message: "Pick a programme in the guide to record it, or press Down while watching a live channel and choose Record.",
                       actionTitle: "Open the guide") { navigate(.liveGuide) }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        } else {
            section("Recorded") {
                ForEach(recorder.recordings) { row($0) }
                Button(role: .destructive) {
                    confirmingDeleteAll = true
                } label: {
                    Label("Delete all", systemImage: "trash")
                }
                .buttonStyle(HarborButtonStyle(.destructive, compact: true))
                .padding(.top, 10)
            }
        }
    }

    private func row(_ recording: LiveRecorder.Recording) -> some View {
        HStack(spacing: 14) {
            Button {
                play(recording)
            } label: {
                ListRowLabel(symbol: recording.kept == true ? "lock.circle.fill" : "play.circle.fill", title: recording.displayTitle,
                             detail: detail(recording), value: Self.size(recording.bytes))
            }
            .buttonStyle(ListRowButtonStyle())
            let menu = Menu {
                Button { navigate(.liveRenameRecording(recording)) } label: { Label("Rename", systemImage: "pencil") }
                Button { recorder.toggleKept(recording) } label: {
                    Label(recording.kept == true ? "Stop keeping" : "Keep", systemImage: recording.kept == true ? "lock.open" : "lock")
                }
                Button(role: .destructive) { deleting = recording } label: { Label("Delete", systemImage: "trash") }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            if Studio.on { menu.buttonStyle(StudioIconStyle(size: 56)) } else { menu.buttonStyle(HarborButtonStyle(.secondary, compact: true)) }
        }
    }

    /// "BBC One · Dec 12, 2026 at 9:05 PM · 1:02:03 · Part 2"
    private func detail(_ recording: LiveRecorder.Recording) -> String {
        var parts: [String] = []
        if recording.displayTitle != recording.title { parts.append(recording.title) }
        parts.append(recording.startedAt.formatted(date: .abbreviated, time: .shortened))
        if recording.duration >= 1 { parts.append(PlayerTimeFormat.clock(recording.duration)) }
        if let part = recording.part { parts.append("Part \(part)") }
        return parts.joined(separator: " · ")
    }

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    private func play(_ recording: LiveRecorder.Recording) {
        guard FileManager.default.fileExists(atPath: recording.url.path) else {
            // The system reclaimed it since the list was drawn.
            recorder.refresh()
            return
        }
        var request = PlaybackRequest(url: recording.url, title: recording.displayTitle,
                                      subtitle: [recording.title, recording.startedAt.formatted(date: .abbreviated, time: .shortened)].joined(separator: " · "))
        request.sourceLabel = "Recording"
        PlayerPresenter.shared.play(request)
    }

    /// Plays a file that is still growing. mpv's `appending:` waits at the end for more instead of stopping there. It takes
    /// the path as it is, so the file gets a second name without spaces.
    private func watch(_ file: URL, title: String, channel: String?) {
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("recording-now.\(file.pathExtension)")
        try? FileManager.default.removeItem(at: link)
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        guard let url = URL(string: "appending://\(link.path)") else { return }
        var request = PlaybackRequest(url: url, title: title, subtitle: channel.map { "\($0) · still recording" } ?? "Still recording", startAt: 0)
        request.sourceLabel = "Recording"
        PlayerPresenter.shared.play(request)
    }
}

private struct LiveRenameRecordingView: View {
    let recording: LiveRecorder.Recording
    @State private var name = ""
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("Rename recording").font(.harborTitle).foregroundStyle(theme.ink)
            TextField(recording.programme ?? recording.title, text: $name).focused($typing).frame(maxWidth: 1000)
            HStack(spacing: 18) {
                Button("Save") {
                    LiveRecorder.shared.rename(recording, to: name)
                    dismiss()
                }
                .buttonStyle(HarborButtonStyle(.primary))
                Button("Cancel") { dismiss() }.buttonStyle(HarborButtonStyle(.ghost))
            }
            .focusSection()
            Text("Leave it empty to use the programme's own name.").font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
            Spacer()
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            name = recording.displayTitle
            typing = true
        }
    }
}
