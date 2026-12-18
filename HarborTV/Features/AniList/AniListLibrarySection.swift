import SwiftUI

extension SettingKey where Value == Bool {
    static let aniListLibraryShowsManga = SettingKey("library.anilist.manga", default: false)
}
extension SettingKey where Value == String {
    static let aniListLibraryStatus = SettingKey("library.anilist.status", default: AniListStatus.current.rawValue)
}

/// My Library → AniList: the viewer's anime and manga lists by status.
struct AniListLibrarySection: View {
    let query: String
    @Environment(\.theme) private var theme

    var body: some View {
        let lists = AniListLibrary.shared, settings = AppSettings.shared
        let kind: AniListEntry.Kind = settings[.aniListLibraryShowsManga] ? .manga : .anime
        let status = AniListStatus(rawValue: settings[.aniListLibraryStatus]) ?? .current
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let entries = lists.entries(kind, status).filter { entry in
            needle.isEmpty || ([entry.title] + entry.altTitles).contains { $0.lowercased().contains(needle) }
        }
        VStack(alignment: .leading, spacing: 36) {
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    if Studio.on {
                        StudioSegments(options: [(false, "Anime"), (true, "Manga")],
                                       selection: Binding(get: { settings[.aniListLibraryShowsManga] }, set: { settings[.aniListLibraryShowsManga] = $0 }))
                            .padding(.trailing, 12)
                    } else {
                        Chip(title: "Anime", symbol: "sparkles.tv", selected: kind == .anime) { settings[.aniListLibraryShowsManga] = false }
                        Chip(title: "Manga", symbol: "book", selected: kind == .manga) { settings[.aniListLibraryShowsManga] = true }
                        Capsule().fill(theme.edgeSoft).frame(width: 2, height: 34)
                    }
                    ForEach(AniListStatus.allCases.filter { $0 == .current || $0 == status || !lists.entries(kind, $0).isEmpty }) { option in
                        Chip(title: "\(option.title(kind)) \(lists.entries(kind, option).count)", selected: option == status) {
                            settings[.aniListLibraryStatus] = option.rawValue
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 14)
            }
            .scrollClipDisabled()
            .padding(.vertical, -14)
            .focusSection()
            if let failure = lists.failure {
                Label(failure, systemImage: "wifi.exclamationmark").font(.harborCaption).foregroundStyle(theme.inkMuted).padding(.horizontal, Metrics.gutter)
            }
            if !entries.isEmpty {
                let width = Metrics.posterSize.width
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: Metrics.cardSpacing, alignment: .top)],
                          alignment: .leading, spacing: 48) {
                    ForEach(entries) { AniListCard(entry: $0, caption: caption($0)) }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
            } else if lists.isSyncing, lists.lastSync == nil {
                RowSkeleton()
            } else {
                StatusView(symbol: status.symbol, title: needle.isEmpty ? "Nothing here" : "No matches",
                           message: needle.isEmpty ? "Titles you mark as \(status.title(kind).lowercased()) on AniList show up in this list." : nil)
            }
        }
        .task { await lists.refreshIfStale() }
    }

    private func caption(_ entry: AniListEntry) -> String {
        var parts = [entry.progressText]
        if entry.score > 0 { parts.append((Studio.on ? "Score " : "★ ") + String(format: "%.1f", entry.score)) }
        if entry.status == .current, let behind = entry.behind, behind > 0 { parts.append("\(behind) behind") }
        else if entry.status == .current, let airs = entry.airsText, let next = entry.nextEpisode { parts.append("Ep \(next) \(airs)") }
        return parts.joined(separator: Studio.on ? ", " : " · ")
    }
}
