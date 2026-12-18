import Foundation

/// Words of one style.
struct BookRun: Hashable, Sendable {
    var text: String
    var bold = false
    var italic = false
}

/// A paragraph, heading or picture of a chapter.
struct BookBlock: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case heading(Int), text, quote, item(String), verbatim, rule
        /// A picture by its address inside the book.
        case image(String)
    }
    var kind: Kind
    var runs: [BookRun] = []
    var centered = false

    var text: String { runs.map(\.text).joined() }
}

/// A chapter as blocks. tvOS has no web view, so books are laid out by Harbor itself.
struct BookDocument: Hashable, Sendable {
    var blocks: [BookBlock] = []
    /// Named places ("#chapter-3") and the block each is at.
    var anchors: [String: Int] = [:]

    var isEmpty: Bool { blocks.isEmpty }
    var plainText: String {
        blocks.compactMap { block in
            if case .image = block.kind { return nil }
            if case .item(let mark) = block.kind { return "\(mark) \(block.text)" }
            return block.kind == .rule ? "* * *" : block.text
        }.joined(separator: "\n")
    }
}

/// Turns a chapter's HTML, or plain text, into blocks.
enum BookHTML {
    static func plainText(_ html: String) -> String { document(html).plainText }

    static func document(text: String) -> BookDocument {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Text wrapped at a fixed width has an empty line between paragraphs; other text has one line each.
        let wrapped = text.contains(#/\n[ \t]*\n/#) && text.split(separator: "\n").filter { $0.count > 90 }.isEmpty
        let parts = wrapped ? text.split(separator: #/\n[ \t]*\n/#).map { $0.replacingOccurrences(of: "\n", with: " ") } : text.split(separator: "\n").map(String.init)
        return BookDocument(blocks: parts.compactMap { part in
            let words = part.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !words.isEmpty else { return nil }
            if words.allSatisfy({ "*-_=~#·• ".contains($0) }) { return BookBlock(kind: .rule) }
            return BookBlock(kind: .text, runs: [BookRun(text: words)])
        })
    }

    static func document(_ html: String) -> BookDocument {
        var builder = Builder()
        let bytes = Array(html.utf8), count = bytes.count
        var i = 0
        while i < count {
            guard bytes[i] == UInt8(ascii: "<") else {
                var j = i
                while j < count, bytes[j] != UInt8(ascii: "<") { j += 1 }
                builder.text(entities(String(decoding: bytes[i..<j], as: UTF8.self)))
                i = j
                continue
            }
            if starts(bytes, i, "<!--") { i = find(bytes, i + 4, "-->"); continue }
            if starts(bytes, i, "<![CDATA[") {
                let end = find(bytes, i + 9, "]]>")
                builder.text(String(decoding: bytes[min(i + 9, count)..<max(min(i + 9, count), min(end, count) - (end <= count && starts(bytes, end - 3, "]]>") ? 3 : 0))], as: UTF8.self))
                i = end
                continue
            }
            let next = i + 1 < count ? bytes[i + 1] : 0
            guard next == UInt8(ascii: "/") || next == UInt8(ascii: "!") || next == UInt8(ascii: "?") || isLetter(next) else {
                builder.text("<")
                i += 1
                continue
            }
            if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") { i = find(bytes, i, ">"); continue }
            let tag = readTag(bytes, &i)
            // Their contents are not words.
            if !tag.closes, !tag.selfClosing, ["script", "style", "title", "template", "rt", "rp"].contains(tag.name) {
                i = find(bytes, i, "</" + tag.name)
                i = i < count ? find(bytes, i, ">") : count
                continue
            }
            builder.tag(tag)
        }
        return builder.finish()
    }

    // MARK: Tags

    struct Tag { var name: String; var attributes: [String: String] = [:]; var closes = false; var selfClosing = false }

    private static func isLetter(_ b: UInt8) -> Bool { (b | 32) >= 97 && (b | 32) <= 122 }
    private static func isSpace(_ b: UInt8) -> Bool { b == 32 || (b >= 9 && b <= 13) }
    private static func starts(_ bytes: [UInt8], _ at: Int, _ text: String) -> Bool {
        let want = Array(text.utf8)
        guard at >= 0, at + want.count <= bytes.count else { return false }
        for (k, w) in want.enumerated() {
            let b = bytes[at + k]
            if b != w, !(isLetter(b) && isLetter(w) && b | 32 == w | 32) { return false }
        }
        return true
    }
    /// Just past the next `text`, or the end.
    private static func find(_ bytes: [UInt8], _ from: Int, _ text: String) -> Int {
        var i = from
        let first = text.utf8.first!, length = text.utf8.count
        while i + length <= bytes.count {
            if bytes[i] | 32 == first | 32, starts(bytes, i, text) { return i + length }
            i += 1
        }
        return bytes.count
    }

    private static func readTag(_ b: [UInt8], _ i: inout Int) -> Tag {
        let n = b.count
        i += 1
        var tag = Tag(name: "")
        if i < n, b[i] == UInt8(ascii: "/") { tag.closes = true; i += 1 }
        var start = i
        while i < n, !isSpace(b[i]), b[i] != UInt8(ascii: ">"), b[i] != UInt8(ascii: "/") { i += 1 }
        tag.name = String(decoding: b[start..<i], as: UTF8.self).lowercased()
        if let colon = tag.name.lastIndex(of: ":") { tag.name = String(tag.name[tag.name.index(after: colon)...]) }
        while i < n, b[i] != UInt8(ascii: ">") {
            if isSpace(b[i]) { i += 1; continue }
            if b[i] == UInt8(ascii: "/") { tag.selfClosing = true; i += 1; continue }
            tag.selfClosing = false
            start = i
            while i < n, !isSpace(b[i]), b[i] != UInt8(ascii: "="), b[i] != UInt8(ascii: ">"), b[i] != UInt8(ascii: "/") { i += 1 }
            if i == start { i += 1; continue }
            var name = String(decoding: b[start..<i], as: UTF8.self).lowercased()
            if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
            while i < n, isSpace(b[i]) { i += 1 }
            var value = ""
            if i < n, b[i] == UInt8(ascii: "=") {
                i += 1
                while i < n, isSpace(b[i]) { i += 1 }
                if i < n, b[i] == UInt8(ascii: "\"") || b[i] == UInt8(ascii: "'") {
                    let quote = b[i]
                    i += 1
                    start = i
                    while i < n, b[i] != quote { i += 1 }
                    value = String(decoding: b[start..<i], as: UTF8.self)
                    if i < n { i += 1 }
                } else {
                    start = i
                    while i < n, !isSpace(b[i]), b[i] != UInt8(ascii: ">") { i += 1 }
                    value = String(decoding: b[start..<i], as: UTF8.self)
                }
            }
            if tag.attributes[name] == nil { tag.attributes[name] = value.contains("&") ? entities(value) : value }
        }
        if i < n { i += 1 }
        return tag
    }

    // MARK: Building

    private struct Builder {
        private var document = BookDocument()
        private var runs: [BookRun] = []
        private var bold = 0, italic = 0, verbatim = 0, centre: [Bool] = []
        private var heading: Int?
        private var quotes = 0
        /// The next number of each open list; nil for bullets.
        private var lists: [Int?] = []
        private var mark: String?
        private var pending: [String] = []

        private static let blocks: Set<String> = ["p", "div", "section", "article", "header", "footer", "main", "aside", "nav", "figure", "figcaption", "table",
                                                  "tr", "dl", "dt", "dd", "body", "address", "fieldset", "form", "center", "caption", "details", "summary", "hgroup"]

        mutating func text(_ raw: String) {
            if verbatim > 0 { append(raw); return }
            var out = "", space = false
            let holds = runs.last.map { !$0.text.hasSuffix(" ") && !$0.text.hasSuffix("\n") } ?? false
            for c in raw.unicodeScalars {
                if c == " " || c == "\n" || c == "\t" || c == "\r" || c == "\u{0C}" { space = true; continue }
                if space { if !out.isEmpty || holds { out.append(" ") }; space = false }
                if c != "\u{AD}" { out.unicodeScalars.append(c) }
            }
            if space, !out.isEmpty || holds { out.append(" ") }
            append(out)
        }

        private mutating func append(_ text: String) {
            guard !text.isEmpty else { return }
            let b = bold > 0, i = italic > 0
            if let last = runs.last, last.bold == b, last.italic == i { runs[runs.count - 1].text += text }
            else { runs.append(BookRun(text: text, bold: b, italic: i)) }
        }

        private mutating func close() {
            var kept = runs
            runs = []
            while let last = kept.last {
                let trimmed = last.text.replacing(#/\s+$/#, with: "")
                if trimmed.isEmpty { kept.removeLast() } else { kept[kept.count - 1].text = trimmed; break }
            }
            if verbatim == 0, let first = kept.first { kept[0].text = first.text.replacing(#/^[ \n\t]+/#, with: "") }
            guard kept.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{A0}\u{200B}\u{FEFF}"))).isEmpty }) else { return }
            let kind: BookBlock.Kind = if let heading { .heading(heading) } else if let mark { .item(mark) } else if verbatim > 0 { .verbatim } else if quotes > 0 { .quote } else { .text }
            mark = nil
            add(BookBlock(kind: kind, runs: kept, centered: centre.last ?? false))
        }

        private mutating func add(_ block: BookBlock) {
            for name in pending where document.anchors[name] == nil { document.anchors[name] = document.blocks.count }
            pending = []
            if block.kind == .rule, document.blocks.last?.kind == .rule || document.blocks.isEmpty { return }
            document.blocks.append(block)
        }

        mutating func tag(_ tag: Tag) {
            if !tag.closes, let id = tag.attributes["id"] ?? (tag.name == "a" ? tag.attributes["name"] : nil), !id.isEmpty { pending.append(id) }
            let step = tag.closes ? -1 : 1
            switch tag.name {
            case "b", "strong", "th": if !tag.selfClosing { bold = max(0, bold + step) }
            case "i", "em", "cite", "dfn", "var": if !tag.selfClosing { italic = max(0, italic + step) }
            case "br": if !tag.closes { append("\n") }
            case "hr": if !tag.closes { close(); add(BookBlock(kind: .rule)) }
            case "img", "image":
                guard !tag.closes, let source = (tag.attributes["src"] ?? tag.attributes["href"])?.nilIfEmpty else { return }
                // Small signs between words would break the sentence over two pages.
                if let h = tag.attributes["height"].flatMap({ Int($0) }), h < 48, !runs.isEmpty { return }
                close()
                add(BookBlock(kind: .image(source)))
            case "td": if tag.closes { append("  ") }
            case "pre": close(); verbatim = max(0, verbatim + step)
            case "blockquote": close(); quotes = max(0, quotes + step)
            case "ul", "ol":
                close()
                if tag.closes { _ = lists.popLast() } else { lists.append(tag.name == "ol" ? (Int(tag.attributes["start"] ?? "") ?? 1) as Int? : nil as Int?) }
            case "li":
                close()
                mark = nil
                guard !tag.closes else { return }
                if let number = lists.last ?? nil { mark = "\(number)."; lists[lists.count - 1] = number + 1 } else { mark = "•" }
            case "h1", "h2", "h3", "h4", "h5", "h6":
                close()
                heading = tag.closes ? nil : Int(tag.name.dropFirst())
                centred(tag)
            default:
                guard Self.blocks.contains(tag.name) else { return }
                close()
                centred(tag)
            }
        }

        private mutating func centred(_ tag: Tag) {
            if tag.selfClosing { return }
            if tag.closes { _ = centre.popLast(); return }
            let style = (tag.attributes["style"] ?? "").replacingOccurrences(of: " ", with: "").lowercased()
            let align = tag.attributes["align"]?.lowercased()
            if style.contains("text-align:center") || align == "center" || tag.name == "center" { centre.append(true) }
            else if style.contains("text-align:") || align != nil { centre.append(false) }
            else { centre.append(centre.last ?? false) }
        }

        mutating func finish() -> BookDocument {
            close()
            for name in pending where document.anchors[name] == nil { document.anchors[name] = max(0, document.blocks.count - 1) }
            while document.blocks.last?.kind == .rule { document.blocks.removeLast() }
            return document
        }
    }

    // MARK: Entities

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}",
        "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„", "laquo": "«", "raquo": "»",
        "lsaquo": "‹", "rsaquo": "›", "hellip": "…", "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "sect": "§", "para": "¶",
        "dagger": "†", "Dagger": "‡", "times": "×", "divide": "÷", "plusmn": "±", "frac12": "½", "frac14": "¼", "frac34": "¾", "pound": "£", "euro": "€",
        "cent": "¢", "yen": "¥", "iexcl": "¡", "iquest": "¿", "szlig": "ß", "shy": "\u{AD}", "zwnj": "\u{200C}", "zwj": "\u{200D}", "prime": "′", "Prime": "″",
        "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "minus": "−", "infin": "∞", "hearts": "♥", "ordf": "ª", "ordm": "º", "sup2": "²", "sup3": "³",
        "AElig": "Æ", "aelig": "æ", "OElig": "Œ", "oelig": "œ", "Oslash": "Ø", "oslash": "ø", "ETH": "Ð", "eth": "ð", "THORN": "Þ", "thorn": "þ", "Yuml": "Ÿ",
        "Scaron": "Š", "scaron": "š",
    ]
    /// "eacute" is e with an acute; composed here instead of listed.
    private static let accents: [(String, String)] = [("grave", "\u{300}"), ("acute", "\u{301}"), ("circ", "\u{302}"), ("tilde", "\u{303}"), ("uml", "\u{308}"),
                                                       ("ring", "\u{30A}"), ("cedil", "\u{327}"), ("caron", "\u{30C}")]

    private static func character(_ name: Substring) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let code = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            guard var code else { return nil }
            // Old pages number these as Windows does.
            if let fixed = [0x85: 0x2026, 0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014][code] as UInt32? { code = fixed }
            return code == 0 ? "\u{FFFD}" : Unicode.Scalar(code).map { String(Character($0)) } ?? "\u{FFFD}"
        }
        if let hit = named[String(name)] { return hit }
        guard let letter = name.first, let accent = accents.first(where: { $0.0 == name.dropFirst() }) else { return nil }
        return (String(letter) + accent.1).precomposedStringWithCanonicalMapping
    }

    static func entities(_ text: String) -> String { replace(text) { character($0) } }

    /// For the XML reader: named entities become characters, and an ampersand that starts nothing is written out.
    static func mendEntities(_ text: String) -> String {
        replace(text, loose: "&amp;") { ["amp", "lt", "gt", "quot", "apos"].contains($0) || $0.hasPrefix("#") ? "&\($0);" : character($0) }
    }

    private static func replace(_ text: String, loose: String = "&", _ value: (Substring) -> String?) -> String {
        guard text.utf8.contains(UInt8(ascii: "&")) else { return text }
        var out = "", rest = Substring(text)
        while let at = rest.firstIndex(of: "&") {
            out += rest[..<at]
            let after = rest.index(after: at)
            if let end = rest[after...].prefix(32).firstIndex(of: ";"), let made = value(rest[after..<end]) {
                out += made
                rest = rest[rest.index(after: end)...]
            } else {
                out += loose
                rest = rest[after...]
            }
        }
        return out + rest
    }
}
