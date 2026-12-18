import SwiftUI
import UIKit
import QuartzCore

/// Two, three or four channels at once. Focus a tile to hear it, select it for full screen, hold for options.
/// Present it full screen (the Live room uses a `fullScreenCover`); it shuts its engines down when it goes away.
struct LiveMultiviewView: View {
    @State private var model = LiveMultiviewModel()
    @State private var store = IPTVStore.shared
    @State private var picking: Int?
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Int?

    init() {}

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !model.engineAvailable {
                StatusView(symbol: "rectangle.split.2x2", title: "Multiview is not available",
                           message: "This build does not include the playback engine.", actionTitle: "Close") { dismiss() }
            } else if store.channels.isEmpty {
                StatusView(symbol: "rectangle.split.2x2", title: "No channels yet",
                           message: "Add a playlist in Live TV, then pick channels for each tile.", actionTitle: "Close") { dismiss() }
            } else {
                VStack(spacing: 0) {
                    if model.zoomed == nil { toolbar }
                    GeometryReader { geo in tiles(in: geo.size) }
                }
                .ignoresSafeArea(edges: model.zoomed == nil ? [] : .all)
                .disabled(picking != nil)
                if let index = picking {
                    LiveMultiviewPicker(tile: index + 1, current: model.tiles[index].channel) { channel in
                        if let channel { model.assign(channel, to: index) }
                        picking = nil
                        focus = index
                    }
                    .transition(.move(edge: .trailing))
                }
            }
        }
        .animation(Studio.on ? .studio(0.26) : .easeOut(duration: 0.22), value: picking)
        .onAppear {
            store.start()
            model.open()
            if focus == nil { focus = 0 }
        }
        .onDisappear { model.close() }
        .keepsScreenAwake(while: model.isWatching)
        .onChange(of: focus) { _, index in
            if let index, model.zoomed == nil { model.setAudio(index) }
        }
        .onExitCommand {
            if picking != nil {
                let index = picking
                picking = nil
                focus = index
            } else if model.zoomed != nil {
                model.unzoom()
            } else {
                dismiss()
            }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text("Multiview").font(.harborRowTitle).foregroundStyle(.white).lineLimit(1).fixedSize()
                    .padding(.trailing, Studio.on ? 14 : 0)
                ForEach(model.layouts, id: \.self) { count in
                    Chip(title: "\(count)", symbol: count == 2 ? "rectangle.split.2x1" : (count == 3 ? "rectangle.split.3x1" : "rectangle.split.2x2"),
                         selected: model.layout == count) {
                        model.setLayout(count)
                    }
                    .accessibilityLabel("\(count) channels")
                }
                menu("rectangle.3.group", model.arrangement.label, LiveMultiviewArrangement.allCases, selected: model.arrangement,
                     label: \.label) { model.setArrangement($0) }
                if model.hasLargeTile {
                    sizeButton("minus", "Make the large channel smaller", enabled: model.canShrinkLarge) { model.resizeLarge(-1) }
                    sizeButton("plus", "Make the large channel larger", enabled: model.canGrowLarge) { model.resizeLarge(1) }
                }
                menu("sparkles.tv", model.quality.label, LiveMultiviewQuality.allCases, selected: model.quality, label: \.label) { model.setQuality($0) }
                Button { model.toggleMute() } label: {
                    Label(model.allMuted ? "Sound on" : "Mute all", systemImage: model.allMuted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                Spacer(minLength: 10)
                Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
            }
            Text(hint).font(Studio.on ? .studio(20) : .harborTiny)
                .foregroundStyle(.white.opacity(model.notice == nil ? (Studio.on ? 0.66 : 0.55) : 0.9)).lineLimit(2)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 14)
        .focusSection()
    }

    private var hint: String {
        if let notice = model.notice { return notice }
        if model.hasOfflineTile {
            return "Most providers allow only one or two streams at a time. If a channel goes offline while others play, remove one and try again."
        }
        return "Select: full screen  ·  Play/Pause: change channel  ·  Hold: more, such as making it the large one"
    }

    private func menu<Option: Hashable>(_ symbol: String, _ title: String, _ options: [Option], selected: Option,
                                        label: KeyPath<Option, String>, pick: @escaping (Option) -> Void) -> some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button { pick(option) } label: {
                    if option == selected { Label(option[keyPath: label], systemImage: "checkmark") } else { Text(option[keyPath: label]) }
                }
            }
        } label: {
            if Studio.on { StudioMenuLabel(title: title, symbol: symbol) } else { Label(title, systemImage: symbol) }
        }
        .buttonStyle(HarborButtonStyle(.secondary, compact: true))
    }

    /// Not disabled at the end of the range: a button that turns off under the viewer's finger loses focus.
    @ViewBuilder
    private func sizeButton(_ symbol: String, _ name: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        if Studio.on {
            StudioIconButton(symbol: symbol, label: name, size: 50) { if enabled { action() } }
                .opacity(enabled ? 1 : 0.45)
        } else {
            Button { if enabled { action() } } label: { Image(systemName: symbol) }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .opacity(enabled ? 1 : 0.45)
                .accessibilityLabel(name)
        }
    }

    // MARK: Tiles

    private func tiles(in size: CGSize) -> some View {
        let rects = LiveMultiviewGeometry.frames(count: model.layout, arrangement: model.arrangement, large: model.largeIndex,
                                                 share: model.largeShare, in: size)
        return ZStack(alignment: .topLeading) {
            ForEach(model.activeTiles) { tile in
                let zoomedHere = model.zoomed == tile.id
                let hidden = model.zoomed != nil && !zoomedHere
                let rect = zoomedHere ? CGRect(origin: .zero, size: size) : rects[min(tile.id, rects.count - 1)]
                LiveMultiviewTileView(tile: tile, audible: model.audioIndex == tile.id && !model.allMuted, zoomed: zoomedHere,
                                      isLarge: model.hasLargeTile && model.largeIndex == tile.id,
                                      number: tile.channel.flatMap { store.number(for: $0) }) {
                    if tile.channel == nil { picking = tile.id } else if zoomedHere { model.unzoom() } else { model.zoom(tile.id) }
                } onPick: {
                    picking = tile.id
                } onReload: {
                    model.reload(tile.id)
                } onRemove: {
                    model.clear(tile.id)
                } onLarge: {
                    model.makeLarge(tile.id)
                }
                .focused($focus, equals: tile.id)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .opacity(hidden ? 0 : 1)
                .disabled(hidden)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .animation(Studio.on ? .studio(0.22) : .easeOut(duration: 0.2), value: rects)
        .onChange(of: size, initial: true) { _, size in if model.zoomed == nil { model.area = size } }
        .focusSection()
    }
}

// MARK: - Tile

private struct LiveMultiviewTileView: View {
    let tile: LiveMultiviewTile
    let audible: Bool
    let zoomed: Bool
    let isLarge: Bool
    let number: String?
    let action: () -> Void
    let onPick: () -> Void
    let onReload: () -> Void
    let onRemove: () -> Void
    let onLarge: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            ZStack {
                Color.black
                if Studio.on, tile.status == .empty { Color.white.opacity(0.07) }
                if let layer = tile.layer {
                    LiveMultiviewSurface(videoLayer: layer)
                }
                overlay
                if let channel = tile.channel, !zoomed, Studio.on {
                    HStack(spacing: 10) {
                        Image(systemName: audible ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .font(.system(size: 17, weight: .medium)).opacity(audible ? 1 : 0.6)
                        Text(channel.name).font(.studio(20, .medium)).lineLimit(1)
                        if let number { Text(number).font(.studio(19)).monospacedDigit().opacity(0.66) }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 42)
                    .background(Studio.onArt, in: Capsule())
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                } else if let channel = tile.channel, !zoomed {
                    VStack {
                        Spacer()
                        HStack(spacing: 10) {
                            Image(systemName: audible ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(audible ? theme.accent : .white.opacity(0.6))
                            if let number { Text(number).font(.harborTiny).monospacedDigit().foregroundStyle(.white.opacity(0.6)) }
                            Text(channel.name).font(.harborTiny).foregroundStyle(.white).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                    }
                }
            }
        }
        .buttonStyle(LiveMultiviewTileStyle(zoomed: zoomed))
        .onPlayPauseCommand(perform: onPick)
        .contextMenu {
            Button(action: onPick) { Label(tile.channel == nil ? "Add a channel" : "Change channel", systemImage: "rectangle.2.swap") }
            if !isLarge {
                Button(action: onLarge) { Label("Make this the large one", systemImage: "rectangle.inset.filled") }
            }
            if tile.channel != nil {
                Button(action: onReload) { Label("Reload stream", systemImage: "arrow.clockwise") }
                Button(role: .destructive, action: onRemove) { Label("Remove from tile", systemImage: "xmark") }
            }
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch tile.status {
        case .empty:
            if Studio.on {
                VStack(spacing: 18) {
                    Image(systemName: "plus").font(.system(size: 32, weight: .regular)).frame(width: 84, height: 84)
                        .background(.white.opacity(0.1), in: Circle())
                    Text("Add a channel").font(.studio(Studio.labelSize, .medium))
                }
                .foregroundStyle(.white.opacity(0.88))
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "plus.circle").font(.system(size: 54, weight: .light))
                    Text("Add a channel").font(.harborLabel)
                }
                .foregroundStyle(.white.opacity(0.7))
            }
        case .waiting, .loading:
            VStack(spacing: 14) {
                ProgressView()
                Text(tile.status == .waiting ? "Waiting to start" : "Tuning in").font(.harborCaption).foregroundStyle(.white.opacity(0.7))
            }
        case .retrying:
            VStack(spacing: 14) {
                ProgressView()
                Text("Reconnecting").font(.harborCaption).foregroundStyle(.white.opacity(0.7))
            }
            .padding(24)
            .background(Studio.on ? Studio.onArt : .black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .offline(let message):
            VStack(spacing: 10) {
                Image(systemName: "wifi.slash").font(.system(size: 40, weight: .light))
                Text(message).font(.harborCaption).multilineTextAlignment(.center).lineLimit(3)
                Text("Hold for options").font(.harborTiny).opacity(Studio.on ? 0.8 : 0.6)
            }
            .foregroundStyle(.white.opacity(0.8))
            .padding(24)
        case .playing:
            EmptyView()
        }
    }
}

/// A bright ring on the focused tile and no scaling, so the video layer is never resampled.
private struct LiveMultiviewTileStyle: ButtonStyle {
    let zoomed: Bool
    func makeBody(configuration: Configuration) -> some View { Ring(configuration: configuration, zoomed: zoomed) }

    private struct Ring: View {
        let configuration: ButtonStyle.Configuration
        let zoomed: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            let radius: CGFloat = zoomed ? 0 : (Studio.on ? Studio.cardRadius : 12)
            configuration.label
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(focused && !zoomed ? (Studio.on ? .white : theme.ink) : .white.opacity(zoomed ? 0 : 0.12), lineWidth: focused && !zoomed ? 5 : 1)
                )
                .opacity(configuration.isPressed ? 0.85 : 1)
        }
    }
}

