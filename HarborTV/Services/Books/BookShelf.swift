import Foundation
import Observation

/// A book or novel that was opened, and where the reader is in it.
struct BookShelfEntry: Codable, Hashable, Identifiable {
    enum Origin: Codable, Hashable { case book(BookItem), novel(NovelSummary) }
    var origin: Origin
    var title: String
    var author: String?
    var cover: String?
    var place: BookPlace
    /// The chapter's name, and how far through the whole book.
    var chapter: String?
    var progress: Double
    var finished = false

    var id: String {
        switch origin {
        case .book(let item): return item.id
        case .novel(let novel): return novel.id
        }
    }
}

extension SettingKey where Value == [BookShelfEntry] {
    static var bookShelf: SettingKey { SettingKey("books.shelf", default: []) }
}
extension SettingKey where Value == BookLook {
    static var bookLook: SettingKey { SettingKey("books.look", default: BookLook()) }
}

/// Reading positions, newest first, per profile. Kept in the settings because tvOS may clear everything else.
@MainActor
enum BookShelf {
    private static let limit = 80

    static var entries: [BookShelfEntry] { AppSettings.shared[.bookShelf] }
    static var reading: [BookShelfEntry] { entries.filter { !$0.finished } }
    static func entry(_ id: String) -> BookShelfEntry? { entries.first { $0.id == id } }

    static func keep(_ entry: BookShelfEntry) {
        var slim = entry
        // The long description can be asked for again; this list has to stay small.
        switch slim.origin {
        case .book(var item): item.about = nil; slim.origin = .book(item)
        case .novel(var novel): novel.about = nil; novel.genres = nil; slim.origin = .novel(novel)
        }
        AppSettings.shared[.bookShelf] = Array(([slim] + entries.filter { $0.id != slim.id }).prefix(limit))
    }
    static func remove(_ id: String) { AppSettings.shared[.bookShelf] = entries.filter { $0.id != id } }
}

/// How pages look. The sizes are made for a sofa three metres away.
struct BookLook: Codable, Hashable, Sendable {
    enum Paper: String, Codable, CaseIterable, Sendable {
        case night, dusk, sepia, paper
        var name: String {
            switch self {
            case .night: return "Black"
            case .dusk: return "Dark grey"
            case .sepia: return "Sepia"
            case .paper: return "White"
            }
        }
    }
    enum Face: String, Codable, CaseIterable, Sendable {
        case serif, sans, rounded
        var name: String {
            switch self {
            case .serif: return "Serif"
            case .sans: return "Plain"
            case .rounded: return "Rounded"
            }
        }
    }
    static let sizes = [34, 38, 42, 46, 52, 58, 66]
    var size = 46
    var paper = Paper.night
    var face = Face.serif
}
