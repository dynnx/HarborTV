import Foundation
import Observation

/// A place novels can be read from, chapter by chapter: a site extension, for one. The reader and the Books room only
/// know this, so a new kind of source plugs in by answering it and calling `NovelSources.shared.register`.
/// The iPhone app has the same protocol.
protocol NovelSource: Sendable {
    /// Stable, and without "~": it is part of every saved novel's id.
    var id: String { get }
    var name: String { get }
    /// An SF Symbol for lists.
    var symbol: String { get }
    /// Pages count from 1; an empty answer is the end.
    func popular(page: Int) async throws -> [NovelSummary]
    func search(_ query: String, page: Int) async throws -> [NovelSummary]
    func detail(_ novel: NovelSummary) async throws -> NovelSummary
    /// In reading order.
    func chapters(_ novel: NovelSummary) async throws -> [NovelChapter]
    func content(_ chapter: NovelChapter, of novel: NovelSummary) async throws -> NovelContent
    /// A picture inside a chapter, by the address written there. Without an answer it is left out.
    func picture(_ address: String, in chapter: NovelChapter) async -> Data?
}

extension NovelSource {
    var symbol: String { "text.book.closed" }
    func picture(_ address: String, in chapter: NovelChapter) async -> Data? { nil }
}

struct NovelSummary: Codable, Hashable, Identifiable, Sendable {
    var sourceId: String
    /// The source's own name for it, usually a path.
    var key: String
    var title: String
    var author: String?
    var cover: String?
    var about: String?
    var status: String?
    var genres: [String]?
    var id: String { "\(sourceId)~\(key)" }
}

struct NovelChapter: Codable, Hashable, Identifiable, Sendable {
    var key: String
    var title: String
    var number: Double?
    var publishedAt: Date?
    var id: String { key }
}

/// A chapter as the source hands it over.
enum NovelContent: Sendable { case html(String), text(String) }

@MainActor @Observable
final class NovelSources {
    static let shared = NovelSources()
    private(set) var all: [any NovelSource] = []
    private init() {}

    /// Adds a source, or replaces the one with the same id.
    func register(_ source: any NovelSource) {
        if let i = all.firstIndex(where: { $0.id == source.id }) { all[i] = source } else { all.append(source) }
    }
    func remove(_ id: String) { all.removeAll { $0.id == id } }
    func source(_ id: String) -> (any NovelSource)? { all.first { $0.id == id } }
}
