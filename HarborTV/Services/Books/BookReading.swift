import Foundation

/// Something open in the reader: an EPUB, or a novel that comes chapter by chapter.
protocol BookReading: Sendable {
    /// What can be gone to from the list of chapters.
    var contents: [EPUBBook.Entry] { get }
    var partCount: Int { get }
    func document(_ part: Int) async throws -> BookDocument
    func image(_ address: String, part: Int) async -> Data?
    /// Where a place kept elsewhere is in here.
    func resolve(_ place: BookPlace) -> BookPlace?
    /// The place with what a server needs to find it again.
    func describe(_ place: BookPlace) -> BookPlace
    func report(_ place: BookPlace, finished: Bool) async
    /// Parts differ in length, so percentages count letters when that is known.
    func weight(_ part: Int) -> Double
}

extension BookReading {
    func weight(_ part: Int) -> Double { 1 }
    func heading(_ part: Int) -> String? { contents.last { $0.part <= part }?.title }
    /// 0 to 1 over the whole book.
    func overall(_ place: BookPlace) -> Double {
        let all = (0..<partCount).map(weight), total = all.reduce(0, +)
        guard total > 0, all.indices.contains(place.part) else { return 0 }
        return min(1, (all[..<place.part].reduce(0, +) + all[place.part] * place.fraction) / total)
    }
}

struct EPUBReading: BookReading {
    let item: BookItem
    let book: EPUBBook
    let catalog: (any BookCatalog)?

    var contents: [EPUBBook.Entry] { book.contents }
    var partCount: Int { book.parts.count }
    func document(_ part: Int) async throws -> BookDocument { book.document(part) }
    func image(_ address: String, part: Int) async -> Data? { address.hasPrefix("data:") ? BookImage.inline(address) : book.image(address) }
    func weight(_ part: Int) -> Double { Double(max(1, book.size(part))) }

    func resolve(_ place: BookPlace) -> BookPlace? {
        var place = place
        if let href = place.href, let part = book.part(of: href) { place.part = part }
        else if place.part < 0 { return nil }
        place.part = min(place.part, partCount - 1)
        place.href = book.parts[place.part].path
        return place
    }
    func describe(_ place: BookPlace) -> BookPlace {
        var place = place
        if book.parts.indices.contains(place.part) { place.href = book.parts[place.part].path }
        return place
    }
    func report(_ place: BookPlace, finished: Bool) async { await catalog?.report(item, at: place, parts: partCount, finished: finished) }
}

struct NovelReading: BookReading {
    let source: any NovelSource
    let novel: NovelSummary
    let chapters: [NovelChapter]
    let contents: [EPUBBook.Entry]

    init(source: any NovelSource, novel: NovelSummary, chapters: [NovelChapter]) {
        self.source = source; self.novel = novel; self.chapters = chapters
        contents = chapters.enumerated().map { .init(title: $0.element.title, part: $0.offset, anchor: nil, level: 0) }
    }

    var partCount: Int { chapters.count }
    func document(_ part: Int) async throws -> BookDocument {
        guard chapters.indices.contains(part) else { return BookDocument() }
        switch try await source.content(chapters[part], of: novel) {
        case .html(let html): return BookHTML.document(html)
        case .text(let text): return BookHTML.document(text: text)
        }
    }
    func image(_ address: String, part: Int) async -> Data? {
        if address.hasPrefix("data:") { return BookImage.inline(address) }
        return chapters.indices.contains(part) ? await source.picture(address, in: chapters[part]) : nil
    }
    /// New chapters can be put in before old ones, so the place is found by its chapter and not by its number.
    func resolve(_ place: BookPlace) -> BookPlace? {
        var place = place
        if let href = place.href {
            guard let part = chapters.firstIndex(where: { $0.key == href }) else { return nil }
            place.part = part
        }
        return chapters.indices.contains(place.part) ? place : nil
    }
    func describe(_ place: BookPlace) -> BookPlace {
        var place = place
        if chapters.indices.contains(place.part) { place.href = chapters[place.part].key }
        return place
    }
    func report(_ place: BookPlace, finished: Bool) async {}
}

enum BookImage {
    /// "data:image/png;base64,…"
    static func inline(_ address: String) -> Data? {
        guard let comma = address.firstIndex(of: ","), address[..<comma].contains("base64") else { return nil }
        return Data(base64Encoded: String(address[address.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }
}
