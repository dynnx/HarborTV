import SwiftUI

// MARK: - Subtitles

struct PlayerSubtitlePanel: View {
    let controls: PlayerControls
    let scope: Namespace.ID

    private var session: PlayerSession { controls.session }

    var body: some View {
        let state = session.state
        let embedded = state.subtitleTracks.filter { !$0.isExternal }
        let activeOffer = session.activeSubtitleOfferURL
        let off = state.subtitleID == nil && session.loadingSubtitleURL == nil
        let toSubling = controls.cameFrom == .subling

        PlayerPanelRow(symbol: PlayerPanelKind.subling.symbol, title: "Subling", detail: "Translations, word look-up and subtitles made from the sound",
                       value: controls.subling.isOn ? "On" : "Off", opens: true, preferred: toSubling, scope: scope) { controls.open(.subling) }
        PlayerPanelHeader(title: "Subtitles")
        PlayerPanelRow(title: "Off", checked: off, preferred: off && !toSubling, scope: scope) { session.selectSubtitle(nil) }

        if !embedded.isEmpty { PlayerPanelHeader(title: "In this file") }
        ForEach(embedded) { track in
            PlayerPanelRow(title: PlayerTrackSelection.label(track), detail: PlayerTrackSelection.detail(track),
                           checked: track.id == state.subtitleID, preferred: track.id == state.subtitleID && !toSubling, scope: scope) {
                session.selectSubtitle(track)
            }
        }

        // A second track needs a first one and something else to show beside it.
        let secondID = state.secondarySubtitleID
        let placement = AppSettings.shared[.playerSecondSubtitlePlacement]
        let seconds = state.subtitleTracks.filter { $0.id != state.subtitleID }
        if secondID != nil || (state.subtitleID != nil && !seconds.isEmpty) {
            PlayerPanelHeader(title: "Second subtitle")
            PlayerPanelRow(title: "Off", checked: secondID == nil, scope: scope) { session.selectSecondarySubtitle(nil) }
            ForEach(seconds) { track in
                PlayerPanelRow(title: PlayerTrackSelection.label(track), detail: PlayerTrackSelection.detail(track),
                               checked: track.id == secondID, scope: scope) {
                    session.selectSecondarySubtitle(track)
                }
            }
            PlayerPanelRow(title: "Where it sits", value: placement.label, scope: scope) {
                session.setSecondSubtitlePlacement(placement == .top ? .above : .top)
            }
        }

        PlayerPanelHeader(title: "Adjust")
        let delayStep = AppSettings.shared[.playerSubtitleDelayStep]
        PlayerStepperRow(title: "Delay", value: PlayerTimeFormat.signedSeconds(session.subtitleDelay),
                         onReset: session.subtitleDelay == 0 ? nil : { session.resetSubtitleDelay() },
                         onMinus: { session.adjustSubtitleDelay(by: -delayStep) }, onPlus: { session.adjustSubtitleDelay(by: delayStep) })
        if !session.isLive, MadeSound.isSupported {
            PlayerPanelRow(title: "Match to the sound", detail: session.soundSync.detail, busy: session.soundSync.isOn, scope: scope) { session.toggleSoundSync() }
        }
        PlayerPanelRow(title: "Delay step", detail: "How far one press moves them", value: String(format: "%g s", delayStep), scope: scope) { cycleDelayStep() }
        PlayerStepperRow(title: "Size", value: String(format: "%.0f%%", session.subtitleStyle.fontSize / 32 * 100),
                         onMinus: { session.stepSubtitleSize(-1) }, onPlus: { session.stepSubtitleSize(1) })
        PlayerPanelRow(title: "Style", value: presetName, scope: scope) { cyclePreset() }
        PlayerPanelRow(title: "Styled subtitles", detail: session.subtitleStyle.assOverride.label, scope: scope) { cycleOverride() }
        PlayerPanelRow(title: "Hide sound descriptions", detail: "Removes [door slams] and speaker names from SDH subtitles",
                       isOn: session.subtitleStyle.hideSDH, scope: scope) {
            session.updateSubtitleStyle { $0.hideSDH.toggle() }
        }

        if session.request.kind == .video {
            if session.subtitleOffersLoading {
                PlayerPanelLoading(text: "Searching for more subtitles…")
                    .padding(.top, 12)
            } else if session.subtitleOffers.isEmpty {
                PlayerPanelNote(text: "No subtitles were found online for this title.")
            }
            LazyVStack(alignment: .leading, spacing: PlayerLayout.rowSpacing) {
                ForEach(groups, id: \.language) { group in
                    PlayerPanelHeader(title: group.language)
                    ForEach(Array(group.offers.enumerated()), id: \.element.url) { index, offer in
                        PlayerPanelRow(title: PlayerSession.title(of: offer),
                                       detail: group.offers.count > 1 ? "Option \(index + 1) of \(group.offers.count)" : nil,
                                       checked: activeOffer == offer.url, busy: session.loadingSubtitleURL == offer.url, scope: scope) {
                            session.selectSubtitle(offer: offer)
                        }
                    }
                }
            }
        }
    }

