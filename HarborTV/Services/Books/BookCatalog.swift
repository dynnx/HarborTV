import Foundation

/// A shelf on a server that can be opened: a library, a series, an author.
struct BookFolder: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var detail: String?
    var cover: String?
}

/// A book on a server, before it is downloaded.
struct BookItem: Codable, Hashable, Identifiable, Sendable {
    /// "<server>~<the server's own id>".
    var id: String
    var serverId: String
    var title: String
    var author: String?
    var series: String?
    var about: String?
    var cover: String?
    /// What the server needs to hand over the file.
    var file: String
    var fraction: Double?
    var finished = false
    /// A comic: it opens in the manga reader, and `file` is its chapter id there.
    var isComic = false
}

struct BookPage: Sendable {
    var folders: [BookFolder] = []
    var books: [BookItem] = []
    /// How many were left out because nothing here can open them (PDF, Kindle files).
    var unreadable = 0
    /// Passed back for the next page; nil at the end.
    var next: String?
}

/// Where somebody is in a book, in terms both this app and a server understand.
struct BookPlace: Codable, Hashable, Sendable {
    /// The part of the book, counted from 0.
    var part: Int
    /// Its file inside the book.
    var href: String?
    /// How far into the part, 0 to 1.
    var fraction: Double
    var updatedAt = Date()
}

/// A server with EPUB books on it.
protocol BookCatalog: Sendable {
    func open(_ folder: BookFolder?, next: String?) async throws -> BookPage
    func searchBooks(_ query: String) async throws -> [BookItem]
    func download(_ book: BookItem, to file: URL) async throws
    /// The place kept on the server, when it keeps one.
    func place(of book: BookItem) async -> BookPlace?
    func report(_ book: BookItem, at place: BookPlace, parts: Int, finished: Bool) async
}

extension BookCatalog {
    func place(of book: BookItem) async -> BookPlace? { nil }
    func report(_ book: BookItem, at place: BookPlace, parts: Int, finished: Bool) async {}
}
