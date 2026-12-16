import SwiftUI

/// The page of a movie, a series or an addon-native title. Renders at once from the card's data and fills in as
/// metadata arrives. Owner of `Destinations.detail` (anime ids are routed to the anime page by the app).
struct TitleDetailView: View {
    @State private var model: TitleDetailModel
    @State private var sheet: DetailSheet?
    @State private var afterDismiss: (() -> Void)?
    @State private var playWhenReady = false
    @State private var playbackFailure: String?

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init(item: MediaItem) {
        _model = State(initialValue: TitleDetailModel(item: item))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                TitleDetailHero(model: model, playPending: playWhenReady, onPlay: play, present: { sheet = $0 })
                if let note = model.note { TitleDetailNoteRow(note: note) }
                if model.isEpisodic {
                    TitleDetailEpisodesSection(model: model, onPlay: play(episode:), present: { sheet = $0 })
                }
                if let detail = model.detail {
                    rows(detail)
                } else {
                    RowSkeleton(title: "Cast")
                }
            }
            .padding(.bottom, 90)
        }
        .ignoresSafeArea(edges: .top)
        .task { model.appear() }
        .onReceive(NotificationCenter.default.publisher(for: .harborLibraryChanged)) { _ in model.libraryChanged() }
        .onChange(of: model.episodesSettled) { _, settled in
            if settled, playWhenReady {
                playWhenReady = false
                play()
            }
        }
        .fullScreenCover(item: $sheet, onDismiss: runAfterDismiss) { sheet in
            cover(sheet)
                .environment(\.theme, theme)
                .presentationBackground(.clear)
        }
        .alert("Couldn't start playback", isPresented: Binding(get: { playbackFailure != nil }, set: { if !$0 { playbackFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(playbackFailure ?? "")
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func rows(_ detail: TitleDetail) -> some View {
        let guide = model.item.imdbID?.hasPrefix("tt") == true
        let reviews = model.item.imdbID != nil && !ParentalGate.isActive, grid = model.ratedEpisodeCount > 3
        if reviews || grid || guide {
            HStack(spacing: 18) {
                if grid { Button { sheet = .ratingGrid } label: { Label("Episode ratings", systemImage: "square.grid.3x3.fill") } }
                if reviews { Button { sheet = .reviews } label: { Label("Reviews", systemImage: "text.quote") } }
                if guide { Button { sheet = .parentsGuide } label: { Label("Parents' guide", systemImage: "figure.and.child.holdinghands") } }
            }
            .buttonStyle(HarborButtonStyle(.secondary))
            .padding(.horizontal, Metrics.gutter)
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
        }
        let providers = detail.watchProviders.filter { $0.link != nil || StreamingServiceCatalog.service(forProviderID: $0.id) != nil }
        if !providers.isEmpty {
            TitleDetailWatchOnRow(title: model.item.title, providers: providers, present: { sheet = $0 })
        }
        if !model.serverCopies.isEmpty {
            TitleDetailServerRow(copies: model.serverCopies, episode: model.serverCopiesEpisode) { copy in
                play(copy, episode: model.serverCopiesEpisode)
            }
        }
        let cast = TitleDetailPeopleRow.unique(detail.cast)
        if !cast.isEmpty { TitleDetailPeopleRow(title: "Cast", people: cast) }
        let crew = TitleDetailPeopleRow.crew(of: detail)
        if !crew.isEmpty { TitleDetailPeopleRow(title: "Crew", people: crew) }
        let videos = detail.trailers + detail.extraVideos
        if !videos.isEmpty { TitleDetailVideosRow(videos: Array(videos.prefix(24)), present: { sheet = $0 }) }
        if let collection = detail.collection, !model.collectionParts.isEmpty {
            TitleDetailCollectionRow(collection: collection, parts: model.collectionParts, currentID: model.item.id)
        }
        if !model.recommendations.isEmpty { MediaRow(title: "More like this", items: model.recommendations) }
        if !model.similar.isEmpty { MediaRow(title: "You might also like", items: model.similar) }
        let facts = DetailFacts.rows(for: detail, seasons: model.seasons.filter { !$0.isSpecials }.count)
        if !facts.isEmpty { TitleDetailFactsTile(rows: facts) { sheet = .facts } }
        if !detail.gallery.backdrops.isEmpty {
            TitleDetailGalleryRow(title: "Backdrops", urls: detail.gallery.backdrops, shape: .wide, present: { sheet = $0 })
        }
        if !detail.gallery.posters.isEmpty {
            TitleDetailGalleryRow(title: "Posters", urls: detail.gallery.posters, shape: .tall, present: { sheet = $0 })
        }
        if !detail.gallery.logos.isEmpty {
            TitleDetailGalleryRow(title: "Logos", urls: detail.gallery.logos, shape: .logo, present: { sheet = $0 })
        }
    }

    // MARK: Overlays

    @ViewBuilder
    private func cover(_ sheet: DetailSheet) -> some View {
        switch sheet {
        case .text(let title, let subtitle, let body):
            DetailTextSheet(title: title, subtitle: subtitle, text: body)
        case .trailer(let trailer):
            DetailTrailerSheet(trailer: trailer, titleName: model.item.title)
        case .link(let title, let message, let url):
            DetailLinkSheet(title: title, message: message, url: url)
        case .episode(let episode):
            TitleDetailEpisodeSheet(model: model, episode: episode, leave: leave, onPlay: play(episode:),
                                    onPlayCopy: { copy, episode in play(copy, episode: episode) },
                                    onRate: { self.sheet = .rate($0) })
        case .rate(let episode):
            DetailRateSheet(item: model.item, episode: episode)
        case .facts:
            DetailFactsSheet(title: model.item.title,
                             rows: model.detail.map { DetailFacts.rows(for: $0, seasons: model.seasons.filter { !$0.isSpecials }.count) } ?? [])
        case .reviews:
            DetailReviewsSheet(title: model.item.title, source: "Trakt") { [item = model.item] in try await TitleReviews.trakt(for: item) }
        case .parentsGuide:
            DetailParentsGuideSheet(title: model.item.title, imdb: model.item.imdbID ?? "")
        case .ratingGrid:
            DetailRatingGrid(model: model) { self.sheet = .episode($0) }
        case .lists:
            DetailListsSheet(item: model.item)
        case .gallery(let urls, let index, let fit):
            DetailGalleryViewer(urls: urls, index: index, fit: fit)
        }
    }

    /// Closes the cover and runs `action` once it is gone.
    private func leave(_ action: @escaping () -> Void) {
        afterDismiss = action
        sheet = nil
    }

    private func runAfterDismiss() {
        let action = afterDismiss
        afterDismiss = nil
        action?()
    }

    // MARK: Playback

    private func play() {
        switch model.playTarget {
        case .movie:
            navigate(.streams(model.item))
        case .episode(let episode, _):
            navigate(.streams(model.item, episode: episode, episodes: model.allEpisodes))
        case .pending:
            // A series must not ask addons for title-level streams while its episodes are still on the way.
            if model.episodesSettled { navigate(.streams(model.item)) } else { playWhenReady = true }
        }
    }

    private func play(episode: Episode) {
        navigate(.streams(model.item, episode: episode, episodes: model.allEpisodes))
    }

    private func play(_ copy: MediaServerCopy, episode: Episode?) {
        Task {
            do {
                try await model.play(copy, episode: episode)
            } catch {
                playbackFailure = error.localizedDescription
            }
        }
    }
}
