import SwiftUI
import UIKit

/// "TV · Finished Airing · Spring 2024 · 24 episodes · MAPPA · PG-13"
struct AnimeFactsRow: View {
    let facts: [String]
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 14) {
            ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                if index > 0 { Circle().fill(theme.inkSubtle).frame(width: 5, height: 5) }
                Text(fact).foregroundStyle(theme.inkMuted)
            }
        }
        .font(.harborLabel)
        .lineLimit(1)
    }
}

/// MyAnimeList score, rank and popularity (Kitsu's rating when the entry has no MAL score).
struct AnimeScoreRow: View {
    let detail: AnimeDetail
    @Environment(\.theme) private var theme

    private static func compact(_ value: Int) -> String {
        value >= 1_000_000 ? String(format: "%.1fM", Double(value) / 1_000_000) : value >= 1000 ? "\(value / 1000)K" : "\(value)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: Studio.on ? 56 : 26) {
            if let score = detail.mal?.score, score > 0 {
                stat(symbol: "star.fill", value: String(format: "%.2f", score), label: "MAL score")
            } else if let rating = detail.kitsuRating, rating > 0 {
                stat(symbol: "star.fill", value: String(format: "%.1f", rating), label: "Kitsu rating")
            }
            if let rank = detail.mal?.rank, rank > 0 { stat(symbol: "chart.bar.fill", value: "#\(rank)", label: "Ranked") }
            if let popularity = detail.mal?.popularity, popularity > 0 { stat(symbol: "flame.fill", value: "#\(popularity)", label: "Popularity") }
            if let members = detail.mal?.members, members > 0 { stat(symbol: "person.2.fill", value: Self.compact(members), label: "Members") }
        }
    }

    @ViewBuilder
    private func stat(symbol: String, value: String, label: String) -> some View {
        if Studio.on {
            VStack(alignment: .leading, spacing: 4) {
                Text(value).font(.studio(30, .semibold)).foregroundStyle(theme.ink).monospacedDigit()
                Text(label).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
            }
            .accessibilityElement(children: .combine)
        } else {
            classicStat(symbol: symbol, value: value, label: label)
        }
    }

    private func classicStat(symbol: String, value: String, label: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                .foregroundStyle(symbol == "star.fill" ? Color(red: 0.96, green: 0.77, blue: 0.19) : theme.inkSubtle)
            Text(value).font(.harborLabel).fontWeight(.bold).foregroundStyle(theme.ink).monospacedDigit()
            Text(label).font(.harborCaption).foregroundStyle(theme.inkSubtle)
        }
    }
}

/// Legal streaming services that carry the title, in their brand colors. Informational: Apple TV cannot open their pages.
struct AnimeStreamingChips: View {
    let services: [AnimeStreamingService]
    @Environment(\.theme) private var theme

    private static func textColor(_ service: AnimeStreamingService) -> Color {
        if let hex = service.textColorHex { return Color(hex: hex) }
        var value: UInt64 = 0
        Scanner(string: String(service.brandColorHex.dropFirst())).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xff), g = Double((value >> 8) & 0xff), b = Double(value & 0xff)
        return (0.299 * r + 0.587 * g + 0.114 * b) / 255 > 0.6 ? .black : .white
    }

    var body: some View {
        HStack(spacing: 12) {
            Text("Streaming on").font(.harborCaption).foregroundStyle(theme.inkSubtle)
            ForEach(services.prefix(6)) { service in
                HStack(spacing: 8) {
                    Text(service.name)
                    if !service.dubs.isEmpty { Text("Dub").opacity(0.75) }
                }
                .font(.harborTiny)
                .foregroundStyle(Self.textColor(service))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Color(hex: service.brandColorHex), in: Capsule(style: .continuous))
            }
        }
        .lineLimit(1)
    }
}

