import SwiftUI

/// Search across every extension of the viewer's servers (results stream in per extension) and the MangaUpdates catalogue.
struct MangaSearchView: View {
    @State private var query = ""
    @State private var results: [MangaSummary] = []
    @State private var catalogue: [MangaSummary] = []
    @State private var searching = false
    @State private var failure: String?
    @State private var searched = ""
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var hasSource: Bool { MangaCatalog.hasSource }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                RoomTitle(title: "Search manga", subtitle: hasSource ? "Every extension on your servers, plus the MangaUpdates catalogue" : "The MangaUpdates catalogue")
                TextField("Title", text: $query)
                    .font(.harborBody)
                    .padding(.horizontal, Metrics.gutter)
                    .onSubmit { searched = "" }
                content
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task(id: query) {
            // Wait for a pause in typing before fanning out to every extension.
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            await run()
        }
    }

    @ViewBuilder
    private var content: some View {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            StatusView(symbol: "magnifyingglass", title: "Find a manga", message: "Type a title. Results arrive extension by extension.")
        } else {
            if hasSource {
                if !results.isEmpty {
                    VStack(alignment: .leading, spacing: 24) {
                        RowHeader(title: "On your sources", subtitle: searching ? "Searching…" : "\(results.count) found")
                        MangaGrid(items: results) { navigate(.mangaTitle($0)) }
                    }
                } else if searching {
                    RowSkeleton(title: "On your sources")
                } else if let failure {
                    StatusView(symbol: "exclamationmark.triangle", title: "Search failed", message: failure, actionTitle: "Try again") {
                        searched = ""
                        Task { await run() }
                    }
                } else if searched == trimmed {
                    StatusView(symbol: "tray", title: "Nothing on your sources", message: "No extension returned \u{201C}\(trimmed)\u{201D}.")
                }
            }
            if !catalogue.isEmpty {
                MangaRail(title: "Catalogue", subtitle: hasSource ? "MangaUpdates · opens the matching copy on your sources" : "MangaUpdates · add a source to read", items: catalogue)
            }
        }
    }

    private func run() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q != searched else { return }
        searched = q
        results = []
        catalogue = []
        failure = nil
        guard !q.isEmpty else { searching = false; return }
        searching = true
        async let catalogueHits = MangaUpdatesClient.search(q)
        if hasSource {
            let collector = MangaChunkCollector()
            do {
                try await MangaCatalog.search(q) { chunk in
                    await collector.add(chunk)
                    let all = await collector.items
                    await MainActor.run { if searched == q { results = Self.ranked(all, q) } }
                }
            } catch is CancellationError {
            } catch {
                if results.isEmpty { failure = error.localizedDescription }
            }
        }
        let hits = await catalogueHits
        guard !Task.isCancelled, searched == q else { return }
        catalogue = hits.map(\.summary)
        searching = false
    }

    /// Exact and prefix title matches first, otherwise arrival order.
    private static func ranked(_ items: [MangaSummary], _ query: String) -> [MangaSummary] {
        let key = MangaText.key(query)
        func score(_ manga: MangaSummary) -> Int {
            let title = MangaText.key(manga.title)
            if title == key { return 0 }
            if title.hasPrefix(key) { return 1 }
            return title.contains(key) ? 2 : 3
        }
        return items.enumerated().sorted { a, b in
            let (sa, sb) = (score(a.element), score(b.element))
            return sa == sb ? a.offset < b.offset : sa < sb
        }.map(\.element)
    }
}
