import SwiftUI

/// The anime detail page: backdrop, titles, facts, MAL score, awards, actions, episodes with season chips,
/// characters, the franchise and recommendations.
struct AnimeDetailView: View {
    let item: MediaItem

    @State private var model = AnimeDetailModel()
    @State private var listsItem: MediaItem?
    @State private var showsReviews = false
    @FocusState private var focus: Action?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private enum Action: Hashable { case primary, library, watched, lists, trailer, reviews }

    /// Studio shows one part of the page at a time.
    private enum Pane: Hashable { case episodes, details, characters, more }
    @State private var pane: Pane?

    init(item: MediaItem) {
        self.item = item
    }

    /// The manga the anime was made from.
    @State private var source: AniListEntry?

    var body: some View {
        Group {
            if let detail = model.detail, let playItem = model.playItem {
                page(detail, playItem)
            } else if let failure = model.failure {
                StatusView(symbol: "exclamationmark.triangle", title: item.title, message: failure, actionTitle: "Try again") {
                    Task { await model.load(item, force: true) }
                }
            } else if Studio.on {
                studioLoading
            } else {
                ZStack {
                    VStack { HeroBackdrop(url: item.backdrop, height: 760); Spacer() }
                    LoadingView(caption: item.title)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .task { await model.load(item) }
        .task(id: model.playItem?.id) {
            source = nil
            guard let playItem = model.playItem, AppGates.roomAllowed(.manga),
                  let id = await AnimeListTarget(item: playItem, episode: nil)?.anilistID() else { return }
            source = try? await AniListAPI.mangaSource(ofAnime: id)
        }
    }

    @ViewBuilder
    private func page(_ detail: AnimeDetail, _ playItem: MediaItem) -> some View {
        if Studio.on { studioPage(detail, playItem) } else { classicPage(detail, playItem) }
    }

    private func classicPage(_ detail: AnimeDetail, _ playItem: MediaItem) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                header(detail, playItem)
                if detail.franchise.count > 1 { franchiseChips(detail) }
                if !detail.isMovie, !detail.episodes.isEmpty {
                    AnimeDetailEpisodes(model: model, detail: detail, item: playItem)
                } else if !detail.isMovie {
                    StatusView(symbol: "calendar.badge.clock", title: "No episodes yet",
                               message: detail.status.isEmpty ? nil : "\(detail.status). Episodes appear here once they are listed.")
                }
                if !detail.characters.isEmpty {
                    CardRow(title: "Characters", subtitle: "Select a card to see its voice actor", items: Array(detail.characters.prefix(40)), id: \.id) {
                        AnimeCharacterCard(character: $0)
                    }
                }
                related(detail)
                if !detail.recommendations.isEmpty {
                    AnimeTitleRail(title: "More like this", items: detail.recommendations, showsTitles: true, badge: Self.awardBadge)
                }
                if !detail.similar.isEmpty {
                    AnimeTitleRail(title: "You might like", items: detail.similar, showsTitles: true, badge: Self.awardBadge)
                }
                AnimeAboutSection(detail: detail)
            }
            .padding(.bottom, 80)
        }
        .defaultFocus($focus, .primary)
    }

    // MARK: Studio

    /// Only the parts with something in them; a series keeps Episodes, which says when none are out yet.
    private func panes(_ detail: AnimeDetail) -> [(Pane, String)] {
        var out: [(Pane, String)] = []
        if !detail.isMovie { out.append((.episodes, "Episodes")) }
        out.append((.details, "Details"))
        if !detail.characters.isEmpty { out.append((.characters, "Characters")) }
        if detail.franchise.contains(where: { !$0.isCurrent }) || !detail.related.isEmpty || !detail.recommendations.isEmpty || !detail.similar.isEmpty {
            out.append((.more, "More like this"))
        }
        return out
    }

