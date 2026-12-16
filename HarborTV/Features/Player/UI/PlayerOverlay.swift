import SwiftUI

/// Title, clock, scrub bar and the row of panel buttons. Display only: the surface underneath owns the remote.
struct PlayerTransportOverlay: View {
    let controls: PlayerControls
    @Environment(\.theme) private var theme

    private var session: PlayerSession { controls.session }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(session.request.title)
                        .font(.harborTitle).foregroundStyle(.white).lineLimit(1)
                    if let line = subtitleLine {
                        Text(line).font(.harborBody).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    }
                }
                Spacer(minLength: 40)
                if AppSettings.shared[.playerShowClock] { PlayerClock(session: session) }
            }
            Spacer()
            VStack(spacing: 22) {
                if session.isLive {
                    PlayerLiveBar(session: session)
                } else {
                    PlayerScrubBar(session: session, scrubTarget: controls.scrubTarget)
                        .overlay(alignment: .top) { PlayerSeekPreviewOverlay(session: session, scrubTarget: controls.scrubTarget) }
                }
                // The interactive copy of this row is drawn by PlayerScreen while the menu has focus.
                PlayerMenuRow(controls: controls, interactive: false)
                    .opacity(controls.mode == .transport ? 1 : 0)
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 60)
        .padding(.bottom, PlayerLayout.bottomInset)
        .background(
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).frame(height: 260)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).frame(height: 380)
            }
            .ignoresSafeArea()
        )
        .ignoresSafeArea()
    }

    private var subtitleLine: String? {
        if let episode = session.request.episode {
            return episode.title.isEmpty ? episode.code : "\(episode.code) · \(episode.title)"
        }
        return session.request.subtitle
    }
}

private struct PlayerClock: View {
    let session: PlayerSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            VStack(alignment: .trailing, spacing: 6) {
                Text(PlayerTimeFormat.wallClock(context.date))
                    .font(.harborRowTitle).foregroundStyle(.white)
                if let end = endsAt(from: context.date) {
                    Text("Ends at \(PlayerTimeFormat.wallClock(end))")
                        .font(.harborCaption).foregroundStyle(.white.opacity(0.7))
                }
            }
            .monospacedDigit()
        }
    }

    private func endsAt(from now: Date) -> Date? {
        let state = session.state
        guard !session.isLive, state.duration > 0 else { return nil }
        let remaining = max(0, state.duration - state.position) / max(0.25, state.speed)
        return now.addingTimeInterval(remaining)
    }
}

/// Elapsed and remaining time around a bar that shows the played and buffered ranges, skip segments and,
/// while scrubbing, where a click would land.
struct PlayerScrubBar: View {
    let session: PlayerSession
    let scrubTarget: Double?
    @Environment(\.theme) private var theme

    var body: some View {
        let state = session.state
        let duration = max(1, state.duration)
        let shown = scrubTarget ?? state.position
        let played = min(1, max(0, state.position / duration))
        let buffered = min(1, max(played, (state.position + state.cacheDuration) / duration))

        VStack(spacing: 14) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(.white.opacity(0.32)).frame(width: width * buffered)
                    Capsule().fill(scrubTarget == nil ? theme.accent : theme.accent.opacity(0.55)).frame(width: max(0, width * played))
                    ForEach(session.skipSegments, id: \.self) { segment in
                        let start = min(1, max(0, segment.start / duration))
                        let end = min(1, max(start, segment.end / duration))
                        Capsule()
                            .fill(.white.opacity(0.85))
                            .frame(width: max(6, width * (end - start)), height: 4)
                            .offset(x: width * start, y: 12)
                    }
                    if let scrubTarget {
                        let fraction = min(1, max(0, scrubTarget / duration))
                        Circle().fill(.white)
                            .frame(width: 30, height: 30)
                            .shadow(color: .black.opacity(0.5), radius: 6)
                            .offset(x: width * fraction - 15)
                        Text(PlayerTimeFormat.clock(scrubTarget))
                            .font(.harborLabel).monospacedDigit().foregroundStyle(.black)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(.white, in: Capsule())
                            .fixedSize()
                            .frame(width: 200)
                            .offset(x: min(width - 200, max(0, width * fraction - 100)), y: -50)
                    } else if state.paused {
                        Circle().fill(.white)
                            .frame(width: 22, height: 22)
                            .offset(x: width * played - 11)
                    }
                }
                .frame(height: 10)
            }
            .frame(height: 10)

            HStack {
                Text(PlayerTimeFormat.clock(shown))
                Spacer()
                if scrubTarget != nil {
                    Text("Click to jump · Back to cancel").foregroundStyle(.white.opacity(0.7))
                } else if state.paused {
                    Label("Paused", systemImage: "pause.fill").foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
                Text("-" + PlayerTimeFormat.clock(max(0, state.duration - shown)))
            }
            .font(.harborLabel).monospacedDigit().foregroundStyle(.white)
        }
    }
}

private struct PlayerLiveBar: View {
    let session: PlayerSession
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 18) {
            HStack(spacing: 10) {
                Circle().fill(theme.danger).frame(width: 14, height: 14)
                Text("LIVE").font(.harborLabel).fontWeight(.bold)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(.black.opacity(0.5), in: Capsule())
            if session.state.paused {
                Label("Paused", systemImage: "pause.fill").font(.harborLabel).foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
            Label("Channel up / down when the controls are hidden", systemImage: "arrow.up.arrow.down")
                .font(.harborCaption).foregroundStyle(.white.opacity(0.6))
        }
        .foregroundStyle(.white)
    }
}

