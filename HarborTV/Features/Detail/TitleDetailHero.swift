import SwiftUI

/// The top of a title page: backdrop, logo or title, facts, scores, laurels, synopsis, makers and the action row.
struct TitleDetailHero: View {
    let model: TitleDetailModel
    /// True while Play was pressed before the episode list arrived.
    let playPending: Bool
    let onPlay: () -> Void
    let present: (DetailSheet) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate
    @FocusState private var playFocused: Bool
    @State private var confirmsMarkAll = false

    static let height: CGFloat = 820
    private static let longSynopsis = 240

    private var item: MediaItem { model.item }
    private var detail: TitleDetail? { model.detail }

    var body: some View {
        Group {
            if Studio.on { studio } else { classic }
        }
        .frame(height: Self.height)
        .focusSection()
        .defaultFocus($playFocused, true)
        .alert(model.allWatched ? "Mark every episode unwatched?" : "Mark every episode watched?", isPresented: $confirmsMarkAll) {
            Button(model.allWatched ? "Mark unwatched" : "Mark watched") { model.setAllWatched(!model.allWatched) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.allWatched ? "Every tick on \(item.title) is cleared." : "Every episode of \(item.title) that has aired gets a tick.")
        }
    }

    // MARK: Studio

    private var studio: some View {
        ZStack(alignment: .bottomLeading) {
            StudioHeroArt(url: item.backdrop ?? item.poster, height: Self.height, wideText: true)
            HStack(alignment: .bottom, spacing: 52) {
                if item.poster != nil {
                    StudioArt(title: item.title, image: item.poster, size: Self.posterSize)
                        .clipShape(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 20) {
                    studioName
                    if let tagline = detail?.tagline?.nilIfEmpty {
                        Text(tagline).font(.studio(Studio.labelSize)).foregroundStyle(theme.ink.opacity(0.88)).lineLimit(1)
                    }
                    FactsLine(item: factsItem, extra: extraFacts)
                    if let overview = item.overview?.nilIfEmpty {
                        Text(overview).font(.studio(Studio.bodySize)).foregroundStyle(theme.ink.opacity(0.74)).lineLimit(3).lineSpacing(4)
                            .frame(maxWidth: 1000, alignment: .leading)
                    }
                    if let detail, !detail.ratings.isEmpty || !detail.heroAwards.isEmpty {
                        HStack(spacing: 36) {
                            TitleDetailScoreChips(ratings: detail.ratings)
                            ForEach(detail.heroAwards) { TitleDetailLaurel(tally: $0) }
                        }
                    }
                    makers
                    studioProgress
                    studioActions.padding(.top, 8)
                }
                .frame(maxWidth: 1260, alignment: .leading)
            }
            .padding(.horizontal, Metrics.gutter)
            // Room for the name under a focused round button.
            .padding(.bottom, 44)
        }
    }

    private static let posterSize = CGSize(width: 280, height: 420)

    @ViewBuilder
    private var studioName: some View {
        let name = Text(item.title).font(.studioTitle(Studio.heroSize)).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
        if let logo = item.logo {
            StudioLogo(url: logo, box: CGSize(width: 560, height: 150)) { name }
                .accessibilityLabel(item.title)
        } else {
            name
        }
    }

    private var studioActions: some View {
        let store = LibraryStore.shared
        let inLibrary = store.isInLibrary(item)
        return HStack(spacing: 18) {
            Button(action: onPlay) {
                HStack(spacing: 12) {
                    if playPending { ProgressView() } else { Image(systemName: "play.fill") }
                    Text(playLabel)
                }
            }
            .buttonStyle(.studio(.primary, size: .large))
            .focused($playFocused)

            if let trailer = detail?.trailer {
                Button { present(.trailer(trailer)) } label: { Label("Trailer", systemImage: "play.rectangle") }
                    .buttonStyle(.studio(size: .large))
            }
            TitleDetailRoundAction(name: inLibrary ? "In library" : "Add to library") {
                StudioIconButton(symbol: inLibrary ? "checkmark" : "plus", label: inLibrary ? "In library" : "Add to library",
                                 size: Self.roundSize) { _ = store.toggle(item) }
            }
            if model.isEpisodic {
                if !model.allEpisodes.isEmpty {
                    let name = model.allWatched ? "All watched" : "Mark all watched"
                    TitleDetailRoundAction(name: name) {
                        StudioIconButton(symbol: model.allWatched ? "eye.fill" : "eye", label: name, size: Self.roundSize) { confirmsMarkAll = true }
                    }
                }
            } else {
                let watched = store.isWatched(item: item, episode: nil)
                let name = watched ? "Watched" : "Mark watched"
                TitleDetailRoundAction(name: name) {
                    StudioIconButton(symbol: watched ? "eye.fill" : "eye", label: name, size: Self.roundSize) {
                        model.setWatched(!watched, episode: nil)
                    }
                }
            }
            if let overview = item.overview, overview.count > Self.longSynopsis {
                TitleDetailRoundAction(name: "Read more") {
                    StudioIconButton(symbol: "text.alignleft", label: "Read more", size: Self.roundSize) {
                        present(.text(title: item.title, subtitle: detail?.tagline?.nilIfEmpty, body: overview))
                    }
                }
            }
            if detail != nil {
                TitleDetailRoundAction(name: "More") {
                    Menu { moreItems } label: { Image(systemName: "ellipsis") }
                        .buttonStyle(StudioIconStyle(size: Self.roundSize))
                        .accessibilityLabel("More")
                }
            }
        }
    }

    private static let roundSize: CGFloat = 74

    @ViewBuilder
    private var studioProgress: some View {
        if let saved, saved.duration > 0 {
            HStack(spacing: 18) {
                StudioProgress(fraction: saved.position / saved.duration, height: 6).frame(width: 340)
                if let left = DetailFormat.remaining(position: saved.position, duration: saved.duration) {
                    Text(left).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
                }
            }
        }
    }

    // MARK: Classic

    private var classic: some View {
        ZStack(alignment: .bottomLeading) {
            HeroBackdrop(url: item.backdrop ?? item.poster, height: Self.height)
            VStack(alignment: .leading, spacing: 18) {
                titlePlate
                if let tagline = detail?.tagline?.nilIfEmpty {
                    Text(tagline).font(.harborLabel).italic().foregroundStyle(theme.inkMuted).lineLimit(2)
                }
                FactsLine(item: factsItem, extra: extraFacts)
                if let detail, !detail.ratings.isEmpty || !detail.heroAwards.isEmpty {
                    HStack(spacing: 14) {
                        TitleDetailScoreChips(ratings: detail.ratings)
                        ForEach(detail.heroAwards) { TitleDetailLaurel(tally: $0) }
                    }
                }
                if let overview = item.overview?.nilIfEmpty {
                    Text(overview).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(3).lineSpacing(4)
                }
                makers
                actions.padding(.top, 6)
                progressLine
            }
            .frame(maxWidth: 1040, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 26)
        }
    }

    // MARK: Title and facts

    @ViewBuilder
    private var titlePlate: some View {
        let title = Text(item.title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
        if let logo = item.logo {
            RemoteImage(url: logo, maxPixel: 900, contentMode: .fit) { title }
                .frame(maxWidth: 600, maxHeight: 190, alignment: .bottomLeading)
                .shadow(color: .black.opacity(0.6), radius: 18, y: 5)
        } else {
            title
        }
    }

    /// The star in the facts line stands in for the score chips until ratings arrive.
    private var factsItem: MediaItem {
        var copy = item
        if let detail, !detail.ratings.isEmpty { copy.rating = nil }
        return copy
    }

    private var extraFacts: [String] {
        guard let detail else { return [] }
        var out: [String] = []
        if detail.isEpisodic {
            let regular = model.seasons.filter { !$0.isSpecials }.count
            if regular > 0 { out.append("\(regular) season\(regular == 1 ? "" : "s")") }
        }
        if let status = detail.status?.nilIfEmpty, status != "Released" { out.append(status) }
        return out
    }

    @ViewBuilder
    private var makers: some View {
        if let detail {
            let facts = Self.makerFacts(detail)
            if !facts.isEmpty {
                HStack(alignment: .top, spacing: 48) {
                    ForEach(facts) { LabeledFact(label: $0.label, value: $0.value).frame(maxWidth: 320, alignment: .leading) }
                }
            }
        }
    }

    private static func makerFacts(_ detail: TitleDetail) -> [DetailFactRow] {
        var out: [DetailFactRow] = []
        if !detail.directors.isEmpty {
            out.append(DetailFactRow(label: detail.directors.count == 1 ? "Director" : "Directors", value: DetailFormat.names(detail.directors, limit: 2)))
        }
        if !detail.creators.isEmpty {
            out.append(DetailFactRow(label: detail.creators.count == 1 ? "Creator" : "Creators", value: DetailFormat.names(detail.creators, limit: 2)))
        }
        if out.isEmpty, !detail.writers.isEmpty {
            out.append(DetailFactRow(label: detail.writers.count == 1 ? "Writer" : "Writers", value: DetailFormat.names(detail.writers, limit: 2)))
        }
        if let network = detail.networks.first {
            out.append(DetailFactRow(label: "Network", value: network.name))
        } else if let studio = detail.studios.first {
            out.append(DetailFactRow(label: "Studio", value: studio.name))
        }
        return Array(out.prefix(3))
    }

    // MARK: Actions

    private var saved: (position: Double, duration: Double)? {
        let store = LibraryStore.shared
        switch model.playTarget {
        case .movie:
            return store.resumePosition(for: item, episodeID: nil) == nil ? nil : store.progress(for: item, episodeID: nil)
        case .episode(let episode, _):
            return store.resumePosition(for: item, episodeID: episode.id) == nil ? nil : store.progress(for: item, episodeID: episode.id)
        case .pending:
            return nil
        }
    }

    private var playLabel: String {
        switch model.playTarget {
        case .movie:
            return saved.map { "Resume from \(DetailFormat.clock($0.position))" } ?? "Play"
        case .episode(let episode, let kind):
            switch kind {
            case .first: return "Play \(episode.code)"
            case .resume: return "Resume \(episode.code)"
            case .next: return "Next episode \(episode.code)"
            }
        case .pending:
            return "Play"
        }
    }

    private var actions: some View {
        let store = LibraryStore.shared
        let inLibrary = store.isInLibrary(item)
        return HStack(spacing: 16) {
            Button(action: onPlay) {
                HStack(spacing: 12) {
                    if playPending { ProgressView() } else { Image(systemName: "play.fill") }
                    Text(playLabel)
                }
            }
            .buttonStyle(HarborButtonStyle(.primary))
            .focused($playFocused)

            if let trailer = detail?.trailer {
                Button { present(.trailer(trailer)) } label: { Label("Trailer", systemImage: "play.rectangle") }
                    .buttonStyle(HarborButtonStyle(.secondary))
            }
            Button { _ = store.toggle(item) } label: {
                Label(inLibrary ? "In library" : "Add to library", systemImage: inLibrary ? "checkmark" : "plus")
            }
            .buttonStyle(HarborButtonStyle(.secondary))

            if model.isEpisodic {
                if !model.allEpisodes.isEmpty {
                    Button { confirmsMarkAll = true } label: {
                        Label(model.allWatched ? "All watched" : "Mark all watched", systemImage: model.allWatched ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                }
            } else {
                let watched = store.isWatched(item: item, episode: nil)
                Button { model.setWatched(!watched, episode: nil) } label: {
                    Label(watched ? "Watched" : "Mark watched", systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .buttonStyle(HarborButtonStyle(.secondary))
            }
            if let overview = item.overview, overview.count > Self.longSynopsis {
                Button { present(.text(title: item.title, subtitle: detail?.tagline?.nilIfEmpty, body: overview)) } label: {
                    Label("Read more", systemImage: "text.alignleft")
                }
                .buttonStyle(HarborButtonStyle(.ghost))
            }
            if detail != nil { moreMenu }
        }
    }

    private var moreMenu: some View {
        Menu { moreItems } label: { Label("More", systemImage: "ellipsis") }
            .buttonStyle(HarborButtonStyle(.secondary))
    }

    @ViewBuilder
    private var moreItems: some View {
        let store = LibraryStore.shared
        let recordID = store.recordID(for: item)
        let trakt = TraktService.shared
        let canRate = trakt.isConnected && TraktTarget(item: item) != nil
        let listCount = CustomListsStore.shared.lists(containing: item).count
        Group {
            Button { present(.lists) } label: {
                Label(listCount == 0 ? "Add to list" : (listCount == 1 ? "Add to list (in 1 list)" : "Add to list (in \(listCount) lists)"),
                      systemImage: listCount == 0 ? "text.badge.plus" : "text.badge.checkmark")
            }
            if canRate {
                Button { present(.rate(nil)) } label: { Label("Rate on Trakt", systemImage: "star") }
                let listed = trakt.isInWatchlist(item)
                Button {
                    Task { _ = listed ? await trakt.removeFromWatchlist(item) : await trakt.addToWatchlist(item) }
                } label: {
                    Label(listed ? "Remove from Trakt watchlist" : "Add to Trakt watchlist", systemImage: listed ? "bookmark.slash" : "bookmark")
                }
            }
            if store.continueWatching.contains(where: { $0.item.id == recordID }) {
                Button { store.dismissFromContinueWatching(item: item) } label: {
                    Label("Remove from Continue Watching", systemImage: "minus.circle")
                }
            }
            if store.history.contains(where: { $0.item.id == recordID }) {
                Button(role: .destructive) { store.clearHistory(for: item) } label: {
                    Label("Clear watch history", systemImage: "clock.arrow.circlepath")
                }
            }
            if let homepage = detail?.homepage {
                Button {
                    present(.link(title: item.title, message: "Scan to open the official site on your phone.", url: homepage))
                } label: { Label("Official site", systemImage: "globe") }
            }
            if TogetherStore.shared.isInRoom {
                Button { TogetherStore.shared.summon(item) } label: { Label("Show this to the room", systemImage: "person.2.wave.2") }
            }
            Button { navigate(TogetherRoutes.home()) } label: { Label("Watch Together", systemImage: "person.2.fill") }
            Button { present(.facts) } label: { Label("All details", systemImage: "info.circle") }
        }
    }

    @ViewBuilder
    private var progressLine: some View {
        if let saved, saved.duration > 0 {
            HStack(spacing: 16) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.raised)
                        Capsule().fill(theme.accent).frame(width: geo.size.width * min(1, max(0, saved.position / saved.duration)))
                    }
                }
                .frame(width: 300, height: 7)
                if let left = DetailFormat.remaining(position: saved.position, duration: saved.duration) {
                    Text(left).font(.harborCaption).foregroundStyle(theme.inkMuted)
                }
            }
        }
    }
}

/// A round button of the hero with its name under it while it has focus.
private struct TitleDetailRoundAction<Content: View>: View {
    let name: String
    @ViewBuilder let content: () -> Content
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        content()
            .focused($focused)
            .overlay(alignment: .bottom) {
                Text(name).font(.studio(20, .medium)).foregroundStyle(theme.ink).fixedSize()
                    .offset(y: 46)
                    .opacity(focused ? 1 : 0)
                    .animation(.studio(0.15), value: focused)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// Score chips: the source's short name and its value on a darkened surface.
struct TitleDetailScoreChips: View {
    let ratings: TitleRatings
    @Environment(\.theme) private var theme

    private var entries: [DetailFactRow] {
        var out: [DetailFactRow] = []
        if let imdb = ratings.imdb, imdb > 0 { out.append(DetailFactRow(label: "IMDb", value: String(format: "%.1f", imdb))) }
        if let critics = ratings.rottenTomatoes { out.append(DetailFactRow(label: ratings.certifiedFresh ? "RT Fresh" : "RT", value: "\(critics)%")) }
        if let audience = ratings.rottenTomatoesAudience { out.append(DetailFactRow(label: "Audience", value: "\(audience)%")) }
        if let metacritic = ratings.metacritic { out.append(DetailFactRow(label: "Metacritic", value: "\(metacritic)")) }
        if let tmdb = ratings.tmdb, tmdb > 0 { out.append(DetailFactRow(label: "TMDB", value: String(format: "%.1f", tmdb))) }
        if let mal = ratings.mal, mal > 0 { out.append(DetailFactRow(label: "MAL", value: String(format: "%.1f", mal))) }
        if let letterboxd = ratings.letterboxd, letterboxd > 0 { out.append(DetailFactRow(label: "Letterboxd", value: String(format: "%.1f", letterboxd))) }
        if let trakt = ratings.trakt { out.append(DetailFactRow(label: "Trakt", value: "\(trakt)%")) }
        return Array(out.prefix(6))
    }

    var body: some View {
        if Studio.on {
            HStack(spacing: 36) {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.value).font(.studio(Studio.bodySize, .semibold)).monospacedDigit().foregroundStyle(theme.ink)
                        Text(entry.label).font(.studio(Studio.microSize)).foregroundStyle(theme.inkMuted)
                    }
                    .lineLimit(1)
                    .accessibilityElement(children: .combine)
                }
            }
        } else {
            classic
        }
    }

    private var classic: some View {
        HStack(spacing: 12) {
            ForEach(entries) { entry in
                HStack(spacing: 9) {
                    Text(entry.label.uppercased()).font(.harborTiny).tracking(1).foregroundStyle(theme.inkSubtle)
                    Text(entry.value).font(.harborCaption).fontWeight(.bold).monospacedDigit().foregroundStyle(theme.ink)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(theme.canvas.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.edge, lineWidth: 1))
            }
        }
    }
}

/// "3 Oscars" between laurel branches.
struct TitleDetailLaurel: View {
    let tally: AwardTally
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "laurel.leading")
            Text(tally.label).font(.harborCaption).fontWeight(Studio.on ? .medium : .semibold).lineLimit(1)
            Image(systemName: "laurel.trailing")
        }
        .font(.system(size: 26, weight: .regular))
        .foregroundStyle(tally.wins > 0 ? (Studio.on ? theme.ink : theme.accent) : theme.inkMuted)
    }
}
