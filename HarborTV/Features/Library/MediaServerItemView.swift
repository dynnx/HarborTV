import SwiftUI

/// The server's own page for a movie or an episode: used when the title has no IMDb or TMDB id the app's detail page
/// could open, and to choose between several files of the same title.
struct MediaServerItemView: View {
    let connection: MediaServerConnection

    @State private var entry: MediaServerEntry
    @State private var loading = true
    @State private var busyVersion: String?
    @State private var failure: String?
    @State private var presenter = PlayerPresenter.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var playFocused: Bool

    init(entry: MediaServerEntry, connection: MediaServerConnection) {
        self.connection = connection
        _entry = State(initialValue: entry)
    }

    private var played: Bool { entry.progress?.played ?? false }
    private var resumePosition: Double? {
        guard !played, let position = entry.progress?.position, position > 0 else { return nil }
        return position
    }
    private var heroItem: MediaItem {
        var item = entry.mediaItem
        if entry.kind == .episode { item.overview = entry.overview }
        return item
    }
    private var eyebrow: String {
        var parts = [connection.provider.displayName, connection.name]
        if entry.kind == .episode, let subtitle = entry.browseSubtitle { parts.append(subtitle) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                ZStack(alignment: .bottomLeading) {
                    HeroBackdrop(url: entry.backdrop ?? entry.thumbnail ?? entry.poster, height: 600)
                    VStack(alignment: .leading, spacing: 24) {
                        HeroInfo(item: heroItem, eyebrow: eyebrow, overviewLines: 4)
                        actions
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.bottom, 30)
                }
                .focusSection()
                .defaultFocus($playFocused, true)
                versions
            }
            .padding(.bottom, 80)
        }
        .ignoresSafeArea(edges: .top)
        .task { await load() }
        .onChange(of: presenter.current == nil) { _, closed in
            if closed { Task { await refreshProgress() } }
        }
        .mediaServerProblem($failure)
    }

    private var actions: some View {
        HStack(spacing: 20) {
            Button { play(nil) } label: {
                Label(resumePosition.map { "Resume from \(Self.clock($0))" } ?? "Play", systemImage: "play.fill")
            }
            .buttonStyle(HarborButtonStyle(.primary))
            .focused($playFocused)
            .disabled(busyVersion != nil || (!loading && entry.versions.isEmpty))
            if resumePosition != nil {
                Button { play(nil, fromStart: true) } label: { Label("From the beginning", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .disabled(busyVersion != nil)
            }
            Button { setWatched(!played) } label: {
                Label(played ? "Mark unwatched" : "Mark watched", systemImage: played ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .buttonStyle(HarborButtonStyle(.secondary))
            if entry.hasCatalogID {
                Button { navigate(.detail(entry.mediaItem)) } label: { Label("Full details", systemImage: "info.circle") }
                    .buttonStyle(HarborButtonStyle(.ghost))
            }
        }
    }

    @ViewBuilder
    private var versions: some View {
        if loading, entry.versions.isEmpty {
            LoadingView(caption: "Asking \(connection.name)").frame(height: 220)
        } else if entry.versions.isEmpty {
            StatusView(symbol: "play.slash", title: "No playable file", message: "\(connection.name) lists no media file for this title.")
        } else if entry.versions.count > 1 {
            Group {
                if Studio.on {
                    StudioGroup("Versions", footer: "\(entry.versions.count) files on \(connection.name)") { versionRows }
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        RowHeader(title: "Versions", subtitle: "\(entry.versions.count) files on \(connection.name)").padding(.horizontal, -Metrics.gutter)
                        versionRows
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .focusSection()
        } else if let only = entry.versions.first {
            HStack(spacing: 60) {
                LabeledFact(label: "Quality", value: only.qualityLabel)
                if let detail = only.detailLabel.nilIfEmpty { LabeledFact(label: "File", value: detail) }
                LabeledFact(label: "Playback", value: connection.preferredQuality.fits(only) && only.directPlayable && connection.directPlay
                            ? "Direct play" : "Transcode to \(connection.preferredQuality.label)")
            }
            .padding(.horizontal, Metrics.gutter)
        }
    }

    private var versionRows: some View {
        ForEach(entry.versions) { version in
            Button { play(version) } label: {
                ListRowLabel(symbol: busyVersion == version.id ? "hourglass" : "play.circle", title: version.qualityLabel,
                             detail: version.detailLabel.nilIfEmpty ?? version.filename,
                             value: connection.preferredQuality.fits(version) && version.directPlayable && connection.directPlay ? "Direct play" : "Transcode")
            }
            .buttonStyle(ListRowButtonStyle())
            .disabled(busyVersion != nil)
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
                             : String(format: "%d:%02d", total / 60, total % 60)
    }

    private func load() async {
        defer { loading = false }
        guard entry.versions.isEmpty else { return }
        do {
            entry = try await MediaServerPlayer.detailed(entry, on: connection)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func refreshProgress() async {
        guard let fresh = try? await MediaServerStore.client(for: connection).detail(entry.serverID) else { return }
        entry.progress = fresh.progress
    }

    private func play(_ version: MediaServerVersion?, fromStart: Bool = false) {
        guard busyVersion == nil else { return }
        busyVersion = version?.id ?? "default"
        Task {
            do {
                try await MediaServerPlayer.play(entry, on: connection, version: version, fromStart: fromStart)
            } catch {
                failure = error.localizedDescription
            }
            busyVersion = nil
        }
    }

    private func setWatched(_ watched: Bool) {
        let before = entry.progress
        entry.progress = MediaServerProgress(position: 0, duration: before?.duration, played: watched, updatedAt: Date())
        Task {
            do {
                try await MediaServerStore.shared.setWatched(entry, watched: watched, on: connection)
            } catch {
                entry.progress = before
                failure = error.localizedDescription
            }
        }
    }
}
