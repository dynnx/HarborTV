import SwiftUI

/// The side sheet a panel lives in. Back returns to the row of panel buttons.
struct PlayerPanelHost: View {
    let kind: PlayerPanelKind
    let controls: PlayerControls
    @Environment(\.theme) private var theme
    @Namespace private var scope

    private var session: PlayerSession { controls.session }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            if Studio.on { studio } else { classic }
        }
        .ignoresSafeArea()
        .focusScope(scope)
        .onChange(of: kind, initial: true) { PanelFocus.opened = Date() }
        .focusSection()
    }

    /// A dark sheet that floats beside the picture.
    private var studio: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(kind.title).font(.studioTitle(34)).foregroundStyle(theme.ink)
                .padding(.horizontal, 44).padding(.top, 36).padding(.bottom, 14)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                rows
                    .padding(.horizontal, 20)
                    .padding(.top, 10).padding(.bottom, 30)
            }
        }
        .environment(\.studioGrouped, true)
        .frame(width: kind == .episodes ? 800 : 680)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: Studio.panelRadius, style: .continuous))
        .studioPanel()
        .padding(48)
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 16) {
                Image(systemName: kind.symbol).font(.system(size: 34, weight: .medium))
                Text(kind.title).font(.harborTitle)
            }
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 12)
            ScrollView {
                rows
                    .padding(.horizontal, 12)
                    .padding(.vertical, 16)
            }
            .scrollClipDisabled()
        }
        .padding(.horizontal, 36)
        .padding(.top, 70)
        .frame(width: kind == .episodes ? 820 : 700)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.canvas.opacity(0.94))
        .clipped()
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: PlayerLayout.rowSpacing) {
            content
            if kind == .audio || kind == .streams || kind == .episodes {
                // These lists can be empty or still loading; focus always needs somewhere to land.
                PlayerPanelRow(symbol: "chevron.left", title: "Back", scope: scope) { controls.back() }
                    .padding(.top, 10)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .audio: PlayerAudioPanel(session: session, scope: scope)
        case .subtitles: PlayerSubtitlePanel(controls: controls, scope: scope)
        case .subling: SublingPanel(subling: controls.subling, scope: scope)
        case .speed: PlayerSpeedPanel(session: session, scope: scope)
        case .streams: PlayerStreamsPanel(session: session, scope: scope)
        case .episodes: PlayerEpisodesPanel(session: session, scope: scope)
        case .chapters: PlayerChaptersPanel(session: session, scope: scope)
        case .channels: PlayerChannelsPanel(session: session, scope: scope)
        case .video: PlayerVideoPanel(controls: controls, scope: scope)
        case .picture: PlayerPicturePanel(session: session, scope: scope)
        case .info: PlayerInfoPanel(session: session, scope: scope)
        case .sleep: PlayerSleepPanel(session: session, scope: scope)
        case .harbors: PlayerHarborsPanel(controls: controls, scope: scope)
        case .record: EmptyView()
        }
    }
}

/// One selectable row of a panel.
struct PlayerPanelRow: View {
    var symbol: String?
    let title: String
    var detail: String?
    var value: String?
    /// For a row that switches something: a switch in Studio, "On" or "Off" in the classic look.
    var isOn: Bool?
    /// The row leads to another panel (a small arrow in Studio).
    var opens = false
    var checked = false
    var busy = false
    /// The row focus lands on when the panel opens.
    var preferred = false
    let scope: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ListRowLabel(symbol: symbol, title: title, detail: detail, value: value, checked: checked && !busy,
                             showsChevron: opens && Studio.on, isOn: isOn)
                if busy { PlayerRowSpinner() }
            }
        }
        .buttonStyle(ListRowButtonStyle(selected: checked))
        .accessibilityValue(Studio.on ? isOn.map { $0 ? "On" : "Off" } ?? "" : "")
        .opensFocused(preferred, in: scope)
    }
}

/// Puts focus on the chosen row when a panel opens: `prefersDefaultFocus` alone always lands on the first one.
struct PanelFocus: ViewModifier {
    @MainActor static var opened = Date.distantPast
    let preferred: Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focused($focused).task {
            guard preferred else { return }
            try? await Task.sleep(for: .milliseconds(60))
            // A list that loads later must not pull focus away from where the viewer went.
            if Date().timeIntervalSince(Self.opened) < 0.5 { focused = true }
        }
    }
}

extension View {
    func opensFocused(_ preferred: Bool, in scope: Namespace.ID) -> some View {
        prefersDefaultFocus(preferred, in: scope).modifier(PanelFocus(preferred: preferred))
    }
}

/// A spinner inside a row's label. In Studio it turns dark on the white row that has focus.
struct PlayerRowSpinner: View {
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { ProgressView().tint(focused ? theme.canvas : theme.ink) } else { ProgressView() }
    }
}

