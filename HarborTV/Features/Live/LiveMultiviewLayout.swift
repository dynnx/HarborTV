import SwiftUI
import UIKit

/// How Multiview places its tiles.
enum LiveMultiviewArrangement: String, Codable, CaseIterable {
    /// Two side by side, one large with two small for three, a grid for four.
    case auto
    case grid
    /// One tile of the viewer's choice is large, the others stand beside it.
    case focus

    var label: String {
        switch self {
        case .auto: return "Automatic"
        case .grid: return "Same size"
        case .focus: return "One large"
        }
    }
}

/// How much of each stream Multiview asks for. Only channels that offer several qualities can follow it.
enum LiveMultiviewQuality: String, Codable, CaseIterable {
    case best, balanced, saver

    var label: String {
        switch self {
        case .best: return "Best"
        case .balanced: return "Balanced"
        case .saver: return "Data saver"
        }
    }

    /// mpv's `hls-bitrate`: "max" or bits per second.
    var hlsBitrate: String {
        switch self {
        case .best: return "max"
        case .balanced: return "4000000"
        case .saver: return "1500000"
        }
    }
}

extension SettingKey where Value == LiveMultiviewArrangement {
    static let liveMultiviewArrangement = SettingKey("live.multiview.arrangement", default: .auto)
}

extension SettingKey where Value == LiveMultiviewQuality {
    static let liveMultiviewQuality = SettingKey("live.multiview.quality", default: .best)
}

extension SettingKey where Value == Bool {
    /// Multiview opens with the channels it last showed.
    static let liveMultiviewRemember = SettingKey("live.multiview.remember", default: true)
}

extension SettingKey where Value == Double {
    /// The large tile's part of the width, in the layouts that have one.
    static let liveMultiviewLargeShare = SettingKey("live.multiview.largeShare", default: 0.68)
}

extension SettingKey where Value == Int {
    /// The tile that is large, counted from 0.
    static let liveMultiviewLargeTile = SettingKey("live.multiview.largeTile", default: 0)
}

/// Where each tile goes. Every picture keeps 16:9 inside its place, so the focus ring hugs it.
enum LiveMultiviewGeometry {
    static let gap: CGFloat = 10
    static let shareStep = 0.04

    static func hasLarge(_ arrangement: LiveMultiviewArrangement, count: Int) -> Bool {
        arrangement == .focus || (arrangement == .auto && count == 3)
    }

    /// The sizes the large tile can have with `count` tiles: the small ones must fit beside it, one above the other.
    static func shareRange(count: Int, in size: CGSize) -> ClosedRange<Double> {
        guard size.width > 100, size.height > 100, count > 1 else { return 0.5...0.84 }
        let small = CGFloat(count - 1)
        let widestSmall = (size.height - (small - 1) * gap) / small * 16 / 9
        let low = max(0.5, Double((size.width - gap - widestSmall) / size.width))
        let high = min(0.86, Double(size.height * 16 / 9 / size.width))
        return low...max(low, high)
    }

    static func frames(count: Int, arrangement: LiveMultiviewArrangement, large: Int, share: Double, in size: CGSize) -> [CGRect] {
        if hasLarge(arrangement, count: count) { return focusFrames(count: count, large: min(max(0, large), count - 1), share: share, in: size) }
        let w = size.width, h = size.height
        if count == 2 {
            let half = (w - gap) / 2
            return [fit(CGRect(x: 0, y: 0, width: half, height: h)), fit(CGRect(x: half + gap, y: 0, width: half, height: h))]
        }
        let cw = (w - gap) / 2, ch = (h - gap) / 2
        let bottom = count == 3
            ? [fit(CGRect(x: (w - cw) / 2, y: ch + gap, width: cw, height: ch))]
            : [fit(CGRect(x: 0, y: ch + gap, width: cw, height: ch)), fit(CGRect(x: cw + gap, y: ch + gap, width: cw, height: ch))]
        return [fit(CGRect(x: 0, y: 0, width: cw, height: ch)), fit(CGRect(x: cw + gap, y: 0, width: cw, height: ch))] + bottom
    }

    private static func focusFrames(count: Int, large: Int, share: Double, in size: CGSize) -> [CGRect] {
        let range = shareRange(count: count, in: size)
        let part = min(max(share, range.lowerBound), range.upperBound)
        let mainWidth = min(size.width * part, size.height * 16 / 9)
        let mainHeight = mainWidth * 9 / 16
        let smallCount = CGFloat(count - 1)
        let smallWidth = max(80, size.width - mainWidth - gap)
        let smallHeight = min(smallWidth * 9 / 16, (size.height - (smallCount - 1) * gap) / smallCount)
        let stack = smallCount * smallHeight + (smallCount - 1) * gap
        var y = (size.height - stack) / 2
        return (0..<count).map { index in
            if index == large { return CGRect(x: 0, y: (size.height - mainHeight) / 2, width: mainWidth, height: mainHeight) }
            defer { y += smallHeight + gap }
            return CGRect(x: mainWidth + gap, y: y, width: smallHeight * 16 / 9, height: smallHeight)
        }
    }

