import SwiftUI

struct DetailFactRow: Identifiable, Hashable {
    let label: String
    let value: String
    var id: String { label }
}

/// The fact panel of a title: who made it, when, where, how long, what it cost and what it won.
enum DetailFacts {
    static func rows(for detail: TitleDetail, seasons: Int) -> [DetailFactRow] {
        var rows: [DetailFactRow] = []
        func push(_ label: String, _ value: String?) {
            if let value = value?.nilIfEmpty { rows.append(DetailFactRow(label: label, value: value)) }
        }
        let item = detail.item
        let isShow = detail.isEpisodic

        push("Directed by", DetailFormat.names(detail.directors))
        push("Created by", DetailFormat.names(detail.creators))
        push("Written by", DetailFormat.names(detail.writers))
        push("Status", detail.status)
        if isShow {
            push("First aired", item.releaseDate.map(DetailFormat.date))
            push("Last aired", detail.lastEpisode.flatMap { airing($0) })
            push("Next episode", detail.nextEpisode.flatMap { airing($0) })
            if detail.numberOfEpisodes > 0 {
                let seasonText = seasons > 0 ? "\(seasons) season\(seasons == 1 ? "" : "s") · " : ""
                push("Length", "\(seasonText)\(detail.numberOfEpisodes) episodes")
            }
        } else {
            push("Released", item.releaseDate.map(DetailFormat.date) ?? item.yearText)
            for release in detail.releases.filter({ $0.date > Date() }).prefix(2) {
                push(release.kind == .cinema ? "In cinemas" : "Digital release", DetailFormat.date(release.date))
            }
            push("Runtime", item.runtimeMinutes.flatMap { $0 > 0 ? FactsLine.runtime($0) : nil })
        }
        push("Network", detail.networks.prefix(2).map(\.name).joined(separator: ", "))
        push("Studio", detail.studios.prefix(2).map(\.name).joined(separator: ", "))
        push("Country", detail.countries.prefix(2).map(DetailFormat.country).joined(separator: ", "))
        if !detail.spokenLanguages.isEmpty {
            push("Language", detail.spokenLanguages.prefix(2).joined(separator: ", "))
        } else {
            push("Language", detail.originalLanguage.map(DetailFormat.language))
        }
        if detail.spokenLanguages.isEmpty == false, let original = detail.originalLanguage {
            push("Original language", DetailFormat.language(original))
        }
        push("Genres", item.genres.prefix(4).joined(separator: ", "))
        if let original = detail.originalTitle, original != item.title { push("Original title", original) }
        push("Budget", DetailFormat.money(detail.budget))
        push("Box office", DetailFormat.money(detail.revenue))
        if let imdb = detail.ratings.imdb {
            let votes = detail.ratings.imdbVotes.flatMap { $0 > 0 ? " · \(DetailFormat.votes($0)) votes" : nil } ?? ""
            push("IMDb rating", String(format: "%.1f", imdb) + votes)
        }
        if !detail.awards.isEmpty {
            push("Awards", detail.awards.prefix(4).map(\.label).joined(separator: ", "))
        } else if let wins = detail.totalWins, let nominations = detail.totalNominations, wins + nominations > 0 {
            push("Awards", "\(wins) win\(wins == 1 ? "" : "s") · \(nominations) nomination\(nominations == 1 ? "" : "s")")
        }
        push("Keywords", detail.keywords.prefix(5).map(\.name).joined(separator: ", "))
        return rows
    }

    /// "S2 · E5 · The Return · Mar 4, 2025"
    static func airing(_ episode: TitleDetail.AiringEpisode) -> String? {
        var parts = ["S\(episode.season) · E\(episode.number)"]
        if let name = episode.name?.nilIfEmpty { parts.append(name) }
        if let date = episode.airDate { parts.append(DetailFormat.date(date)) }
        return parts.joined(separator: " · ")
    }
}

/// The "Details" row: one focusable tile that previews the first facts and opens the full panel.
/// (A grid of plain text at the bottom of a page cannot be reached with a remote.)
struct TitleDetailFactsTile: View {
    let rows: [DetailFactRow]
    let action: () -> Void
    @Environment(\.theme) private var theme

    private static let preview = 4

    var body: some View {
        let shown = Array(rows.prefix(Self.preview))
        let rest = rows.count - shown.count
        VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: "Details")
            Button(action: action) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(shown) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 28) {
                            Text(row.label.uppercased()).font(.harborTiny).tracking(1.5).foregroundStyle(theme.inkSubtle)
                                .frame(width: 230, alignment: .leading)
                            Text(row.value).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    Label(rest > 0 ? "\(rest) more details" : "All details", systemImage: "info.circle")
                        .font(.harborCaption).foregroundStyle(theme.inkMuted).padding(.top, 4)
                }
                .padding(30)
                .frame(width: 1000, alignment: .leading)
                .background(theme.surface)
            }
            .buttonStyle(CardButtonStyle(focusScale: 1.03))
            .padding(.horizontal, Metrics.gutter)
        }
        .focusSection()
    }
}
