import SwiftUI

/// Settings, Subling: the master switch, languages, and the saved words and cards.
struct SublingSettingsSection: View {
    struct Counts: Decodable {
        struct Deck: Decodable, Identifiable { var lang: String; var name: String; var total: Int; var due: Int; var id: String { lang } }
        var learning: Int
        var known: Int
        var decks: [Deck]
    }

    @State private var settings = AppSettings.shared
    @State private var sync = SublingSync.shared
    @State private var languages: [SublingLanguage] = []
    @State private var counts: Counts?
    @State private var reviewing: Counts.Deck?
    @State private var browsing = false
    @State private var list: SublingListView.Kind?
    @State private var problem: String?

    var body: some View {
        ToggleRow(symbol: "character.book.closed", title: "Subling", detail: "Learn a language from subtitles: every word can be looked up and saved while you watch",
                  isOn: settings.binding(.sublingAvailable))
        if settings[.sublingAvailable] {
            SettingsHeading("Languages")
            language("I'm learning", "graduationcap", .sublingTarget)
            language("I speak", "person", .sublingNative)
            if settings[.sublingTarget] == settings[.sublingNative] { SettingsNote("Pick two different languages.") }

            SettingsHeading("On the picture")
            ToggleRow(symbol: "text.bubble", title: "Translation under the line", isOn: settings.binding(.sublingTranslation))
            PickerRow(symbol: "text.below.photo", title: "Meanings under words", options: SublingMeanings.allCases, selection: settings.binding(.sublingMeanings)) { $0.label }
            ToggleRow(symbol: "textformat.superscript", title: "Furigana and pinyin", detail: "How to read Japanese and Chinese words, above them", isOn: settings.binding(.sublingReadings))
            ToggleRow(symbol: "underline", title: "Underline words", detail: "Blue for new words, amber for the ones you are learning", isOn: settings.binding(.sublingUnderlines))

            SettingsHeading("Words and cards")
            if let counts {
                SettingsInfoRow(symbol: "textformat.abc", title: "\(name(settings[.sublingTarget])) words", value: "\(counts.known) known · \(counts.learning) learning")
                ForEach(counts.decks) { deck in
                    SettingsActionRow(symbol: "rectangle.on.rectangle.angled", title: "Review \(deck.name) cards", value: deck.due > 0 ? "\(deck.due) due" : "Done for today") {
                        if deck.due > 0 { reviewing = deck }
                    }
                }
                if !counts.decks.isEmpty {
                    SettingsActionRow(symbol: "list.bullet.rectangle", title: "Saved cards", value: "\(counts.decks.reduce(0) { $0 + $1.total })") { browsing = true }
                }
            }
            SettingsActionRow(symbol: "clock.arrow.circlepath", title: "Words you looked up", value: "") { list = .history }
            SettingsActionRow(symbol: "bookmark", title: "Lines you kept", value: "") { list = .bookmarks }
            if let problem { SettingsNote(problem) }

            SettingsHeading("Sync")
            SublingSyncPanel(sync: sync)
            SettingsNote("Lines and words are sent to Google Translate, Microsoft Translator or MyMemory to be translated, and words are looked up in Wiktionary, Tatoeba and Jisho. Google speaks them, and word lists come from GitHub.")
        }
        Color.clear.frame(height: 1)
            .onChange(of: sync.status?.lastSync) { reload() }
            .task(id: "\(settings[.sublingAvailable])\(settings[.sublingTarget])\(settings[.sublingNative])\(settings.activeProfileID)") { await load() }
            .fullScreenCover(item: $reviewing, onDismiss: reload) { SublingReviewView(deck: $0) }
            .fullScreenCover(item: $list) { SublingListView(kind: $0) }
            .fullScreenCover(isPresented: $browsing, onDismiss: reload) { SublingCardsView() }
    }

    private func name(_ code: String) -> String { languages.first { $0.code == code }?.name ?? code }

    private func language(_ title: String, _ symbol: String, _ key: SettingKey<String>) -> some View {
        let choice = Binding { settings[key] } set: { code in
            sync.languagesChosen()
            settings[key] = code
        }
        return PickerRow(symbol: symbol, title: title, options: languages.isEmpty ? [settings[key]] : languages.map(\.code), selection: choice) { code in
            guard let language = languages.first(where: { $0.code == code }) else { return Locale.current.localizedString(forIdentifier: code) ?? code }
            return language.native == language.name ? language.name : "\(language.name) · \(language.native)"
        }
    }

