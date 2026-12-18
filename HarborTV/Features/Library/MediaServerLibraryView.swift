import SwiftUI

/// One library of a media server: what was added lately and every movie or show, paged as the grid scrolls.
struct MediaServerLibraryView: View {
    let connection: MediaServerConnection
    let library: MediaServerLibrary

    @State private var kind: MediaServerEntry.Kind
    @State private var entries: [MediaServerEntry] = []
    @State private var total: Int?
    @State private var recent: [MediaServerEntry] = []
    @State private var loading = false
    @State private var finished = false
    @State private var failure: String?
    @State private var generation = 0
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    static let pageSize = 60

    init(connection: MediaServerConnection, library: MediaServerLibrary) {
        self.connection = connection
        self.library = library
        _kind = State(initialValue: library.kind == .series ? .series : .movie)
    }

    private var subtitle: String {
        var parts = [connection.provider.displayName, connection.name]
        if let total { parts.append(total == 1 ? "1 title" : "\(total) titles") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                RoomTitle(title: library.name, subtitle: subtitle)
                if library.kind == .mixed {
                    HStack(spacing: 16) {
                        if Studio.on {
                            StudioSegments(options: [(.movie, "Movies"), (.series, "Shows")],
                                           selection: Binding(get: { kind }, set: { switchKind($0) }))
                            Spacer(minLength: 0)
                        } else {
                            Chip(title: "Movies", symbol: "film", selected: kind == .movie) { switchKind(.movie) }
                            Chip(title: "Shows", symbol: "tv", selected: kind == .series) { switchKind(.series) }
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
                if !recent.isEmpty {
                    CardRow(title: "Recently added", items: recent, id: \.id) { entry in
                        MediaServerEntryCard(entry: entry, connection: connection)
                    }
                }
                grid
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task {
            if recent.isEmpty { recent = (try? await MediaServerStore.shared.recentlyAdded(on: connection, library: library, limit: 24)) ?? [] }
            if entries.isEmpty { await loadMore() }
        }
    }

    @ViewBuilder
    private var grid: some View {
        if entries.isEmpty, let failure {
            StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load \(library.name)", message: failure, actionTitle: "Try again") {
                Task { await loadMore() }
            }
        } else if entries.isEmpty, finished {
            StatusView(symbol: "tray", title: "Nothing here yet", message: "\(connection.name) lists no \(kind == .series ? "shows" : "movies") in this library.")
        } else if entries.isEmpty {
            RowSkeleton(title: kind == .series ? "All shows" : "All movies")
        } else {
            VStack(alignment: .leading, spacing: 24) {
                RowHeader(title: kind == .series ? "All shows" : "All movies", subtitle: "A to Z")
                let width = Metrics.posterSize.width
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: Metrics.cardSpacing, alignment: .top)],
                          alignment: .leading, spacing: 48) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        MediaServerEntryCard(entry: entry, connection: connection)
                            .onAppear { if index >= entries.count - 12 { Task { await loadMore() } } }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
                if loading { ProgressView().frame(maxWidth: .infinity).padding(30) }
            }
        }
    }

    private func switchKind(_ next: MediaServerEntry.Kind) {
        guard next != kind else { return }
        kind = next
        generation += 1
        entries = []; total = nil; finished = false; failure = nil; loading = false
        Task { await loadMore() }
    }

    private func loadMore() async {
        guard !loading, !finished else { return }
        loading = true
        failure = nil
        let token = generation
        do {
            let page = try await MediaServerStore.shared.items(on: connection, library: library, kind: kind, start: entries.count, limit: Self.pageSize)
            guard token == generation else { return }
            let known = Set(entries.map(\.id))
            let fresh = page.entries.filter { !known.contains($0.id) }
            entries.append(contentsOf: fresh)
            total = max(page.total, entries.count)
            if fresh.isEmpty || entries.count >= page.total { finished = true }
        } catch {
            guard token == generation else { return }
            failure = error.localizedDescription
            if !entries.isEmpty { finished = true }
        }
        loading = false
    }
}