    /// Provider subtitles grouped by language, preferred languages first.
    private var groups: [(language: String, offers: [SubtitleOffer])] {
        let preferred = session.subtitleLanguages
        var order: [String] = []
        var byLanguage: [String: [SubtitleOffer]] = [:]
        for offer in session.subtitleOffers {
            let code = PlayerLanguage.normalize(offer.lang)
            if byLanguage[code] == nil { order.append(code) }
            byLanguage[code, default: []].append(offer)
        }
        return order
            .sorted { a, b in
                let scoreA = PlayerLanguage.score(a, preferred: preferred), scoreB = PlayerLanguage.score(b, preferred: preferred)
                return scoreA != scoreB ? scoreA > scoreB : PlayerLanguage.name(a) < PlayerLanguage.name(b)
            }
            .map { (PlayerLanguage.name($0), byLanguage[$0] ?? []) }
    }

    private var presetName: String {
        PlayerSubtitlePreset.all.first { preset in
            var probe = session.subtitleStyle
            preset.apply(&probe)
            return probe == session.subtitleStyle
        }?.name ?? "Custom"
    }

    private func cyclePreset() {
        let presets = PlayerSubtitlePreset.all
        let current = presets.firstIndex { $0.name == presetName } ?? -1
        let next = presets[(current + 1) % presets.count]
        session.updateSubtitleStyle { next.apply(&$0) }
    }

    private func cycleDelayStep() {
        let steps = PlayerSettingsOptions.subtitleDelaySteps
        let index = steps.firstIndex { abs($0 - AppSettings.shared[.playerSubtitleDelayStep]) < 0.001 } ?? 0
        AppSettings.shared[.playerSubtitleDelayStep] = steps[(index + 1) % steps.count]
    }

    private func cycleOverride() {
        let all = PlayerSubtitleStyle.ASSOverride.allCases
        let index = all.firstIndex(of: session.subtitleStyle.assOverride) ?? 0
        session.updateSubtitleStyle { $0.assOverride = all[(index + 1) % all.count] }
    }
}

// MARK: - Episodes

struct PlayerEpisodesPanel: View {
    let session: PlayerSession
    let scope: Namespace.ID
    @State private var season: Int?
    @Environment(\.theme) private var theme

    private var seasons: [Int] {
        var seen = Set<Int>()
        return session.request.episodes.map(\.season).filter { seen.insert($0).inserted }
    }