    private func studioPage(_ detail: AnimeDetail, _ playItem: MediaItem) -> some View {
        let panes = panes(detail)
        let current = panes.first { $0.0 == pane }?.0 ?? panes[0].0
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                studioHeader(detail, playItem)
                StudioTabs(options: panes, selection: Binding(get: { current }, set: { pane = $0 }))
                // Outside the pane, so the chosen chip keeps focus when it opens a film after a season.
                if current == panes[0].0, detail.franchise.count > 1 { franchiseRail(detail) }
                studioPane(current, detail, playItem)
                    // A short pane must not pull the tabs down the screen.
                    .frame(maxWidth: .infinity, minHeight: 620, alignment: .topLeading)
            }
            .padding(.bottom, 80)
        }
        .defaultFocus($focus, .primary)
    }

    @ViewBuilder
    private func studioPane(_ pane: Pane, _ detail: AnimeDetail, _ playItem: MediaItem) -> some View {
        switch pane {
        case .episodes:
            if detail.episodes.isEmpty {
                StatusView(symbol: "calendar.badge.clock", title: "No episodes yet",
                           message: detail.status.isEmpty ? nil : "\(detail.status). Episodes appear here once they are listed.")
            } else {
                AnimeDetailEpisodes(model: model, detail: detail, item: playItem)
            }
        case .details:
            AnimeAboutSection(detail: detail)
        case .characters:
            VStack(alignment: .leading, spacing: 30) {
                Text("Select a card to see its voice actor").font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted)
                let width = AnimeCharacterCard.studioSize.width
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: Studio.cardGap, alignment: .top)], alignment: .leading, spacing: 44) {
                    ForEach(detail.characters.prefix(40)) { AnimeCharacterCard(character: $0) }
                }
                .focusSection()
            }
            .padding(.horizontal, Metrics.gutter)
        case .more:
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                related(detail)
                if !detail.recommendations.isEmpty {
                    AnimeTitleRail(title: "Viewers also liked", items: detail.recommendations, showsTitles: true, badge: Self.awardBadge)
                }
                if !detail.similar.isEmpty {
                    AnimeTitleRail(title: "You might like", items: detail.similar, showsTitles: true, badge: Self.awardBadge)
                }
            }
        }
    }

    private var studioLoading: some View {
        VStack(alignment: .leading, spacing: 22) {
            Spacer(minLength: 0)
            Text(item.title).font(.studioTitle(Studio.heroSize)).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
                .frame(maxWidth: 1100, alignment: .leading)
            StudioSkeleton(radius: 8).frame(width: 520, height: 24)
            StudioSkeleton(radius: 8).frame(width: 820, height: 24)
            StudioSkeleton(radius: 100).frame(width: 210, height: 64).padding(.top, 8)
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.bottom, 34)
        .frame(maxWidth: .infinity, minHeight: 760, maxHeight: 760, alignment: .bottomLeading)
        .background(alignment: .top) { HeroBackdrop(url: item.backdrop ?? item.poster, height: 760) }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
    }

    private func studioHeader(_ detail: AnimeDetail, _ playItem: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 150)
            if let win = detail.topAward { AnimeAwardPill(win: win) }
            if let logo = detail.item.logo {
                StudioLogo(url: logo, box: CGSize(width: 560, height: 170)) { titleText(detail) }
                    .accessibilityLabel(detail.titles.display)
            } else {
                titleText(detail)
            }
            titles(detail)
            HStack(spacing: 14) {
                if let score = detail.mal?.score ?? detail.kitsuRating, score > 0 {
                    Label(String(format: "%.1f", score), systemImage: "star.fill").font(.harborLabel).foregroundStyle(theme.ink)
                    Circle().fill(theme.inkSubtle).frame(width: 5, height: 5)
                }
                AnimeFactsRow(facts: facts(detail))
            }
            if !detail.synopsis.isEmpty {
                Text(detail.synopsis).font(.studio(Studio.bodySize)).foregroundStyle(theme.ink.opacity(0.74)).lineLimit(3).lineSpacing(4)
                    .frame(maxWidth: 980, alignment: .leading)
            }
            actions(detail, playItem).padding(.top, 12)
        }
        .padding(.horizontal, Metrics.gutter)
        // Room for the name under a round button.
        .padding(.bottom, 34)
        .frame(maxWidth: .infinity, minHeight: 760, alignment: .bottomLeading)
        .background(alignment: .top) { HeroBackdrop(url: detail.item.backdrop ?? detail.item.poster, height: 760) }
    }

    /// Studio's round button; its name shows under it while it has focus.
    private func iconAction(_ field: Action, symbol: String, label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        StudioIconButton(symbol: symbol, label: label, isOn: isOn, action: action)
            .focused($focus, equals: field)
            .overlay(alignment: .bottom) {
                if focus == field {
                    Text(label).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted)
                        .lineLimit(1).fixedSize().offset(y: 46).accessibilityHidden(true)
                }
            }
    }

    private static func awardBadge(_ item: MediaItem) -> String? {
        AnimeAwards.topAward(for: item).map { "\($0.source.shortName) \($0.year)" }
    }

    // MARK: Header

    private func header(_ detail: AnimeDetail, _ playItem: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 150)
            if let win = detail.topAward { AnimeAwardPill(win: win, prominent: true) }
            if let logo = detail.item.logo {
                RemoteImage(url: logo, maxPixel: 900, contentMode: .fit) { titleText(detail) }
                    .frame(maxWidth: 560, maxHeight: 170, alignment: .bottomLeading)
            } else {
                titleText(detail)
            }
            titles(detail)
            AnimeFactsRow(facts: facts(detail))
            AnimeScoreRow(detail: detail)
            if detail.awards.count > 1 {
                HStack(spacing: 12) {
                    ForEach(Array(detail.awards.dropFirst().prefix(3).enumerated()), id: \.offset) { _, win in AnimeAwardPill(win: win) }
                    if detail.awards.count > 4 {
                        Text("+\(detail.awards.count - 4) more").font(.harborTiny).foregroundStyle(theme.inkSubtle)
                    }
                }
            }
            if !detail.streaming.isEmpty { AnimeStreamingChips(services: detail.streaming) }
            if !detail.synopsis.isEmpty {
                Text(detail.synopsis).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(4).lineSpacing(4)
                    .frame(maxWidth: 980, alignment: .leading)
            }
            actions(detail, playItem).padding(.top, 8)
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, minHeight: 780, alignment: .bottomLeading)
        .background(alignment: .top) { HeroBackdrop(url: detail.item.backdrop ?? detail.item.poster, height: 780) }
    }

    private func titleText(_ detail: AnimeDetail) -> some View {
        Text(detail.titles.display).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
            .frame(maxWidth: 1100, alignment: .leading)
    }

    /// The other names of the show: with a logo the display title is spelled out too.
    @ViewBuilder
    private func titles(_ detail: AnimeDetail) -> some View {
        let shown = detail.item.logo == nil ? [detail.titles.display] : []
        let names = ([detail.item.logo == nil ? nil : detail.titles.display, detail.titles.english, detail.titles.romaji, detail.titles.native] as [String?])
            .compactMap { $0?.nilIfEmpty }
            .reduce(into: [String]()) { out, name in if !out.contains(name), !shown.contains(name) { out.append(name) } }
        if !names.isEmpty {
            Text(names.joined(separator: Studio.on ? ",  " : "  ·  ")).font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(1)
                .frame(maxWidth: 1300, alignment: .leading)
        }
    }

    private func facts(_ detail: AnimeDetail) -> [String] {
        var out: [String] = []
        if let format = detail.format?.nilIfEmpty { out.append(format) }
        if !detail.status.isEmpty { out.append(detail.status) }
        if let season = detail.season ?? detail.year.map(String.init) { out.append(season) }
        if !detail.isMovie, let count = detail.episodeCount, count > 0 { out.append(count == 1 ? "1 episode" : "\(count) episodes") }
        if detail.isMovie, let length = detail.episodeLength, length > 0 { out.append(FactsLine.runtime(length)) }
        if let studio = detail.studios.first { out.append(studio) }
        if let rating = detail.ageRating?.nilIfEmpty { out.append(rating) }
        return out
    }

    // MARK: Actions

    private func actions(_ detail: AnimeDetail, _ playItem: MediaItem) -> some View {
        let library = LibraryStore.shared
        let saved = library.isInLibrary(playItem)
        let watched = library.isWatched(item: playItem, episode: nil)
        return HStack(spacing: 20) {
            primaryAction(detail, playItem)
            let listCount = CustomListsStore.shared.lists(containing: playItem).count
            let listLabel = listCount == 0 ? "Add to list" : "In \(listCount) list\(listCount == 1 ? "" : "s")"
            Group {
                if Studio.on {
                    iconAction(.library, symbol: saved ? "checkmark" : "plus", label: saved ? "In library" : "Add to library", isOn: saved) {
                        library.toggle(playItem)
                    }
                    iconAction(.watched, symbol: watched ? "eye.fill" : "eye", label: watched ? "Watched" : "Mark watched", isOn: watched) {
                        library.markWatched(item: playItem, episode: nil, watched: !watched)
                    }
                    iconAction(.lists, symbol: listCount == 0 ? "text.badge.plus" : "text.badge.checkmark", label: listLabel, isOn: listCount > 0) {
                        listsItem = playItem
                    }
                } else {
                    Button { library.toggle(playItem) } label: {
                        Label(saved ? "In library" : "Add to library", systemImage: saved ? "bookmark.fill" : "bookmark")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .focused($focus, equals: .library)

                    Button { library.markWatched(item: playItem, episode: nil, watched: !watched) } label: {
                        Label(watched ? "Watched" : "Mark watched", systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                    .focused($focus, equals: .watched)

                    Button { listsItem = playItem } label: {
                        Label(listLabel, systemImage: listCount == 0 ? "text.badge.plus" : "text.badge.checkmark")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary))
                }
            }

            if AniListService.shared.isConnected {
                let mine = AniListLibrary.shared.anime(for: playItem)
                Button {
                    if let mine { return navigate(.aniListEditor(mine)) }
                    navigate(.aniListLookup(id: playItem.id) {
                        guard let id = await AnimeListTarget(item: playItem, episode: nil)?.anilistID() else { return nil }
                        return try? await AniListAPI.media(id, .anime)
                    })
                } label: { Label(mine?.progressText ?? "AniList", systemImage: mine?.status?.symbol ?? "plus.circle") }
                    .buttonStyle(HarborButtonStyle(.secondary))
            }

            if let source {
                Button { navigate(.mangaListing(source)) } label: { Label("Read manga", systemImage: "book.pages") }.buttonStyle(HarborButtonStyle(.secondary))
            }

            if let trailer = detail.trailerYouTubeID?.nilIfEmpty {
                Button {
                    navigate(Route(id: "anime-trailer:\(trailer)") { AnimeTrailerScreen(title: detail.titles.display, youtubeID: trailer) })
                } label: { Label("Trailer", systemImage: "play.rectangle") }
                    .buttonStyle(HarborButtonStyle(.ghost))
                    .focused($focus, equals: .trailer)
            }

            if !ParentalGate.isActive {
                Button { showsReviews = true } label: { Label("Reviews", systemImage: "text.quote") }
                    .buttonStyle(HarborButtonStyle(.ghost))
                    .focused($focus, equals: .reviews)
                    .fullScreenCover(isPresented: $showsReviews) {
                        DetailReviewsSheet(title: detail.titles.display, source: "AniList") {
                            guard let id = await AnimeListTarget(item: playItem, episode: nil)?.anilistID() else { return [] }
                            return try await TitleReviews.anilist(id)
                        }
                        .environment(\.theme, theme)
                        .presentationBackground(.clear)
                    }
            }
        }
        .focusSection()
        .fullScreenCover(item: $listsItem) { DetailListsSheet(item: $0) }
    }

    @ViewBuilder
    private func primaryAction(_ detail: AnimeDetail, _ playItem: MediaItem) -> some View {
        if detail.isMovie {
            let resumes = LibraryStore.shared.resumePosition(for: playItem, episodeID: nil) != nil
            Button { navigate(.streams(playItem)) } label: {
                Label(resumes ? "Resume" : "Play", systemImage: resumes ? "arrow.counterclockwise" : "play.fill")
            }
            .buttonStyle(HarborButtonStyle(.primary))
            .focused($focus, equals: .primary)
        } else if let pick = AnimeLibraryBridge.pick(item: playItem, episodes: detail.episodes), pick.episode.isReleased {
            Button { navigate(.streams(playItem, episode: pick.episode, episodes: detail.episodes)) } label: {
                Label(pick.label, systemImage: pick.symbol)
            }
            .buttonStyle(HarborButtonStyle(.primary))
            .focused($focus, equals: .primary)
        }
    }

    // MARK: Franchise

    /// Season and film chips for a franchise with several entries; picking one swaps the page in place.
    private func franchiseChips(_ detail: AnimeDetail) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            RowHeader(title: "Seasons and films", subtitle: "\(detail.franchise.count)")
            franchiseRail(detail)
        }
        .focusSection()
    }

    private func franchiseRail(_ detail: AnimeDetail) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                ForEach(detail.franchise) { entry in
                    Chip(title: chipTitle(entry), symbol: model.switchingTo == entry.item.id ? "hourglass" : (entry.isUpcoming ? "clock" : nil),
                         selected: entry.isCurrent) {
                        // Back to the first tab, whichever that is for the next entry, so this row stays put.
                        pane = nil
                        Task { await model.open(entry.item) }
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }

    private func chipTitle(_ entry: AnimeFranchiseEntry) -> String {
        let name = entry.item.title.count > 34 ? String(entry.item.title.prefix(32)).trimmingCharacters(in: .whitespaces) + "…" : entry.item.title
        return entry.tag.isEmpty ? name : "\(entry.tag)\(Studio.on ? ", " : " · ")\(name)"
    }

    /// The franchise (sequels, prequels, films, side stories) followed by other directly related entries.
    @ViewBuilder
    private func related(_ detail: AnimeDetail) -> some View {
        let franchise = detail.franchise.filter { !$0.isCurrent }
        let franchiseIDs = Set(detail.franchise.map(\.item.id))
        let others = detail.related.filter { !franchiseIDs.contains($0.item.id) }
        let roles = Dictionary(detail.related.map { ($0.item.id, $0.roleLabel) }, uniquingKeysWith: { first, _ in first })
        let captions = Dictionary(franchise.map { entry in
            (entry.item.id, [entry.tag.nilIfEmpty, roles[entry.item.id], entry.isUpcoming ? "Upcoming" : nil].compactMap { $0 }.joined(separator: Studio.on ? ", " : " · "))
        } + others.map { ($0.item.id, $0.roleLabel) }, uniquingKeysWith: { first, _ in first })
        let items = franchise.map(\.item) + others.map(\.item)
        if !items.isEmpty {
            AnimeTitleRail(title: "Related", subtitle: "Sequels, prequels and side stories", items: items, showsTitles: true,
                           badge: Self.awardBadge, caption: { captions[$0.id]?.nilIfEmpty })
        }
    }
}
