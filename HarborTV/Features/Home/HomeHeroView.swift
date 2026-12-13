import SwiftUI

/// Home's billboard: up to four featured titles that rotate on their own until something in the hero takes focus.
struct HomeHeroView: View {
    let slides: [MediaItem]

    /// How long a slide holds before the next one (upstream's ten-foot hero cycle).
    static let hold: Duration = .seconds(7)

    private enum Control: Hashable { case play, details }

    @State private var index = 0
    @State private var halo: Color?
    @FocusState private var focus: Control?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var slide: MediaItem { slides[min(index, slides.count - 1)] }

    var body: some View {
        let current = slide
        let art = current.backdrop ?? current.poster
        ZStack(alignment: .bottomLeading) {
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
        .onChange(of: slides.count) { _, count in if index >= count { index = 0 } }
        .task(id: RotationKey(index: index, count: slides.count, paused: focus != nil)) { await rotate() }
        .task(id: art) { await sampleHalo(art) }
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
        guard slides.count > 1, focus == nil else { return }
        try? await Task.sleep(for: Self.hold)
        guard !Task.isCancelled, focus == nil else { return }
        step(1)
    }

    private func step(_ delta: Int) {
        guard slides.count > 1 else { return }
        let next = (index + delta + slides.count) % slides.count
        if AppSettings.shared[.reduceMotion] { index = next } else { withAnimation(.easeInOut(duration: 0.5)) { index = next } }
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