    var body: some View {
        let currentID = session.request.episode?.id
        let shown = season ?? session.request.episode?.season ?? seasons.first ?? 1
        if seasons.count > 1 {
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(seasons, id: \.self) { number in
                        Chip(title: number == 0 ? "Specials" : "Season \(number)", selected: number == shown) { season = number }
                    }
                }
                .padding(.vertical, 12).padding(.horizontal, Studio.on ? 24 : 4)
            }
            .scrollClipDisabled()
        }
        ForEach(session.request.episodes.filter { $0.season == shown }) { episode in
            let isCurrent = episode.id == currentID
            Button { session.playEpisode(episode) } label: {
                PlayerEpisodeLabel(episode: episode, isCurrent: isCurrent,
                                   watched: PlayerLibraryHooks.isEpisodeWatched(session.request, episode),
                                   busy: session.busyChoiceID == episode.id)
            }
            .buttonStyle(ListRowButtonStyle(selected: isCurrent))
            .opensFocused(isCurrent, in: scope)
            .disabled(!episode.isReleased)
        }
    }
}

/// The chapters of an audiobook or podcast.
struct PlayerChaptersPanel: View {
    let session: PlayerSession
    let scope: Namespace.ID

    var body: some View {
        // Read once: the list shouldn't be rebuilt with every second that passes.
        let current = session.request.chapter(at: session.state.position)?.id
        ForEach(session.request.chapters) { chapter in
            Button { session.seek(to: chapter.start + 0.05) } label: {
                ListRowLabel(title: chapter.title, value: PlayerTimeFormat.clock(chapter.start), checked: chapter.id == current)
            }
            .buttonStyle(ListRowButtonStyle(selected: chapter.id == current))
            .opensFocused(chapter.id == current, in: scope)
        }
    }
}

extension PlaybackRequest {
    func chapter(at position: Double) -> PlaybackChapter? { chapters.last { $0.start <= position + 0.5 } ?? chapters.first }
}

private struct PlayerEpisodeLabel: View {
    let episode: Episode
    let isCurrent: Bool
    let watched: Bool
    let busy: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let quiet = focused ? theme.canvas.opacity(0.7) : theme.inkMuted
        return HStack(spacing: 22) {
            RemoteImage(url: episode.thumbnail, maxPixel: 480) { ArtPlaceholder(symbol: "play.rectangle") }
                .still(of: episode)
                .frame(width: 208, height: 117)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay { StudioCardMarks(watched: watched) }
            VStack(alignment: .leading, spacing: 5) {
                Text(isCurrent ? "\(episode.code) · Now playing" : episode.code).font(.studio(20, .medium))
                    .foregroundStyle(isCurrent && !focused ? theme.ink : quiet)
                Text(episode.title.isEmpty ? "Episode \(episode.number)" : episode.title)
                    .font(.studio(Studio.labelSize, .medium)).lineLimit(2)
                if !episode.isReleased {
                    Text("Not yet released").font(.studio(20)).foregroundStyle(quiet)
                } else if let minutes = episode.runtimeMinutes, minutes > 0 {
                    Text("\(minutes) min").font(.studio(20)).foregroundStyle(quiet)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if busy { PlayerRowSpinner() }
        }
    }

    private var classic: some View {
        HStack(spacing: 22) {
            RemoteImage(url: episode.thumbnail, maxPixel: 480) { ArtPlaceholder(symbol: "play.rectangle") }
                .still(of: episode)
                .frame(width: 208, height: 117)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if watched {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 28)).foregroundStyle(.white, theme.accent)
                            .padding(8)
                    }
                }
            VStack(alignment: .leading, spacing: 6) {
                Text(isCurrent ? "\(episode.code) · Now playing" : episode.code)
                    .font(.harborCaption)
                    .foregroundStyle(focused ? theme.canvas.opacity(0.7) : (isCurrent ? theme.accent : theme.inkMuted))
                Text(episode.title.isEmpty ? "Episode \(episode.number)" : episode.title)
                    .font(.harborLabel).lineLimit(2)
                if !episode.isReleased {
                    Text("Not yet released").font(.harborCaption).foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkSubtle)
                } else if let minutes = episode.runtimeMinutes, minutes > 0 {
                    Text("\(minutes) min").font(.harborCaption).foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkSubtle)
                }
            }
            Spacer(minLength: 8)
            if busy { ProgressView() }
        }
    }
}
