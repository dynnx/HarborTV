import Foundation
import Observation

/// A page the viewer wants to find again. Field names are the Mac app's.
struct MangaBookmark: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    var mangaId: String
    var title: String
    var cover: URL?
    var chapterId: String
    var chapterNumber: String?
    var chapterLabel: String
    /// Zero-based.
    var page: Int
    var totalPages: Int
    var createdAt = Date()

    var summary: MangaSummary { MangaSummary(id: mangaId, title: title, cover: cover) }
    var place: String { "\(chapterLabel) · page \(page + 1)" }
}

extension SettingKey where Value == [MangaBookmark] {
    static let mangaBookmarks = SettingKey("manga.bookmarks", default: [])
}

/// The active profile's bookmarks, newest first.
@MainActor
enum MangaBookmarks {
    /// Settings have little room on tvOS.
    private static let limit = 200

    static var all: [MangaBookmark] { AppSettings.shared[.mangaBookmarks] }
    static func of(_ mangaID: String) -> [MangaBookmark] {
        let tracking = MangaTracking.shared, series = tracking.series(mangaID)
        return all.filter { $0.mangaId == mangaID || tracking.series($0.mangaId) == series }
    }
    static func at(_ chapterID: String, page: Int) -> MangaBookmark? { all.first { $0.chapterId == chapterID && $0.page == page } }

    static func add(_ bookmark: MangaBookmark) {
        guard at(bookmark.chapterId, page: bookmark.page) == nil else { return }
        AppSettings.shared[.mangaBookmarks] = Array(([bookmark] + all).prefix(limit))
    }
    static func remove(_ id: String) { AppSettings.shared[.mangaBookmarks] = all.filter { $0.id != id } }

    /// Opens the reader at the bookmark. False when its source no longer has the chapter.
    static func open(_ bookmark: MangaBookmark) async -> Bool {
        guard let chapters = try? await MangaCatalog.chapters(bookmark.mangaId).filter({ $0.externalURL == nil }),
              let chapter = chapters.first(where: { $0.id == bookmark.chapterId })
                ?? chapters.first(where: { $0.number != nil && $0.number == bookmark.chapterNumber }) else { return false }
        MangaReaderWindow.shared.open(MangaReaderSession(manga: bookmark.summary, chapters: chapters, chapterID: chapter.id,
                                                         page: bookmark.page, pagesThere: bookmark.totalPages))
        return true
    }
}
