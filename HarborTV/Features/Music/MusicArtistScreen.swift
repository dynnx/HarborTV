import SwiftUI

/// An artist: their top songs, then albums and related artists where the source has them.
struct MusicArtistScreen: View {
    let artist: MusicArtist

    @State private var top: Loadable<[MusicTrack]> = .idle
    @State private var shelves: [MusicShelf] = []
    @State private var expanded = false
    @FocusState private var focus: Entry?
    @Environment(\.theme) private var theme
    private var player: MusicPlayer { .shared }

    private enum Entry: Hashable { case play }
    private static let collapsedCount = 6

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                header
                songs
                ForEach(shelves) { shelf in MusicShelfRow(shelf: shelf) }
            }
            .padding(.top, 50)
            .padding(.bottom, 80)
        }
        .musicChrome()
        .defaultFocus($focus, .play)
        .task { await load() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 44) {
            MusicArtwork(url: artist.artworkURL ?? top.value?.first?.artworkURL, size: 280, symbol: "music.mic", round: true)
                .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
            VStack(alignment: .leading, spacing: 16) {
                Text("ARTIST \u{00B7} \(MusicSources.name(artist.connectorID).uppercased())").font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                Text(artist.name).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                if let subtitle = artist.subtitle { Text(subtitle).font(.harborLabel).foregroundStyle(theme.inkMuted) }
                HStack(spacing: 20) {
                    Button { player.play(top.value ?? [], context: artist.name) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused($focus, equals: .play)
                    Button { player.playShuffled(top.value ?? [], context: artist.name) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                }
                .disabled((top.value ?? []).isEmpty)
                .padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    @ViewBuilder
    private var songs: some View {
        switch top {
        case .idle, .loading:
            LoadingView(caption: "Loading songs").frame(height: 260)
        case .failed(let message):
            StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load songs", message: message, actionTitle: "Try again") {
                Task { await load(force: true) }
            }
        case .loaded(let tracks):
            if !tracks.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Top songs").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.bottom, 8)
                    ForEach(Array(tracks.prefix(expanded ? tracks.count : Self.collapsedCount).enumerated()), id: \.offset) { position, track in
                        MusicTrackRow(track: track, number: position + 1, isCurrent: player.current?.sourceKey == track.sourceKey) {
                            player.play(tracks, startAt: position, context: artist.name)
                        }
                    }
                    if tracks.count > Self.collapsedCount {
                        Button(expanded ? "Show fewer" : "Show all \(tracks.count) songs") { expanded.toggle() }
                            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                            .padding(.top, 10)
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
            }
        }
    }

    private func load(force: Bool = false) async {
        if !force, top.value != nil { return }
        top = .loading
        async let rows = try? MusicSources.artistShelves(artist)
        do { top = .loaded(try await MusicSources.artistTop(artist)) }
        catch { top = error is CancellationError ? .idle : .failed(error.localizedDescription) }
        shelves = await rows ?? []
    }
}