    private func reload() { Task { await load() } }

    private func load() async {
        guard settings[.sublingAvailable] else { return }
        do {
            if languages.isEmpty {
                let all: [SublingLanguage] = try await SublingEngine.shared.call("langs")
                languages = all.sorted { $0.name < $1.name }
            }
            try await sync.agreeOnLanguages()
            counts = try await SublingEngine.shared.call("counts", ["lang": settings[.sublingTarget]])
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct SublingSavedCard: Decodable, Identifiable {
    var id: String
    var lang: String
    var word: String
    var reading: String
    var sentence: String
    var sentenceTranslation: String
    var wordTranslation: String
    var definition: String
    var title: String
}

/// Reviewing saved cards: the line with its word, then the answer and how well it went.
struct SublingReviewView: View {
    struct Turn: Decodable { var card: SublingSavedCard?; var left: Int; var buttons: [String] }

    let deck: SublingSettingsSection.Counts.Deck
    @State private var turn: Turn?
    @State private var revealed = false
    @State private var busy = false
    @State private var problem: String?
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// The answer's "Good", and the button that reveals it.
    private enum Target { case reveal, good }
    @FocusState private var target: Target?

    var body: some View {
        ZStack {
            theme.canvas.ignoresSafeArea()
            if let card = turn?.card {
                VStack(spacing: 34) {
                    Text("\(deck.name) · \(turn?.left ?? 0) left").font(.harborLabel).foregroundStyle(theme.inkMuted)
                    Spacer(minLength: 0)
                    Text(marked(card)).font(.system(size: 58, weight: .semibold)).foregroundStyle(theme.ink).multilineTextAlignment(.center).lineLimit(4)
                    VStack(spacing: 18) {
                        Text([card.word, card.reading].filter { !$0.isEmpty }.joined(separator: "  ·  ")).font(.harborRowTitle).foregroundStyle(theme.inkMuted)
                        Text(card.wordTranslation).font(.harborTitle).foregroundStyle(theme.accent)
                        Text(card.sentenceTranslation).font(.harborRowTitle).foregroundStyle(theme.ink)
                        Text(card.definition).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(3)
                        Text(card.title).font(.harborCaption).foregroundStyle(theme.inkSubtle)
                    }
                    .multilineTextAlignment(.center)
                    .opacity(revealed ? 1 : 0)
                    Spacer(minLength: 0)
                    HStack(spacing: 26) {
                        if revealed {
                            ForEach(Array(["Again", "Hard", "Good", "Easy"].enumerated()), id: \.offset) { index, label in
                                Button { grade(card, index + 1) } label: {
                                    VStack(spacing: 2) {
                                        Text(label)
                                        if let wait = turn?.buttons, wait.indices.contains(index) { Text(wait[index]).font(.harborTiny).opacity(0.7) }
                                    }
                                    .frame(minWidth: 130)
                                }
                                .buttonStyle(HarborButtonStyle(index == 2 ? .primary : .secondary))
                                .focused($target, equals: index == 2 ? .good : nil)
                            }
                        } else {
                            Button("Show the answer") { revealed = true }.buttonStyle(HarborButtonStyle(.primary)).focused($target, equals: .reveal)
                        }
                        Button { SublingVoice.shared.say(card.sentence.isEmpty ? card.word : card.sentence, lang: card.lang) } label: { Image(systemName: "speaker.wave.2") }
                            .buttonStyle(HarborButtonStyle(.secondary))
                    }
                    .disabled(busy)
                }
                .padding(80)
            } else if turn != nil || problem != nil {
                VStack(spacing: 30) {
                    Text(problem ?? "Done for today").font(.harborTitle).foregroundStyle(theme.ink)
                    Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.primary))
                }
            } else {
                ProgressView()
            }
        }
        .onChange(of: revealed) { _, revealed in focus(revealed ? .good : .reveal) }
        .task { await next() }
    }

    /// The button that had focus is gone by now, and its successor is only there on the next turn.
    private func focus(_ next: Target) { Task { target = next } }

    private func marked(_ card: SublingSavedCard) -> AttributedString {
        var text = AttributedString(card.sentence.isEmpty ? card.word : card.sentence)
        if let range = text.range(of: card.word, options: .caseInsensitive) { text[range].foregroundColor = theme.accent }
        return text
    }

    private func next() async {
        do {
            turn = try await SublingEngine.shared.call("next", ["lang": deck.lang])
            revealed = false
        } catch { problem = error.localizedDescription; turn = nil }
        busy = false
    }

    private func grade(_ card: SublingSavedCard, _ grade: Int) {
        struct Graded: Decodable {}
        busy = true
        Task {
            do {
                let _: Graded = try await SublingEngine.shared.call("cards.grade", ["id": card.id, "grade": grade])
                await next()
            } catch { problem = error.localizedDescription; turn = nil; busy = false }
        }
    }
}

/// Every saved card, newest first. Clicking one asks before removing it.
struct SublingCardsView: View {
    @State private var cards: [SublingSavedCard]?
    @State private var removing: SublingSavedCard?
    @State private var problem: String?
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            theme.canvas.ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("Saved cards").font(.harborTitle).foregroundStyle(theme.ink).padding(.bottom, 16)
                    if let problem { SettingsNote(problem) }
                    if cards?.isEmpty == true { SettingsNote("No cards yet. Open a word while watching and choose Save card.") }
                    ForEach(cards ?? []) { card in
                        Button { removing = card } label: {
                            ListRowLabel(title: card.word.isEmpty ? card.sentence : "\(card.word)  –  \(card.wordTranslation)", detail: card.sentence, value: card.title)
                        }
                        .buttonStyle(ListRowButtonStyle())
                    }
                }
                .padding(.horizontal, 240).padding(.vertical, 80)
            }
        }
        .task { await load() }
        .confirmationDialog("Remove this card?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { card in
            Button("Remove", role: .destructive) {
                Task {
                    let _: Bool? = try? await SublingEngine.shared.call("cards.remove", ["id": card.id])
                    await load()
                }
            }
            Button("Keep", role: .cancel) {}
        } message: { Text($0.word.isEmpty ? $0.sentence : $0.word) }
    }

    private func load() async {
        do { cards = try await SublingEngine.shared.call("cards") } catch { problem = error.localizedDescription }
    }
}

