import SwiftUI

extension Route {
    static func mangaFilters(_ current: MangaFilter, apply: @escaping (MangaFilter) -> Void) -> Route {
        Route(id: "manga-filters") { MangaFilterView(current, apply: apply) }
    }
    static var mangaHistory: Route { Route(id: "manga-history") { MangaHistoryView() } }
}

/// Puts several wishes together: genres, where it is from, whether it is finished, how well it is rated.
struct MangaFilterView: View {
    @State private var filter: MangaFilter
    private let apply: (MangaFilter) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    init(_ current: MangaFilter, apply: @escaping (MangaFilter) -> Void) {
        var start = current
        if !start.isCustom {
            start.recent = false
            start.symbol = nil
            start.title = MangaFilter.custom.title
        }
        _filter = State(initialValue: start)
        self.apply = apply
    }

    private static let countries: [String?] = [nil, "JP", "KR", "CN"]
    private static let statuses: [String?] = [nil, "FINISHED", "RELEASING"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                RoomTitle(title: "Filters")
                HStack(spacing: 20) {
                    Button { show() } label: { Label("Show manga", systemImage: "checkmark") }.buttonStyle(HarborButtonStyle(.primary))
                    Button("Reset") { filter = .custom }.buttonStyle(HarborButtonStyle(.secondary)).disabled(filter == .custom)
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
                Group {
                    if Studio.on { StudioGroup { choices } } else { VStack(spacing: 14) { choices } }
                }
                .frame(maxWidth: 1300)
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
                VStack(alignment: .leading, spacing: 18) {
                    RowHeader(title: "Genres", subtitle: filter.genres.count > 1 ? "Titles that have all \(filter.genres.count)" : nil)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 20, alignment: .leading)], alignment: .leading, spacing: 20) {
                        ForEach(MangaFilter.genreNames, id: \.self) { genre in
                            Chip(title: genre, selected: filter.genres.contains(genre)) {
                                if filter.genres.contains(genre) { filter.genres.removeAll { $0 == genre } } else { filter.genres.append(genre) }
                            }
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                }
                .focusSection()
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
    }

    @ViewBuilder private var choices: some View {
        PickerRow(symbol: "arrow.up.arrow.down", title: "Sort by", options: MangaFilter.sorts.map(\.value), selection: $filter.sort) { value in
            MangaFilter.sorts.first { $0.value == value }?.title ?? value
        }
        PickerRow(symbol: "globe", title: "From", options: Self.countries, selection: $filter.country) {
            switch $0 {
            case "JP": return "Japan (manga)"
            case "KR": return "Korea (manhwa)"
            case "CN": return "China (manhua)"
            default: return "Anywhere"
            }
        }
        PickerRow(symbol: "flag.checkered", title: "Status", options: Self.statuses, selection: $filter.status) {
            $0 == nil ? "Any" : $0 == "FINISHED" ? "Finished" : "Still coming out"
        }
        PickerRow(symbol: "star", title: "Rating", options: [0, 60, 70, 75, 80, 85], selection: $filter.minScore) { $0 == 0 ? "Any" : "\($0)% or better" }
    }

    private func show() {
        // Nothing asked for is the plain list.
        apply(filter == .custom ? .popular : filter)
        dismiss()
    }
}