struct PlayerPanelHeader: View {
    let title: String
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            Text(title).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted)
                .padding(.top, 26).padding(.bottom, 6).padding(.horizontal, 24)
                .accessibilityAddTraits(.isHeader)
        } else {
            Text(title.uppercased())
                .font(.harborTiny).foregroundStyle(theme.inkSubtle)
                .padding(.top, 18).padding(.leading, 8)
        }
    }
}

struct PlayerPanelNote: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        let studio = Studio.on
        Text(text).font(studio ? .studio(Studio.metaSize) : .harborCaption).foregroundStyle(theme.inkMuted)
            .padding(.horizontal, studio ? 24 : 8).padding(.vertical, studio ? 8 : 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Looking for other streams…" with a spinner before it.
struct PlayerPanelLoading: View {
    let text: String
    /// Between spinner and text in the classic look.
    var spacing: CGFloat = 16
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            HStack(spacing: 18) {
                ProgressView()
                Text(text).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: spacing) {
                ProgressView()
                PlayerPanelNote(text: text)
            }
        }
    }
}

/// A value with a minus and a plus button (subtitle delay, subtitle size).
struct PlayerStepperRow: View {
    let title: String
    let value: String
    var onReset: (() -> Void)?
    let onMinus: () -> Void
    let onPlus: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.ink)
                Text(value).font(.studio(Studio.metaSize, .medium)).monospacedDigit().foregroundStyle(theme.inkMuted)
            }
            Spacer(minLength: 12)
            Button(action: onMinus) { Image(systemName: "minus") }.buttonStyle(StudioIconStyle(size: 54))
            if let onReset {
                Button("Reset", action: onReset).buttonStyle(.studio(.quiet, size: .small))
            }
            Button(action: onPlus) { Image(systemName: "plus") }.buttonStyle(StudioIconStyle(size: 54))
        }
        .padding(.horizontal, 24).padding(.vertical, 12)
    }

    private var classic: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.harborLabel).foregroundStyle(theme.ink)
                Text(value).font(.harborCaption).monospacedDigit().foregroundStyle(theme.inkMuted)
            }
            Spacer(minLength: 12)
            Button(action: onMinus) { Image(systemName: "minus") }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
            if let onReset {
                Button("Reset", action: onReset).buttonStyle(HarborButtonStyle(.ghost, compact: true))
            }
            Button(action: onPlus) { Image(systemName: "plus") }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
        }
        .padding(.horizontal, 28).padding(.vertical, 14)
        .background(theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Audio

struct PlayerAudioPanel: View {
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        let state = session.state
        let tracks = state.audioTracks
        if tracks.isEmpty {
            PlayerPanelNote(text: "This stream has no selectable audio tracks.")
        }
        ForEach(tracks) { track in
            let current = track.id == state.audioID || (state.audioID == nil && track.isSelected)
            PlayerPanelRow(title: PlayerTrackSelection.label(track), detail: PlayerTrackSelection.detail(track),
                           checked: current, preferred: current, scope: scope) {
                session.selectAudio(track)
            }
        }
        PlayerSoundRows(session: session, scope: scope)
    }
}

// MARK: - Speed

struct PlayerSpeedPanel: View {
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        ForEach(PlayerSettingsOptions.speeds, id: \.self) { speed in
            let current = abs(session.speed - speed) < 0.01
            PlayerPanelRow(title: speed == 1 ? "Normal" : String(format: "%g×", speed), checked: current, preferred: current, scope: scope) {
                session.setSpeed(speed)
            }
        }
        PlayerStepperRow(title: "Fine tune", value: String(format: "%g×", session.speed),
                         onMinus: { session.nudgeSpeed(-1) }, onPlus: { session.nudgeSpeed(1) })
        if session.isSeekable {
            PlayerPanelHeader(title: "A/B loop")
            PlayerPanelRow(symbol: "a.circle", title: "Set loop start (A)", detail: "Marks where playback is now",
                           value: session.abLoopA.map(PlayerTimeFormat.clock), scope: scope) {
                session.setLoopStart()
            }
            PlayerPanelRow(symbol: "b.circle", title: "Set loop end (B)", detail: "Playback then repeats from A",
                           value: session.abLoopB.map(PlayerTimeFormat.clock), scope: scope) {
                session.setLoopEnd()
            }
            PlayerPanelRow(symbol: "xmark.circle", title: "Clear loop", value: session.abLoopLabel, scope: scope) {
                session.clearLoop()
            }
        }
    }
}

// MARK: - Streams

