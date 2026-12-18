import SwiftUI

/// One title in Home's billboard: a featured one or, in Studio, one the viewer is in the middle of.
struct HomeHeroSlide: Identifiable {
    private static let resumeSlides = 3

    let id: String
    var item: MediaItem
    var watching: WatchingItem? = nil

    /// What is being watched first, then the featured titles that are not among it.
    static func slides(resume: [WatchingItem], featured: [MediaItem]) -> [HomeHeroSlide] {
        let watching = resume.compactMap { entry -> HomeHeroSlide? in
            var item: MediaItem
            switch entry {
            case .library(let e): item = e.item
            case .listed(let e): item = e.mediaItem
            }
            if item.backdrop == nil, item.id.hasPrefix("tt") { item.backdrop = MetadataSupport.metahubBackground(item.id) }
            return item.backdrop == nil ? nil : HomeHeroSlide(id: entry.id, item: item, watching: entry)
        }.prefix(resumeSlides)
        let seen = Set(watching.map(\.item.id))
        return watching + featured.filter { !seen.contains($0.id) }.map { HomeHeroSlide(id: $0.id, item: $0) }
    }

    /// Nil for a featured title.
    var entry: ContinueWatchingEntry? { if case .library(let entry) = watching { return entry } else { return nil } }
    /// Changes with the episode.
    var key: String { "\(id)|\(entry?.episodeID ?? "")|\(entry?.episode ?? 0)" }

    var eyebrow: String? {
        guard watching != nil else { return nil }
        return entry.map { !$0.isUpNext } == true ? "Continue watching" : "Up next"
    }

    /// "Season 1, Episode 4"
    var place: String? {
        if case .listed(let entry) = watching { return entry.nextLabel }
        guard let entry, entry.item.type != .movie, let number = entry.episode, number > 0 else { return nil }
        return entry.item.isAnimeID || entry.item.type == .anime ? "Episode \(number)" : "Season \(entry.season ?? 1), Episode \(number)"
    }
}

/// Home's billboard: up to four featured titles that rotate on their own until something in the hero takes focus.
struct HomeHeroView: View {
    let slides: [HomeHeroSlide]

    /// How long a slide holds before the next one (upstream's ten-foot hero cycle).
    static let hold: Duration = .seconds(7)

    static let studioHold: Duration = .seconds(10)
    /// Leaves the whole first row on screen.
    static let studioHeight: CGFloat = 600

    private enum Control: Hashable { case play, more, details }

    @State private var index = 0
    @State private var halo: Color?
    /// Studio: logos and facts of the titles being watched, by title, and episode names, by slide key.
    @State private var facts: [String: MediaItem] = [:]
    @State private var names: [String: String] = [:]
    @State private var opening: String?
    @FocusState private var focus: Control?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var slide: HomeHeroSlide { slides[min(index, slides.count - 1)] }

    var body: some View {
        Group {
            if Studio.on { studio } else { classic }
        }
        .onChange(of: slides.count) { _, count in if index >= count { index = 0 } }
        .task(id: RotationKey(index: index, count: slides.count, paused: focus != nil)) { await rotate() }
    }

