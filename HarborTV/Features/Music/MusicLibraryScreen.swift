import SwiftUI

/// Your side of the Music room: liked songs, recents and the playlists built on this Apple TV.
struct MusicLibraryScreen: View {
    @State private var creating = false
    @State private var name = ""
    @FocusState private var focus: Entry?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    private var library: MusicLibraryStore { .shared }

    private enum Entry: Hashable { case liked }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                RoomTitle(title: "Your music", subtitle: "Kept on this Apple TV for \(AppSettings.shared.activeProfile.name)")
                    .padding(.horizontal, -Metrics.gutter)
                    .padding(.bottom, 24)
                Button { navigate(.musicLiked) } label: {
                    ListRowLabel(symbol: "heart.fill", title: "Liked songs", value: count(library.liked.count), showsChevron: true)
                }
                .buttonStyle(ListRowButtonStyle())
                .focused($focus, equals: .liked)
                Button { navigate(.musicRecents) } label: {
                    ListRowLabel(symbol: "clock.arrow.circlepath", title: "Recently played", value: count(library.recents.count), showsChevron: true)
                }
                .buttonStyle(ListRowButtonStyle())

                Text("Playlists").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.top, 30).padding(.bottom, 6)
                Button { name = ""; creating = true } label: { ListRowLabel(symbol: "plus", title: "New playlist") }
                    .buttonStyle(ListRowButtonStyle())
                ForEach(library.playlists) { playlist in
                    Button { navigate(.musicUserPlaylist(playlist.id)) } label: {
                        ListRowLabel(symbol: "music.note.list", title: playlist.name, value: count(playlist.tracks.count), showsChevron: true)
                    }
                    .buttonStyle(ListRowButtonStyle())
                    .contextMenu {
                        Button { MusicPlayer.shared.play(playlist.tracks, context: playlist.name) } label: { Label("Play", systemImage: "play.fill") }
                        Button(role: .destructive) { library.deletePlaylist(playlist.id) } label: { Label("Delete playlist", systemImage: "trash") }
                    }
                }
                if library.playlists.isEmpty {
                    Text("Hold the select button on any song to add it to a playlist.")
                        .font(.harborCaption).foregroundStyle(theme.inkSubtle).padding(.top, 10)
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 50)
            .padding(.bottom, 80)
            .frame(maxWidth: 1300, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .musicChrome()
        .defaultFocus($focus, .liked)
        .alert("New playlist", isPresented: $creating) {
            TextField("Name", text: $name)
            Button("Create") { library.createPlaylist(named: name) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func count(_ songs: Int) -> String { songs == 1 ? "1 song" : "\(songs) songs" }
}
