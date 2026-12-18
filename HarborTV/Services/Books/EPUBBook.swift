import Foundation

/// An EPUB file opened for reading.
struct EPUBBook: Sendable {
    struct Part: Hashable, Sendable { var path: String; var isText = true }
    /// A line of the book's own table of contents.
    struct Entry: Hashable, Sendable { var title: String; var part: Int; var anchor: String?; var level: Int }

    let title: String?
    let author: String?
    let parts: [Part]
    let contents: [Entry]
    let coverPath: String?
    private let zip: ZipArchive

    init(file: URL) throws {
        guard let zip = ZipArchive(url: file) else { throw OwnServerError.plain("This file isn't a book Harbor can open, or it didn't download completely.") }
        try self.init(zip: zip)
    }

    init(zip: ZipArchive) throws {
        self.zip = zip
        guard !Self.isLocked(zip) else { throw OwnServerError.plain("This book is copy protected by the shop it came from, so only that shop's app can open it.") }
        let listed = zip.read("META-INF/container.xml").flatMap(BookXML.parse)?.deep("rootfile")?["full-path"]
        guard let packagePath = listed ?? zip.entries.first(where: { $0.name.lowercased().hasSuffix(".opf") })?.name,
              let package = zip.read(packagePath).flatMap(BookXML.parse) else { throw OwnServerError.plain("This book has no readable contents.") }

        var items: [String: (path: String, type: String, properties: String)] = [:]
        for item in package.first("manifest")?.all("item") ?? [] {
            guard let id = item["id"], let href = item["href"] else { continue }
            items[id] = (Self.resolve(href, from: packagePath).path, item["media-type"] ?? "", item["properties"] ?? "")
        }
        let spine = package.first("spine")
        var parts: [Part] = [], seen = Set<String>()
        for reference in spine?.all("itemref") ?? [] {
            guard let id = reference["idref"], let item = items[id], zip.has(item.path), seen.insert(item.path).inserted else { continue }
            let isText = item.type.contains("html") || item.type.contains("xml") && !item.type.contains("svg") || item.type.isEmpty
            guard isText || item.type.hasPrefix("image/") else { continue }
            parts.append(Part(path: item.path, isText: isText))
        }
        guard !parts.isEmpty else { throw OwnServerError.plain("This book has no pages with text.") }

        let meta = package.first("metadata")
        title = meta?.first("title")?.words
        author = meta?.all("creator").compactMap(\.words).prefix(3).joined(separator: ", ").nilIfEmpty
        self.parts = parts
        let coverID = meta?.all("meta").first { $0["name"] == "cover" }?["content"]
        coverPath = items.values.first { $0.properties.contains("cover-image") }?.path ?? coverID.flatMap { items[$0]?.path }

        let order = Dictionary(parts.enumerated().map { ($0.element.path.lowercased(), $0.offset) }) { a, _ in a }
        var contents: [Entry] = []
        if let nav = items.values.first(where: { $0.properties.split(separator: " ").contains("nav") })?.path, let data = zip.read(nav), let tree = BookXML.parse(data) {
            contents = Self.navigation(tree, at: nav, order)
        }
        if contents.isEmpty, let ncx = (spine?["toc"].flatMap { items[$0]?.path }) ?? items.values.first(where: { $0.type.contains("ncx") })?.path,
           let map = zip.read(ncx).flatMap(BookXML.parse)?.first("navmap") {
            func walk(_ node: BookXML, _ level: Int) {
                for point in node.all("navpoint") {
                    if let name = point.first("navlabel")?.words, let source = point.first("content")?["src"],
                       let made = Self.entry(name, source, from: ncx, order, level) { contents.append(made) }
                    walk(point, level + 1)
                }
            }
            walk(map, 0)
        }
        self.contents = contents.isEmpty ? parts.indices.map { Entry(title: "Part \($0 + 1)", part: $0, anchor: nil, level: 0) } : contents
    }

