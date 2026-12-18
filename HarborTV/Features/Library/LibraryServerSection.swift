import SwiftUI

/// A media server's section of My Library: what is in progress, what was added, and a tile per library.
struct LibraryServerSection: View {
    let model: LibraryRoomModel
    let connection: MediaServerConnection

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var searching: Bool { !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        Group {
            if searching { searchResults } else { shelf }
        }
        .task(id: "\(connection.id)|\(model.query)") {
            guard searching else { model.serverSearch = .idle; return }
            // Wait for a pause in typing before asking the server.
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await model.searchServer(connection.id) }
        }
    }

    @ViewBuilder
    private var shelf: some View {
        switch model.shelves[connection.id] ?? .idle {
        case .idle, .loading:
            RowSkeleton(title: "Recently added")
            RowSkeleton(title: "Libraries", style: .landscape).libraryRowGap()
        case .failed(let message):
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't reach \(connection.name)", message: message, actionTitle: "Try again") {
                Task { await model.load(.server(connection.id), force: true) }
            }
            Button { navigate(.settings("integrations")) } label: { Label("Server settings", systemImage: "gearshape") }
                .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                .frame(maxWidth: .infinity)
        case .loaded(let shelf):
            if shelf.libraries.isEmpty, shelf.recent.isEmpty, shelf.resume.isEmpty {
                StatusView(symbol: "tray", title: "\(connection.name) has nothing to show",
                           message: "No movie or show library is enabled for this server. Choose its libraries in Settings.",
                           actionTitle: "Server settings") { navigate(.settings("integrations")) }
            } else {
                if !shelf.resume.isEmpty {
                    CardRow(title: "Continue watching", subtitle: connection.provider.displayName, items: shelf.resume, id: \.id) { entry in
                        MediaServerEntryCard(entry: entry, connection: connection, landscape: true)
                    }
                }
                if !shelf.recent.isEmpty {
                    CardRow(title: "Recently added", items: shelf.recent, id: \.id) { entry in
                        MediaServerEntryCard(entry: entry, connection: connection)
                    }
                    .libraryRowGap(!shelf.resume.isEmpty)
                }
                if !shelf.libraries.isEmpty {
                    CardRow(title: "Libraries", subtitle: "Everything on \(connection.name)", items: shelf.libraries, id: \.id) { library in
                        TileCard(title: library.name, subtitle: Self.kindLabel(library.kind), symbol: Self.symbol(library.kind)) {
                            navigate(.mediaServerLibrary(library, on: connection))
                        }
                    }
                    .libraryRowGap(!shelf.resume.isEmpty || !shelf.recent.isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        switch model.serverSearch {
        case .idle, .loading:
            RowSkeleton(title: "On \(connection.name)")
        case .failed(let message):
            StatusView(symbol: "exclamationmark.triangle", title: "Search failed", message: message, actionTitle: "Try again") {
                Task { await model.searchServer(connection.id) }
            }
        case .loaded(let found):
            if found.isEmpty {
                StatusView(symbol: "magnifyingglass", title: "Nothing found", message: "\(connection.name) has no match for \u{201C}\(model.query)\u{201D}.",
                           actionTitle: "Clear search") { model.query = "" }
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    RowHeader(title: "On \(connection.name)", subtitle: found.count == 1 ? "1 result" : "\(found.count) results")
                    let width = Metrics.posterSize.width
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: Metrics.cardSpacing, alignment: .top)],
                              alignment: .leading, spacing: 48) {
                        ForEach(found) { entry in MediaServerEntryCard(entry: entry, connection: connection) }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
            }
        }
    }

    private static func kindLabel(_ kind: MediaServerLibrary.Kind) -> String {
        switch kind {
        case .movie: return "Movies"
        case .series: return "Shows"
        case .mixed: return "Movies and shows"
        }
    }

    private static func symbol(_ kind: MediaServerLibrary.Kind) -> String {
        switch kind {
        case .movie: return "film"
        case .series: return "tv"
        case .mixed: return "square.stack"
        }
    }
}
