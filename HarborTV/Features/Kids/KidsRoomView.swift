import SwiftUI

/// The kids room keeps its own colourful look in every theme. Where the accent is as white as the text (Studio), it
/// borrows Harbor classic's.
private extension HarborTheme {
    private var borrows: Bool { Studio.on && accent == ink }
    var kidsAccent: Color { borrows ? HarborTheme.harbor.accent : accent }
    var kidsAccentSoft: Color { borrows ? HarborTheme.harbor.accentSoft : accentSoft }
}

/// Harbor's kids space: a hero of five picks, age chips, franchise worlds and family rails.
/// Every title here passes `ParentalGate`'s kid rules whichever profile is watching.
struct KidsRoomView: View {
    @State private var model = KidsRoomModel()
    @State private var askingPIN = false
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                KidsHeroBanner(items: model.hero, isLoading: model.phase == .loading) { navigate(.detail($0)) }
                controls
                content
            }
            .padding(.bottom, 80)
        }
        .ignoresSafeArea(edges: .top)
        .task { await model.loadIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: .harborSourcesChanged)) { _ in
            Task { await model.loadIfNeeded() }
        }
        .fullScreenCover(isPresented: $askingPIN) {
            PinEntryView(title: "Parent PIN", subtitle: "Enter the PIN to switch profiles.",
                         onSuccess: { askingPIN = false; showProfiles() },
                         onCancel: { askingPIN = false })
                .background(theme.background)
                .environment(\.theme, theme)
        }
    }

    // MARK: Age chips

    private var controls: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                Text("Ages").font(.harborLabel).fontDesign(.rounded).foregroundStyle(theme.inkMuted).padding(.trailing, 6)
                ForEach(ParentalGate.ageBands, id: \.self) { age in
                    Chip(title: "\(age)+", selected: model.ageBand == age) { model.setAgeBand(age) }
                }
                Text(capNote).font(.harborCaption).foregroundStyle(theme.inkSubtle).padding(.leading, 10)
                if ParentalGate.isActive {
                    Chip(title: "Switch profile", symbol: "person.2.fill") {
                        if ParentalGate.hasParentPIN { askingPIN = true } else { showProfiles() }
                    }
                    .padding(.leading, 20)
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
        .padding(.vertical, -20)
        .focusSection()
    }

    private var capNote: String {
        _ = model.ageBand
        return model.usesTMDB ? "Movies rated \(ParentalGate.maxMovieCertification) and under" : "Family and animated picks only"
    }

    private func showProfiles() {
        NotificationCenter.default.post(name: .harborShowProfilePicker, object: nil)
    }

    // MARK: Rails

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            RowSkeleton()
            RowSkeleton()
        case .failed(let message):
            StatusView(symbol: "wifi.exclamationmark", title: "Nothing to show yet", message: message, actionTitle: "Try again") {
                Task { await model.load() }
            }
        case .ready:
            let rails = model.visibleRails
            if !model.usesTMDB { keyNudge }
            ForEach(Array(rails.enumerated()), id: \.element.id) { index, rail in
                MediaRow(title: rail.title, items: rail.items, onReachEnd: { model.loadMore(rail.id) })
                // Upstream slots the franchise rail in after the second row.
                if model.usesTMDB, index == min(1, rails.count - 1) { franchises }
            }
            if rails.isEmpty {
                if model.usesTMDB { franchises }
                StatusView(symbol: "sparkles", title: "No picks for this age yet",
                           message: "Try an older age level, or check back later.")
            }
        }
    }

    private var franchises: some View {
        CardRow(title: "Pick a world", items: KidsCatalog.franchises, id: \.id, spacing: 30) { franchise in
            KidsFranchiseTile(franchise: franchise) {
                navigate(.grid(GridSpec(id: "kids-world-\(franchise.id)", title: franchise.name, subtitle: "Pick a world") { page in
                    try await KidsCatalog.items(of: franchise, page: page)
                }))
            }
        }
    }

    private var keyNudge: some View {
        HStack(spacing: 24) {
            Image(systemName: "key.fill").font(.system(size: 34, weight: .semibold)).foregroundStyle(theme.kidsAccent)
            VStack(alignment: .leading, spacing: 4) {
                Text("Add a TMDB key for the full kids space").font(.harborLabel).foregroundStyle(theme.ink)
                Text("A free key unlocks Kids TV, franchise worlds and rails capped by age rating.")
                    .font(.harborCaption).foregroundStyle(theme.inkMuted)
            }
            Spacer(minLength: 20)
            if !ParentalGate.isActive {
                Button("Open Settings") { navigate(.settings()) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
            }
        }
        .padding(28)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

// MARK: - Hero

/// "What should we watch?" over five big picks. The focused pick's artwork washes the banner.
private struct KidsHeroBanner: View {
    let items: [MediaItem]
    let isLoading: Bool
    let open: (MediaItem) -> Void

    @Environment(\.theme) private var theme
    @FocusState private var focusedID: String?
    @State private var shownID: String?

    /// Five cards fit between the margins, also on the narrower page beside a Studio menu that stays open.
    private static var cardSize: CGSize {
        Studio.on && StudioMenu.isPinned ? CGSize(width: 236, height: 133) : CGSize(width: 318, height: 180)
    }
    private static let height: CGFloat = 600
    /// The page starts a little in from the screen's edges; the banner goes all the way.
    private static var bleed: CGFloat { Studio.on ? Metrics.roomInset : 0 }

    var body: some View {
        let shown = items.first { $0.id == shownID } ?? items.first
        ZStack(alignment: .bottom) {
            HeroBackdrop(url: shown?.backdrop, height: Self.height)
                .opacity(0.55)
            LinearGradient(colors: [theme.kidsAccent.opacity(0.34), theme.kidsAccentSoft, .clear], startPoint: .top, endPoint: .bottom)
            KidsDoodles()
            VStack(spacing: 26) {
                VStack(spacing: 6) {
                    if Studio.on {
                        Text("Just for kids").font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.ink)
                    } else {
                        Text("JUST FOR KIDS").font(.harborTiny).tracking(7).foregroundStyle(theme.inkMuted)
                    }
                    Text("What should we watch?").font(.system(size: 76, weight: .heavy, design: Font.titleDesign)).fontDesign(.rounded).foregroundStyle(theme.ink)
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                HStack(spacing: 30) {
                    if items.isEmpty {
                        ForEach(0..<(isLoading ? KidsCatalog.heroCount : 0), id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 28, style: .continuous).fill(theme.surface.opacity(0.8))
                                .frame(width: Self.cardSize.width, height: Self.cardSize.height)
                        }
                    } else {
                        ForEach(items) { item in
                            Button { open(item) } label: { KidsHeroCard(item: item, size: Self.cardSize) }
                                .buttonStyle(CardButtonStyle(radius: 28, focusScale: 1.1))
                                .focused($focusedID, equals: item.id)
                        }
                    }
                }
                .frame(height: Self.cardSize.height)
            }
            .padding(.horizontal, Metrics.gutter + Self.bleed)
            .padding(.bottom, 56)
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .clipped()
        .padding(.horizontal, -Self.bleed)
        .focusSection()
        .defaultFocus($focusedID, items.first?.id)
        .onChange(of: focusedID) { _, id in
            guard let id else { return }
            if AppSettings.shared[.reduceMotion] { shownID = id } else { withAnimation(.easeInOut(duration: 0.4)) { shownID = id } }
        }
    }
}

private struct KidsHeroCard: View {
    let item: MediaItem
    let size: CGSize

    var body: some View {
        ZStack(alignment: .bottom) {
            RemoteImage(url: item.backdrop ?? item.poster, maxPixel: size.width * 2) { PosterFallback(item: item) }
            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
            if let logo = item.logo {
                RemoteImage(url: logo, maxPixel: 500, contentMode: .fit) { title }
                    .frame(maxWidth: size.width * 0.8, maxHeight: size.height * 0.38)
                    .padding(.bottom, 14)
            } else {
                title.padding(.horizontal, 14).padding(.bottom, 14)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityLabel(item.title)
    }

    private var title: some View {
        Text(item.title).font(.harborLabel).fontDesign(.rounded).fontWeight(.bold).foregroundStyle(.white)
            .multilineTextAlignment(.center).lineLimit(2).shadow(color: .black.opacity(0.7), radius: 6, y: 2)
    }
}

/// Scattered stars and bubbles in theme colors: the playful layer upstream paints with doodle art.
private struct KidsDoodles: View {
    @Environment(\.theme) private var theme

    private struct Doodle: Identifiable {
        let id: Int
        let symbol: String
        let x: CGFloat
        let y: CGFloat
        let size: CGFloat
        let rotation: Double
        let accent: Bool
    }

    private static let doodles: [Doodle] = [
        Doodle(id: 0, symbol: "star.fill", x: 0.06, y: 0.24, size: 44, rotation: -14, accent: true),
        Doodle(id: 1, symbol: "sparkle", x: 0.17, y: 0.46, size: 30, rotation: 8, accent: false),
        Doodle(id: 2, symbol: "moon.stars.fill", x: 0.27, y: 0.16, size: 52, rotation: -8, accent: false),
        Doodle(id: 3, symbol: "circle.fill", x: 0.4, y: 0.1, size: 18, rotation: 0, accent: true),
        Doodle(id: 4, symbol: "star.fill", x: 0.6, y: 0.13, size: 26, rotation: 18, accent: false),
        Doodle(id: 5, symbol: "cloud.fill", x: 0.73, y: 0.2, size: 64, rotation: 0, accent: false),
        Doodle(id: 6, symbol: "sparkles", x: 0.85, y: 0.42, size: 46, rotation: 10, accent: true),
        Doodle(id: 7, symbol: "star.fill", x: 0.94, y: 0.18, size: 34, rotation: 22, accent: true),
        Doodle(id: 8, symbol: "circle.fill", x: 0.9, y: 0.6, size: 14, rotation: 0, accent: false),
        Doodle(id: 9, symbol: "circle.fill", x: 0.1, y: 0.62, size: 14, rotation: 0, accent: false),
    ]

    var body: some View {
        GeometryReader { geo in
            ForEach(Self.doodles) { doodle in
                Image(systemName: doodle.symbol)
                    .font(.system(size: doodle.size, weight: .bold))
                    .foregroundStyle(doodle.accent ? theme.kidsAccent.opacity(0.75) : theme.ink.opacity(0.22))
                    .rotationEffect(.degrees(doodle.rotation))
                    .position(x: geo.size.width * doodle.x, y: geo.size.height * doodle.y)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Franchise tile

private struct KidsFranchiseTile: View {
    let franchise: KidsFranchise
    let action: () -> Void

    private static let size = CGSize(width: 384, height: 240)

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: franchise.colors.map { Color(hex: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(.white.opacity(0.25)).frame(width: 190, height: 190).blur(radius: 6).offset(x: 250, y: -130)
                Circle().fill(.white.opacity(0.15)).frame(width: 140, height: 140).blur(radius: 6).offset(x: -40, y: 60)
                Image(systemName: franchise.symbol)
                    .font(.system(size: 120, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.3), radius: 10, y: 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(.trailing, 26)
                LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0.1), .clear], startPoint: .leading, endPoint: .trailing)
                VStack(alignment: .leading, spacing: 6) {
                    Text(franchise.name).font(.harborRowTitle).fontDesign(.rounded).lineLimit(2).minimumScaleFactor(0.7)
                    HStack(spacing: 6) {
                        Text("Explore")
                        Image(systemName: "arrow.right")
                    }
                    .font(.harborTiny)
                    .opacity(0.9)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
                .frame(maxWidth: Self.size.width * 0.56, alignment: .leading)
                .padding(22)
            }
            .frame(width: Self.size.width, height: Self.size.height)
        }
        .buttonStyle(CardButtonStyle(radius: 30))
        .accessibilityLabel(franchise.name)
    }
}
