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
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 16) {
                    Image(systemName: kind.symbol).font(.system(size: 34, weight: .medium))
                    Text(kind.title).font(.harborTitle)
                }
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        content
                        if kind == .audio || kind == .streams || kind == .episodes {
                            // These lists can be empty or still loading; focus always needs somewhere to land.
                            PlayerPanelRow(symbol: "chevron.left", title: "Back", scope: scope) { controls.back() }
                                .padding(.top, 10)
                        }
                    }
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
        .ignoresSafeArea()
        .focusScope(scope)
        .focusSection()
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
        case .channels: PlayerChannelsPanel(session: session, scope: scope)
        case .video: PlayerVideoPanel(session: session, scope: scope)
        case .info: PlayerInfoPanel(session: session, scope: scope)
        case .sleep: PlayerSleepPanel(session: session, scope: scope)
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
    var checked = false
    var busy = false
    /// The row focus lands on when the panel opens.
    var preferred = false
    let scope: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ListRowLabel(symbol: symbol, title: title, detail: detail, value: value, checked: checked && !busy)
                if busy { ProgressView() }
            }
        }
        .buttonStyle(ListRowButtonStyle(selected: checked))
        .prefersDefaultFocus(preferred, in: scope)
    }
}

struct PlayerPanelHeader: View {
    let title: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(title.uppercased())
            .font(.harborTiny).foregroundStyle(theme.inkSubtle)
            .padding(.top, 18).padding(.leading, 8)
    }
}

struct PlayerPanelNote: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(text).font(.harborCaption).foregroundStyle(theme.inkMuted)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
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
            HStack(spacing: 16) {
                ProgressView()
                PlayerPanelNote(text: "Looking for other streams…")
            }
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
        LazyVStack(alignment: .leading, spacing: 12) {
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
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        PlayerPiPRows(session: session, scope: scope)
        PlayerPanelHeader(title: "Picture size")
        ForEach(PlayerAspectMode.allCases) { mode in
            PlayerPanelRow(title: mode.label, checked: session.aspect == mode, preferred: session.aspect == mode, scope: scope) {
                session.setAspect(mode)
            }
        }
        PlayerPanelHeader(title: "Processing")
        PlayerPanelRow(title: "Deinterlace", detail: "For interlaced broadcasts and DVDs", value: session.deinterlace ? "On" : "Off", scope: scope) {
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

// MARK: - Sleep

struct PlayerSleepPanel: View {
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        ForEach(PlayerSleepOption.choices, id: \.self) { option in
            if option != .endOfItem || !session.isLive {
                // Every row sits in a timeline so the running one can count down without changing identity (and losing focus).
                TimelineView(.periodic(from: .now, by: 10)) { context in
                    let current = session.sleepOption == option
                    PlayerPanelRow(title: option.label, value: current ? remaining(option, at: context.date) : nil,
                                   checked: current, preferred: current, scope: scope) {
                        session.setSleep(option)
                    }
                }
            }
        }
        PlayerPanelNote(text: "Playback pauses when the timer runs out. The player stays open.")
    }

    private func remaining(_ option: PlayerSleepOption, at date: Date) -> String? {
        switch option {
        case .off: return nil
        case .minutes: return session.sleepRemainingLabel(at: date)
        case .endOfItem: return "Pauses at the end"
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
                       value: session.showStats ? "On" : "Off", preferred: true, scope: scope) {
            session.showStats.toggle()
        }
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
