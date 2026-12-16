import SwiftUI

/// Harbor's full-screen player. Present it over everything while `PlayerPresenter.shared.current` is set:
///
///     if let request = PlayerPresenter.shared.current { PlayerView(request: request) }
///
/// Passing a new request (next episode, another stream, another channel) swaps playback in place, so do
/// not give the view an `.id` tied to the request.
struct PlayerView: View {
    let request: PlaybackRequest
    /// Called instead of `PlayerPresenter.shared.dismiss()` when the player closes (for embedding).
    var onClose: (() -> Void)?

    @State private var controls: PlayerControls?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controls {
                PlayerScreen(controls: controls)
                    .id(ObjectIdentifier(controls))
            }
        }
        .task(id: request.id) { open(request) }
        .onDisappear {
            // A session handed to picture in picture plays on without the player.
            if let session = controls?.session, !PlayerPiP.shared.isHolding(session) { session.stop() }
        }
    }

    private func open(_ request: PlaybackRequest) {
        guard controls?.session.request.id != request.id else { return }
        // Normally the outgoing session already stopped itself; this covers a request replaced from outside.
        controls?.session.stop(.replacing)
        // Coming back from picture in picture: the session is still playing, so wrap the player around it.
        if let held = PlayerPiP.shared.takeSession(for: request) {
            controls = PlayerControls(session: held)
            return
        }
        let session = PlayerSession(request: request)
        if let onClose { session.onClose = onClose }
        controls = PlayerControls(session: session)
        session.start()
    }
}

/// Trailers and loose clips: the same player without resume, progress or Up Next.
struct TrailerPlayerView: View {
    let request: PlaybackRequest
    var onClose: (() -> Void)?

    init(url: URL, title: String, headers: [String: String] = [:], onClose: (() -> Void)? = nil) {
        request = PlaybackRequest(kind: .trailer, url: url, headers: headers, title: title)
        self.onClose = onClose
    }

    init(request: PlaybackRequest, onClose: (() -> Void)? = nil) {
        var trailer = request
        if trailer.kind == .video { trailer.kind = .trailer }
        self.request = trailer
        self.onClose = onClose
    }

    var body: some View {
        PlayerView(request: request, onClose: onClose)
    }
}

struct PlayerScreen: View {
    let controls: PlayerControls
    @Environment(\.theme) private var theme

    private var session: PlayerSession { controls.session }