    /// Protected books say which files are scrambled; scrambled fonts are normal and don't matter here.
    private static func isLocked(_ zip: ZipArchive) -> Bool {
        if zip.has("META-INF/license.lcpl") { return true }
        guard let tree = zip.read("META-INF/encryption.xml").flatMap(BookXML.parse) else { return false }
        return tree.all("encrypteddata").contains { data in
            let method = data.first("encryptionmethod")?["algorithm"] ?? ""
            return !method.contains("obfuscation") && !method.contains("adobe.com/pdf/enc#RC")
        }
    }

    private static func navigation(_ tree: BookXML, at path: String, _ order: [String: Int]) -> [Entry] {
        func navs(_ node: BookXML) -> [BookXML] { node.children.flatMap { $0.name == "nav" ? [$0] : navs($0) } }
        let all = navs(tree)
        guard let list = (all.first { $0["type"]?.contains("toc") == true } ?? all.first)?.deep("ol") else { return [] }
        var out: [Entry] = []
        func walk(_ list: BookXML, _ level: Int) {
            for item in list.all("li") {
                if let link = item.first("a") ?? item.children.first(where: { $0.name != "ol" })?.deep("a"), let href = link["href"], let name = link.words,
                   let made = entry(name, href, from: path, order, level) { out.append(made) }
                if let below = item.first("ol") { walk(below, level + 1) }
            }
        }
        walk(list, 0)
        return out
    }

    private static func entry(_ title: String, _ href: String, from path: String, _ order: [String: Int], _ level: Int) -> Entry? {
        let target = resolve(href, from: path)
        guard let part = order[target.path.lowercased()] else { return nil }
        return Entry(title: title.split(whereSeparator: \.isWhitespace).joined(separator: " "), part: part, anchor: target.anchor, level: min(level, 3))
    }

    /// A link inside the book as a path in the file and the place in it.
    static func resolve(_ href: String, from path: String) -> (path: String, anchor: String?) {
        let split = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let anchor = split.count > 1 ? (split[1].removingPercentEncoding ?? split[1]).nilIfEmpty : nil
        let file = (split[0].split(separator: "?").first.map(String.init) ?? "")
        if file.isEmpty { return (path, anchor) }
        let name = file.removingPercentEncoding ?? file
        var parts = name.hasPrefix("/") ? [] : path.split(separator: "/").dropLast().map(String.init)
        for piece in name.split(separator: "/") {
            if piece == ".." { _ = parts.popLast() } else if piece != "." { parts.append(String(piece)) }
        }
        return (parts.joined(separator: "/"), anchor)
    }

    // MARK: Reading

    func document(_ part: Int) -> BookDocument {
        guard parts.indices.contains(part) else { return BookDocument() }
        let path = parts[part].path
        guard parts[part].isText else { return BookDocument(blocks: [BookBlock(kind: .image(path))]) }
        guard let data = zip.read(path) else { return BookDocument() }
        var document = BookHTML.document(Self.text(data))
        for i in document.blocks.indices {
            if case .image(let source) = document.blocks[i].kind, !source.hasPrefix("data:") { document.blocks[i].kind = .image(Self.resolve(source, from: path).path) }
        }
        return document
    }

    static func text(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) ?? "" }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    func image(_ path: String) -> Data? { zip.read(path) }
    /// How long a part is, in bytes.
    func size(_ part: Int) -> Int { parts.indices.contains(part) && parts[part].isText ? zip.size(parts[part].path) ?? 1 : 1 }

    /// The title of the place, from the table of contents: the last line at or before it.
    func heading(part: Int) -> String? { contents.last { $0.part <= part }?.title }

    /// The part a file of the book is, however its path was written down.
    func part(of href: String) -> Int? {
        let wanted = (href.split(separator: "#").first.map(String.init) ?? href).removingPercentEncoding ?? href
        return parts.firstIndex { $0.path == wanted } ?? parts.firstIndex { $0.path.hasSuffix("/" + wanted) || wanted.hasSuffix("/" + $0.path) }
    }
}
