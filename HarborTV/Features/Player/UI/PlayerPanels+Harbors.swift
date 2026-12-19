import SwiftUI

/// Moves what plays to another screen at home: Harbor on another device (the first time, that one shows a code to enter
/// here), or a Chromecast, Google TV, Roku or DLNA smart TV, which fetches the stream by itself.
struct PlayerHarborsPanel: View {
    let controls: PlayerControls
    let scope: Namespace.ID
    @State private var cast = HarborCast.shared
    @State private var tvs = CastStore.shared

    private var session: PlayerSession { controls.session }
    private var hasHarbors: Bool { session.castTitle != nil }

    var body: some View {
        Group {
            switch cast.stage {
            case .code(let peer), .checking(let peer): HarborCodePad(peer: peer, busy: cast.stage.isBusy, scope: scope) { cast.submit(code: $0) }
            default:
                if tvs.isCasting { remote } else { list }
            }
        }
        .onAppear {
            if hasHarbors { cast.begin() }
            tvs.errorMessage = nil
            tvs.beginDiscovery()
        }
        .onDisappear {
            if hasHarbors { cast.end() }
            tvs.endDiscovery()
        }
    }

    @ViewBuilder
    private var list: some View {
        if hasHarbors { harborList }
        if session.canCastToTVs { tvList }
        PlayerPanelRow(symbol: "chevron.left", title: "Back", preferred: !hasHarbors && tvs.devices.isEmpty && tvs.discoveryEnabled, scope: scope) { controls.back() }
            .padding(.top, 10)
    }

    // MARK: TVs and speakers

    @ViewBuilder
    private var tvList: some View {
        PlayerPanelHeader(title: "TVs and speakers")
        switch CastAbility.check(url: session.request.url, headers: session.request.headers) {
        case .notCastable(let reason):
            PlayerPanelNote(text: reason)
        case let ability:
            if !tvs.discoveryEnabled {
                PlayerPanelNote(text: "Chromecast and Google TV, Roku, and smart TVs from Samsung, LG, Sony and others (DLNA). The TV fetches the stream by itself.")
                PlayerPanelRow(symbol: "tv.badge.wifi", title: "Look for TVs", detail: "Finds them on this Wi-Fi from now on",
                               preferred: !hasHarbors, scope: scope) { tvs.discoveryEnabled = true }
            } else {
                if let explanation = ability.headerExplanation { PlayerPanelNote(text: explanation) }
                if let problem = tvs.discoveryProblem { PlayerPanelNote(text: problem) }
                if let error = tvs.errorMessage { PlayerPanelNote(text: error) }
                ForEach(Array(tvs.devices.enumerated()), id: \.element.id) { index, device in
                    PlayerPanelRow(symbol: device.audioOnly ? "hifispeaker" : device.kind.symbol, title: device.name,
                                   detail: tvs.connectingID == device.id ? "Connecting…" : Self.detail(device),
                                   busy: tvs.connectingID == device.id,
                                   preferred: !hasHarbors && index == 0, scope: scope) { start(device) }
                        .disabled(tvs.connectingID != nil || cast.stage.isBusy)
                }
                if tvs.devices.isEmpty {
                    Group {
                        if tvs.isScanning {
                            PlayerPanelLoading(text: "Looking for TVs…", spacing: 18)
                        } else {
                            PlayerPanelNote(text: "No TV found. Check that it's on and on the same Wi-Fi.")
                        }
                    }
                    .padding(.leading, Studio.on ? 0 : 8)
                    if !tvs.isScanning {
                        PlayerPanelRow(symbol: "arrow.clockwise", title: "Search again", scope: scope) { tvs.refresh() }
                    }
                }
            }
        }
    }

    private static func detail(_ device: CastDevice) -> String {
        var parts = [device.kind.label]
        if let model = device.model, !model.isEmpty, model.caseInsensitiveCompare(device.name) != .orderedSame { parts.append(model) }
        if device.audioOnly { parts.append("Speaker, sound only") }
        return parts.joined(separator: " · ")
    }

    private func start(_ device: CastDevice) {
        let request = session.request
        let media = CastMedia(url: request.url, headers: request.headers, title: request.title,
                              poster: request.artwork ?? request.item?.poster, position: session.isLive ? 0 : session.state.position,
                              isLive: session.isLive)
        let session = session
        Task {
            let started = await tvs.cast(media, to: device) { seconds in
                guard !session.stopped else { return }
                if !session.isLive, seconds > 1 { session.seek(to: seconds) }
            }
            if started { session.setPaused(true) }
        }
    }

    /// Play, pause, jump and stop for the running cast.
    @ViewBuilder
    private var remote: some View {
        if let device = tvs.activeDevice {
            PlayerPanelHeader(title: "Playing on \(device.name)")
            PlayerPanelNote(text: tvs.canSeek
                            ? "\(CastClock.display(tvs.position)) of \(CastClock.display(tvs.duration))"
                            : (tvs.playerState == .buffering ? "Starting…" : device.kind.label))
            if let error = tvs.errorMessage { PlayerPanelNote(text: error) }
            PlayerPanelRow(symbol: tvs.isPaused ? "play.fill" : "pause.fill", title: tvs.isPaused ? "Play" : "Pause",
                           preferred: true, scope: scope) { tvs.togglePlayPause() }
            if tvs.canSeek {
                PlayerPanelRow(symbol: "gobackward.10", title: "Back 10 seconds", scope: scope) { tvs.skip(by: -10) }
                PlayerPanelRow(symbol: "goforward.30", title: "Forward 30 seconds", scope: scope) { tvs.skip(by: 30) }
            }
            PlayerPanelRow(symbol: "stop.fill", title: "Stop and watch here", scope: scope) {
                Task {
                    await tvs.stop()
                    session.setPaused(false)
                }
            }
            PlayerPanelRow(symbol: "chevron.left", title: "Back", scope: scope) { controls.back() }.padding(.top, 10)
        }
    }

