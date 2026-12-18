import SwiftUI

/// Award winners: pick an award and a year, then browse each category's winners. Selecting one opens its page.
struct AnimeAwardsScreen: View {
    @State private var source: AnimeAwardSource
    @State private var year: Int?
    @State private var posters: [String: URL] = [:]
    @State private var resolving: String?
    @State private var notFound: String?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init(source: AnimeAwardSource = .crunchyroll) {
        _source = State(initialValue: source)
    }

    private struct Winner: Identifiable {
        var year: Int
        var title: String
        var category: String
        var id: String { "\(category)|\(year)|\(title)" }
    }

    private struct CategoryRow: Identifiable {
        var category: AnimeAwardCategory
        var winners: [Winner]
        var id: String { category.key }
    }

    var body: some View {
        let data = AnimeAwards.categories(source)
        let rows = rows(data.categories)
        let total = data.categories.reduce(0) { $0 + $1.winners.count }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                if Studio.on {
                    VStack(alignment: .leading, spacing: 30) {
                        header(total: total, categories: data.categories.count, years: data.years)
                        sourceTabs
                        if !data.years.isEmpty { yearChips(data.years) }
                    }
                } else {
                    header(total: total, categories: data.categories.count, years: data.years)
                    sourceChips
                    if !data.years.isEmpty { yearChips(data.years) }
                }
                if rows.isEmpty {
                    StatusView(symbol: "trophy", title: data.categories.isEmpty ? "No winners recorded for this award yet" : "No winners match this year")
                } else {
                    ForEach(rows) { row in
                        CardRow(title: row.category.name,
                                subtitle: row.category.isTopPrize ? "Top prize\(Studio.on ? ", " : " · ")\(row.winners.count)" : "\(row.winners.count)",
                                items: row.winners, id: \.id) { winner in
                            if Studio.on {
                                StudioPosterCard(title: winner.title, detail: String(winner.year), image: posters[AnimeText.awardFranchiseKey(winner.title)],
                                                 badge: resolving == winner.id ? "Opening…" : nil) { open(winner) }
                            } else {
                                TileCard(title: winner.title, subtitle: resolving == winner.id ? "Opening…" : String(winner.year),
                                         symbol: posters[AnimeText.awardFranchiseKey(winner.title)] == nil ? "trophy.fill" : nil,
                                         image: posters[AnimeText.awardFranchiseKey(winner.title)],
                                         tint: row.category.isTopPrize ? theme.accent.opacity(0.55) : nil,
                                         size: CGSize(width: 340, height: 200)) {
                                    open(winner)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task(id: source) { await loadPosters() }
        .alert("Couldn't find that title", isPresented: Binding(get: { notFound != nil && !Studio.on }, set: { if !$0 { notFound = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("\(notFound ?? "") isn't listed on MyAnimeList or Kitsu.")
        }
        .fullScreenCover(isPresented: Binding(get: { notFound != nil && Studio.on }, set: { if !$0 { notFound = nil } })) {
            StudioDialog(title: "Couldn't find that title", message: "\(notFound ?? "") isn't listed on MyAnimeList or Kitsu.") {
                Button("OK") { notFound = nil }.buttonStyle(.studio(.primary))
            }
            .environment(\.theme, theme)
            .presentationBackground(.clear)
        }
    }

    private func rows(_ categories: [AnimeAwardCategory]) -> [CategoryRow] {
        categories.compactMap { category in
            let winners = category.winners.filter { year == nil || $0.year == year }
                .map { Winner(year: $0.year, title: $0.title, category: category.key) }
            return winners.isEmpty ? nil : CategoryRow(category: category, winners: winners)
        }
    }

    @ViewBuilder
    private func header(total: Int, categories: Int, years: [Int]) -> some View {
        let facts = ["\(total) recorded winners", categories == 1 ? "1 category" : "\(categories) categories",
                     years.count > 1 ? "\(years[years.count - 1]) – \(years[0])" : years.first.map(String.init)].compactMap { $0 }
        if Studio.on {
            StudioPageHeader(title: source.name, subtitle: facts.joined(separator: ", "))
        } else {
            classicHeader(facts)
        }
    }

    private func classicHeader(_ facts: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Anime award", systemImage: "trophy.fill")
                .font(.harborTiny).textCase(.uppercase).tracking(2.5).foregroundStyle(theme.accent)
            Text(source.name).font(.harborTitle).foregroundStyle(theme.ink)
            Text(facts.joined(separator: " · "))
                .font(.harborBody).foregroundStyle(theme.inkMuted)
        }
        .padding(.horizontal, Metrics.gutter)
    }

    private var sourceTabs: some View {
        StudioTabs(options: AnimeAwardSource.allCases.sorted { $0.prestige > $1.prestige }.map { ($0, $0.name) },
                   selection: Binding(get: { source }, set: { source = $0; year = nil }))
    }

    private var sourceChips: some View {
        chipRow {
            ForEach(AnimeAwardSource.allCases.sorted { $0.prestige > $1.prestige }, id: \.self) { candidate in
                Chip(title: candidate.name, selected: candidate == source) {
                    source = candidate
                    year = nil
                }
            }
        }
    }

    private func yearChips(_ years: [Int]) -> some View {
        chipRow {
            Chip(title: "All years", selected: year == nil) { year = nil }
            ForEach(years, id: \.self) { candidate in
                Chip(title: String(candidate), selected: year == candidate) { year = year == candidate ? nil : candidate }
            }
        }
    }

    private func chipRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) { content() }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }

    /// Posters for winners that are already resolved (bundled ids hydrate from Kitsu a few at a time).
    private func loadPosters() async {
        let winners = await AnimeAwards.winners(source: source)
        var known = posters
        for winner in winners {
            if let poster = winner.item.poster { known[AnimeText.awardFranchiseKey(winner.win.title)] = poster }
        }
        posters = known
        let missing = winners.filter { $0.item.poster == nil && $0.item.kitsuID != nil && known[AnimeText.awardFranchiseKey($0.win.title)] == nil }.prefix(48)
        for chunk in stride(from: 0, to: missing.count, by: 6).map({ Array(missing.dropFirst($0).prefix(6)) }) {
            let found = await withTaskGroup(of: (String, URL?).self) { group -> [String: URL] in
                for winner in chunk {
                    group.addTask { (AnimeText.awardFranchiseKey(winner.win.title), await KitsuClient.anime(winner.item.kitsuID ?? 0)?.mediaItem.poster) }
                }
                var out: [String: URL] = [:]
                for await (key, url) in group { if let url { out[key] = url } }
                return out
            }
            if Task.isCancelled { return }
            posters.merge(found) { _, new in new }
        }
    }

    /// A winner is a title string: use Harbor's bundled id when there is one, else the closest search hit.
    private func open(_ winner: Winner) {
        if let id = AnimeAwards.bundledID(for: winner.title) {
            navigate(.detail(MediaItem(id: id, type: .anime, title: winner.title, poster: posters[AnimeText.awardFranchiseKey(winner.title)])))
            return
        }
        guard resolving == nil else { return }
        resolving = winner.id
        Task {
            let key = AnimeText.awardFranchiseKey(winner.title)
            let hits = await AnimeCatalog.search(winner.title, limit: 10)
            resolving = nil
            if let hit = hits.first(where: { AnimeText.awardFranchiseKey($0.title) == key }) ?? hits.first {
                navigate(.detail(hit))
            } else {
                notFound = winner.title
            }
        }
    }
}
