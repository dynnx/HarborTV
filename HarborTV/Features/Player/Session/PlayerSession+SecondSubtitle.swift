import Foundation

/// The viewer's choice for the second subtitle in this player.
enum PlayerSecondSubtitle: Hashable {
    case off
    case embedded(PlayerTrackKey)
    case language(String)
}

enum PlayerSecondSubtitlePlacement: String, Codable, CaseIterable, Identifiable {
    case top, above
    var id: String { rawValue }
    var label: String { self == .top ? "At the top" : "Above the first" }
}

extension SettingKey where Value == PlayerSecondSubtitlePlacement {
    static let playerSecondSubtitlePlacement = SettingKey("player.secondSubtitlePlacement", default: PlayerSecondSubtitlePlacement.top)
}

extension SettingKey where Value == String {
    /// A second subtitle in this language is shown by itself. Empty is off.
    static let playerSecondSubtitleLanguage = SettingKey("player.secondSubtitleLanguage", default: "")
}

extension PlayerSession {
    /// Subling decides about the second line itself while it is on.
    private var sublingHasSecondLine: Bool { AppSettings.shared[.sublingAvailable] && AppSettings.shared[.sublingOn] }

    func applySecondSubtitlePlacement() {
        guard let engine = engine as? MPVEngine else { return }
        switch AppSettings.shared[.playerSecondSubtitlePlacement] {
        case .top: engine.setSecondSubtitlePosition(0)
        case .above:
            // Room for two lines of the first subtitle: a line is about 5.5 percent of the picture at normal size.
            let lines = 11 * subtitleStyle.fontSize / 32
            engine.setSecondSubtitlePosition(max(0, 100 - drawnSubtitleStyle.marginY - lines))
        }
    }

    func setSecondSubtitlePlacement(_ placement: PlayerSecondSubtitlePlacement) {
        AppSettings.shared[.playerSecondSubtitlePlacement] = placement
        applySecondSubtitlePlacement()
    }

    /// Heartbeat: shows the second subtitle once a first one is on screen, from the file or else from an addon.
    func followSecondSubtitle(_ state: PlayerEngineState) {
        if let url = pendingSecondSubtitleURL, let track = state.subtitleTracks.first(where: { $0.externalFilename == url }) {
            pendingSecondSubtitleURL = nil
            if track.id != state.subtitleID, secondSubtitleChoice != .off { engine?.selectSecondarySubtitle(track.id) }
            return
        }
        guard !secondSubtitleSettled, request.kind == .video, let first = state.subtitleID, state.secondarySubtitleID == nil, !sublingHasSecondLine else { return }
        let others = state.subtitleTracks.filter { $0.id != first && !$0.isImageSubtitle && !$0.isForced }
        let language: String
        switch secondSubtitleChoice {
        case .off: return
        case .embedded(let key):
            if let track = key.find(in: others, kind: .sub) {
                secondSubtitleSettled = true
                engine?.selectSecondarySubtitle(track.id)
                return
            }
            // The next episode may have it only as a separate file.
            language = key.lang
        case .language(let chosen): language = chosen
        case nil: language = AppSettings.shared[.playerSecondSubtitleLanguage]
        }
        guard !language.isEmpty else { return }
        // The same words twice help nobody.
        if let own = state.subtitleTracks.first(where: { $0.id == first }), PlayerLanguage.normalize(own.lang) == PlayerLanguage.normalize(language) { return }
        let fits = others.filter { PlayerLanguage.score(PlayerLanguage.normalize($0.lang), preferred: [language]) >= 0 }
        if let track = fits.first(where: { !$0.isHearingImpaired }) ?? fits.first {
            secondSubtitleSettled = true
            engine?.selectSecondarySubtitle(track.id)
        } else if !subtitleOffersLoading {
            secondSubtitleSettled = true
            if let offer = PlayerTrackSelection.externalSubtitle(subtitleOffers, languages: [language]) { addSecond(offer) }
        }
    }

    func selectSecondSubtitle(offer: SubtitleOffer) {
        secondSubtitleSettled = true
        secondSubtitleChoice = .language(PlayerLanguage.normalize(offer.lang))
        addSecond(offer)
    }

    private func addSecond(_ offer: SubtitleOffer) {
        if let loaded = state.subtitleTracks.first(where: { $0.externalFilename == offer.url }) {
            engine?.selectSecondarySubtitle(loaded.id)
            return
        }
        pendingSecondSubtitleURL = offer.url
        let language = PlayerLanguage.normalize(offer.lang)
        engine?.addSubtitle(url: offer.url, title: PlayerSession.title(of: offer), lang: language.isEmpty ? nil : language, select: false)
    }
}