/// A character portrait with the voice actor under it; selecting the card flips to the voice actor's photo.
struct AnimeCharacterCard: View {
    let character: AnimeCharacter
    @State private var showsActor = false
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    private var flipped: Bool { showsActor && character.voiceActorImage != nil }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        let size = Self.studioSize, role = flipped ? "Voice" : character.role
        return VStack(alignment: .leading, spacing: 20) {
            Button { if character.voiceActorImage != nil { withAnimation(.studio()) { showsActor.toggle() } } } label: {
                theme.elevated
                    .overlay {
                        RemoteImage(url: flipped ? character.voiceActorImage : character.image, maxPixel: size.height * 2) { ArtPlaceholder(symbol: "person.fill") }
                            .id(flipped)
                            .transition(.opacity)
                    }
                    .overlay { StudioCardMarks(badge: role == "Background" ? nil : role) }
                    .frame(width: size.width, height: size.height)
            }
            .buttonStyle(StudioCardStyle())
            .accessibilityLabel([character.name, role, character.voiceActor?.nilIfEmpty].compactMap { $0 }.joined(separator: ", "))
            StudioCardText(title: character.name, detail: character.voiceActor?.nilIfEmpty, width: size.width).accessibilityHidden(true)
        }
    }

    static let studioSize = CGSize(width: 218, height: 290)

    private var classic: some View {
        let size = CGSize(width: 190, height: 260)
        return VStack(alignment: .leading, spacing: 12) {
            Button { if character.voiceActorImage != nil { showsActor.toggle() } } label: {
                ZStack(alignment: .topLeading) {
                    RemoteImage(url: flipped ? character.voiceActorImage : character.image, maxPixel: size.height * 2) {
                        ArtPlaceholder(symbol: "person.fill")
                    }
                    .id(flipped)
                    if let role = flipped ? "Voice" : character.role, role != "Background" {
                        Text(role).font(.harborTiny).foregroundStyle(.white)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .padding(10)
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            VStack(alignment: .leading, spacing: 3) {
                Text(character.name).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                if let actor = character.voiceActor?.nilIfEmpty {
                    Text(actor).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                }
            }
            .frame(width: size.width, alignment: .leading)
        }
    }
}

/// The full synopsis and the remaining facts. Focusable so the page scrolls it into view for reading.
struct AnimeAboutSection: View {
    let detail: AnimeDetail
    @FocusState private var focused: Bool
    @FocusState private var card: StudioCard?
    @Environment(\.theme) private var theme

    private enum StudioCard: Hashable { case synopsis, facts, awards }

    private var facts: [(label: String, value: String)] {
        var out: [(String, String)] = []
        if let source = detail.source?.nilIfEmpty { out.append(("Source", source)) }
        if let start = detail.startDate {
            let from = start.formatted(date: .abbreviated, time: .omitted)
            let to = detail.endDate.map { $0.formatted(date: .abbreviated, time: .omitted) }
            out.append(("Aired", to == nil || to == from ? from : "\(from) – \(to!)"))
        }
        if let length = detail.episodeLength, length > 0 { out.append((detail.isMovie ? "Runtime" : "Episode length", "\(length) min")) }
        if !detail.studios.isEmpty { out.append(("Studios", detail.studios.prefix(4).joined(separator: ", "))) }
        if !detail.genres.isEmpty { out.append(("Genres", detail.genres.prefix(6).joined(separator: ", "))) }
        if let guide = detail.ageRatingGuide?.nilIfEmpty { out.append(("Rated", [detail.ageRating, guide].compactMap { $0 }.joined(separator: Studio.on ? ", " : " · "))) }
        let known = Set([detail.titles.display, detail.titles.english, detail.titles.romaji, detail.titles.native].compactMap { $0 })
        let other = detail.titles.alternatives.filter { !known.contains($0) }
        if !other.isEmpty { out.append(("Also known as", other.prefix(3).joined(separator: ", "))) }
        return out
    }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    /// The Details tab: one card each for the text, the facts and the awards, so a long page can be read step by step.
    private var studio: some View {
        let awards = AnimeAwards.winsBySource(title: detail.titles.display, year: detail.year)
        var facts = facts
        if !detail.streaming.isEmpty {
            facts.append(("Streaming on", detail.streaming.prefix(6).map { $0.dubs.isEmpty ? $0.name : "\($0.name) (Dub)" }.joined(separator: ", ")))
        }
        return VStack(alignment: .leading, spacing: 28) {
            AnimeScoreRow(detail: detail).padding(.horizontal, Metrics.gutter).padding(.bottom, 8)
            if !detail.synopsis.isEmpty {
                studioCard(.synopsis) {
                    Text(detail.synopsis).font(.studio(Studio.bodySize)).foregroundStyle(theme.ink.opacity(0.85)).lineSpacing(7)
                        .frame(maxWidth: 1300, alignment: .leading)
                }
            }
            if !facts.isEmpty {
                studioCard(.facts) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 400), spacing: 40, alignment: .topLeading)], alignment: .leading, spacing: 30) {
                        ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in LabeledFact(label: fact.0, value: fact.1) }
                    }
                }
            }
            if !awards.isEmpty {
                studioCard(.awards) {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("Awards").font(.studio(Studio.bodySize, .semibold)).foregroundStyle(theme.ink)
                        ForEach(awards, id: \.source) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.source.name).font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.ink)
                                Text(group.wins.prefix(6).map { "\($0.categoryName) (\(String($0.year)))" }.joined(separator: ", "))
                                    .font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted).lineLimit(3)
                            }
                        }
                    }
                }
            }
        }
    }

    private func studioCard<Content: View>(_ id: StudioCard, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(36)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: Studio.groupRadius, style: .continuous))
            .studioFocus(card == id, radius: Studio.groupRadius, scale: 1)
            .focusable()
            .focused($card, equals: id)
            .padding(.horizontal, Metrics.gutter)
    }

    private var classic: some View {
        let awards = AnimeAwards.winsBySource(title: detail.titles.display, year: detail.year)
        return VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: "About")
            VStack(alignment: .leading, spacing: 26) {
                if !detail.synopsis.isEmpty {
                    Text(detail.synopsis).font(.harborBody).foregroundStyle(theme.inkMuted).lineSpacing(5)
                        .frame(maxWidth: 1300, alignment: .leading)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: 40, alignment: .topLeading)], alignment: .leading, spacing: 26) {
                    ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                        LabeledFact(label: fact.label, value: fact.value)
                    }
                }
                if !awards.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("AWARDS").font(.harborTiny).tracking(1.5).foregroundStyle(theme.inkSubtle)
                        ForEach(awards, id: \.source) { group in
                            Text("\(group.source.name): " + group.wins.prefix(6).map { "\($0.categoryName) (\(String($0.year)))" }.joined(separator: ", "))
                                .font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(3)
                        }
                    }
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface.opacity(focused ? 1 : 0.6), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(focused ? theme.ink.opacity(0.7) : theme.edgeSoft, lineWidth: focused ? 3 : 1))
            .focusable()
            .focused($focused)
            .padding(.horizontal, Metrics.gutter)
        }
    }
}

