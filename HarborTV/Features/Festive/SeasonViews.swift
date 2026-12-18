import SwiftUI

/// Home's way into the season: a string of lights, the countdown and today's film. Opens the season's page.
struct SeasonBanner: View {
    enum Season: String { case christmas, spooktober }
    let season: Season

    @Environment(\.navigate) private var navigate

    var body: some View {
        Button { navigate(Route(id: "season:\(season.rawValue)") { SeasonPage(season: season) }) } label: {
            SeasonBannerLabel(season: season)
        }
        .buttonStyle(CardButtonStyle(radius: Studio.on ? Studio.groupRadius : 26, focusScale: 1.02))
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

private struct SeasonBannerLabel: View {
    let season: SeasonBanner.Season
    @Environment(\.theme) private var theme

    private var words: (title: String, line: String) {
        season == .christmas ? Festive.greeting() : ("Spooktober", "A month of films and series for dark evenings.")
    }
    private var glow: Color { season == .christmas ? Color(oklch: 0.45, 0.16, 25) : Color(oklch: 0.50, 0.15, 50) }

    var body: some View { if Studio.on { studio } else { classic } }

    private var studio: some View {
        HStack(spacing: 32) {
            Text(season == .christmas ? "🎄" : "🎃").font(.system(size: 64)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(words.title).font(.studioTitle(Studio.sectionSize)).foregroundStyle(theme.ink)
                Text(words.line).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted)
            }
            Spacer(minLength: 20)
            HStack(spacing: 12) {
                Text("Step inside").font(.studio(Studio.labelSize, .medium))
                Image(systemName: "chevron.right").font(.system(size: 20, weight: .medium)).accessibilityHidden(true)
            }
            .foregroundStyle(theme.ink)
        }
        .padding(.horizontal, 40)
        .padding(.top, season == .christmas ? 48 : 34).padding(.bottom, 34)
        .background(theme.surface)
        .overlay(alignment: .top) { if season == .christmas { ChristmasLights().frame(height: 30) } }
    }

    private var classic: some View {
        HStack(spacing: 34) {
            Text(season == .christmas ? "🎄" : "🎃").font(.system(size: 76)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(words.title).font(.harborRowTitle).foregroundStyle(theme.ink)
                Text(words.line).font(.harborBody).foregroundStyle(theme.inkMuted)
            }
            Spacer(minLength: 20)
            Text("Step inside").font(.harborLabel).foregroundStyle(theme.ink)
            Image(systemName: "chevron.right").font(.system(size: 24, weight: .semibold)).foregroundStyle(theme.inkMuted)
        }
        .padding(.horizontal, 40)
        .padding(.top, season == .christmas ? 48 : 34).padding(.bottom, 34)
        .background {
            theme.surface
            LinearGradient(colors: [glow.opacity(0.55), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .overlay(alignment: .top) { if season == .christmas { ChristmasLights().frame(height: 30) } }
    }
}

/// A string of bulbs that take turns. Three drawings that fade, so nothing is redrawn while they twinkle.
struct ChristmasLights: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var lit = false
    private static let colors: [Color] = [Color(oklch: 0.68, 0.21, 25), Color(oklch: 0.78, 0.16, 145), Color(oklch: 0.85, 0.15, 85), Color(oklch: 0.72, 0.13, 240)]
    private static let spacing: CGFloat = 46

    private var still: Bool { systemReduceMotion || AppSettings.shared[.reduceMotion] }

    var body: some View {
        ZStack {
            Canvas { context, size in
                let count = max(4, Int(size.width / Self.spacing)), step = size.width / CGFloat(count)
                var wire = Path()
                wire.move(to: CGPoint(x: 0, y: 3))
                for i in 0..<count {
                    wire.addQuadCurve(to: CGPoint(x: CGFloat(i + 1) * step, y: 3), control: CGPoint(x: (CGFloat(i) + 0.5) * step, y: 17))
                }
                context.stroke(wire, with: .color(.white.opacity(0.28)), lineWidth: 2)
                draw(0..<3, in: context, size: size, opacity: 0.35)
            }
            ForEach(0..<3, id: \.self) { group in
                Canvas { context, size in draw(group..<(group + 1), in: context, size: size, opacity: 1) }
                    .opacity(still || lit ? 1 : 0)
                    .animation(still ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true).delay(Double(group) * 0.6), value: lit)
            }
        }
        .onAppear { lit = true }
        .accessibilityHidden(true)
    }

    private func draw(_ groups: Range<Int>, in context: GraphicsContext, size: CGSize, opacity: Double) {
        let count = max(4, Int(size.width / Self.spacing)), step = size.width / CGFloat(count)
        for i in 0..<count where groups.contains(i % 3) {
            let bulb = CGRect(x: (CGFloat(i) + 0.5) * step - 6, y: 10, width: 12, height: 17)
            context.fill(Path(roundedRect: bulb, cornerRadius: 6), with: .color(Self.colors[i % 4].opacity(opacity)))
        }
    }
}

/// The season's films on Home.
struct SeasonHomeRow: View {
    let season: SeasonBanner.Season
    var body: some View {
        let collection = season == .christmas ? SeasonCollection.christmas : SeasonCollection.spooktober
        let items = collection.items(collection.home)
        if !items.isEmpty, Studio.on {
            HomeSeasonRow(title: season == .christmas ? "Christmas picks" : "Spooktober picks", items: items)
        } else if !items.isEmpty {
            MediaRow(title: season == .christmas ? "Christmas films" : "Spooktober picks", items: items)
        }
    }
}

/// Christmas: today's pick, the advent calendar and shelves of films. Spooktober: its shelves.
struct SeasonPage: View {
    let season: SeasonBanner.Season
    @State private var focused = FocusedTitle()
    @Environment(\.navigate) private var navigate

    private var collection: SeasonCollection { season == .christmas ? .christmas : .spooktober }
    private var pick: MediaItem? {
        season == .christmas ? SeasonCollection.pickOfTheDay(Festive.today) : collection.items(collection.home).first
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                AmbientHeader(focused: focused, fallback: pick, eyebrow: season == .christmas ? "Christmas" : "Spooktober", height: 480)
                if season == .christmas, SeasonCollection.doorsOpen(Festive.today) > 0 {
                    AdventCalendar(date: Festive.today, onFocus: { focused.set($0) })
                }
                ForEach(collection.rows) { row in
                    MediaRow(title: row.title, items: row.items.map(\.item), onFocus: { focused.set($0) })
                }
            }
            .padding(.bottom, 80)
        }
        .ignoresSafeArea(edges: .top)
    }
}

