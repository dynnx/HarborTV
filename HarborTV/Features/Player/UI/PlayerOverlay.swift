import SwiftUI

/// Title, clock, scrub bar and the row of panel buttons. Display only: the surface underneath owns the remote.
struct PlayerTransportOverlay: View {
    let controls: PlayerControls
    @Environment(\.theme) private var theme

    private var session: PlayerSession { controls.session }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    /// The name at the top left, one thin line, and the panels as plain words and symbols on the picture.
    private var studio: some View {
        // The loading screen says what is opening; the buttons stay, so another stream is in reach.
        let waiting = session.showsLoader
        return VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(session.request.title).font(.studioTitle(38)).foregroundStyle(.white)
                    PlayerStudioLine(session: session)
                }
                .lineLimit(1)
                Spacer(minLength: 40)
                if AppSettings.shared[.playerShowClock] { PlayerClock(session: session) }
            }
            .opacity(waiting ? 0 : 1)
            Spacer()
            VStack(spacing: 32) {
                Group {
                    if session.isLive {
                        PlayerLiveBar(session: session)
                    } else {
                        PlayerScrubBar(session: session, scrubTarget: controls.scrubTarget)
                            .overlay(alignment: .top) { PlayerSeekPreviewOverlay(session: session, scrubTarget: controls.scrubTarget) }
                            .overlay(alignment: .bottom) { PlayerStudioTransport(session: session) }
                    }
                }
                .opacity(waiting ? 0 : 1)
                PlayerMenuRow(controls: controls, interactive: false)
                    .opacity(controls.mode == .transport ? 1 : 0)
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 60)
        .padding(.bottom, PlayerLayout.bottomInset)
        .background(
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom).frame(height: 240)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.45), .black.opacity(0.78)], startPoint: .top, endPoint: .bottom).frame(height: 380)
            }
            .opacity(waiting ? 0 : 1)
            .ignoresSafeArea()
        )
        .ignoresSafeArea()
    }

    private var classic: some View {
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

/// Studio's line under the name: "S2 · E3" a little brighter than the episode's title, or whatever the request says.
struct PlayerStudioLine: View {
    let session: PlayerSession

    var body: some View {
        if let episode = session.request.episode {
            HStack(spacing: 14) {
                Text(episode.code).fontWeight(.medium).foregroundStyle(.white.opacity(0.92)).fixedSize()
                if !episode.title.isEmpty { Text(episode.title).foregroundStyle(.white.opacity(0.7)) }
            }
            .font(.studio(Studio.labelSize)).lineLimit(1)
        } else if let line = session.request.subtitle, !line.isEmpty {
            Text(line).font(.studio(Studio.labelSize)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
    }
}

private struct PlayerClock: View {
    let session: PlayerSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            VStack(alignment: .trailing, spacing: 6) {
                Text(PlayerTimeFormat.wallClock(context.date))
                    .font(Studio.on ? .studio(30, .medium) : .harborRowTitle).foregroundStyle(.white)
                if let end = endsAt(from: context.date) {
                    Text("Ends at \(PlayerTimeFormat.wallClock(end))")
                        .font(Studio.on ? .studio(Studio.metaSize) : .harborCaption).foregroundStyle(.white.opacity(0.7))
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

/// Play with a skip either side, in the middle under the bar. The remote works all three at once: click is play, left
/// and right are the skips.
private struct PlayerStudioTransport: View {
    let session: PlayerSession
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 40) {
            if session.isSeekable { skip(-1) }
            Image(systemName: session.state.paused ? "play.fill" : "pause.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(theme.canvas)
                .frame(width: 62, height: 62)
                .background(theme.ink, in: Circle())
            if session.isSeekable { skip(1) }
        }
        // The bar's own time line is shorter than the buttons, so they hang a little lower to stay clear of the bar.
        .frame(height: 34)
        .offset(y: 14)
    }

    private func skip(_ direction: Int) -> some View {
        let seconds = Int(PlayerSettingsOptions.seekStep(direction))
        let base = direction < 0 ? "gobackward" : "goforward"
        let numbered = [5, 10, 15, 30, 45, 60, 75, 90].contains(seconds)
        return Image(systemName: numbered ? "\(base).\(seconds)" : base)
            .font(.system(size: 40, weight: .medium)).foregroundStyle(.white)
            .frame(width: 70, height: 70)
    }
}

/// Elapsed and remaining time around a bar that shows the played and buffered ranges, skip segments and,
/// while scrubbing, where a click would land.
struct PlayerScrubBar: View {
    let session: PlayerSession
    let scrubTarget: Double?
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let state = session.state
        let duration = max(1, state.duration)
        let shown = scrubTarget ?? state.position
        let played = min(1, max(0, state.position / duration))
        let buffered = min(1, max(played, (state.position + state.cacheDuration) / duration))
        let scrubbing = scrubTarget != nil
        let line: CGFloat = scrubbing ? 10 : 6

        return VStack(spacing: 14) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22)).frame(height: line)
                    Capsule().fill(.white.opacity(0.22)).frame(width: width * buffered, height: line)
                    ForEach(session.skipSegments, id: \.self) { segment in
                        let start = min(1, max(0, segment.start / duration))
                        let end = min(1, max(start, segment.end / duration))
                        Capsule().fill(.white.opacity(0.4))
                            .frame(width: max(6, width * (end - start)), height: line)
                            .offset(x: width * start)
                    }
                    Capsule().fill(theme.ink.opacity(scrubbing ? 0.6 : 1)).frame(width: max(0, width * played), height: line)
                    if let scrubTarget {
                        let fraction = min(1, max(0, scrubTarget / duration))
                        Circle().fill(.white)
                            .frame(width: 30, height: 30)
                            .shadow(color: .black.opacity(0.4), radius: 5)
                            .offset(x: width * fraction - 15)
                        Text(PlayerTimeFormat.clock(scrubTarget))
                            .font(.studio(Studio.bodySize, .semibold)).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 18).frame(height: 46)
                            .background(Studio.onArt, in: Capsule())
                            .fixedSize()
                            .frame(width: 200)
                            .offset(x: min(width - 200, max(0, width * fraction - 100)), y: -50)
                    } else {
                        Circle().fill(.white)
                            .frame(width: state.paused ? 22 : 16, height: state.paused ? 22 : 16)
                            .offset(x: width * played - (state.paused ? 11 : 8))
                    }
                }
                .frame(height: 10)
            }
            .frame(height: 10)
            .animation(.studio(0.15), value: scrubbing)

            HStack(spacing: 8) {
                Text(PlayerTimeFormat.clock(shown))
                if state.duration > 0 {
                    Text("/").foregroundStyle(.white.opacity(0.5))
                    Text(PlayerTimeFormat.clock(state.duration)).foregroundStyle(.white.opacity(0.7))
                }
                if scrubbing {
                    Text("Click to jump · Back to cancel").foregroundStyle(.white.opacity(0.7)).padding(.leading, 26)
                } else if state.paused {
                    Label("Paused", systemImage: "pause.fill").foregroundStyle(.white.opacity(0.7)).padding(.leading, 26)
                }
                Spacer()
                Text("-" + PlayerTimeFormat.clock(max(0, state.duration - shown))).foregroundStyle(.white.opacity(0.7))
            }
            .font(.studio(Studio.labelSize, .medium)).monospacedDigit().foregroundStyle(.white)
        }
    }

    private var classic: some View {
        let state = session.state
        let duration = max(1, state.duration)
        let shown = scrubTarget ?? state.position
        let played = min(1, max(0, state.position / duration))
        let buffered = min(1, max(played, (state.position + state.cacheDuration) / duration))

        return VStack(spacing: 14) {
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
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        HStack(spacing: 18) {
            HStack(spacing: 9) {
                Circle().fill(.white).frame(width: 9, height: 9)
                Text("Live").font(.studio(20, .semibold))
            }
            .padding(.horizontal, 16).frame(height: 38)
            .background(theme.danger, in: Capsule())
            if session.state.paused {
                Label("Paused", systemImage: "pause.fill").font(.studio(Studio.labelSize, .medium)).foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
            Label("Channel up / down when the controls are hidden", systemImage: "arrow.up.arrow.down")
                .font(.studio(Studio.metaSize)).foregroundStyle(.white.opacity(0.7))
        }
        .foregroundStyle(.white)
    }

    private var classic: some View {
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
        HStack(spacing: Studio.on ? 4 : 18) {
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
        // Without a fill, it is the first symbol that lines up with the bar above.
        .padding(.horizontal, Studio.on ? -PlayerMenuChrome.studioInset : 0)
        .modifier(PlayerMenuRowBehavior(controls: controls, interactive: interactive, focused: $focused))
    }

    private func label(_ panel: PlayerPanelKind) -> some View {
        HStack(spacing: 12) {
            Image(systemName: controls.menuSymbol(for: panel)).font(.system(size: 24, weight: Studio.on ? .regular : .medium))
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
    static let studioInset: CGFloat = 20
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        if Studio.on {
            content
                .foregroundStyle(focused ? theme.canvas : .white.opacity(0.9))
                .padding(.horizontal, Self.studioInset)
                .frame(height: 58)
                .background(focused ? theme.ink : .clear, in: Capsule())
                .studioFocus(focused, pressed: pressed, radius: 100)
        } else {
            classic(content)
        }
    }

    private func classic(_ content: Content) -> some View {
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
                    .transition(.playerSide)
            } else if AppSettings.shared[.playerShowSkipButton], let segment = session.activeSkip, session.skipPromptArmed || controls.mode == .transport {
                skipButton(segment)
                    .transition(.playerSide)
            }
        }
        .padding(.trailing, Metrics.gutter)
        .padding(.bottom, raised ? 250 : 90)
        .animation(.player(0.25), value: session.upNext?.request.id)
        .animation(.player(0.25), value: session.activeSkip)
        .animation(.player(0.25), value: session.skipPromptArmed)
        .animation(.player(0.25), value: raised)
    }

    @ViewBuilder
    private func skipButton(_ segment: SkipSegment) -> some View {
        if Studio.on {
            // White with a ring while Select would skip, like any button that has focus.
            let armed = session.skipPromptArmed
            HStack(spacing: 14) {
                Image(systemName: "forward.end.fill").font(.system(size: 20, weight: .semibold))
                Text(segment.playerLabel)
            }
            .font(.studio(Studio.bodySize, .semibold))
            .foregroundStyle(armed ? theme.canvas : .white)
            .padding(.horizontal, 36).frame(height: 70)
            .background(armed ? theme.ink : Studio.onArt, in: Capsule())
            .studioFocus(armed, radius: 100)
        } else {
            classicSkipButton(segment)
        }
    }

    private func classicSkipButton(_ segment: SkipSegment) -> some View {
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
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let request = upNext.request
        return HStack(spacing: 26) {
            RemoteImage(url: request.episode == nil ? request.item?.backdrop : request.episode?.thumbnail, maxPixel: 640) {
                RemoteImage(url: request.item?.backdrop, maxPixel: 640) { ArtPlaceholder(symbol: "play.rectangle") }
            }
                .still(of: request.episode)
                .frame(width: 304, height: 171)
                .clipShape(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text(upNext.asksStillWatching ? "Still watching?" : "Up next").font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted)
                Text(request.episode.map { $0.title.isEmpty ? $0.code : $0.title } ?? request.title)
                    .font(.studio(28, .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                if let episode = request.episode {
                    Text(episode.code).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
                }
                Spacer(minLength: 4)
                if let seconds = upNext.secondsLeft {
                    Text("Starts in \(seconds) s").font(.studio(Studio.labelSize, .semibold)).monospacedDigit().foregroundStyle(theme.ink)
                }
                Text("Click to play now · Back to dismiss").font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(1)
            }
            .frame(width: 400, height: 171, alignment: .leading)
        }
        .padding(22)
        .padding(.trailing, 8)
        .studioPanel()
    }

    private var classic: some View {
        let request = upNext.request
        return HStack(spacing: 24) {
            RemoteImage(url: request.episode == nil ? request.item?.backdrop : request.episode?.thumbnail, maxPixel: 640) {
                RemoteImage(url: request.item?.backdrop, maxPixel: 640) { ArtPlaceholder(symbol: "play.rectangle") }
            }
                .still(of: request.episode)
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
