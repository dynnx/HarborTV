import SwiftUI

/// Every episode's IMDb rating as a grid: a row for each season, a square for each episode.
struct DetailRatingGrid: View {
    let model: TitleDetailModel
    let open: (Episode) -> Void

    @FocusState private var focused: String?
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    private struct Season: Identifiable {
        var id: Int
        var cells: [Cell]
        var average: Double
    }
    private struct Cell: Identifiable {
        var season: Int
        var number: Int
        var rating: Double
        var id: String { "\(season):\(number)" }
    }

    private var seasons: [Season] {
        let cells = model.episodeRatings.compactMap { key, rating -> Cell? in
            let parts = key.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 && parts[0] > 0 ? Cell(season: parts[0], number: parts[1], rating: rating) : nil
        }
        return Dictionary(grouping: cells, by: \.season).map { season, cells in
            Season(id: season, cells: cells.sorted { $0.number < $1.number }, average: cells.reduce(0) { $0 + $1.rating } / Double(cells.count))
        }.sorted { $0.id < $1.id }
    }

    var body: some View {
        let seasons = seasons
        let episodes = Dictionary(model.allEpisodes.map { ("\($0.season):\($0.number)", $0) }, uniquingKeysWith: { first, _ in first })
        DetailSheetPanel(width: 1640) {
            VStack(alignment: .leading, spacing: 24) {
                DetailSheetHeader(title: model.item.title, about: "Episode ratings on IMDb")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(seasons) { season in
                            HStack(alignment: .top, spacing: 24) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Season \(season.id)").font(.harborLabel).foregroundStyle(theme.ink)
                                    Text("\(season.average.formatted(.number.precision(.fractionLength(1)))) average").font(.harborTiny).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
                                }
                                .frame(width: 170, height: Self.side, alignment: .leading)
                                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.side), spacing: Self.gap), count: 15), alignment: .leading, spacing: Self.gap) {
                                    ForEach(season.cells) { cell in
                                        Button { if let episode = episodes[cell.id] { open(episode) } } label: { EmptyView() }
                                            .buttonStyle(RatingSquareStyle(rating: cell.rating))
                                            .focused($focused, equals: cell.id)
                                            .accessibilityLabel("Season \(cell.season), episode \(cell.number), rated \(cell.rating.formatted())")
                                    }
                                }
                            }
                            .focusSection()
                        }
                    }
                    .padding(Studio.on ? 20 : 12)
                }
                .frame(maxHeight: 560)
                HStack(spacing: 30) {
                    Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary))
                    caption(episodes)
                }
            }
        }
        .defaultFocus($focused, seasons.first?.cells.first?.id)
    }

    // Smaller in Studio, so the ring around a square stays clear of its neighbours.
    fileprivate static var side: CGFloat { Studio.on ? 72 : 76 }
    private static var gap: CGFloat { Studio.on ? 14 : 10 }

    private func caption(_ episodes: [String: Episode]) -> some View {
        let parts = (focused ?? "").split(separator: ":")
        return Group {
            if parts.count == 2 {
                let title = focused.flatMap { episodes[$0]?.title }.map { "  \($0)" } ?? ""
                Text("S\(parts[0]) · E\(parts[1])\(title)")
            } else {
                Text("Select an episode to see more about it.")
            }
        }
        .font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(1)
    }
}

/// A square colored by its rating, from red through yellow to green. The number is always there, so the color is never the only sign.
private struct RatingSquareStyle: ButtonStyle {
    let rating: Double

    func makeBody(configuration: Configuration) -> some View { Square(rating: rating, pressed: configuration.isPressed) }

    private struct Square: View {
        let rating: Double
        let pressed: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            // Most episodes sit between 6 and 9.5, so that is where the colors change.
            let place = min(1, max(0, (rating - 6) / 3.5))
            let square = Text(rating.formatted(.number.precision(.fractionLength(1))))
                .font(.system(size: 24, weight: .semibold, design: Studio.on ? .default : .rounded))
                .foregroundStyle(.black.opacity(0.85))
                .frame(width: DetailRatingGrid.side, height: DetailRatingGrid.side)
                .background(Color(oklch: 0.70 + 0.08 * place, 0.15, 25 + 125 * place), in: RoundedRectangle(cornerRadius: Studio.on ? 12 : 14, style: .continuous))
            if Studio.on {
                square.studioFocus(focused, pressed: pressed, radius: 12)
            } else {
                square
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(focused ? theme.ink : .clear, lineWidth: 5))
                    .scaleEffect(pressed ? 1 : focused ? 1.12 : 1)
                    .animation(.easeOut(duration: 0.15), value: focused)
            }
        }
    }
}