/// What was read, how much of it, and when.
struct MangaHistoryView: View {
    @State private var library = MangaLibraryStore.shared
    @State private var settings = AppSettings.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 40) {
                RoomTitle(title: "Your reading")
                if library.history.isEmpty, MangaBookmarks.all.isEmpty {
                    StatusView(symbol: "clock", title: "Nothing read yet", message: "Titles you open in the reader are listed here.")
                } else {
                    HStack(spacing: 90) {
                        let read = library.readChapters.values.reduce(0) { $0 + $1.count }
                        figure(read, read == 1 ? "chapter read" : "chapters read")
                        figure(library.history.count, library.history.count == 1 ? "title" : "titles")
                        figure(library.readingStreak, library.readingStreak == 1 ? "day in a row" : "days in a row")
                    }
                    .padding(.horizontal, Metrics.gutter)
                    days
                    MangaBookmarksList()
                    LazyVStack(spacing: 12) { ForEach(library.history) { row($0) } }
                        .frame(maxWidth: 1300)
                        .padding(.horizontal, Metrics.gutter)
                        .focusSection()
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
    }

    private func figure(_ value: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)").font(Studio.on ? .studioTitle(Studio.titleSize) : .harborHero).monospacedDigit().foregroundStyle(theme.ink)
            Text(label).font(.harborLabel).foregroundStyle(theme.inkMuted)
        }
        .accessibilityElement(children: .combine)
    }

    /// Chapters finished on each of the last two weeks' days.
    @ViewBuilder
    private var days: some View {
        let log = settings[.mangaReadingLog], calendar = Calendar.current
        let week = (0..<14).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: Date()) }
        let most = max(1, week.map { log[MangaLibraryStore.dayKey($0)] ?? 0 }.max() ?? 1)
        if !log.isEmpty {
            HStack(alignment: .bottom, spacing: 18) {
                ForEach(week, id: \.self) { day in
                    let count = log[MangaLibraryStore.dayKey(day)] ?? 0
                    VStack(spacing: 8) {
                        Text(count == 0 ? " " : "\(count)").font(.harborTiny).monospacedDigit().foregroundStyle(theme.inkMuted)
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(count == 0 ? theme.inkSubtle.opacity(0.25) : Studio.on ? theme.ink : theme.accent)
                            .frame(height: count == 0 ? 6 : max(12, 130 * CGFloat(count) / CGFloat(most)))
                        Text(day.formatted(.dateTime.weekday(.narrow))).font(.harborTiny).foregroundStyle(theme.readingQuiet)
                    }
                    .frame(width: 54)
                }
            }
            .frame(height: 190, alignment: .bottom)
            .padding(.horizontal, Metrics.gutter)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Chapters finished per day, last two weeks")
        }
    }

    private func row(_ entry: MangaProgressEntry) -> some View {
        Button { navigate(.mangaTitle(entry.summary)) } label: {
            ListRowLabel(symbol: entry.completed ? "checkmark.circle.fill" : "bookmark.fill", title: entry.title,
                         detail: entry.chapterLabel + (entry.completed ? " · read" : " · \(entry.pageText)"),
                         value: entry.updatedAt.formatted(.relative(presentation: .named)), showsChevron: true)
        }
        .buttonStyle(ListRowButtonStyle())
        .contextMenu {
            Button(role: .destructive) { library.removeFromHistory(entry.id) } label: { Label("Remove", systemImage: "trash") }
        }
    }
}

/// Every bookmarked page, opening the reader right there.
private struct MangaBookmarksList: View {
    @State private var settings = AppSettings.shared
    @State private var opening: String?
    @State private var missing: MangaBookmark?
    @Environment(\.navigate) private var navigate

    var body: some View {
        let bookmarks = settings[.mangaBookmarks]
        if !bookmarks.isEmpty {
            CardRow(title: "Bookmarks", items: bookmarks, id: \.id) { bookmark in
                MangaCoverCard(manga: bookmark.summary, badge: opening == bookmark.id ? "Opening…" : nil, caption: bookmark.place, menu: {
                    AnyView(Group {
                        Button { navigate(.mangaTitle(bookmark.summary)) } label: { Label("Open title page", systemImage: "book") }
                        Button(role: .destructive) { MangaBookmarks.remove(bookmark.id) } label: { Label("Remove bookmark", systemImage: "bookmark.slash") }
                    })
                }) {
                    guard opening == nil else { return }
                    opening = bookmark.id
                    Task {
                        if await !MangaBookmarks.open(bookmark) { missing = bookmark }
                        opening = nil
                    }
                }
            }
            .readingDialog("Couldn't open this bookmark", isPresented: Binding(get: { missing != nil }, set: { if !$0 { missing = nil } }),
                           message: "Its source did not answer, or no longer has that chapter.", isAlert: true,
                           choices: [ReadingChoice(title: "Open title page") { [missing] in if let missing { navigate(.mangaTitle(missing.summary)) } },
                                     ReadingChoice(title: "Cancel", role: .cancel)])
        }
    }
}
