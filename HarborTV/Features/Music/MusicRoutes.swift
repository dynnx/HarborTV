import SwiftUI

/// The Music room's pushed screens.
extension Route {
    static func musicAlbum(_ album: MusicAlbum) -> Route {
        Route(id: "music:album:\(album.connectorID):\(album.id)") { MusicCollectionScreen(kind: .album(album)) }
    }
    static func musicPlaylist(_ playlist: MusicPlaylist) -> Route {
        Route(id: "music:playlist:\(playlist.connectorID):\(playlist.id)") { MusicCollectionScreen(kind: .playlist(playlist)) }
    }
    static func musicUserPlaylist(_ id: String) -> Route {
        Route(id: "music:user-playlist:\(id)") { MusicCollectionScreen(kind: .userPlaylist(id)) }
    }
    static var musicLiked: Route { Route(id: "music:liked") { MusicCollectionScreen(kind: .liked) } }
    static var musicRecents: Route { Route(id: "music:recents") { MusicCollectionScreen(kind: .recents) } }
    static func musicArtist(_ artist: MusicArtist) -> Route {
        Route(id: "music:artist:\(artist.connectorID):\(artist.id)") { MusicArtistScreen(artist: artist) }
    }
    static var musicSearch: Route { Route(id: "music:search") { MusicSearchScreen() } }
    static var musicLibrary: Route { Route(id: "music:library") { MusicLibraryScreen() } }
    static var musicNowPlaying: Route { Route(id: "music:now-playing") { MusicNowPlayingView() } }
    static var musicSources: Route { Route(id: "music:sources") { MusicSourcesScreen() } }

    static func music(_ item: MusicShelfItem) -> Route? {
        switch item {
        case .album(let album): return .musicAlbum(album)
        case .artist(let artist): return .musicArtist(artist)
        case .playlist(let playlist): return .musicPlaylist(playlist)
        case .track: return nil
        }
    }
}