    private static func fit(_ rect: CGRect) -> CGRect {
        let width = min(rect.width, rect.height * 16 / 9), height = width * 9 / 16
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }
}

/// Engine options only Live TV needs. An engine other than mpv ignores them.
enum LiveEngineOptions {
    /// Which quality of a stream with several to open. Set it before `load`.
    static func setHLSBitrate(_ value: String, on engine: any PlayerEngine) { set("hls-bitrate", value, on: engine) }

    /// For recording without watching: nothing is drawn or heard and only key pictures are decoded, while every packet
    /// of the stream still passes by the recorder. (Turning video off instead would leave it out of the file.)
    static func setRecordingOnly(_ engine: any PlayerEngine) {
        for (name, value) in [("vo", "null"), ("ao", "null"), ("mute", "yes"), ("hwdec", "no"), ("vd-lavc-skipframe", "nokey"),
                              ("vd-lavc-skiploopfilter", "all"), ("vd-lavc-threads", "1")] {
            set(name, value, on: engine)
        }
    }

    private static func set(_ name: String, _ value: String, on engine: any PlayerEngine) {
        #if canImport(Libmpv)
        (engine as? MPVEngine)?.setStringProperty(name, value)
        #endif
    }
}

/// The channels Multiview shows, by tile, also while it is closed, so a channel can be put there from its menu.
@MainActor
enum LiveMultiviewLineup {
    /// Used while "Remember the channels" is off: kept until Multiview is closed.
    private static var session: [String] = []

    private static var remembers: Bool { AppSettings.shared[.liveMultiviewRemember] }

    static var channelIDs: [String] {
        get { remembers ? AppSettings.shared[.liveMultiviewChannels] : session }
        set { if remembers { AppSettings.shared[.liveMultiviewChannels] = newValue } else { session = newValue } }
    }

    static func multiviewClosed() { session = [] }

    /// For switching "Remember the channels" off.
    static func forget() {
        session = []
        AppSettings.shared.reset(.liveMultiviewChannels)
    }

    static func contains(_ channel: IPTVChannel) -> Bool {
        channelIDs.prefix(shownTiles).contains(channel.id)
    }

    static var shownTiles: Int { min(LiveMultiviewModel.maxTiles, max(2, AppSettings.shared[.liveMultiviewLayout])) }

    /// Puts the channel in the first empty tile, adds a tile when all are taken, and takes the last one's place when
    /// there is no room for another.
    static func add(_ channel: IPTVChannel) {
        guard !contains(channel) else { return }
        var ids = Array(channelIDs.prefix(LiveMultiviewModel.hardLimit))
        while ids.count < LiveMultiviewModel.hardLimit { ids.append("") }
        // A tile whose channel has left the playlists counts as empty.
        let store = IPTVStore.shared
        let free = (0..<LiveMultiviewModel.maxTiles).first { ids[$0].isEmpty || store.channel(id: ids[$0]) == nil }
        let index = free ?? LiveMultiviewModel.maxTiles - 1
        ids[index] = channel.id
        channelIDs = ids
        if index >= shownTiles { AppSettings.shared[.liveMultiviewLayout] = index + 1 }
    }

    /// `add`, with a word about it and a way to go there.
    static func addTelling(_ channel: IPTVChannel) {
        let known = contains(channel)
        add(channel)
        InAppBanners.shared.show(InAppBanner(id: "live-multiview-add", symbol: "rectangle.split.2x2", title: known ? "Already in Multiview" : "Added to Multiview",
                                             message: channel.name, actionTitle: "Open Multiview", action: LiveMultiviewDoor.open))
    }
}

/// Opens Multiview from anywhere, closing the player first.
@MainActor
enum LiveMultiviewDoor {
    static func open() {
        let wait = PlayerPresenter.shared.current == nil ? 0.0 : 0.6
        PlayerPresenter.shared.dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            guard var top = PlayerWindow.main?.rootViewController else { return }
            while let next = top.presentedViewController { top = next }
            let theme = HarborTheme.preset(AppSettings.shared[.themeID])
            let host = UIHostingController(rootView: LiveMultiviewView().environment(\.theme, theme).tint(theme.accent).preferredColorScheme(.dark)
                .background(Color.black.ignoresSafeArea()))
            host.modalPresentationStyle = .fullScreen
            top.present(host, animated: true)
        }
    }
}
