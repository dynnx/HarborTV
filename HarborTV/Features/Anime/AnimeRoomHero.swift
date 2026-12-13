import SwiftUI

/// The room's hero: one slide at a time (an award winner first) with Play, Details and a control to step through the rest.
struct AnimeRoomHero: View {
    let model: AnimeRoomModel

    @State private var index = 0
    @State private var resolving = false
    @FocusState private var focus: Field?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private enum Field: Hashable { case play, details, next }
    private let height: CGFloat = 720

    var body: some View {
        let slides = model.slides
        if slides.isEmpty {
            ZStack {
                if !model.heroLoaded { ProgressView().scaleEffect(1.4) }
            }
            .frame(maxWidth: .infinity)
            .frame(height: model.heroLoaded ? 140 : height)
        } else {
            let slide = slides[min(index, slides.count - 1)]
            ZStack(alignment: .bottomLeading) {
                HeroBackdrop(url: slide.backdrop ?? slide.poster, height: height)
                VStack(alignment: .leading, spacing: 20) {
                    if let win = model.hero.awards[slide.id] {
                        AnimeAwardPill(win: win, prominent: true)
                    }
                    HeroInfo(item: slide, eyebrow: eyebrow(slide), overviewLines: 3)
                        .id(slide.id)
                        .transition(.opacity)
                    actions(slide, count: slides.count)
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 30)
            }
            .frame(height: height)
            .defaultFocus($focus, .play)
            .onChange(of: slides.map(\.id)) { _, _ in index = 0 }
        }
    }

    private func eyebrow(_ slide: MediaItem) -> String? {
        if let source = model.hero.trendingSource[slide.id] { return "Trending on \(source) · \(slide.isAnimeMovie ? "Film" : "Series")" }
        return slide.isAnimeMovie ? "Film" : "Series"
    }

    private func actions(_ slide: MediaItem, count: Int) -> some View {
        let resumes = LibraryStore.shared.continueWatching.contains { $0.item.id == slide.id }
        return HStack(spacing: 20) {
            Button { play(slide) } label: {
                if resolving {
                    Label("Opening…", systemImage: "hourglass")
                } else {
                    Label(resumes ? "Resume" : "Play", systemImage: resumes ? "arrow.counterclockwise" : "play.fill")
                }
            }
            .buttonStyle(HarborButtonStyle(.primary))
            .focused($focus, equals: .play)
            .animeTitleMenu(slide)

            Button { navigate(.detail(slide)) } label: { Label("Details", systemImage: "info.circle") }
                .buttonStyle(HarborButtonStyle(.secondary))
                .focused($focus, equals: .details)

            if count > 1 {
                Button { step(count) } label: {
                    Label("\(min(index, count - 1) + 1) of \(count)", systemImage: "chevron.right")
                        .labelStyle(AnimeTrailingIconLabelStyle())
                }
                .buttonStyle(HarborButtonStyle(.ghost))
                .focused($focus, equals: .next)
            }
        }
        .focusSection()
    }

    private func step(_ count: Int) {
        let next = (min(index, count - 1) + 1) % count
        if AppSettings.shared[.reduceMotion] { index = next } else { withAnimation(.easeInOut(duration: 0.35)) { index = next } }
    }

    /// Play goes straight to the stream picker (the episode in progress, or the first); titles that cannot be
    /// resolved without their page open the detail page instead.
    private func play(_ slide: MediaItem) {
        guard !resolving else { return }
        resolving = true
        Task {
            let target = await AnimeLibraryBridge.resolve(slide)
            resolving = false
            if let target {
                navigate(.streams(target.item, episode: target.episode, episodes: target.episodes))
            } else {
                navigate(.detail(slide))
            }
        }
    }
}

/// Text first, icon after ("3 of 8 ›").
struct AnimeTrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.title
            configuration.icon
        }
    }
}