/// Hosts an engine's Metal layer and keeps its drawable matched to the tile, including when a tile goes full screen.
private struct LiveMultiviewSurface: UIViewRepresentable {
    let videoLayer: CALayer

    func makeUIView(context: Context) -> LiveMultiviewSurfaceView { LiveMultiviewSurfaceView() }
    func updateUIView(_ view: LiveMultiviewSurfaceView, context: Context) { view.setVideoLayer(videoLayer) }
    static func dismantleUIView(_ view: LiveMultiviewSurfaceView, coordinator: ()) { view.setVideoLayer(nil) }
}

private final class LiveMultiviewSurfaceView: UIView {
    private var videoLayer: CALayer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setVideoLayer(_ layer: CALayer?) {
        guard layer !== videoLayer else { return }
        videoLayer?.removeFromSuperlayer()
        videoLayer = layer
        if let layer {
            self.layer.addSublayer(layer)
            fit()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fit()
    }

    private func fit() {
        guard let videoLayer, bounds.width > 1, bounds.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        // The engine sizes its layer for the whole screen; a tile needs the drawable to follow its own bounds.
        if let metal = videoLayer as? CAMetalLayer {
            let scale = metal.contentsScale
            metal.drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        }
        CATransaction.commit()
    }
}

// MARK: - Channel picker

/// The side panel that picks a channel for a tile: favourites and recents first, then the lineup, with search.
private struct LiveMultiviewPicker: View {
    let tile: Int
    let current: IPTVChannel?
    let done: (IPTVChannel?) -> Void