    var body: some View {
        ZStack {
            PlayerSurface(videoLayer: session.engine?.videoLayer, acceptsInput: controls.surfaceHasFocus, onBack: controls.back,
                          onPlayPause: controls.playPauseFromMenu, onActivity: controls.remoteTouched) { command in
                controls.handle(command)
            }
            .ignoresSafeArea()

            // Everything in this group is display only; hit testing is off so it can never shadow the surface's focus.
            Group {
                PlayerLoadingBackdrop(session: session)
                if controls.mode == .transport || controls.mode == .menu {
                    PlayerTransportOverlay(controls: controls)
                        .transition(.opacity)
                }
                SublingLayer(controls: controls)
                PlayerStatusLayer(session: session)
                PlayerPrompts(controls: controls)
                TogetherPlayerOverlay()
                if session.showStats { PlayerStatsHUD(session: session) }
                PlayerRecordingBadge(session: session)
            }
            .allowsHitTesting(false)

            if controls.mode == .menu {
                PlayerMenuRow(controls: controls, interactive: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.bottom, PlayerLayout.bottomInset)
                    .ignoresSafeArea()
            }
            if controls.mode == .wordCard, let card = controls.subling.card {
                SublingCardView(card: card, controls: controls)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if case .panel(let kind) = controls.mode {
                PlayerPanelHost(kind: kind, controls: controls)
                    .id(kind)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if case .failed(let failure) = session.phase {
                PlayerErrorView(failure: failure, session: session)
            }
        }
        .animation(.easeOut(duration: 0.22), value: controls.mode)
        .animation(.easeOut(duration: 0.22), value: session.phase)
        #if DEBUG
        .task { await PlayerDebugRoutes.drive(controls) }
        #endif
        // The controls stay longer on a paused picture; start over with the right time.
        .onChange(of: session.state.paused) { controls.noteActivity() }
        .onChange(of: controls.mode, initial: true) { _, mode in
            session.setControlsUp(mode == .transport || mode == .menu)
        }
        .onChange(of: session.phase) { _, phase in
            // The error screen takes over the remote; a panel left open underneath would fight it for focus.
            if case .failed = phase { controls.dismissPanels() }
        }
    }
}

enum PlayerLayout {
    static let bottomInset: CGFloat = 56
    static let menuRowHeight: CGFloat = 70
}

/// Artwork behind the spinner until the first frame arrives.
private struct PlayerLoadingBackdrop: View {
    let session: PlayerSession

    var body: some View {
        if session.phase == .opening, !session.state.hasVideo, let backdrop = session.request.item?.backdrop ?? session.request.episode?.thumbnail {
            RemoteImage(url: backdrop, maxPixel: 1920) { Color.black }
                .overlay(Color.black.opacity(0.6))
                .ignoresSafeArea()
                .transition(.opacity)
        }
    }
}

/// Spinner, buffering percentage and short notices.
private struct PlayerStatusLayer: View {
    let session: PlayerSession
    @Environment(\.theme) private var theme

    private var status: String? {
        let state = session.state
        if case .failed = session.phase { return nil }
        if session.phase == .opening { return session.isReconnecting ? "Reconnecting…" : "Loading…" }
        if state.pausedForCache { return state.cachePercent > 0 ? "Buffering \(min(99, state.cachePercent))%" : "Buffering…" }
        return nil
    }

    var body: some View {
        ZStack {
            if let status {
                VStack(spacing: 22) {
                    ProgressView().scaleEffect(1.6)
                    Text(status).font(.harborLabel).foregroundStyle(.white.opacity(0.9)).monospacedDigit()
                }
                .padding(.horizontal, 44).padding(.vertical, 34)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .transition(.opacity)
            }
            if let boost = session.boostSpeed {
                Label(String(format: "%g× while held", boost), systemImage: "forward.fill")
                    .font(.harborLabel).foregroundStyle(.white).monospacedDigit()
                    .padding(.horizontal, 30).padding(.vertical, 16)
                    .background(.black.opacity(0.7), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 150)
                    .transition(.opacity)
            } else if let notice = session.notice {
                Text(notice)
                    .font(.harborLabel).foregroundStyle(.white)
                    .padding(.horizontal, 30).padding(.vertical, 16)
                    .background(.black.opacity(0.7), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 150)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: status)
        .animation(.easeOut(duration: 0.2), value: session.notice)
        .animation(.easeOut(duration: 0.2), value: session.boostSpeed)
    }
}

/// The error screen: what went wrong and what the viewer can do about it.
private struct PlayerErrorView: View {
    let failure: PlayerFailure
    let session: PlayerSession
    @Environment(\.theme) private var theme
    @FocusState private var first: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.82).ignoresSafeArea()
            VStack(spacing: 26) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 64)).foregroundStyle(theme.danger)
                Text(failure.title).font(.harborTitle).foregroundStyle(theme.ink).multilineTextAlignment(.center)
                if let detail = failure.detail {
                    Text(detail).font(.harborBody).foregroundStyle(theme.inkMuted)
                        .multilineTextAlignment(.center).lineLimit(3).frame(maxWidth: 1100)
                }
                HStack(spacing: 28) {
                    if failure.canTryAnotherStream {
                        Button("Try another stream") { session.tryAnotherStream() }
                            .buttonStyle(HarborButtonStyle(.primary))
                            .focused($first)
                    }
                    Button("Retry") { session.retry() }
                        .buttonStyle(HarborButtonStyle(failure.canTryAnotherStream ? .secondary : .primary))
                        .modifier(FocusWhen(focus: $first, active: !failure.canTryAnotherStream))
                    Button("Close") { session.close() }
                        .buttonStyle(HarborButtonStyle(.secondary))
                }
                .padding(.top, 14)
            }
            .padding(60)
        }
        .onAppear {
            // The UIKit surface lets go of focus a moment after this appears, and nothing else asks for it.
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                first = true
            }
        }
    }

    private struct FocusWhen: ViewModifier {
        let focus: FocusState<Bool>.Binding
        let active: Bool
        func body(content: Content) -> some View {
            if active { content.focused(focus) } else { content }
        }
    }
}

