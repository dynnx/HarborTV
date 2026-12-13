import SwiftUI

extension Route {
    static var liveRecordings: Route { Route(id: "live-recordings") { LiveRecordingsView() } }
}

/// Recordings made with the player's Record button: play, delete, delete all.
struct LiveRecordingsView: View {
    @State private var recorder = LiveRecorder.shared
    @State private var deleting: LiveRecorder.Recording?
    @State private var confirmingDeleteAll = false
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: "Recordings", subtitle: summary)
                VStack(alignment: .leading, spacing: 26) {
                    Label("Apple TV may remove recordings when it runs low on storage.", systemImage: "exclamationmark.triangle")
                        .font(.harborCaption).foregroundStyle(theme.inkMuted)
                    if recorder.recordings.isEmpty {
                        StatusView(symbol: "record.circle", title: "No recordings",
                                   message: "While watching a live channel, press Down on the remote and choose Record.")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    } else {
                        Button(role: .destructive) {
                            confirmingDeleteAll = true
                        } label: {
                            Label("Delete all", systemImage: "trash")
                        }
                        .buttonStyle(HarborButtonStyle(.destructive, compact: true))
                        .focusSection()
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(recorder.recordings) { recording in
                                row(recording)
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
        .onAppear { recorder.refresh() }
        .alert("Delete this recording?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let deleting { recorder.delete(deleting) }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("\u{201C}\(deleting?.title ?? "Recording")\u{201D} will be removed from this Apple TV.")
        }
        .alert("Delete all recordings?", isPresented: $confirmingDeleteAll) {
            Button("Delete all", role: .destructive) { recorder.deleteAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This frees \(Self.size(recorder.totalBytes)) and can't be undone.")
        }
    }

    private var summary: String? {
        guard !recorder.recordings.isEmpty else { return nil }
        var text = "\(LiveFormat.count(recorder.recordings.count, "recording")) · \(Self.size(recorder.totalBytes))"
        if let free = LiveRecorder.freeSpace { text += " · \(Self.size(free)) free" }
        return text
    }

    private func row(_ recording: LiveRecorder.Recording) -> some View {
        HStack(spacing: 14) {
            Button {
                play(recording)
            } label: {
                ListRowLabel(symbol: "play.circle.fill", title: recording.title, detail: detail(recording), value: Self.size(recording.bytes))
            }
            .buttonStyle(ListRowButtonStyle())
            Button(role: .destructive) {
                deleting = recording
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .buttonStyle(HarborButtonStyle(.destructive, compact: true))
        }
    }

    /// "Match of the Day · Dec 12, 2026 at 9:05 PM · 1:02:03"
    private func detail(_ recording: LiveRecorder.Recording) -> String {
        var parts: [String] = []
        if let programme = recording.programme { parts.append(programme) }
        parts.append(recording.startedAt.formatted(date: .abbreviated, time: .shortened))
        if recording.duration >= 1 { parts.append(PlayerTimeFormat.clock(recording.duration)) }
        return parts.joined(separator: " · ")
    }

    private static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    private func play(_ recording: LiveRecorder.Recording) {
        guard FileManager.default.fileExists(atPath: recording.url.path) else {
            // The system reclaimed it since the list was drawn.
            recorder.refresh()
            return
        }
        var request = PlaybackRequest(url: recording.url, title: recording.title,
                                      subtitle: recording.programme ?? recording.startedAt.formatted(date: .abbreviated, time: .shortened))
        request.sourceLabel = "Recording"
        PlayerPresenter.shared.play(request)
    }
}
