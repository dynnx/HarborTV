import Foundation

/// One page of an OPDS catalogue (1.2 in Atom, 2.0 in JSON). Links are as written in the feed.
struct OPDSFeed: Sendable {
    struct Folder: Hashable, Sendable { var title: String; var href: String; var detail: String?; var cover: String? }
    struct File: Hashable, Sendable {
        enum Form: Sendable { case epub, cbz, other }
        var href: String; var form: Form
    }
    /// Pages read one by one from the server ("page streaming").
    struct Stream: Hashable, Sendable { var template: String; var count: Int; var lastRead: Int? }
    struct Publication: Hashable, Sendable {
        var id: String; var title: String
        var author: String?; var about: String?; var series: String?; var cover: String?; var published: Date?
        var files: [File] = []
        var stream: Stream?
        /// A list of pages to fetch first (OPDS 2 comics).
        var manifest: String?
        var isComic: Bool { stream != nil || manifest != nil || (!files.contains { $0.form == .epub } && files.contains { $0.form == .cbz }) }
        var epub: File? { files.first { $0.form == .epub } }
        var cbz: File? { files.first { $0.form == .cbz } }
        var isReadable: Bool { isComic || epub != nil }
    }
    struct Search: Hashable, Sendable { var href: String; /// The address is of a description that holds the real one.
        var isDescription: Bool }

    var title = ""
    var folders: [Folder] = []
    var publications: [Publication] = []
    var next: String?
    var search: Search?

    static func parse(_ data: Data) -> OPDSFeed? {
        let first = data.first { $0 > 32 && $0 < 128 }
        if first == UInt8(ascii: "{") { return (try? JSONSerialization.jsonObject(with: data) as? JSONObject).flatMap(fromJSON) }
        return BookXML.parse(data).flatMap(fromAtom)
    }

    private static func form(_ type: String, _ href: String) -> File.Form {
        let type = type.lowercased(), path = (href.split(separator: "?").first ?? "").lowercased()
        if type.contains("epub+zip") || (type.isEmpty || type.contains("octet-stream")) && path.hasSuffix(".epub") { return .epub }
        if type.contains("comicbook+zip") || type.contains("x-cbz") || path.hasSuffix(".cbz") { return .cbz }
        return .other
    }
    private static func isImage(_ rel: String) -> Bool { rel.contains("opds-spec.org/image") || rel.contains("opds-spec.org/cover") || rel.contains("thumbnail") || rel == "x-stanza-cover-image" }
    /// Buying, borrowing and samples are not the book itself.
    private static func isFile(_ rel: String) -> Bool {
        rel == "http://opds-spec.org/acquisition" || rel.hasSuffix("acquisition/open-access")
    }

    // MARK: 1.2

    private static func fromAtom(_ root: BookXML) -> OPDSFeed? {
        guard root.name == "feed" || root.name == "entry" else { return nil }
        var feed = OPDSFeed(title: root.first("title")?.words ?? "")
        if root.name == "entry" { feed.add(root); return feed }
        for link in root.all("link") {
            guard let href = link["href"]?.nilIfEmpty else { continue }
            let rel = link["rel"] ?? "", type = link["type"] ?? ""
            if rel == "next" { feed.next = href }
            if rel == "search", feed.search == nil || feed.search?.isDescription == true {
                feed.search = Search(href: href, isDescription: !href.contains("{") || type.contains("opensearchdescription"))
            }
        }
        root.all("entry").forEach { feed.add($0) }
        return feed
    }

    private mutating func add(_ entry: BookXML) {
        let links = entry.all("link").compactMap { l in l["href"]?.nilIfEmpty.map { (href: $0, rel: l["rel"] ?? "", type: l["type"] ?? "", node: l) } }
        let title = entry.first("title")?.words ?? "Untitled"
        let about = (entry.first("content") ?? entry.first("summary")).flatMap { $0.words }.flatMap { J.plain($0) }
        let images = links.filter { Self.isImage($0.rel) }
        // The small picture is enough for a card; a full cover can be many megabytes.
        let cover = (images.first { $0.rel.contains("thumbnail") } ?? images.first)?.href
        let stream = links.first { $0.rel.contains("opds-pse/stream") }.map {
            Stream(template: $0.href, count: Int($0.node["count"] ?? "") ?? 0, lastRead: $0.node["lastread"].flatMap { Int($0) })
        }
        let files = links.filter { Self.isFile($0.rel) }.map { File(href: $0.href, form: Self.form($0.type, $0.href)) }
        if stream?.count ?? 0 > 0 || !files.isEmpty {
            var p = Publication(id: entry.first("id")?.words ?? files.first?.href ?? title, title: title)
            p.author = entry.all("author").compactMap { $0.first("name")?.words }.prefix(3).joined(separator: ", ").nilIfEmpty
            p.about = about
            p.cover = cover
            p.published = J.date(entry.first("published")?.words ?? entry.first("issued")?.words)
            p.files = files
            p.stream = stream.flatMap { $0.count > 0 ? $0 : nil }
            publications.append(p)
        } else if let link = links.first(where: { $0.type.contains("atom+xml") && !["self", "up", "start", "related"].contains($0.rel) })
                    ?? links.first(where: { $0.rel == "subsection" || ($0.rel.isEmpty && $0.type.isEmpty) }) {
            folders.append(Folder(title: title, href: link.href, detail: about, cover: cover))
        }
    }

