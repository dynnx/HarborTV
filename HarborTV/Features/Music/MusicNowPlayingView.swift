import SwiftUI

/// The full-screen player: large artwork, scrubber and transport on the left; the queue or the lyrics on the right.
struct MusicNowPlayingView: View {
    private enum Panel: Hashable { case queue, lyrics }
    private enum Control: Hashable { case play }

    @State private var panel: Panel = .queue
    @State private var lyrics: Loadable<MusicLyrics?> = .idle
    @FocusState private var focus: Control?
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    private var player: MusicPlayer { .shared }
    private var library: MusicLibraryStore { .shared }

    var body: some View {
        ZStack {
            backdrop
            if let track = player.current {
                HStack(alignment: .top, spacing: 70) {
                    stage(track).frame(width: 760)
                    side(track).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 50)
                .padding(.bottom, 40)
            } else {
                StatusView(symbol: "music.note", title: "Nothing is playing", message: "Pick a song, album or playlist to start.",
                           actionTitle: "Back to Music") { dismiss() }
            }
        }
        .defaultFocus($focus, .play)
        .onPlayPauseCommand { player.togglePlayPause() }
        .task(id: player.current?.sourceKey) { await loadLyrics() }
    }

    private var backdrop: some View {
        RemoteImage(url: player.current?.artworkURL, maxPixel: 400) { Color.clear }
            .blur(radius: 90)
            .opacity(0.28)
            .ignoresSafeArea()
            .animation(AppSettings.shared[.reduceMotion] ? nil : .easeInOut(duration: 0.6), value: player.current?.artwork)
    }

    // MARK: Left: artwork, title, scrubber, transport

    private func stage(_ track: MusicTrack) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MusicArtwork(url: track.artworkURL, size: 440)
                .shadow(color: .black.opacity(0.5), radius: 40, y: 24)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 34)
            Text(track.title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
            Text(track.album.map { "\(track.artist) \u{00B7} \($0)" } ?? track.artist)
                .font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(1).padding(.top, 6)
            Text(statusLine).font(.harborTiny).foregroundStyle(player.phase == .error ? theme.danger : theme.inkSubtle).lineLimit(2)
                .padding(.top, 10)
            scrubber.padding(.top, 26)
            transport.padding(.top, 26)
        }
    }

    private var statusLine: String {
        switch player.phase {
        case .error: return player.errorMessage ?? "This song could not be played"
        case .resolving: return "Finding a stream\u{2026}"
        default:
            var parts: [String] = []
            if let context = player.contextTitle { parts.append("Playing from \(context)") }
            if let source = player.audioSourceName { parts.append("Audio from \(source)") }
            return parts.isEmpty ? " " : parts.joined(separator: " \u{00B7} ")
        }
    }

    private var scrubber: some View {
        let fraction = player.duration > 0 ? min(max(player.currentTime / player.duration, 0), 1) : 0
        return VStack(spacing: 10) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.raised)
                    Capsule().fill(theme.accent).frame(width: max(8, proxy.size.width * fraction))
                }
            }
            .frame(height: 8)
            HStack {
                Text(clock(player.currentTime))
                Spacer()
                if player.isBuffering || player.phase == .resolving { ProgressView().scaleEffect(0.7) }
                Spacer()
                Text(player.duration > 0 ? "-" + clock(max(player.duration - player.currentTime, 0)) : "--:--")
            }
            .font(.harborCaption).monospacedDigit().foregroundStyle(theme.inkMuted)
        }
    }

    private func clock(_ seconds: Double) -> String {
        let label = MusicText.duration(Int(seconds))
        return label.isEmpty ? "0:00" : label
    }

    private var transport: some View {
        HStack(spacing: 18) {
            Button { player.toggleShuffle() } label: { Image(systemName: "shuffle") }
                .buttonStyle(MusicTransportButtonStyle(diameter: 68, active: player.shuffle))
            Button { player.seek(by: -10) } label: { Image(systemName: "gobackward.10") }
                .buttonStyle(MusicTransportButtonStyle(diameter: 68))
            Button { player.previous() } label: { Image(systemName: "backward.fill") }
                .buttonStyle(MusicTransportButtonStyle())
            Button { player.togglePlayPause() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
                .buttonStyle(MusicTransportButtonStyle(diameter: 96, prominent: true))
                .focused($focus, equals: .play)
            Button { player.next() } label: { Image(systemName: "forward.fill") }
                .buttonStyle(MusicTransportButtonStyle())
                .disabled(!player.hasNext)
            Button { player.seek(by: 10) } label: { Image(systemName: "goforward.10") }
                .buttonStyle(MusicTransportButtonStyle(diameter: 68))
            Button { player.cycleRepeat() } label: { Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat") }
                .buttonStyle(MusicTransportButtonStyle(diameter: 68, active: player.repeatMode != .off))
            if let track = player.current {
                Button { library.toggleLike(track) } label: { Image(systemName: library.isLiked(track) ? "heart.fill" : "heart") }
                    .buttonStyle(MusicTransportButtonStyle(diameter: 68, active: library.isLiked(track)))
            }
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }

    // MARK: Right: queue or lyrics

    private func side(_ track: MusicTrack) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                Chip(title: "Up next", symbol: "list.bullet", selected: panel == .queue) { panel = .queue }
                Chip(title: "Lyrics", symbol: "quote.bubble", selected: panel == .lyrics) { panel = .lyrics }
                Spacer()
                if panel == .queue, !player.upNext.isEmpty {
                    Button("Clear") { player.clearUpNext() }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
                }
            }
            .padding(.vertical, 8)
            .focusSection()
            switch panel {
            case .queue: MusicQueuePanel()
            case .lyrics: MusicLyricsPanel(state: lyrics)
            }
        }
    }

    private func loadLyrics() async {
        guard let track = player.current else { lyrics = .idle; return }
        lyrics = .loading
        let found = await MusicLyricsClient.shared.lyrics(for: track)
        if !Task.isCancelled { lyrics = .loaded(found) }
    }
}

