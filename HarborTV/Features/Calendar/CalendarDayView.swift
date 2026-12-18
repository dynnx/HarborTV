import SwiftUI

/// The releases of one day: poster, title, episode line and synopsis per row. Selecting a row opens the title.
/// Pushed from the month grid (a pushed screen rather than a sheet, so opening a title keeps the back stack intact).
struct CalendarDayView: View {
    let day: String
    let entries: [CalendarEntry]

    /// Feeds built from saved titles carry no synopsis; they are looked up once the day opens.
    @State private var details: [String: MediaItem] = [:]
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    private var subtitle: String {
        if entries.isEmpty { return "No releases" }
        let movies = entries.filter { $0.item.type == .movie }.count
        let episodes = entries.count - movies
        var parts: [String] = []
        if movies > 0 { parts.append(movies == 1 ? "1 movie" : "\(movies) movies") }
        if episodes > 0 { parts.append(episodes == 1 ? "1 episode" : "\(episodes) episodes") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                RoomTitle(title: CalendarRoomText.longDay(day), subtitle: subtitle)
                if entries.isEmpty {
                    StatusView(symbol: "calendar", title: "Nothing on this day",
                               message: "No release from the chosen feed falls on this day. Try the All feed or another media filter.")
                } else {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(entries) { entry in
                            let item = details[entry.item.id] ?? entry.item
                            Button { navigate(.detail(item)) } label: {
                                CalendarDayRowLabel(entry: entry, item: item)
                            }
                            .buttonStyle(ListRowButtonStyle())
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task { await hydrate() }
    }

    private func hydrate() async {
        var seen = Set<String>()
        let missing = entries.map(\.item).filter { ($0.overview?.nilIfEmpty == nil || $0.poster == nil) && details[$0.id] == nil && seen.insert($0.id).inserted }
        guard !missing.isEmpty else { return }
        let done = await IntegrationHTTP.mapLimit(missing, limit: 6) { await IntegrationHydrator.hydrate($0) }
        guard !Task.isCancelled else { return }
        var merged = details
        for item in done { merged[item.id] = item }
        details = merged
    }
}

private struct CalendarDayRowLabel: View {
    let entry: CalendarEntry
    let item: MediaItem
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    private var facts: String {
        var parts: [String] = [entry.item.type == .movie ? "Movie" : (entry.isAnime ? "Anime" : "Series")]
        if let at = entry.airsAt { parts.append(at.formatted(date: .omitted, time: .shortened)) }
        if entry.date > Date() || (entry.airsAt ?? .distantPast) > Date() { parts.append("Upcoming") }
        parts.append(Self.sourceName(entry.source))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if Studio.on { studio } else { classic }
    }

    private var studio: some View {
        HStack(spacing: 28) {
            StudioArt(title: item.title, image: ArtworkService.poster(for: item) ?? item.poster, fallback: item.poster ?? item.backdrop,
                      size: CGSize(width: 120, height: 180))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title).font(.studio(Studio.bodySize, .semibold)).lineLimit(1)
                if entry.item.type != .movie, CalendarRoomText.episodeLine(entry) != nil {
                    Text(CalendarRoomText.studioLine(entry)).font(.studio(Studio.labelSize, .medium)).lineLimit(1)
                        .foregroundStyle(focused ? theme.canvas.opacity(0.85) : theme.ink.opacity(0.8))
                }
                Text(facts).font(.studio(20)).foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkMuted).lineLimit(1)
                if let overview = item.overview?.nilIfEmpty {
                    Text(overview).font(.studio(Studio.metaSize)).foregroundStyle(focused ? theme.canvas.opacity(0.78) : theme.inkMuted)
                        .lineLimit(2).lineSpacing(3)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
    }

    private var classic: some View {
        HStack(alignment: .top, spacing: 30) {
            RemoteImage(url: ArtworkService.poster(for: item) ?? item.poster, maxPixel: 420) { PosterFallback(item: item) }
                .frame(width: 130, height: 195)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title).font(.harborRowTitle).lineLimit(1)
                if let line = CalendarRoomText.episodeLine(entry) {
                    Text(line).font(.harborLabel).foregroundStyle(focused ? theme.canvas.opacity(0.85) : theme.accent).lineLimit(1)
                }
                Text(facts).font(.harborTiny).foregroundStyle(focused ? theme.canvas.opacity(0.65) : theme.inkSubtle).lineLimit(1)
                if let overview = item.overview?.nilIfEmpty {
                    Text(overview).font(.harborCaption).foregroundStyle(focused ? theme.canvas.opacity(0.78) : theme.inkMuted)
                        .lineLimit(3).lineSpacing(3).padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 22, weight: .semibold))
                .foregroundStyle(focused ? theme.canvas.opacity(0.6) : theme.inkSubtle)
                .frame(maxHeight: .infinity)
        }
    }

    private static func sourceName(_ source: CalendarSource) -> String {
        switch source {
        case .releases: return "TMDB"
        case .library: return "My Library"
        case .trakt: return "Trakt"
        case .anticipated: return "Trakt anticipated"
        case .simkl: return "Simkl"
        }
    }
}