/// An anime trailer: plays in Harbor's player straight away. When YouTube won't give Harbor a playable link, offers the
/// YouTube app or a phone through the QR code.
struct AnimeTrailerScreen: View {
    let title: String
    let youtubeID: String
    @State private var resolving = true
    @State private var failed = false
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            if resolving {
                VStack(spacing: 24) {
                    ProgressView().scaleEffect(1.6)
                    Text("Loading the trailer…").font(.harborLabel).foregroundStyle(theme.ink)
                }
            } else {
                fallback
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Metrics.gutter)
        .task { await playHere() }
    }

    private func playHere() async {
        resolving = true
        do {
            try await PlayActions.playYouTube(youtubeID, title: "Trailer", subtitle: title)
        } catch {}
        resolving = false
    }

    private var fallback: some View {
        HStack(spacing: 80) {
            QRCodeView(string: "https://youtu.be/\(youtubeID)", size: 360)
            VStack(alignment: .leading, spacing: 22) {
                if Studio.on {
                    Text("Trailer").font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.inkMuted)
                } else {
                    Text("Trailer").font(.harborTiny).textCase(.uppercase).tracking(2.5).foregroundStyle(theme.accent)
                }
                Text(title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2)
                Text(failed ? "YouTube isn't installed on this Apple TV. Scan the code to watch the trailer on your phone."
                            : "Play the trailer again, open it in the YouTube app, or scan the code to watch it on your phone.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted)
                HStack(spacing: 24) {
                    Button { Task { await playHere() } } label: { Label("Play trailer", systemImage: "play.fill") }
                        .buttonStyle(HarborButtonStyle(.primary))
                    Button {
                        guard let url = URL(string: "youtube://watch/\(youtubeID)") else { return }
                        UIApplication.shared.open(url) { opened in
                            Task { @MainActor in failed = !opened }
                        }
                    } label: { Label("Open in YouTube", systemImage: "play.rectangle.fill") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
    }
}
