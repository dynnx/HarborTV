import SwiftUI

/// The Calendar room: the coming week as a rail, then a month grid fed by TMDB releases, the library, Trakt and Simkl.
struct CalendarRoomView: View {
    @State private var model = CalendarRoomModel()
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focusedDay: String?

    init() {}

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Studio.on ? 36 : 34) {
                RoomTitle(title: "Calendar", subtitle: "Release days of movies and episodes you follow")
                weekRail
                if Studio.on {
                    studioMonthBar.padding(.top, 28)
                    StudioTabs(options: scopes, selection: $model.scope)
                    HStack(spacing: 0) {
                        StudioSegments(options: CalendarRoomMedia.allCases.map { media in
                            (media, chipTitle(media.title, count: model.count(of: media), loading: model.isLoading(model.scope)))
                        }, selection: $model.media)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                } else {
                    monthBar
                    sourceChips
                    mediaChips
                }
                notices
                CalendarMonthGrid(model: model, focusedDay: $focusedDay) { cell, entries in
                    navigate(Route(id: "calendar-day:\(cell.id):\(model.scope.id):\(model.media.rawValue)") {
                        CalendarDayView(day: cell.id, entries: entries)
                    })
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task { if model.visible.isEmpty { model.load() } }
        .onReceive(NotificationCenter.default.publisher(for: .harborLibraryChanged)) { _ in model.libraryChanged() }
        .onReceive(NotificationCenter.default.publisher(for: .harborSourcesChanged)) { _ in model.sourcesChanged() }
        .onReceive(NotificationCenter.default.publisher(for: .harborTrackersChanged)) { _ in model.sourcesChanged() }
        .onReceive(NotificationCenter.default.publisher(for: .harborProfileChanged)) { _ in model.sourcesChanged() }
    }

    // MARK: Upcoming this week

    @ViewBuilder
    private var weekRail: some View {
        let week = model.visibleWeek
        if !model.weekLoaded {
            RowSkeleton(title: "Upcoming this week")
        } else if week.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                RowHeader(title: "Upcoming this week")
                Text("Nothing you follow is out in the next seven days.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted).padding(.horizontal, Metrics.gutter)
            }
        } else {
            CardRow(title: "Upcoming this week", subtitle: week.count == 1 ? "1 release" : "\(week.count) releases", items: week, id: \.id) { entry in
                CalendarWeekCard(entry: entry) { navigate(.detail(entry.item)) }
            }
        }
    }

    // MARK: Month bar and chips

    private var monthBar: some View {
        HStack(spacing: 20) {
            Button { model.step(-1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .accessibilityLabel("Previous month")
            Text(model.monthTitle).font(.harborTitle).foregroundStyle(theme.ink).frame(minWidth: 420, alignment: .center)
            Button { model.step(1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .accessibilityLabel("Next month")
            Button {
                model.goToToday()
                focusedDay = model.todayISO
            } label: {
                Label("Today", systemImage: "calendar.circle")
            }
            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
            if model.isLoading(model.scope) { ProgressView().padding(.leading, 10) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var studioMonthBar: some View {
        HStack(spacing: 16) {
            Text(model.monthTitle).font(.studioTitle(Studio.sectionSize)).foregroundStyle(theme.ink).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if model.isLoading(model.scope) { ProgressView().padding(.leading, 10) }
            Spacer(minLength: 20)
            StudioIconButton(symbol: "chevron.left", label: "Previous month", size: 50) { model.step(-1) }
            StudioIconButton(symbol: "chevron.right", label: "Next month", size: 50) { model.step(1) }
            Button("Today") {
                model.goToToday()
                focusedDay = model.todayISO
            }
            .buttonStyle(.studio(size: .small))
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var scopes: [(CalendarRoomScope, String)] {
        [(.all, chipTitle("All", count: model.count(in: .all), loading: model.isLoading(.all)))] + model.chipSources.map { source in
            let scope = CalendarRoomScope.source(source)
            return (scope, chipTitle(model.title(for: source), count: model.count(in: scope), loading: model.isLoading(scope)))
        }
    }

    private func chipTitle(_ title: String, count: Int, loading: Bool) -> String {
        loading && count == 0 ? title : "\(title)  \(count)"
    }

    private var sourceChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                Chip(title: chipTitle("All", count: model.count(in: .all), loading: model.isLoading(.all)), symbol: "square.grid.2x2",
                     selected: model.scope == .all) { model.scope = .all }
                ForEach(model.chipSources, id: \.self) { source in
                    let scope = CalendarRoomScope.source(source)
                    Chip(title: chipTitle(model.title(for: source), count: model.count(in: scope), loading: model.isLoading(scope)),
                         symbol: Self.symbol(source), selected: model.scope == scope) { model.scope = scope }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 12)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private var mediaChips: some View {
        HStack(spacing: 16) {
            ForEach(CalendarRoomMedia.allCases) { media in
                Chip(title: chipTitle(media.title, count: model.count(of: media), loading: model.isLoading(model.scope)),
                     selected: model.media == media) { model.media = media }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private static func symbol(_ source: CalendarSource) -> String {
        switch source {
        case .releases: return "film.stack"
        case .library: return "bookmark"
        case .trakt: return "list.bullet"
        case .anticipated: return "flame"
        case .simkl: return "eye"
        }
    }

    // MARK: Notices

    /// Short explanations above the grid: why the chosen feed is empty and what a key or an account would add.
    @ViewBuilder
    private var notices: some View {
        let empty = model.visible.isEmpty && !model.isLoading(model.scope)
        VStack(alignment: .leading, spacing: 14) {
            if case .source(.releases) = model.scope, !model.hasTMDB {
                CalendarNotice(symbol: "key", text: "Releases needs a TMDB key. TMDB lists every movie release and series premiere of the month; the key is free and takes about a minute to set up. My Library works without one.",
                               actionTitle: "Add a TMDB key") { navigate(.settings("keys")) }
            } else if empty {
                CalendarNotice(symbol: "calendar.badge.exclamationmark", text: emptyText)
            }
            if model.scope == .all {
                if !model.hasTMDB {
                    CalendarNotice(symbol: "key", text: "Add a free TMDB key to see every movie release and series premiere of the month, not only the titles you follow.",
                                   actionTitle: "Add a TMDB key") { navigate(.settings("keys")) }
                }
                if !model.hasTrakt {
                    CalendarNotice(symbol: "link", text: "Connect Trakt to add the air dates of the shows you track there and the release days of your watchlist.",
                                   actionTitle: "Connect Trakt") { navigate(.settings("integrations")) }
                }
            }
            if case .source(.library) = model.scope, empty, !StremioAccount.shared.isSignedIn, LibraryStore.shared.watchlist.isEmpty {
                CalendarNotice(symbol: "person.crop.circle", text: "My Library follows the shows and movies you saved. Add some from their pages, or sign in to Stremio to load the library you already have.",
                               actionTitle: "Sign in to Stremio") { navigate(.settings("account")) }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var emptyText: String {
        if model.media != .all, model.count(of: .all) > 0 {
            return "No \(model.media.title.lowercased()) this month. Try a different filter."
        }
        switch model.scope {
        case .all:
            return "Nothing this month. Save shows to your library and their episodes appear on the day they air."
        case .source(.releases):
            return "TMDB has no notable releases for this month and region."
        case .source(.library):
            return "Nothing from your library this month. Your saved shows have no episodes scheduled; All shows every feed together."
        case .source(.trakt):
            if model.monthsFromToday < 0 || model.monthsFromToday > CalendarService.traktMaxForwardMonths {
                return "Trakt's calendar covers this month and the six after it. Past months and later dates are not in its feed."
            }
            return "Nothing on Trakt this month. Trakt has no upcoming releases for the shows and lists you track."
        case .source(.anticipated):
            return "Nothing anticipated this month. None of Trakt's most anticipated releases land in it; try another month."
        case .source(.simkl):
            return "Nothing on Simkl this month. Your plan-to-watch and watching lists have no episodes airing."
        }
    }
}

/// One line of explanation with an optional action, sized to sit above the grid.
struct CalendarNotice: View {
    let symbol: String
    let text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            Image(systemName: symbol).font(.system(size: 30, weight: .medium)).foregroundStyle(Studio.on ? theme.inkMuted : theme.accent).frame(width: 44)
            Text(text).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(3).frame(maxWidth: 1150, alignment: .leading)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(HarborButtonStyle(.secondary, compact: true))
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 18)
        .background(theme.surface.opacity(Studio.on ? 1 : 0.7), in: RoundedRectangle(cornerRadius: Studio.on ? Studio.groupRadius : 18, style: .continuous))
    }
}

/// A poster in the "Upcoming this week" rail, tagged with its day.
struct CalendarWeekCard: View {
    let entry: CalendarEntry
    let action: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        if Studio.on {
            StudioPosterCard(title: entry.item.title, detail: CalendarRoomText.studioLine(entry),
                             image: ArtworkService.poster(for: entry.item) ?? entry.item.poster, fallback: entry.item.poster ?? entry.item.backdrop,
                             badge: CalendarRoomText.shortDay(entry), action: action)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        let size = Metrics.posterSize
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: ArtworkService.poster(for: entry.item) ?? entry.item.poster, maxPixel: size.height * 2) { PosterFallback(item: entry.item) }
                    CardMarks(progress: nil, watched: false, badge: CalendarRoomText.shortDay(entry), rating: nil)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            .focused($focused)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.item.title).font(.harborCaption).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                Text(CalendarRoomText.episodeLine(entry) ?? "Movie").font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
            }
            .frame(width: size.width, alignment: .leading)
        }
    }
}

enum CalendarRoomText {
    /// "S3 · E5 — The Title" for an episode, "Premiere" for a premiere, nil for a movie.
    static func episodeLine(_ entry: CalendarEntry) -> String? {
        guard let label = entry.episodeLabel?.nilIfEmpty else { return nil }
        guard let season = entry.season, let number = entry.episode else { return label }
        let code = "S\(season) · E\(number)"
        guard let split = label.range(of: " · ") else { return code }
        let title = String(label[split.upperBound...])
        return title.isEmpty ? code : "\(code) — \(title)"
    }

    /// "S3 E5, The Title", "Premiere" or "Movie".
    static func studioLine(_ entry: CalendarEntry) -> String {
        (episodeLine(entry) ?? "Movie").replacingOccurrences(of: " — ", with: ", ").replacingOccurrences(of: " · ", with: " ")
    }

    /// "Today", "Tomorrow", "Wed 16".
    static func shortDay(_ entry: CalendarEntry) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(entry.date) { return "Today" }
        if calendar.isDateInTomorrow(entry.date) { return "Tomorrow" }
        return entry.date.formatted(.dateTime.weekday(.abbreviated).day())
    }

    /// "Wednesday, 16 December 2026" from "yyyy-MM-dd".
    static func longDay(_ iso: String) -> String {
        guard let date = IntegrationDates.parse(iso) else { return iso }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}