    @State private var store = IPTVStore.shared
    @State private var guide = IPTVEPGStore.shared
    @State private var query = ""
    @State private var results: [IPTVChannel] = []
    @Environment(\.theme) private var theme
    @FocusState private var searchFocused: Bool

    private static let limit = 200

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 20) {
                if Studio.on {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Choose a channel").font(.studioTitle(Studio.sectionSize)).foregroundStyle(theme.ink)
                        Text("Tile \(tile)").font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
                    }
                } else {
                    Text("Tile \(tile)").font(.harborTiny).tracking(2).foregroundStyle(theme.accent)
                    Text("Choose a channel").font(.harborRowTitle).foregroundStyle(theme.ink)
                }
                TextField("Search channels", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($searchFocused)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(results) { channel in
                            Button { done(channel) } label: {
                                ListRowLabel(title: channel.name, detail: guide.now(for: channel)?.title ?? IPTVCountry.stripPrefix(channel.groupName),
                                             value: store.number(for: channel), checked: channel.id == current?.id)
                            }
                            .buttonStyle(ListRowButtonStyle(selected: channel.id == current?.id))
                        }
                        if results.isEmpty {
                            Text(query.isEmpty ? "No channels." : "No channel matches “\(query)”.")
                                .font(.harborLabel).foregroundStyle(theme.inkMuted).padding(.top, 20)
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 6)
                    .environment(\.studioGrouped, true)
                }
                .focusSection()
                Button("Cancel") { done(nil) }.buttonStyle(HarborButtonStyle(.ghost, compact: true))
            }
            .padding(40)
            .frame(width: 720)
            .frame(maxHeight: .infinity)
            .background(Studio.on ? theme.elevated : theme.canvas.opacity(0.96))
        }
        .ignoresSafeArea()
        .task(id: query) {
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if needle.isEmpty {
                // The viewer's own channels first, then the lineup in guide order.
                var seen = Set<String>()
                let own = store.favoriteChannels + store.recentChannels(limit: 20)
                let rest = store.guideOrder.isEmpty ? store.channels : store.guideOrder
                results = Array((own + rest.prefix(Self.limit)).filter { seen.insert($0.id).inserted }.prefix(Self.limit))
            } else {
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                let found = await store.search(needle, limit: Self.limit)
                if !Task.isCancelled { results = found }
            }
        }
    }
}