struct PlayerStreamsPanel: View {
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        if let source = session.request.sourceLabel, !source.isEmpty {
            PlayerPanelNote(text: "Playing: \(source.replacingOccurrences(of: "\n", with: " · "))")
        }
        if session.alternativesLoading {
            PlayerPanelLoading(text: "Looking for other streams…")
        } else if session.alternatives.isEmpty {
            PlayerPanelNote(text: "No other streams were found for this title.")
        }
        ForEach(Array(session.alternatives.enumerated()), id: \.element.id) { index, choice in
            PlayerPanelRow(title: choice.title, detail: choice.detail, checked: choice.isCurrent,
                           busy: session.busyChoiceID == choice.id,
                           preferred: choice.isCurrent || (index == 0 && !session.alternatives.contains(where: \.isCurrent)), scope: scope) {
                session.switchStream(choice)
            }
        }
    }
}

// MARK: - Channels

struct PlayerChannelsPanel: View {
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        PlayerPanelRow(symbol: "chevron.up", title: "Next channel", preferred: session.liveChannels.isEmpty, scope: scope) { session.stepChannel(1) }
        PlayerPanelRow(symbol: "chevron.down", title: "Previous channel", scope: scope) { session.stepChannel(-1) }
        if !session.liveChannels.isEmpty { PlayerPanelHeader(title: "Channels") }
        LazyVStack(alignment: .leading, spacing: PlayerLayout.rowSpacing) {
            ForEach(session.liveChannels) { channel in
                PlayerPanelRow(title: channel.number.map { "\($0)  \(channel.name)" } ?? channel.name, detail: channel.nowPlaying,
                               checked: channel.isCurrent, busy: session.busyChoiceID == channel.id, preferred: channel.isCurrent, scope: scope) {
                    session.playChannel(channel)
                }
            }
        }
    }
}

// MARK: - Video

struct PlayerVideoPanel: View {
    let controls: PlayerControls
    let scope: Namespace.ID

    private var session: PlayerSession { controls.session }

    var body: some View {
        let toPicture = controls.cameFrom == .picture
        PlayerPiPRows(session: session, scope: scope)
        PlayerPanelRow(symbol: PlayerPanelKind.picture.symbol, title: "Picture", detail: "Brightness, color, sharpness and smart picture",
                       value: session.pictureSummary, opens: true, preferred: toPicture, scope: scope) { controls.open(.picture) }
        PlayerPanelHeader(title: "Picture size")
        ForEach(PlayerAspectMode.allCases) { mode in
            PlayerPanelRow(title: mode.label, checked: session.aspect == mode, preferred: session.aspect == mode && !toPicture, scope: scope) {
                session.setAspect(mode)
            }
        }
        PlayerPanelHeader(title: "Processing")
        PlayerPanelRow(title: "Deinterlace", detail: "For interlaced broadcasts and DVDs", isOn: session.deinterlace, scope: scope) {
            session.setDeinterlace(!session.deinterlace)
        }
        PlayerPanelHeader(title: "HDR")
        ForEach(PlayerHDRMode.allCases) { mode in
            PlayerPanelRow(title: mode.label, detail: detail(mode), checked: session.hdrMode == mode, scope: scope) {
                session.setHDRMode(mode)
            }
        }
        PlayerPanelNote(text: "Changing the HDR mode reopens the stream at the current position.")
    }

    private func detail(_ mode: PlayerHDRMode) -> String {
        switch mode {
        case .auto: return PlayerDisplay.supportsHDR ? "This display supports HDR: HDR video is passed through" : "This display is SDR: HDR video is tone mapped"
        case .sdr: return "Always convert HDR video to SDR"
        }
    }
}

// MARK: - Info

struct PlayerInfoPanel: View {
    let session: PlayerSession
    let scope: Namespace.ID
    @Environment(\.theme) private var theme

    var body: some View {
        PlayerPanelRow(symbol: "chart.bar", title: "Stats overlay", detail: "Keep these numbers on screen while playing",
                       isOn: session.showStats, preferred: true, scope: scope) {
            session.showStats.toggle()
        }
        if Studio.on { studio } else { classic }
    }

    /// Name on the left, value on the right, in one quiet block.
    private var studio: some View {
        VStack(spacing: 16) {
            ForEach(PlayerStats.lines(session: session, state: session.state, compact: false), id: \.0) { line in
                HStack(alignment: .firstTextBaseline, spacing: 24) {
                    Text(line.0).foregroundStyle(theme.inkMuted).fixedSize()
                    Spacer(minLength: 0)
                    Text(line.1).foregroundStyle(theme.ink).lineLimit(3).multilineTextAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.studio(Studio.metaSize)).monospacedDigit()
        .padding(24)
        .background(theme.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
        .padding(.top, 16)
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(PlayerStats.lines(session: session, state: session.state, compact: false), id: \.0) { line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.0.uppercased()).font(.harborTiny).foregroundStyle(theme.inkSubtle)
                    Text(line.1).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(3)
                }
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 8).padding(.top, 14)
    }
}
