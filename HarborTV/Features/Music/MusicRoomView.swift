import SwiftUI
import Observation

/// Loads the home shelves, one lane per source so a slow server never holds the open catalog back.
@MainActor
@Observable
final class MusicHomeModel {
    static let shared = MusicHomeModel()

    private(set) var shelves: [MusicShelf] = []
    private(set) var loading = false
    private(set) var errors: [String] = []
    private(set) var loadedOnce = false

    @ObservationIgnored private var bySource: [String: [MusicShelf]] = [:]
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var loadedAt = Date.distantPast
    /// Servers the viewer connected come first, then the open catalog, then SoundCloud's selections.
    private static let order = ["jellyfin", "subsonic", "catalog", "soundcloud"]

    func loadIfNeeded() async {
        if loading { return }
        if loadedOnce, !shelves.isEmpty, Date().timeIntervalSince(loadedAt) < 1800 { return }
        await reload()
    }

    func reload() async {
        run += 1
        let token = run
        loading = true
        errors = []
        let sources = MusicSources.configured
        bySource = bySource.filter { entry in sources.contains { $0.id == entry.key } }
        publish()
        await withTaskGroup(of: (String, Result<[MusicShelf], Error>).self) { group in
            for source in sources {
                group.addTask {
                    do { return (source.id, .success(try await musicWithTimeout(15, source.name) { try await source.home() })) }
                    catch { return (source.id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                guard token == run else { continue }
                switch result {
                case .success(let rows): bySource[id] = rows
                case .failure(let error):
                    if !(error is CancellationError) { errors.append("\(MusicSources.name(id)): \(error.localizedDescription)") }
                }
                publish()
            }
        }
        guard token == run else { return }
        loading = false
        loadedOnce = true
        loadedAt = Date()
    }

    private func publish() {
        shelves = Self.order.flatMap { bySource[$0] ?? [] }
    }
}

/// The Music room: your recent songs and playlists, then charts, new releases and editorial shelves from every source.
struct MusicRoomView: View {
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focus: Entry?
    private var model: MusicHomeModel { .shared }
    private var library: MusicLibraryStore { .shared }
    private var player: MusicPlayer { .shared }

    private enum Entry: Hashable { case search }

    init() {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                header
                personalShelves
                ForEach(model.shelves) { shelf in MusicShelfRow(shelf: shelf) }
                if model.loading {
                    RowSkeleton(title: model.shelves.isEmpty ? "Charts" : nil, style: .landscape)
                } else if model.shelves.isEmpty {
                    StatusView(symbol: "music.note.house", title: "Music could not load",
                               message: model.errors.first ?? "Check the connection, or connect a Jellyfin or Subsonic server in Music sources.",
                               actionTitle: "Try again") { Task { await model.reload() } }
                } else if !model.errors.isEmpty {
                    Text(model.errors.joined(separator: "\n")).font(.harborCaption).foregroundStyle(theme.inkSubtle)
                        .padding(.horizontal, Metrics.gutter)
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .musicChrome()
        .defaultFocus($focus, .search)
        .task { await model.loadIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: .harborMusicSourcesChanged)) { _ in Task { await model.reload() } }
        .onReceive(NotificationCenter.default.publisher(for: .harborProfileChanged)) { _ in Task { await model.reload() } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 26) {
            RoomTitle(title: "Music", subtitle: "Charts, new releases and your own library")
            ScrollView(.horizontal) {
                HStack(spacing: 20) {
                    Button { navigate(.musicSearch) } label: { Label("Search", systemImage: "magnifyingglass") }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused($focus, equals: .search)
                    Button { navigate(.musicLiked) } label: { Label("Liked songs", systemImage: "heart.fill") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                    Button { navigate(.musicLibrary) } label: { Label("Playlists", systemImage: "music.note.list") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                    if player.isActive {
                        Button { navigate(.musicNowPlaying) } label: { Label("Now playing", systemImage: "waveform") }
                            .buttonStyle(HarborButtonStyle(.secondary))
                    }
                    Button { navigate(.musicSources) } label: { Label("Sources", systemImage: "antenna.radiowaves.left.and.right") }
                        .buttonStyle(HarborButtonStyle(.ghost))
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 16)
            }
            .scrollClipDisabled()
            .padding(.vertical, -16)
            .focusSection()
        }
    }

    @ViewBuilder
    private var personalShelves: some View {
        if !library.recents.isEmpty {
            MusicShelfRow(shelf: MusicShelf(id: "library:recents", title: "Recently played", subtitle: nil, layout: .tracks, source: "library",
                                            items: library.recents.prefix(20).map(MusicShelfItem.track)))
        }
        if !library.playlists.isEmpty {
            CardRow(title: "Your playlists", items: library.playlists, id: \.id) { playlist in
                MusicCoverCard(title: playlist.name, subtitle: "\(playlist.tracks.count) songs", artwork: playlist.tracks.first?.artworkURL,
                               symbol: "music.note.list") { navigate(.musicUserPlaylist(playlist.id)) }
            }
        }
    }
}