    // MARK: 2.0

    private static func fromJSON(_ root: JSONObject) -> OPDSFeed? {
        guard root["navigation"] != nil || root["publications"] != nil || root["groups"] != nil || root["catalogs"] != nil || root["metadata"] != nil && root["links"] != nil else { return nil }
        var feed = OPDSFeed(title: name(J.object(root["metadata"])["title"]) ?? "")
        for link in J.list(root["links"]) {
            guard let href = J.text(link["href"]) else { continue }
            let rel = rels(link)
            if rel.contains("next") { feed.next = href }
            if rel.contains("search") { feed.search = Search(href: href, isDescription: !href.contains("{")) }
        }
        feed.add(root)
        for group in J.list(root["groups"]) {
            // A group is a taste of a longer list: its own page is the folder.
            if let own = J.list(group["links"]).first(where: { rels($0).contains("self") }).flatMap({ J.text($0["href"]) }) {
                feed.folders.append(Folder(title: name(J.object(group["metadata"])["title"]) ?? "More", href: own))
            }
            feed.add(group)
        }
        var seen = Set<String>()
        feed.publications = feed.publications.filter { seen.insert($0.id).inserted }
        return feed
    }

    private mutating func add(_ node: JSONObject) {
        for link in J.list(node["navigation"]) + J.list(node["catalogs"]).compactMap({ c in
            J.list(c["links"]).first.map { $0.merging(["title": J.object(c["metadata"])["title"] ?? "Catalogue"]) { a, _ in a } }
        }) {
            guard let href = J.text(link["href"]) else { continue }
            folders.append(Folder(title: Self.name(link["title"]) ?? "Untitled", href: href))
        }
        publications += J.list(node["publications"]).compactMap(Self.publication)
    }

    private static func publication(_ raw: JSONObject) -> Publication? {
        let meta = J.object(raw["metadata"]), links = J.list(raw["links"]).filter { J.text($0["href"]) != nil }
        guard let title = name(meta["title"]) else { return nil }
        func href(_ link: JSONObject) -> String { J.text(link["href"]) ?? "" }
        func type(_ link: JSONObject) -> String { J.text(link["type"]) ?? "" }
        let own = links.first { rels($0).contains("self") }.map(href)
        var p = Publication(id: J.text(meta["identifier"]) ?? own ?? links.first.map(href) ?? title, title: title)
        p.author = names(meta["author"])
        p.about = J.plain(J.text(meta["description"]))
        p.series = (J.object(meta["belongsTo"])["series"]).flatMap { names($0) }
        p.published = J.date(meta["published"])
        p.files = links.filter { rels($0).contains(where: isFile) }.map { File(href: href($0), form: form(type($0), href($0))) }
        p.manifest = links.first { type($0).contains("divina+json") }.map(href)
        let images = J.list(raw["images"])
        p.cover = (images.filter { J.int($0["width"]) ?? 0 >= 200 }.min { (J.int($0["width"]) ?? 0) < (J.int($1["width"]) ?? 0) } ?? images.first).map(href)
        return p
    }

    /// The pages of a comic's manifest.
    static func pages(manifest data: Data) -> [String] {
        J.list(J.object(try? JSONSerialization.jsonObject(with: data))["readingOrder"]).compactMap { link in
            let type = J.text(link["type"]) ?? "image/"
            return type.hasPrefix("image/") ? J.text(link["href"]) : nil
        }
    }

    private static func rels(_ link: JSONObject) -> [String] { (link["rel"] as? [String]) ?? J.text(link["rel"]).map { [$0] } ?? [] }
    /// A name may be plain, or one per language.
    private static func name(_ v: Any?) -> String? {
        if let map = v as? JSONObject { return J.text(map["en"]) ?? map.sorted { $0.key < $1.key }.lazy.compactMap { J.text($0.value) }.first }
        return J.text(v)
    }
    private static func names(_ v: Any?) -> String? {
        let all = (v as? [Any]) ?? v.map { [$0] } ?? []
        return all.compactMap { one in (one as? JSONObject).flatMap { name($0["name"]) } ?? J.text(one) }.prefix(3).joined(separator: ", ").nilIfEmpty
    }

    // MARK: Searching

    /// Reads an OpenSearch description: the address to fill in.
    static func searchTemplate(_ data: Data) -> String? {
        let urls = BookXML.parse(data)?.all("url") ?? []
        return (urls.first { ($0["type"] ?? "").contains("opds-catalog") } ?? urls.first { ($0["type"] ?? "").contains("atom+xml") })?["template"]
    }

    /// Fills in "{searchTerms}" (Atom) or "{?query}" (JSON); anything else in braces is left out.
    static func fill(_ template: String, query: String) -> String {
        let value = OwnServerHTTP.encode(query)
        var out = template
        for match in template.matches(of: #/\{([^}]*)\}/#).reversed() {
            var inside = String(match.output.1), made = ""
            if inside.hasPrefix("?") || inside.hasPrefix("&") {
                let mark = inside.removeFirst()
                let names = inside.split(separator: ",").map(String.init)
                if let name = names.first(where: { $0 == "query" }) ?? names.first(where: { $0 == "title" }) ?? names.first { made = "\(mark)\(name)=\(value)" }
            } else if inside.hasPrefix("searchTerms") || inside == "query" { made = value }
            out.replaceSubrange(match.range, with: made)
        }
        return out
    }
}
