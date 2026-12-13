import SwiftUI

enum MusicMetrics {
    static let cover: CGFloat = 230
    static let circle: CGFloat = 200
}

/// Square (or round) artwork with a music placeholder.
struct MusicArtwork: View {
    let url: URL?
    var size: CGFloat
    var symbol = "music.note"
    var round = false

    var body: some View {
        RemoteImage(url: url, maxPixel: size * 2) { ArtPlaceholder(symbol: symbol) }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : 10, style: .continuous))
    }
}

/// A cover with a title and a line under it: albums, playlists, artists (round) and single tracks on a rail.
struct MusicCoverCard<MenuItems: View>: View {
    let title: String
    var subtitle: String? = nil
    let artwork: URL?
    var symbol = "music.note"
    var round = false
    var playing = false
    let action: () -> Void
    @ViewBuilder var menu: () -> MenuItems

    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        let size = round ? MusicMetrics.circle : MusicMetrics.cover
        VStack(alignment: round ? .center : .leading, spacing: 14) {
            Button(action: action) {
                ZStack(alignment: .bottomTrailing) {
                    RemoteImage(url: artwork, maxPixel: size * 2) { ArtPlaceholder(symbol: symbol) }
                        .frame(width: size, height: size)
                    if playing {
                        Image(systemName: "waveform")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(theme.onAccent)
                            .padding(12)
                            .background(theme.accent, in: Circle())
                            .padding(12)
                    }
                }
            }
            .buttonStyle(CardButtonStyle(radius: round ? size / 2 : nil))
            .focused($focused)
            .contextMenu { menu() }
            VStack(alignment: round ? .center : .leading, spacing: 2) {
                Text(title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                }
            }
            .frame(width: size, alignment: round ? .center : .leading)
        }
    }
}

extension MusicCoverCard where MenuItems == EmptyView {
    init(title: String, subtitle: String? = nil, artwork: URL?, symbol: String = "music.note", round: Bool = false, playing: Bool = false,
         action: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, artwork: artwork, symbol: symbol, round: round, playing: playing, action: action) { EmptyView() }
    }
}

/// Long-press actions for a song.
struct MusicTrackMenu: View {
    let track: MusicTrack
    /// Extra actions for the screen the row sits on (remove from playlist, remove from queue …).
    var remove: (title: String, action: () -> Void)? = nil

    private var player: MusicPlayer { .shared }
    private var library: MusicLibraryStore { .shared }

    var body: some View {
        Button { player.playNext([track]) } label: { Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button { player.addToQueue([track]) } label: { Label("Add to queue", systemImage: "text.append") }
        Button { library.toggleLike(track) } label: {
            Label(library.isLiked(track) ? "Remove from liked songs" : "Like", systemImage: library.isLiked(track) ? "heart.slash" : "heart")
        }
        ForEach(library.playlists.prefix(5)) { playlist in
            Button { library.add([track], toPlaylist: playlist.id) } label: { Label("Add to \(playlist.name)", systemImage: "text.badge.plus") }
        }
        Button { library.createPlaylist(named: track.album ?? track.artist, tracks: [track]) } label: {
            Label("Add to a new playlist", systemImage: "plus.rectangle.on.rectangle")
        }
        if let remove {
            Button(role: .destructive, action: remove.action) { Label(remove.title, systemImage: "minus.circle") }
        }
    }
}

/// A full-width song row for album, playlist, queue and search lists.
struct MusicTrackRow: View {
    let track: MusicTrack
    var number: Int? = nil
    var showsArtwork = true
    var isCurrent = false
    var remove: (title: String, action: () -> Void)? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) { MusicTrackRowLabel(track: track, number: number, showsArtwork: showsArtwork, isCurrent: isCurrent) }
            .buttonStyle(ListRowButtonStyle(selected: isCurrent))
            .contextMenu { MusicTrackMenu(track: track, remove: remove) }
    }
}

