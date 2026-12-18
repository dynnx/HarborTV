import Foundation

/// An add-on made for LNReader as a place to read novels from. `NovelSource` is the same in the iPhone app.
actor ForeignNovelSource: NovelSource {
    nonisolated let id: String
    nonisolated let name: String
    nonisolated var symbol: String { "puzzlepiece.extension" }
    private let plugin: ForeignPlugin
    private let web: ForeignWeb
    /// Where each page of a listing starts: the add-on counts titles, the room counts pages.
    private var starts: [String: [Int]] = [:]
    private var pictureHeaders: [String: String] = [:]

    init(id: String, name: String, plugin: ForeignPlugin, web: ForeignWeb) {
        self.id = id
        self.name = name
        self.plugin = plugin
        self.web = web
    }

    private func page(_ number: Int, of listing: String, _ ask: (Int) async throws -> [ForeignTitle]) async throws -> [NovelSummary] {
        if number <= 1 { starts[listing] = [0] }
        guard let from = starts[listing], number >= 1, number <= from.count else { return [] }
        let titles = try await ask(from[number - 1])
        starts[listing] = from.prefix(number) + (titles.isEmpty ? [] : [from[number - 1] + titles.count])
        return titles.map(summary)
    }
    private func summary(_ t: ForeignTitle) -> NovelSummary {
        NovelSummary(sourceId: id, key: t.id, title: t.title, author: t.author, cover: t.cover, about: t.description, status: t.status,
                     genres: t.genres.isEmpty ? nil : t.genres)
    }

    func popular(page number: Int) async throws -> [NovelSummary] {
        try await page(number, of: "") { try await plugin.popular(offset: $0, web: web) }
    }
    func search(_ query: String, page number: Int) async throws -> [NovelSummary] {
        try await page(number, of: "?" + query) { try await plugin.search(query, offset: $0, web: web) }
    }
    func detail(_ novel: NovelSummary) async throws -> NovelSummary {
        guard var full = try await plugin.detail(novel.key, web: web).map(summary) else { return novel }
        // What is saved is found again by this.
        full.key = novel.key
        full.cover = full.cover ?? novel.cover
        full.author = full.author ?? novel.author
        return full
    }
    func chapters(_ novel: NovelSummary) async throws -> [NovelChapter] {
        try await plugin.chapters(novel.key).map { c in
            NovelChapter(key: c.id, title: c.title ?? c.chapter.map { "Chapter \($0)" } ?? "Chapter", number: c.chapter.flatMap(Double.init), publishedAt: c.publishedAt)
        }
    }
    func content(_ chapter: NovelChapter, of novel: NovelSummary) async throws -> NovelContent {
        let got = try await plugin.content(chapter.key, web: web)
        pictureHeaders = got.headers
        guard !got.text.isEmpty || !got.pictures.isEmpty else { throw ForeignError(message: "\(name) sent nothing for this chapter.") }
        guard !got.pictures.isEmpty else { return .text(got.text) }
        func safe(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        // The text doesn't say where the pictures were, so they come first, as a light novel's do.
        return .html(got.pictures.map { "<p><img src=\"\(safe($0))\"></p>" }.joined()
                     + got.text.components(separatedBy: "\n\n").map { "<p>\(safe($0))</p>" }.joined())
    }
    func picture(_ address: String, in chapter: NovelChapter) async -> Data? {
        guard let answer = try? await web.send(.init(url: address, headers: pictureHeaders.merging(["Accept": "image/*"]) { $1 }, timeout: 20)), answer.isOK else { return nil }
        return answer.body
    }
}
