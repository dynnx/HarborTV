#if DEBUG
import SwiftUI

/// Development aid: `HARBOR_LIVE_DO` in the environment is a list of steps run after launch, split by commas, for looking
/// at Live TV's screens in the simulator without a remote. Use it with `HARBOR_OPEN_ROOM=live` and `HARBOR_TEST_M3U`.
///
///     page:recordings   open a page (guide, channels, recordings, reminders, groups, order, sources, multiview, settings)
///     channel:2, match:2, play:2     the page, the guide match and the player of the third channel
///     remind:2, plan:2, rec:2, add:2    remind of / plan to record its next programme, record it now for two minutes, add to Multiview
///     always:2          record every showing of what is on
///     set:quality=saver one of this file's settings
///     banner, key:down, hold:playPause, wait:3, close
@MainActor
enum LiveDebug {
    static func install() {
        guard let script = ProcessInfo.processInfo.environment["HARBOR_LIVE_DO"] else { return }
        Task {
            while !AppGates.isPastGates { try? await Task.sleep(for: .milliseconds(300)) }
            try? await Task.sleep(for: .seconds(3))
            IPTVStore.shared.start()
            for step in script.split(separator: ",") {
                let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
                await run(parts[0], parts.count > 1 ? parts[1] : "")
                try? await Task.sleep(for: .milliseconds(350))
            }
            print("[LiveDebug] done")
        }
    }

    private static func channel(_ index: String) -> IPTVChannel? {
        let all = IPTVStore.shared.channels
        return Int(index).flatMap { all.indices.contains($0) ? all[$0] : nil }
    }

    private static func run(_ verb: String, _ value: String) async {
        let navigator = Navigator.current
        switch verb {
        case "wait": try? await Task.sleep(for: .seconds(Double(value) ?? 1))
        case "key": RemoteKeys.Key(rawValue: value).map { RemoteKeys.press($0) }
        case "hold":
            guard let key = RemoteKeys.Key(rawValue: value) else { return }
            RemoteKeys.hold(key)
            try? await Task.sleep(for: .seconds(1.2))
            RemoteKeys.release(key)
        case "banner":
            InAppBanners.shared.show(InAppBanner(id: UUID().uuidString, symbol: "bell.fill", title: "Evening Film", message: "Starts in 5 minutes on Test One",
                                                 actionTitle: "Watch", action: { if let channel = channel("0") { LivePlaybackCoordinator.open(channel) } }))
        case "close": PlayerPresenter.shared.dismiss()
        case "channel": channel(value).map { navigator?.push(.liveChannel($0)) }
        case "match": channel(value).map { navigator?.push(.liveGuideMatch($0)) }
        case "play": channel(value).map { _ = LivePlaybackCoordinator.play($0) }
        case "add": channel(value).map { LiveMultiviewLineup.add($0) }
        case "rec": channel(value).map { LiveRecordingScheduler.shared.recordNow($0, programme: IPTVEPGStore.shared.now(for: $0)?.title, until: Date().addingTimeInterval(120)) }
        case "remind": if let channel = channel(value), let next = IPTVEPGStore.shared.next(for: channel) { LiveReminders.shared.toggle(next, on: channel) }
        case "plan": if let channel = channel(value), let next = IPTVEPGStore.shared.next(for: channel) { LiveRecordingScheduler.shared.toggle(next, on: channel) }
        case "always": if let channel = channel(value), let now = IPTVEPGStore.shared.now(for: channel) { LiveRecordingScheduler.shared.toggleRule(now.title, on: channel) }
        case "set":
            let parts = value.split(separator: "=").map(String.init)
            guard parts.count == 2 else { return }
            let settings = AppSettings.shared
            switch parts[0] {
            case "quality": settings[.liveMultiviewQuality] = LiveMultiviewQuality(rawValue: parts[1]) ?? .best
            case "layout": settings[.liveMultiviewArrangement] = LiveMultiviewArrangement(rawValue: parts[1]) ?? .auto
            case "tiles": settings[.liveMultiviewLayout] = Int(parts[1]) ?? 2
            case "lead": settings[.liveReminderLead] = Int(parts[1]) ?? 5
            case "format": settings[.liveRecordingFormat] = LiveRecordingFormat(rawValue: parts[1]) ?? .ts
            case "news": settings[.liveShowNews] = parts[1] == "1"
            default: break
            }
        case "page":
            switch value {
            case "guide": navigator?.push(.liveGuide)
            case "channels": navigator?.push(.liveChannels())
            case "recordings": navigator?.push(.liveRecordings)
            case "reminders": navigator?.push(.liveReminders)
            case "groups": navigator?.push(.liveGroups)
            case "order": navigator?.push(.liveFavoriteOrder)
            case "sources": navigator?.push(.liveSources)
            case "settings": navigator?.push(Route(id: "debug-live-settings") { ScrollView { LiveSettingsSection().padding(Metrics.gutter) } })
            case "multiview": LiveMultiviewDoor.open()
            default: break
            }
        default: print("[LiveDebug] unknown step \(verb)")
        }
    }
}
#endif
