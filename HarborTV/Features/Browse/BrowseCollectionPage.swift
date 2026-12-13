import SwiftUI

/// A TMDB collection: backdrop, overview and the parts in release order with watched ticks.
struct CollectionPageView: View {
    let tmdbID: Int
    let name: String
    @State private var collection: Loadable<TMDBCollection> = .idle
    @FocusState private var playFocused: Bool
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    init(tmdbID: Int, name: String) { self.tmdbID = tmdbID; self.name = name }

    var body: some View {
        Group {
            if !BrowseTMDB.hasKey {
                BrowseKeyRequiredView(title: name, message: "Collections come from TMDB. Add a free TMDB key in Settings to see every film in \(name).")
            } else {
                switch collection {
                case .idle, .loading:
                    LoadingView(caption: name)
                case .failed(let message):
                    StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load \(name)", message: message, actionTitle: "Try again") {
                        Task { await load() }
                    }
                case .loaded(let collection):
                    page(collection)
                }
            }
        }
        .task { if collection.value == nil { await load() } }
    }

    private func load() async {
        guard BrowseTMDB.hasKey else { return }
        collection = .loading
        do {
            collection = .loaded(try await TMDBClient.shared.collection(id: tmdbID))
        } catch {
            collection = .failed(error.localizedDescription)
        }
    }

    private func released(_ collection: TMDBCollection) -> [MediaItem] {
        collection.parts.filter { ($0.releaseDate ?? .distantFuture) <= Date() }
    }

    private func page(_ collection: TMDBCollection) -> some View {
        let parts = collection.parts
        let watched = parts.filter { BrowseLibraryActions.isWatched($0) }.count
        let next = released(collection).first { !BrowseLibraryActions.isWatched($0) }
        return ScrollView {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                ZStack(alignment: .bottomLeading) {
                    HeroBackdrop(url: collection.backdrop ?? parts.first?.backdrop)
                    VStack(alignment: .leading, spacing: 18) {
                        Text("COLLECTION").font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                        Text(collection.name).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                        Text(summary(parts: parts, watched: watched)).font(.harborLabel).foregroundStyle(theme.inkMuted)
                        if !collection.overview.isEmpty {
                            Text(collection.overview).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(4).lineSpacing(4)
                                .frame(maxWidth: 1000, alignment: .leading)
                        }
                        HStack(spacing: 20) {
                            if let next {
                                Button { navigate(.streams(next)) } label: {
                                    Label(watched == 0 ? "Start with \(next.title)" : "Continue with \(next.title)", systemImage: "play.fill").lineLimit(1)
                                }
                                .buttonStyle(HarborButtonStyle(.primary))
                                .focused($playFocused)
                            }
                            Button { parts.forEach(BrowseLibraryActions.addToLibrary) } label: { Label("Add all to library", systemImage: "bookmark") }
                                .buttonStyle(HarborButtonStyle(.secondary))
                        }
                        .padding(.top, 8)
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.bottom, 40)
                }
                .focusSection()
                CardRow(title: "In release order", items: Array(parts.enumerated()), id: \.element.id) { index, part in
                    BrowseTitleCard(item: part, subtitle: part.yearText ?? "Coming soon", badge: String(index + 1), showsTitle: true)
                }
            }
            .padding(.bottom, 80)
        }
        .ignoresSafeArea(edges: .top)
        .defaultFocus($playFocused, true)
    }

    private func summary(parts: [MediaItem], watched: Int) -> String {
        var text = "\(parts.count) \(parts.count == 1 ? "film" : "films")"
        let years = parts.compactMap(\.year)
        if let first = years.min(), let last = years.max() { text += first == last ? " · \(first)" : " · \(first)–\(last)" }
        if watched > 0 { text += " · \(watched) watched" }
        return text
    }
}