private struct MusicTrackRowLabel: View {
    let track: MusicTrack
    let number: Int?
    let showsArtwork: Bool
    let isCurrent: Bool
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        let secondary = focused ? theme.canvas.opacity(0.7) : theme.inkMuted
        HStack(spacing: 22) {
            if isCurrent {
                Image(systemName: "waveform").font(.system(size: 24, weight: .bold)).foregroundStyle(focused ? theme.canvas : theme.accent).frame(width: 44)
            } else if let number {
                Text("\(number)").font(.harborLabel).monospacedDigit().foregroundStyle(secondary).frame(width: 44)
            }
            if showsArtwork { MusicArtwork(url: track.artworkURL, size: 64) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(track.title).font(.harborLabel).lineLimit(1)
                    if track.explicit == true {
                        Text("E").font(.harborTiny).padding(.horizontal, 7).padding(.vertical, 1)
                            .background(secondary.opacity(0.3), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                Text(track.album.map { "\(track.artist) \u{00B7} \($0)" } ?? track.artist).font(.harborCaption).foregroundStyle(secondary).lineLimit(1)
            }
            Spacer(minLength: 16)
            if MusicLibraryStore.shared.isLiked(track) {
                Image(systemName: "heart.fill").font(.system(size: 20)).foregroundStyle(focused ? theme.canvas : theme.accent)
            }
            Text(track.durationLabel).font(.harborCaption).monospacedDigit().foregroundStyle(secondary)
        }
    }
}

/// One shelf of the Music home or an artist page: covers, circles or a rail of songs.
struct MusicShelfRow: View {
    let shelf: MusicShelf
    @Environment(\.navigate) private var navigate
    private var player: MusicPlayer { .shared }

    var body: some View {
        CardRow(title: shelf.title, subtitle: shelf.subtitle, items: shelf.items, id: \.id) { item in
            switch item {
            case .track(let track):
                MusicCoverCard(title: track.title, subtitle: track.artist, artwork: track.artworkURL,
                               playing: player.current?.sourceKey == track.sourceKey) {
                    let tracks = shelf.tracks
                    player.play(tracks, startAt: tracks.firstIndex { $0.sourceKey == track.sourceKey } ?? 0, context: shelf.title)
                } menu: {
                    MusicTrackMenu(track: track)
                }
            case .album(let album):
                MusicCoverCard(title: album.title, subtitle: [album.artist, album.year.map(String.init)].compactMap { $0 }.joined(separator: " \u{00B7} "),
                               artwork: album.artworkURL, symbol: "square.stack") { navigate(.musicAlbum(album)) }
            case .artist(let artist):
                MusicCoverCard(title: artist.name, subtitle: artist.subtitle, artwork: artist.artworkURL, symbol: "music.mic", round: true) {
                    navigate(.musicArtist(artist))
                }
            case .playlist(let playlist):
                MusicCoverCard(title: playlist.name, subtitle: playlist.subtitle ?? playlist.trackCount.map { "\($0) songs" },
                               artwork: playlist.artworkURL, symbol: "music.note.list") { navigate(.musicPlaylist(playlist)) }
            }
        }
    }
}

/// Round transport buttons on the Now Playing screen and the mini player.
struct MusicTransportButtonStyle: ButtonStyle {
    var diameter: CGFloat = 76
    var prominent = false
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        MusicTransportButtonBody(configuration: configuration, diameter: diameter, prominent: prominent, active: active)
    }
}

private struct MusicTransportButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let diameter: CGFloat
    let prominent: Bool
    let active: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme

    var body: some View {
        configuration.label
            .font(.system(size: diameter * (prominent ? 0.42 : 0.36), weight: .semibold))
            .foregroundStyle(focused ? theme.canvas : (active ? theme.accent : theme.ink))
            .frame(width: diameter, height: diameter)
            .background(focused ? theme.ink : (prominent ? theme.raised : theme.surface.opacity(0.6)), in: Circle())
            .overlay(Circle().strokeBorder(active && !focused ? theme.accent.opacity(0.6) : .clear, lineWidth: 2))
            .opacity(enabled ? 1 : 0.35)
            .scaleEffect(configuration.isPressed ? 0.94 : (focused ? 1.12 : 1))
            .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 14, y: 8)
            .animation(.spring(response: 0.26, dampingFraction: 0.8), value: focused)
    }
}