/// Twenty-four doors; one opens each day until Christmas Eve.
private struct AdventCalendar: View {
    let date: Date
    let onFocus: (MediaItem) -> Void

    private struct Door: Identifiable {
        var day: Int
        var item: MediaItem
        var id: Int { day }
    }

    var body: some View {
        let open = SeasonCollection.doorsOpen(date)
        let today = Calendar(identifier: .gregorian).component(.day, from: date)
        let doors = SeasonCollection.christmas.items(SeasonCollection.christmas.advent ?? []).enumerated().map { Door(day: $0 + 1, item: $1) }
        // Today's door first: it is what the calendar is opened for.
        let ordered = doors.filter { $0.day <= open }.reversed() + doors.filter { $0.day > open }
        CardRow(title: "Advent calendar", subtitle: "One door opens each day until Christmas Eve.", items: Array(ordered), id: \.id) { door in
            if door.day <= open {
                OpenDoor(day: door.day, item: door.item, isToday: door.day == today, onFocus: onFocus)
            } else {
                ClosedDoor(day: door.day)
            }
        }
    }
}

private struct OpenDoor: View {
    let day: Int
    let item: MediaItem
    let isToday: Bool
    let onFocus: (MediaItem) -> Void
    @Environment(\.navigate) private var navigate

    var body: some View {
        PosterCard(item: item, badge: isToday ? "Today" : "\(day)", showsTitle: true, onFocus: onFocus) { navigate(.detail(item)) }
    }
}

private struct ClosedDoor: View {
    let day: Int
    @State private var tried = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button { tried = true } label: { if Studio.on { studio } else { classic } }
            .buttonStyle(CardButtonStyle())
            .accessibilityLabel("Door \(day), opens on \(day) December")
    }

    private var studio: some View {
        VStack(spacing: 12) {
            Text("\(day)").font(.studioTitle(84)).foregroundStyle(theme.ink)
            Text(tried ? "Opens on \(day) December" : "Closed").font(.studio(Studio.microSize)).foregroundStyle(theme.inkMuted)
        }
        .frame(width: Metrics.posterSize.width, height: Metrics.posterSize.height)
        .background(theme.elevated)
    }

    private var classic: some View {
        VStack(spacing: 14) {
            Text("\(day)").font(.system(size: 92, weight: .bold, design: .serif)).foregroundStyle(theme.accent)
            Text(tried ? "Opens on \(day) December" : "Closed").font(.harborTiny).foregroundStyle(theme.inkMuted)
        }
        .frame(width: Metrics.posterSize.width, height: Metrics.posterSize.height)
        .background(LinearGradient(colors: [theme.raised, theme.surface], startPoint: .top, endPoint: .bottom))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.accent.opacity(0.35), lineWidth: 3).padding(14))
    }
}

/// Appearance: the Christmas and Halloween switches.
struct FestiveSettingsRows: View {
    private var settings: AppSettings { .shared }

    var body: some View {
        SettingsHeading("Seasons")
        ToggleRow(symbol: "snowflake", title: "Falling snow", detail: "From 1 December to 6 January", isOn: settings.binding(.festiveSnow))
        ToggleRow(symbol: "gift.fill", title: "Countdown and Christmas films on Home", isOn: settings.binding(.festiveHome))
        ToggleRow(symbol: "paintpalette", title: "Christmas colors", detail: "Your own theme comes back by itself on 7 January", isOn: settings.binding(.festiveTheme))
        ToggleRow(symbol: "moon.stars.fill", title: "Spooktober on Home", detail: "Halloween films and series, in October", isOn: settings.binding(.spooktoberHome))
        SettingsNote("Nothing falls over the player, Live TV or the manga reader, and Reduce motion stops it everywhere.")
    }
}