    private var classic: some View {
        let current = slide.item
        let art = current.backdrop ?? current.poster
        return ZStack(alignment: .bottomLeading) {
            HeroBackdrop(url: art, height: Metrics.heroHeight)
                .overlay(alignment: .top) { haloLayer }
            VStack(alignment: .leading, spacing: 28) {
                HeroInfo(item: current, overviewLines: 3)
                    .id(current.id)
                    .transition(.opacity)
                HStack(spacing: 20) {
                    Button { play(current) } label: { Label("Play", systemImage: "play.fill") }
                        .buttonStyle(HarborButtonStyle(.primary))
                        .focused($focus, equals: .play)
                    Button { navigate(.detail(current)) } label: { Label("Details", systemImage: "info.circle") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .focused($focus, equals: .details)
                        // Right from the last button steps to the next slide, so the viewer can browse the hero by hand.
                        .onMoveCommand { direction in if direction == .right { step(1) } }
                    Spacer(minLength: 40)
                    if slides.count > 1 { pips }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 26)
        }
        .frame(height: Metrics.heroHeight)
        .focusSection()
        .task(id: art) { await sampleHalo(art) }
    }

    // MARK: Studio

    /// Harbor starts on Play, also when the hero comes after the rows below it or the page moves while it loads.
    /// Whoever pressed something stays where they are.
    private func startHere() async {
        for _ in 0..<40 {
            if focus != .play, StudioMenu.shared.pageChoseFocus { focus = .play }
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled || !StudioMenu.shared.isUntouched { return }
        }
    }

    private var studio: some View {
        let current = slide
        return StudioHero(item: shown(current), eyebrow: current.eyebrow, detail: current.place,
                          progress: current.entry.flatMap { $0.isUpNext ? nil : $0.progress },
                          index: min(index, slides.count - 1), count: slides.count, height: Self.studioHeight) {
            Button { open(current) } label: {
                Label {
                    Text(current.entry.map { !$0.isUpNext } == true ? "Resume" : "Play")
                } icon: {
                    if opening == current.id { ProgressView().tint(theme.canvas) } else { Image(systemName: "play.fill") }
                }
            }
            .buttonStyle(.studio(.primary, size: .large))
            .focused($focus, equals: .play)
            Menu { menu(current) } label: { Image(systemName: "ellipsis") }
                .buttonStyle(StudioIconStyle(size: 74, onArt: true))
                .accessibilityLabel("More")
                .focused($focus, equals: .more)
            StudioIconButton(symbol: "info.circle", label: "Details", size: 74, onArt: true) { navigate(.detail(current.item)) }
                .focused($focus, equals: .details)
                .onMoveCommand { direction in if direction == .right { step(1) } }
        }
        .focusSection()
        .task(id: current.key) { await look(up: current) }
        .task { await startHere() }
    }

    /// The slide's title with what was looked up. One being watched says the episode's name instead of the story.
    private func shown(_ slide: HomeHeroSlide) -> MediaItem {
        guard slide.watching != nil else { return slide.item }
        var item = slide.item
        if let full = facts[item.id] {
            item.logo = item.logo ?? full.logo
            item.backdrop = full.backdrop ?? item.backdrop
            item.releaseInfo = item.yearText ?? full.yearText
            item.rating = item.rating ?? full.rating
            item.runtimeMinutes = item.runtimeMinutes ?? full.runtimeMinutes
            item.certification = item.certification ?? full.certification
            if item.genres.isEmpty { item.genres = full.genres }
        }
        item.overview = names[slide.key]
        return item
    }

    private func look(up slide: HomeHeroSlide) async {
        guard slide.watching != nil else { return }
        if let entry = slide.entry, names[slide.key] == nil, let name = await HomeResume.episodeName(for: entry) { names[slide.key] = name }
        guard !Task.isCancelled, slide.item.logo == nil, facts[slide.item.id] == nil,
              let detail = try? await MetadataService.detail(for: slide.item) else { return }
        facts[slide.item.id] = detail.item
    }

    private func open(_ slide: HomeHeroSlide) {
        guard let watching = slide.watching else { play(slide.item); return }
        guard opening == nil else { return }
        opening = slide.id
        Task {
            let route = await HomeResume.route(for: watching)
            opening = nil
            navigate(route)
        }
    }

    @ViewBuilder
    private func menu(_ slide: HomeHeroSlide) -> some View {
        let library = LibraryStore.shared
        switch slide.watching {
        case .library(let entry):
            libraryButton(slide.item)
            Button { HomeResume.markWatched(entry) } label: { Label("Mark watched", systemImage: "checkmark.circle") }
            Button(role: .destructive) { library.dismissFromContinueWatching(entry) } label: {
                Label("Remove from Continue Watching", systemImage: "xmark.circle")
            }
        case .listed(let entry):
            AniListMenu(entry: entry, navigate: navigate)
            Button(role: .destructive) { AniListLibrary.shared.hide(entry) } label: { Label("Remove from Continue Watching", systemImage: "xmark.circle") }
        case nil:
            let watched = library.isWatched(item: slide.item, episode: nil)
            libraryButton(slide.item)
            Button { library.markWatched(item: slide.item, episode: nil, watched: !watched) } label: {
                Label(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "eye.slash" : "checkmark.circle")
            }
        }
    }

    private func libraryButton(_ item: MediaItem) -> some View {
        let saved = LibraryStore.shared.isInLibrary(item)
        return Button { LibraryStore.shared.toggle(item) } label: {
            Label(saved ? "Remove from library" : "Add to library", systemImage: saved ? "bookmark.slash" : "bookmark")
        }
    }

    // MARK: Halo

    /// A wash of the backdrop's average color over the corner where the art fades into the canvas, spilling a little
    /// past the hero so the first rows sit in the same light.
    private var haloLayer: some View {
        ZStack {
            if let halo {
                RadialGradient(colors: [halo.opacity(0.42), halo.opacity(0.16), .clear],
                               center: UnitPoint(x: 0.16, y: 0.74), startRadius: 0, endRadius: 980)
                    .blendMode(.screen)
                    .transition(.opacity)
            }
        }
        .frame(height: Metrics.heroHeight + 240)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, -Metrics.roomInset)
        .allowsHitTesting(false)
    }

    private func sampleHalo(_ url: URL?) async {
        guard let url else { halo = nil; return }
        let color: Color?
        if let hit = HomeArtColor.shared.cached(url) { color = hit } else { color = await HomeArtColor.shared.color(for: url) }
        guard !Task.isCancelled else { return }
        if AppSettings.shared[.reduceMotion] { halo = color } else { withAnimation(.easeInOut(duration: 0.8)) { halo = color } }
    }

    // MARK: Rotation

    private struct RotationKey: Hashable {
        var index: Int
        var count: Int
        var paused: Bool
    }

    private func rotate() async {
        guard slides.count > 1, focus == nil, !(Studio.on && Studio.reduceMotion) else { return }
        // Its "More" menu takes focus away from the hero, and must stay with the title it was opened on.
        repeat {
            try? await Task.sleep(for: Studio.on ? Self.studioHold : Self.hold)
            guard !Task.isCancelled, focus == nil else { return }
        } while Studio.on && RemoteKeys.isCovered
        step(1)
    }

    private func step(_ delta: Int) {
        guard slides.count > 1 else { return }
        let next = (index + delta + slides.count) % slides.count
        if Studio.on { withAnimation(.studio(0.4)) { index = next } } else if AppSettings.shared[.reduceMotion] { index = next } else { withAnimation(.easeInOut(duration: 0.5)) { index = next } }
    }

    private var pips: some View {
        HStack(spacing: 10) {
            ForEach(slides.indices, id: \.self) { i in
                Capsule()
                    .fill(i == index ? theme.ink : theme.ink.opacity(0.28))
                    .frame(width: i == index ? 34 : 10, height: 10)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: index)
        .accessibilityLabel("Slide \(index + 1) of \(slides.count)")
    }

    private func play(_ item: MediaItem) {
        if item.type.isEpisodic { navigate(.detail(item)) } else { navigate(.streams(item)) }
    }
}

/// The hero's footprint while the first rows are loading.
struct HomeHeroSkeleton: View {
    @Environment(\.theme) private var theme
    @State private var pulse = false

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        VStack(alignment: .leading, spacing: 22) {
            Spacer()
            StudioSkeleton(radius: 12).frame(width: 520, height: 84)
            StudioSkeleton(radius: 8).frame(width: 380, height: 26)
            StudioSkeleton(radius: 8).frame(width: 760, height: 70)
            HStack(spacing: 20) {
                StudioSkeleton(radius: 37).frame(width: 190, height: 74)
                StudioSkeleton(radius: 37).frame(width: 74, height: 74)
                StudioSkeleton(radius: 37).frame(width: 74, height: 74)
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: HomeHeroView.studioHeight)
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 22) {
            Spacer()
            RoundedRectangle(cornerRadius: 12).fill(theme.surface).frame(width: 520, height: 84)
            RoundedRectangle(cornerRadius: 8).fill(theme.surface).frame(width: 380, height: 26)
            RoundedRectangle(cornerRadius: 8).fill(theme.surface).frame(width: 760, height: 76)
            HStack(spacing: 20) {
                Capsule().fill(theme.surface).frame(width: 170, height: 64)
                Capsule().fill(theme.surface).frame(width: 190, height: 64)
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Metrics.heroHeight)
        .opacity(pulse ? 0.45 : 0.9)
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true } }
    }
}
