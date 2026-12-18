import SwiftUI

/// One word's card beside the picture: meaning, examples, how well it is known, and saving it.
struct SublingCardView: View {
    static let width: CGFloat = 780

    let card: SublingPlayback.Card
    let controls: PlayerControls
    @Environment(\.theme) private var theme
    @Namespace private var scope
    @FocusState private var saveFocused: Bool

    private var subling: SublingPlayback { controls.subling }
    private var quiet: Color { Studio.on ? theme.inkMuted : theme.inkSubtle }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 24) {
                heading.fixedSize(horizontal: false, vertical: true)
                buttons.fixedSize(horizontal: false, vertical: true)
                // Whatever does not fit is cut off rather than pushing the picture out of place.
                Color.clear.overlay(alignment: .topLeading) { details.fixedSize(horizontal: false, vertical: true) }.clipped()
            }
            .padding(.horizontal, 44)
            .padding(.vertical, 64)
            .frame(width: SublingCardView.width, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(theme.canvas.opacity(0.95))
            .clipped()
        }
        .ignoresSafeArea()
        .focusScope(scope)
        .focusSection()
        .onAppear {
            // Focus comes from the UIKit surface, which lets go of it a moment after the card appears.
            Task {
                try? await Task.sleep(for: .milliseconds(60))
                saveFocused = true
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                Text(card.word.text).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.5)
                if let reading = card.meaning?.reading, !reading.isEmpty {
                    Text(reading).font(.harborRowTitle).foregroundStyle(theme.inkMuted).lineLimit(1)
                }
            }
            if let meaning = card.meaning {
                Text(meaning.translation.isEmpty ? "No translation found" : meaning.translation)
                    .font(.system(size: Studio.on ? 34 : 38, weight: .semibold)).foregroundStyle(Studio.on ? theme.ink : theme.accent).lineLimit(2)
                if let rank = card.rank, rank > 0 {
                    Text(rank <= 1000 ? "Very common, number \(rank)" : rank <= 5000 ? "Common, number \(rank)" : rank <= 20000 ? "Less common, number \(rank)" : "Rare, number \(rank)")
                        .font(.harborCaption).foregroundStyle(quiet)
                }
                if !meaning.base.isEmpty {
                    Text("A form of \(meaning.base)").font(.harborLabel).foregroundStyle(theme.inkMuted)
                }
            } else if let error = card.error {
                Text(error).font(.harborBody).foregroundStyle(theme.danger).lineLimit(3)
            } else {
                ProgressView()
            }
        }
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ForEach(SublingStatus.allCases, id: \.self) { status in
                    Chip(title: status.label, selected: card.status == status.rawValue) { subling.setStatus(status) }
                }
            }
            HStack(spacing: 18) {
                Button(action: subling.saveCard) {
                    switch card.saving {
                    case .no, .failed: Label("Save card", systemImage: "plus.rectangle.on.rectangle")
                    case .busy: Label("Saving…", systemImage: "plus.rectangle.on.rectangle")
                    case .saved: Label("Saved", systemImage: "checkmark")
                    }
                }
                .buttonStyle(HarborButtonStyle(.primary, compact: true))
                .focused($saveFocused)
                .prefersDefaultFocus(true, in: scope)
                Button { SublingVoice.shared.say(card.word.text, lang: card.lang) } label: { Label("Word", systemImage: "speaker.wave.2") }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                Button { SublingVoice.shared.say(card.sentence, lang: card.lang) } label: { Label("Line", systemImage: "speaker.wave.2") }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                if card.error != nil {
                    Button("Try again") { subling.loadCard(card) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
                }
            }
            HStack(spacing: 18) {
                if subling.canReplay {
                    Button { subling.replayLine(); controls.leaveWords() } label: { Label("Play again", systemImage: "gobackward") }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    Button(action: subling.bookmarkLine) { Label(card.marking == .saved ? "Line kept" : "Keep line", systemImage: card.marking == .saved ? "bookmark.fill" : "bookmark") }
                        .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                }
            }
            if case .failed(let reason) = card.marking { Text(reason).font(.harborCaption).foregroundStyle(theme.danger) }
            if case .failed(let reason) = card.saving {
                Text(reason).font(.harborCaption).foregroundStyle(theme.danger)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let groups = card.meaning?.dict, !groups.isEmpty {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    row(group.pos, group.terms.joined(separator: ", "))
                }
            }
            if let more = card.more {
                if !more.defs.isEmpty { PlayerPanelHeader(title: "Dictionary") }
                ForEach(Array(more.defs.enumerated()), id: \.offset) { _, sense in
                    row(sense.pos, sense.defs.joined(separator: "\n"))
                }
                if !more.examples.isEmpty { PlayerPanelHeader(title: "Examples") }
                ForEach(Array(more.examples.enumerated()), id: \.offset) { _, example in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(example.text).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(2)
                        Text(example.translation).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(2)
                    }
                }
            }
        }
    }

    private func row(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !label.isEmpty { Text(label.capitalized).font(Studio.on ? .studio(Studio.microSize, .medium) : .harborTiny).foregroundStyle(quiet).lineLimit(1) }
            Text(text).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(3)
        }
    }
}

/// The player's Subling panel.
struct SublingPanel: View {
    let subling: SublingPlayback
    let scope: Namespace.ID

    var body: some View {
        let settings = AppSettings.shared
        PlayerPanelRow(symbol: "character.book.closed", title: "Subling", detail: subling.session.isLive ? "With the controls on screen, press Up to go through the words of a line"
                           : "Press Up while watching to go through the words of a line",
                       value: subling.isOn ? "On" : "Off", preferred: true, scope: scope) { subling.setOn(!subling.isOn) }
        let target = Locale(identifier: "en").localizedString(forIdentifier: settings[.sublingTarget]) ?? settings[.sublingTarget]
        PlayerPanelNote(text: "You are learning \(target). Languages are in Settings, Subling.")
        if !settings[.sublingAvailable] {
            PlayerPanelNote(text: "While it is on, lines and words are sent to Google Translate, Microsoft Translator or MyMemory to be translated.")
        }
        if subling.isOn {
            PlayerPanelRow(symbol: "waveform", title: "Make subtitles from the sound", detail: "For a video without \(target) subtitles. This Apple TV listens by itself",
                           value: subling.made.isOn ? "On" : "Off", scope: scope) { subling.setMade(!subling.made.isOn) }
            if let problem = subling.problem { PlayerPanelNote(text: problem) }
            if subling.made.isOn, let other = subling.spokenLanguage { PlayerPanelNote(text: "The sound that is playing is in \(other), not \(target). Another one may be under Audio.") }
            toggle("text.bubble", "Translation", .sublingTranslation)
            toggle("underline", "Underline new words", .sublingUnderlines)
            toggle("textformat.superscript", "Furigana and pinyin", .sublingReadings)
            PlayerPanelHeader(title: "Meanings under words")
            ForEach(SublingMeanings.allCases, id: \.self) { mode in
                PlayerPanelRow(title: mode.label, checked: settings[.sublingMeanings] == mode, scope: scope) { settings[.sublingMeanings] = mode }
            }
        }
    }

    private func toggle(_ symbol: String, _ title: String, _ key: SettingKey<Bool>) -> some View {
        PlayerPanelRow(symbol: symbol, title: title, value: AppSettings.shared[key] ? "On" : "Off", scope: scope) { AppSettings.shared[key].toggle() }
    }
}