/// The row of panel buttons under the scrub bar. Drawn twice with identical geometry: as plain labels while
/// the transport has the remote, and as real buttons once the viewer presses Down.
struct PlayerMenuRow: View {
    let controls: PlayerControls
    let interactive: Bool
    @FocusState private var focused: PlayerPanelKind?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 18) {
            ForEach(controls.panels) { panel in
                if interactive {
                    Button { controls.open(panel) } label: { label(panel) }
                        .buttonStyle(PlayerMenuButtonStyle())
                        .focused($focused, equals: panel)
                } else {
                    label(panel).modifier(PlayerMenuChrome(focused: false, pressed: false))
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: PlayerLayout.menuRowHeight)
        .modifier(PlayerMenuRowBehavior(controls: controls, interactive: interactive, focused: $focused))
    }

    private func label(_ panel: PlayerPanelKind) -> some View {
        HStack(spacing: 12) {
            Image(systemName: controls.menuSymbol(for: panel)).font(.system(size: 24, weight: .medium))
            Text(controls.menuTitle(for: panel)).font(.harborLabel).monospacedDigit().lineLimit(1)
        }
    }
}

private struct PlayerMenuRowBehavior: ViewModifier {
    let controls: PlayerControls
    let interactive: Bool
    var focused: FocusState<PlayerPanelKind?>.Binding

    func body(content: Content) -> some View {
        if interactive {
            content
                .focusSection()
                .defaultFocus(focused, controls.menuFocus)
                .onAppear {
                    // Focus arrives from the UIKit surface; asking on the next runloop turn makes it land on the remembered button.
                    DispatchQueue.main.async { focused.wrappedValue = controls.menuFocus ?? controls.panels.first }
                }
                .onChange(of: focused.wrappedValue) { _, value in
                    if let value { controls.menuFocus = value }
                }
                .onMoveCommand { direction in
                    if direction == .up { controls.back() }
                }
        } else {
            content
        }
    }
}

private struct PlayerMenuButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PlayerMenuButtonBody(configuration: configuration)
    }
}

private struct PlayerMenuButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isFocused) private var focused

    var body: some View {
        configuration.label.modifier(PlayerMenuChrome(focused: focused, pressed: configuration.isPressed))
    }
}

private struct PlayerMenuChrome: ViewModifier {
    let focused: Bool
    let pressed: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .foregroundStyle(focused ? theme.canvas : .white.opacity(0.85))
            .padding(.horizontal, 24)
            .frame(height: 58)
            .background(focused ? theme.ink : .white.opacity(0.12), in: Capsule(style: .continuous))
            .scaleEffect(pressed ? 0.97 : (focused ? 1.06 : 1))
            .animation(.spring(response: 0.25, dampingFraction: 0.82), value: focused)
    }
}

/// The skip button and the Up Next card, bottom right. Select acts on whichever is showing.
struct PlayerPrompts: View {
    let controls: PlayerControls
    @Environment(\.theme) private var theme

    private var session: PlayerSession { controls.session }

    var body: some View {
        let raised = controls.mode == .transport || controls.mode == .menu
        ZStack(alignment: .bottomTrailing) {
            Color.clear
            if case .panel = controls.mode {
                EmptyView()
            } else if let upNext = session.upNext {
                PlayerUpNextCard(upNext: upNext)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if AppSettings.shared[.playerShowSkipButton], let segment = session.activeSkip, session.skipPromptArmed || controls.mode == .transport {
                skipButton(segment)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.trailing, Metrics.gutter)
        .padding(.bottom, raised ? 250 : 90)
        .animation(.easeOut(duration: 0.25), value: session.upNext?.request.id)
        .animation(.easeOut(duration: 0.25), value: session.activeSkip)
        .animation(.easeOut(duration: 0.25), value: session.skipPromptArmed)
        .animation(.easeOut(duration: 0.25), value: raised)
    }

    private func skipButton(_ segment: SkipSegment) -> some View {
        let armed = session.skipPromptArmed
        return HStack(spacing: 14) {
            Image(systemName: "forward.end.fill")
            Text(segment.playerLabel)
        }
        .font(.harborLabel).fontWeight(.semibold)
        .foregroundStyle(armed ? theme.canvas : .white)
        .padding(.horizontal, 34).padding(.vertical, 18)
        .background(armed ? theme.ink : .black.opacity(0.6), in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(armed ? 0 : 0.5), lineWidth: 2))
        .scaleEffect(armed ? 1.05 : 1)
        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
    }
}

private struct PlayerUpNextCard: View {
    let upNext: PlayerUpNext
    @Environment(\.theme) private var theme

    var body: some View {
        let request = upNext.request
        HStack(spacing: 24) {
            RemoteImage(url: request.episode?.thumbnail ?? request.item?.backdrop, maxPixel: 640) { ArtPlaceholder(symbol: "play.rectangle") }
                .frame(width: 280, height: 158)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text(upNext.asksStillWatching ? "STILL WATCHING?" : "UP NEXT").font(.harborTiny).foregroundStyle(theme.accent)
                Text(request.episode.map { $0.title.isEmpty ? $0.code : $0.title } ?? request.title)
                    .font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(2)
                if let episode = request.episode {
                    Text(episode.code).font(.harborCaption).foregroundStyle(theme.inkMuted)
                }
                Spacer(minLength: 4)
                if let seconds = upNext.secondsLeft {
                    Text("Starts in \(seconds) s").font(.harborLabel).monospacedDigit().foregroundStyle(theme.ink)
                }
                Text("Click to play now · Back to dismiss").font(.harborCaption).foregroundStyle(theme.inkMuted)
            }
            .frame(width: 400, height: 158, alignment: .leading)
        }
        .padding(22)
        .background(theme.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(theme.edge, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
    }
}
