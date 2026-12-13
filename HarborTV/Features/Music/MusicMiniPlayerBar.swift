import SwiftUI

/// The compact player along the bottom of every Music screen while something is queued.
struct MusicMiniPlayerBar: View {
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    private var player: MusicPlayer { .shared }

    var body: some View {
        if let track = player.current {
            HStack(spacing: 22) {
                Button { navigate(.musicNowPlaying) } label: { MusicMiniPlayerLabel(track: track) }
                    .buttonStyle(ListRowButtonStyle())
                Button { player.previous() } label: { Image(systemName: "backward.fill") }
                    .buttonStyle(MusicTransportButtonStyle(diameter: 64))
                Button { player.togglePlayPause() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
                    .buttonStyle(MusicTransportButtonStyle(diameter: 64, prominent: true))
                Button { player.next() } label: { Image(systemName: "forward.fill") }
                    .buttonStyle(MusicTransportButtonStyle(diameter: 64))
                    .disabled(!player.hasNext)
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 20)
            .padding(.bottom, 8)
            .background(
                // Solid behind the controls so rows scrolling underneath never show through; a short fade above it.
                theme.canvas
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [theme.canvas.opacity(0), theme.canvas], startPoint: .top, endPoint: .bottom)
                            .frame(height: 36).offset(y: -36)
                    }
                    .ignoresSafeArea()
            )
            .focusSection()
        }
    }
}

private struct MusicMiniPlayerLabel: View {
    let track: MusicTrack
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme
    private var player: MusicPlayer { .shared }

    var body: some View {
        let secondary = focused ? theme.canvas.opacity(0.7) : theme.inkMuted
        HStack(spacing: 20) {
            MusicArtwork(url: track.artworkURL, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title).font(.harborLabel).lineLimit(1)
                Text(status).font(.harborCaption).foregroundStyle(secondary).lineLimit(1)
            }
            Spacer(minLength: 16)
            if player.phase == .resolving || player.isBuffering { ProgressView() }
            Text(times).font(.harborCaption).monospacedDigit().foregroundStyle(secondary)
            Image(systemName: "chevron.up").font(.system(size: 20, weight: .semibold)).foregroundStyle(secondary)
        }
    }

    private var status: String {
        if player.phase == .error { return player.errorMessage ?? "Could not play this song" }
        return track.artist
    }

    private var times: String {
        let total = MusicText.duration(Int(player.duration))
        let elapsed = MusicText.duration(Int(player.currentTime))
        return total.isEmpty ? elapsed : "\(elapsed.isEmpty ? "0:00" : elapsed) / \(total)"
    }
}

private struct MusicChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) { MusicMiniPlayerBar() }
            .onPlayPauseCommand { MusicPlayer.shared.togglePlayPause() }
    }
}

extension View {
    /// Adds the mini player and the Siri Remote play/pause button to a Music screen.
    func musicChrome() -> some View { modifier(MusicChrome()) }
}
