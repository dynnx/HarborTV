import SwiftUI

/// A list of songs with a header: an album, a source playlist, one of your playlists, liked songs or recents.
struct MusicCollectionScreen: View {
    enum Kind {
        case album(MusicAlbum)
        case playlist(MusicPlaylist)
        case userPlaylist(String)
        case liked
        case recents
    }

    let kind: Kind

    @State private var remote: Loadable<[MusicTrack]> = .idle
    @State private var renaming = false
    @State private var newName = ""
    @FocusState private var focus: Entry?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    private var player: MusicPlayer { .shared }
    private var library: MusicLibraryStore { .shared }

    private enum Entry: Hashable { case play }

    private var tracks: [MusicTrack] {
        switch kind {
        case .album, .playlist: return remote.value ?? []
        case .userPlaylist(let id): return library.playlist(id)?.tracks ?? []
        case .liked: return library.liked
        case .recents: return library.recents
        }
    }

    private var title: String {
        switch kind {
        case .album(let album): return album.title
        case .playlist(let playlist): return playlist.name
        case .userPlaylist(let id): return library.playlist(id)?.name ?? "Playlist"
        case .liked: return "Liked songs"
        case .recents: return "Recently played"
        }
    }

    private var eyebrow: String {
        switch kind {
        case .album(let album): return "Album \u{00B7} \(MusicSources.name(album.connectorID))"
        case .playlist(let playlist): return "Playlist \u{00B7} \(MusicSources.name(playlist.connectorID))"
        case .userPlaylist: return "Your playlist"
        case .liked, .recents: return "Your library"
        }
    }

    private var facts: String {
        var parts: [String] = []
        switch kind {
        case .album(let album):
            parts.append(album.artist)
            if let year = album.year { parts.append(String(year)) }
        case .playlist(let playlist):
            if let subtitle = playlist.subtitle { parts.append(subtitle) }
        default: break
        }
        let list = tracks
        if !list.isEmpty {
            parts.append(list.count == 1 ? "1 song" : "\(list.count) songs")
            let total = list.reduce(0) { $0 + $1.durationSeconds }
            if total > 0 { parts.append(total >= 3600 ? "\(total / 3600) hr \((total % 3600) / 60) min" : "\(max(total / 60, 1)) min") }
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var artwork: URL? {
        switch kind {
        case .album(let album): return album.artworkURL
        case .playlist(let playlist): return playlist.artworkURL ?? tracks.first?.artworkURL
        default: return tracks.first?.artworkURL
        }
    }

    private var showsNumbers: Bool { if case .album = kind { return true } else { return false } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                header.padding(.bottom, 28)
                content
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 50)
            .padding(.bottom, 80)
        }
        .musicChrome()
        .defaultFocus($focus, .play)
        .task { await load() }
        .alert("Rename playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { if case .userPlaylist(let id) = kind { library.renamePlaylist(id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 44) {
            MusicArtwork(url: artwork, size: 340, symbol: showsNumbers ? "square.stack" : "music.note.list")
                .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
            VStack(alignment: .leading, spacing: 16) {
                Text(eyebrow.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                Text(title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
                if !facts.isEmpty { Text(facts).font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(1) }
                HStack(spacing: 20) {
                    Button { player.play(tracks, context: title) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused($focus, equals: .play)
                    Button { player.playShuffled(tracks, context: title) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                    Button { player.addToQueue(tracks) } label: { Label("Add to queue", systemImage: "text.append") }
                        .buttonStyle(HarborButtonStyle(.ghost))
                    extraActions
                }
                .disabled(tracks.isEmpty)
                .padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
        .focusSection()
    }

    @ViewBuilder
    private var extraActions: some View {
        switch kind {
        case .album, .playlist:
            Button { library.createPlaylist(named: title, tracks: tracks) } label: { Label("Save as playlist", systemImage: "plus") }
                .buttonStyle(HarborButtonStyle(.ghost))
        case .userPlaylist(let id):
            Button { newName = title; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                .buttonStyle(HarborButtonStyle(.ghost))
                .disabled(false)
            Button { library.deletePlaylist(id); dismiss() } label: { Label("Delete", systemImage: "trash") }
                .buttonStyle(HarborButtonStyle(.destructive))
                .disabled(false)
        case .recents:
            Button { library.clearRecents() } label: { Label("Clear", systemImage: "trash") }
                .buttonStyle(HarborButtonStyle(.ghost))
        case .liked:
            EmptyView()
        }
    }

    @ViewBuilder
    private var content: some View {
        let list = tracks
        if remote.isLoading {
            LoadingView(caption: "Loading songs").frame(height: 300)
        } else if let error = remote.error, list.isEmpty {
            StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load this list", message: error, actionTitle: "Try again") {
                Task { await load(force: true) }
            }
        } else if list.isEmpty {
            StatusView(symbol: "music.note", title: emptyTitle, message: emptyMessage)
        } else {
            ForEach(Array(list.enumerated()), id: \.offset) { position, track in
                MusicTrackRow(track: track, number: showsNumbers ? position + 1 : nil, showsArtwork: !showsNumbers,
                              isCurrent: player.current?.sourceKey == track.sourceKey, remove: removal(track)) {
                    player.play(list, startAt: position, context: title)
                }
            }
            .focusSection()
        }
    }

    private var emptyTitle: String {
        switch kind {
        case .liked: return "No liked songs yet"
        case .recents: return "Nothing played yet"
        case .userPlaylist: return "This playlist is empty"
        default: return "No songs here"
        }
    }

    private var emptyMessage: String? {
        switch kind {
        case .liked: return "Hold the select button on any song and choose Like."
        case .userPlaylist: return "Hold the select button on any song to add it here."
        default: return nil
        }
    }

    private func removal(_ track: MusicTrack) -> (title: String, action: () -> Void)? {
        switch kind {
        case .userPlaylist(let id): return ("Remove from this playlist", { library.remove(track, fromPlaylist: id) })
        case .recents: return ("Remove from recents", { library.removeRecent(track) })
        default: return nil
        }
    }

    private func load(force: Bool = false) async {
        if !force, remote.value != nil { return }
        switch kind {
        case .album(let album):
            remote = .loading
            do { remote = .loaded(try await MusicSources.albumTracks(album)) } catch { fail(error) }
        case .playlist(let playlist):
            remote = .loading
            do { remote = .loaded(try await MusicSources.playlistTracks(playlist)) } catch { fail(error) }
        default: break
        }
    }

    private func fail(_ error: Error) {
        if error is CancellationError { remote = .idle } else { remote = .failed(error.localizedDescription) }
    }
}
