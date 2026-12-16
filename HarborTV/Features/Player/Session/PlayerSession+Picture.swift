import Foundation

extension SettingKey where Value == PlayerPicture {
    static let playerPicture = SettingKey("player.picture", default: PlayerPicture())
}

extension SettingKey where Value == PlayerSmartPicture {
    static let playerSmartPicture = SettingKey("player.smartPicture", default: PlayerSmartPicture.off)
}

extension PlayerSession {
    private var isAnime: Bool { request.item.map { $0.type == .anime || $0.isAnimeID } ?? false }

    /// The kinds of video that smart picture was too much for since the app started, and the level that was fine.
    private static var smartCeilings: [String: PlayerSmartPicture] = [:]

    private func smartCase(_ video: PlayerVideoParams) -> String {
        "\(isAnime ? "anime" : "film"):\(PlayerPictureTier(width: video.width, height: video.height).rawValue)"
    }

    var smartPictureRest: String? {
        PlayerSmartPlan.restReason(isLive: isLive, quality: AppSettings.shared[.playerVideoQuality],
                                   inPictureInPicture: (engine as? MPVEngine)?.isFrameOutput ?? false)
    }

    /// The level at work now, which can be lower than the chosen one.
    var smartPictureLevel: PlayerSmartPicture {
        guard smartPicture != .off, smartPictureRest == nil, let video = state.video else { return .off }
        guard let ceiling = PlayerSession.smartCeilings[smartCase(video)] else { return smartPicture }
        let order = PlayerSmartPicture.allCases
        return (order.firstIndex(of: ceiling) ?? 0) < (order.firstIndex(of: smartPicture) ?? 0) ? ceiling : smartPicture
    }

    /// Tells the engine about the dials and smart picture, when anything changed.
    func refreshPicture() {
        guard let engine = engine as? MPVEngine else { return }
        let orders = state.video.map {
            PlayerSmartPlan.orders(smartPictureLevel, dials: picture, video: $0, isAnime: isAnime, quality: AppSettings.shared[.playerVideoQuality])
        } ?? PlayerPictureOrders(picture: picture)
        guard orders != appliedPicture else { return }
        // A new engine starts out neutral.
        if appliedPicture != nil || orders != PlayerPictureOrders() { engine.applyPicture(orders) }
        appliedPicture = orders
        pictureGuard.reset()
    }

    /// Heartbeat: keeps the picture in step with the video, and turns smart picture down when frames come too late.
    func followPicture(_ state: PlayerEngineState, now: Date) {
        refreshPicture()
        let level = smartPictureLevel
        guard level != .off, let video = state.video, pictureGuard.check(state, now: now) else { return }
        PlayerSession.smartCeilings[smartCase(video)] = level.weaker
        show(notice: level.weaker == .off ? "Smart picture is off for this video, so it plays smoothly"
            : "Smart picture turned down, so the video plays smoothly")
        refreshPicture()
    }

    func setPicture(_ picture: PlayerPicture) {
        self.picture = picture
        AppSettings.shared[.playerPicture] = picture
        refreshPicture()
    }

    func stepPicture(_ dial: PlayerPictureDial, _ direction: Int) {
        var next = picture
        let value = next[keyPath: dial.keyPath] + Double(direction) * dial.step
        next[keyPath: dial.keyPath] = min(dial.range.upperBound, max(dial.range.lowerBound, (value * 100).rounded() / 100))
        setPicture(next)
    }

    /// Choosing a level is also a fresh try for a video it was turned down for.
    func setSmartPicture(_ level: PlayerSmartPicture) {
        if let video = state.video { PlayerSession.smartCeilings[smartCase(video)] = nil }
        smartPicture = level
        AppSettings.shared[.playerSmartPicture] = level
        refreshPicture()
    }
}