/// Words looked up, or lines kept, newest first.
struct SublingListView: View {
    enum Kind: String, Identifiable { case history, bookmarks; var id: String { rawValue } }
    struct Entry: Decodable, Identifiable { var id: String; var word: String; var translation: String; var sentence: String; var title: String }
    let kind: Kind
    @State private var entries: [Entry]?
    @State private var removing: Entry?
    @State private var problem: String?
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            theme.canvas.ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(kind == .history ? "Words you looked up" : "Lines you kept").font(.harborTitle).foregroundStyle(theme.ink).padding(.bottom, 16)
                    if let problem { SettingsNote(problem) }
                    if entries?.isEmpty == true {
                        Button {} label: { ListRowLabel(title: "Nothing here yet", detail: kind == .history ? "Words you open while watching show up here" : "Open a word while watching and choose Keep line") }
                            .buttonStyle(ListRowButtonStyle())
                    }
                    ForEach(entries ?? []) { entry in
                        Button { if kind == .bookmarks { removing = entry } } label: {
                            ListRowLabel(title: entry.translation.isEmpty ? entry.word : "\(entry.word)  –  \(entry.translation)", detail: entry.sentence.nilIfEmpty, value: entry.title)
                        }
                        .buttonStyle(ListRowButtonStyle())
                    }
                }
                .padding(.horizontal, 240).padding(.vertical, 80)
            }
        }
        .task { await load() }
        .confirmationDialog("Remove this line?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { entry in
            Button("Remove", role: .destructive) {
                Task {
                    let _: Bool? = try? await SublingEngine.shared.call("bookmarks.remove", ["id": entry.id])
                    await load()
                }
            }
            Button("Keep", role: .cancel) {}
        } message: { Text($0.word) }
    }

    private func load() async {
        do { entries = try await SublingEngine.shared.call(kind.rawValue) } catch { problem = error.localizedDescription }
    }
}
