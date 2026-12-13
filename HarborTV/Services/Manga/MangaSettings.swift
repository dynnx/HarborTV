import Foundation

/// How the reader lays pages out.
enum MangaReaderMode: String, Codable, CaseIterable, Identifiable {
    /// One page, fitted to the screen height.
    case paged
    /// Two facing pages.
    case double
    /// Fit-width vertical strip (webtoons).
    case strip

    var id: String { rawValue }
    var title: String {
        switch self {
        case .paged: return "Single page"
        case .double: return "Double page"
        case .strip: return "Long strip"
        }
    }
    var symbol: String {
        switch self {
        case .paged: return "rectangle.portrait"
        case .double: return "book"
        case .strip: return "scroll"
        }
    }
}

/// A finished or in-flight chapter in the viewer's history (one entry per title).
struct MangaProgressEntry: Codable, Hashable, Identifiable {
    /// Manga id.
    var id: String
    var title: String
    var cover: URL?
    var chapterID: String
    var chapterNumber: String?
    var chapterLabel: String
    /// Zero-based page index.
    var page: Int
    var totalPages: Int
    var updatedAt: Date
    var completed: Bool = false

    var summary: MangaSummary { MangaSummary(id: id, title: title, cover: cover) }
    var fraction: Double { totalPages > 0 ? min(1, Double(page + 1) / Double(totalPages)) : 0 }
}

extension SettingKey where Value == [MangaServerConfig] {
    /// Suwayomi servers of the active profile.
    static let mangaServers = SettingKey("manga.servers", default: [])
}

extension SettingKey where Value == [String] {
    /// Languages of the extensions and chapters to show; `["*"]` shows everything (upstream's default for a new server).
    static let mangaLanguages = SettingKey("manga.languages", default: [MangaLanguage.all])
}

extension SettingKey where Value == MangaReaderMode {
    /// Upstream opens in long-strip; on a TV the remote turns pages, so single page is the default here.
    static let mangaReaderMode = SettingKey("manga.reader.mode", default: MangaReaderMode.paged)
}

extension SettingKey where Value == Bool {
    /// Right-to-left page order (manga). Off for left-to-right comics.
    static let mangaReaderRTL = SettingKey("manga.reader.rtl", default: true)
    static let mangaAutoNextChapter = SettingKey("manga.reader.autoNextChapter", default: true)
    /// In double-page mode, keep wide images (spreads) on their own instead of pairing them.
    static let mangaSmartSpreads = SettingKey("manga.reader.smartSpreads", default: true)
    /// In double-page mode, show the first page alone so later pages pair the way the book was printed.
    static let mangaSingleCover = SettingKey("manga.reader.singleCover", default: false)
    /// Write reading progress back to the Suwayomi server.
    static let mangaSyncProgress = SettingKey("manga.syncProgress", default: true)
}

extension SettingKey where Value == [MangaSummary] {
    /// Followed titles (kept small: id, title, cover and a few facts each).
    static let mangaFollows = SettingKey("manga.follows", default: [])
}

extension SettingKey where Value == [MangaProgressEntry] {
    /// Continue-reading history, newest first, capped by `MangaLibraryStore.historyLimit`.
    static let mangaProgress = SettingKey("manga.progress", default: [])
}

extension SettingKey where Value == String {
    /// Language chapters are listed in, on MangaDex and extensions that offer several. Suwayomi servers decide their own.
    static let mangaChapterLanguage = SettingKey("manga.chapterLanguage", default: "en")
    /// The source last picked by hand on a title page; it is tried first for the next title.
    static let mangaPreferredSource = SettingKey("manga.preferredSource", default: "")
}

extension SettingKey where Value == [String: String] {
    /// Titles read in another language than the usual one: manga id → language code.
    static let mangaTitleLanguages = SettingKey("manga.titleLanguages", default: [:])
}

extension SettingKey where Value == [String: [String: String]] {
    /// Headers an extension's covers need, by image host: covers outlive the search that found them.
    static let mangaCoverHeaders = SettingKey("manga.coverHeaders", default: [:], scope: .global)
}

extension SettingKey where Value == [MangaExtension] {
    /// Installed extensions of the active profile. Their code is in the Caches folder (tvOS gives apps no other room for
    /// files) and is downloaded again when tvOS clears it.
    static let mangaExtensions = SettingKey("manga.extensions", default: [])
}

extension SettingKey where Value == Bool {
    /// MangaDex, the source that needs no setup.
    static let mangaUsesMangaDex = SettingKey("manga.usesMangaDex", default: true)
    /// Smaller, recompressed pages from MangaDex.
    static let mangaDataSaver = SettingKey("manga.dataSaver", default: false)
    static let mangaRecommendedDismissed = SettingKey("manga.recommended.dismissed", default: false)
}