/// Live playback numbers in the corner (toggled from the Info panel).
struct PlayerStatsHUD: View {
    let session: PlayerSession

    var body: some View {
        let state = session.state
        VStack(alignment: .leading, spacing: 6) {
            ForEach(PlayerStats.lines(session: session, state: state, compact: true), id: \.0) { line in
                HStack(spacing: 14) {
                    Text(line.0).foregroundStyle(.white.opacity(0.6)).frame(width: 150, alignment: .leading)
                    Text(line.1).foregroundStyle(.white)
                }
            }
        }
        .font(.system(size: 20, weight: .medium)).monospacedDigit()
        .padding(22)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, Metrics.gutter).padding(.top, 190)
    }
}

/// The rows of the Info panel and the stats overlay.
@MainActor
enum PlayerStats {
    static func lines(session: PlayerSession, state: PlayerEngineState, compact: Bool) -> [(String, String)] {
        var lines: [(String, String)] = []
        if !compact, let source = session.request.sourceLabel, !source.isEmpty { lines.append(("Source", source)) }
        if let video = state.video {
            lines.append(("Resolution", "\(video.width)×\(video.height)" + (state.fps > 0 ? String(format: " · %.3g fps", state.fps) : "")))
            let output = video.isHDR ? (session.hdrOutputActive ? "HDR output" : "tone mapped to SDR") : nil
            lines.append(("Picture", [video.dynamicRangeLabel, output, video.primaries.isEmpty ? nil : video.primaries].compactMap { $0 }.joined(separator: " · ")))
        }
        if !state.videoCodec.isEmpty {
            let decoder = state.hwdec.isEmpty || state.hwdec == "no" ? "software decoding" : "hardware (\(state.hwdec))"
            lines.append(("Video", "\(shortCodec(state.videoCodec)) · \(decoder)"))
        }
        if state.videoBitrate > 0 { lines.append(("Video bitrate", PlayerTimeFormat.bitrate(state.videoBitrate))) }
        if !state.audioCodec.isEmpty {
            let parts = [PlayerTrackSelection.codecLabel(state.audioCodec), state.audioChannels.isEmpty ? nil : state.audioChannels,
                         state.audioBitrate > 0 ? PlayerTimeFormat.bitrate(state.audioBitrate) : nil]
            lines.append(("Audio", parts.compactMap { $0 }.joined(separator: " · ")))
        }
        lines.append(("Dropped", "\(state.droppedFrames) output · \(state.decoderDroppedFrames) decoder"))
        let speed = state.cacheSpeed > 0 ? " · " + PlayerTimeFormat.bitrate(state.cacheSpeed * 8) : ""
        lines.append(("Cache", String(format: "%.0f s", state.cacheDuration) + speed))
        if session.smartPicture != .off { lines.append(("Smart picture", session.smartPictureLevel == .off ? "Resting" : session.smartPictureLevel.label)) }
        if !compact { lines.append(("Output", PlayerAudioSession.outputDescription)) }
        return lines
    }

    /// mpv reports "hevc (HEVC (High Efficiency Video Coding))"; the short name is enough.
    private static func shortCodec(_ codec: String) -> String {
        let short = codec.split(separator: " ").first.map(String.init) ?? codec
        return PlayerTrackSelection.codecLabel(short)
    }
}