    // MARK: Other Harbors

    @ViewBuilder
    private var harborList: some View {
        PlayerPanelHeader(title: "Pier apps")
        PlayerPanelNote(text: "It goes on over there from where you are now.")
        if let problem = cast.problem { PlayerPanelNote(text: problem) }
        ForEach(cast.peers) { peer in
            PlayerPanelRow(symbol: peer.symbol, title: peer.name,
                           detail: cast.isPaired(peer) ? peer.brand : "\(peer.brand) · asks for a code the first time",
                           busy: cast.stage.peer == peer, preferred: peer == cast.peers.first, scope: scope) {
                cast.pick(peer, controls.session.castJob)
            }
        }
        if cast.peers.isEmpty {
            if cast.looking {
                PlayerPanelLoading(text: "Looking for Pier on other devices…", spacing: 18).padding(.leading, Studio.on ? 0 : 8)
            } else if cast.problem == nil {
                PlayerPanelNote(text: "Pier isn't open on another device on this Wi-Fi. Open it on the other device. On a computer, also let other devices find it in Settings, Remotes.")
            }
        }
    }
}

extension PlayerSession {
    /// A TV can be handed this stream: one web address, no separate sound file, not something in pieces.
    var canCastToTVs: Bool {
        guard let scheme = request.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return request.audioURL == nil && request.parts.isEmpty && request.kind != .trailer
    }
}

/// Four digits from the other screen, pressed one after the other.
private struct HarborCodePad: View {
    let peer: HarborPeer
    let busy: Bool
    let scope: Namespace.ID
    let done: (String) -> Void
    @State private var code = ""
    @State private var cast = HarborCast.shared
    @Environment(\.theme) private var theme

    var body: some View {
        Group { if Studio.on { studio } else { classic } }
            .onChange(of: cast.problem) { if cast.problem != nil { code = "" } }
    }

    /// The code in four boxes, and round keys like a phone's.
    @ViewBuilder
    private var studio: some View {
        PlayerPanelNote(text: "Enter the code shown on \(peer.name).")
        HStack(spacing: 14) {
            ForEach(0..<4, id: \.self) { index in
                let shape = RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous)
                Text(index < code.count ? String(Array(code)[index]) : " ")
                    .font(.studio(46, .semibold)).monospacedDigit().foregroundStyle(theme.ink)
                    .frame(width: 84, height: 96)
                    .background(theme.raised, in: shape)
                    .overlay { if index == code.count { shape.strokeBorder(theme.ink.opacity(0.6), lineWidth: 2) } }
            }
            if busy { ProgressView().padding(.leading, 10) }
        }
        .padding(.horizontal, 24).padding(.top, 6)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(code.count) of 4 digits entered")
        if let problem = cast.problem { PlayerPanelNote(text: problem) }
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 26), count: 3), alignment: .leading, spacing: 24) {
            ForEach(1..<10, id: \.self) { digit in studioKey(String(digit)) }
            Button { deleteOrLeave() } label: { Image(systemName: code.isEmpty ? "chevron.left" : "delete.left") }
                .buttonStyle(StudioIconStyle(size: 96))
                .accessibilityLabel(code.isEmpty ? "Back" : "Delete")
            studioKey("0")
        }
        .padding(.horizontal, 24).padding(.vertical, 24)
    }

    private func studioKey(_ digit: String) -> some View {
        Button { press(digit) } label: { Text(digit).monospacedDigit() }
            .buttonStyle(StudioIconStyle(size: 96))
            .opensFocused(digit == "5", in: scope)
    }

    private func press(_ digit: String) {
        guard !busy, code.count < 4 else { return }
        code += digit
        if code.count == 4 { done(code) }
    }

    private func deleteOrLeave() {
        if !code.isEmpty { code.removeLast() } else { cast.back() }
    }

    @ViewBuilder
    private var classic: some View {
        PlayerPanelNote(text: "Enter the code shown on \(peer.name).")
        HStack(spacing: 16) {
            ForEach(0..<4, id: \.self) { index in
                Text(index < code.count ? String(Array(code)[index]) : " ")
                    .font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(theme.ink)
                    .frame(width: 84, height: 100)
                    .background(.white.opacity(index == code.count ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            if busy { ProgressView().padding(.leading, 10) }
        }
        .padding(.leading, 8)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(code.count) of 4 digits entered")
        if let problem = cast.problem { PlayerPanelNote(text: problem) }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
            ForEach(1..<10, id: \.self) { digit in key(String(digit)) }
            Button { deleteOrLeave() } label: { label { Image(systemName: code.isEmpty ? "chevron.left" : "delete.left") } }
                .buttonStyle(ListRowButtonStyle(selected: false))
                .accessibilityLabel(code.isEmpty ? "Back" : "Delete")
            key("0")
        }
        .padding(.top, 10)
    }

    private func key(_ digit: String) -> some View {
        Button { press(digit) } label: { label { Text(digit).monospacedDigit() } }
            .buttonStyle(ListRowButtonStyle(selected: false))
            .opensFocused(digit == "5", in: scope)
    }

    private func label(@ViewBuilder _ content: () -> some View) -> some View {
        content().font(.harborTitle).frame(maxWidth: .infinity).padding(.vertical, 4)
    }
}