/// The play queue: the current song, then what follows. Selecting a row jumps to it.
private struct MusicQueuePanel: View {
    @Environment(\.theme) private var theme
    private var player: MusicPlayer { .shared }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(player.queue.enumerated()), id: \.offset) { position, track in
                        MusicTrackRow(track: track, isCurrent: position == player.index,
                                      remove: position == player.index ? nil : ("Remove from queue", { player.removeFromQueue(at: position) })) {
                            player.jump(to: position)
                        }
                        .id(position)
                        .opacity(position < player.index ? 0.55 : 1)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
            .scrollClipDisabled(false)
            .focusSection()
            .onAppear { proxy.scrollTo(player.index, anchor: .top) }
            .onChange(of: player.index) { _, now in
                withAnimation(AppSettings.shared[.reduceMotion] ? nil : .easeInOut(duration: 0.4)) { proxy.scrollTo(now, anchor: .top) }
            }
        }
    }
}

/// Lyrics that follow the song when they are time-synced; selecting a synced line jumps to it.
private struct MusicLyricsPanel: View {
    let state: Loadable<MusicLyrics?>
    @Environment(\.theme) private var theme
    private var player: MusicPlayer { .shared }

    var body: some View {
        switch state {
        case .idle, .loading:
            LoadingView(caption: "Looking for lyrics")
        case .failed(let message):
            StatusView(symbol: "quote.bubble", title: "No lyrics", message: message)
        case .loaded(let lyrics):
            if let lyrics, !lyrics.lines.isEmpty {
                lines(lyrics)
            } else {
                StatusView(symbol: "quote.bubble", title: "No lyrics for this song", message: "LRCLIB has no words for it, or it is instrumental.")
            }
        }
    }

    private func lines(_ lyrics: MusicLyrics) -> some View {
        let active = lyrics.index(at: player.currentTime)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { position, line in
                        Button {
                            if lyrics.synced { player.seek(to: line.at) }
                        } label: {
                            Text(line.text.isEmpty ? "\u{266A}" : line.text)
                                .font(.system(size: lyrics.synced ? 36 : 30, weight: lyrics.synced ? .bold : .medium))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(MusicLyricLineStyle(state: lineState(position, active: active, synced: lyrics.synced)))
                        .id(position)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
            .focusSection()
            .onChange(of: active) { _, now in
                guard let now else { return }
                withAnimation(AppSettings.shared[.reduceMotion] ? nil : .easeInOut(duration: 0.45)) { proxy.scrollTo(now, anchor: .center) }
            }
        }
    }

    private func lineState(_ position: Int, active: Int?, synced: Bool) -> MusicLyricLineStyle.LineState {
        guard synced else { return .plain }
        guard let active else { return .upcoming }
        return position == active ? .current : (position < active ? .sung : .upcoming)
    }
}

private struct MusicLyricLineStyle: ButtonStyle {
    enum LineState { case plain, sung, current, upcoming }
    let state: LineState

    func makeBody(configuration: Configuration) -> some View { LineBody(configuration: configuration, state: state) }

    private struct LineBody: View {
        let configuration: ButtonStyle.Configuration
        let state: LineState
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            configuration.label
                .foregroundStyle(color)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(focused ? theme.raised.opacity(0.9) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .animation(.easeOut(duration: 0.2), value: focused)
        }

        private var color: Color {
            switch state {
            case .current: return theme.ink
            case .plain: return focused ? theme.ink : theme.inkMuted
            case .sung: return focused ? theme.ink : theme.inkSubtle
            case .upcoming: return focused ? theme.ink : theme.inkMuted.opacity(0.7)
            }
        }
    }
}
