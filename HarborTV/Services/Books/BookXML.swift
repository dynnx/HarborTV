import Foundation

/// A small XML tree for feeds and the files that describe an EPUB. Names come without their prefix.
final class BookXML {
    let name: String
    let attributes: [String: String]
    fileprivate(set) var children: [BookXML] = []
    /// The text directly inside, and of everything below.
    fileprivate(set) var text = ""
    fileprivate var pieces: [String] = []

    fileprivate init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }

    subscript(_ attribute: String) -> String? { attributes[attribute.lowercased()] }
    func all(_ name: String) -> [BookXML] { children.filter { $0.name == name } }
    func first(_ name: String) -> BookXML? { children.first { $0.name == name } }
    func deep(_ name: String) -> BookXML? {
        for child in children {
            if child.name == name { return child }
            if let hit = child.deep(name) { return hit }
        }
        return nil
    }
    var words: String? { text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }

    static func parse(_ data: Data) -> BookXML? {
        if let tree = Reader().run(data) { return tree }
        // HTML's own entities ("&nbsp;") and loose ampersands stop an XML reader.
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        return Reader().run(Data(BookHTML.mendEntities(text).utf8))
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private var stack: [BookXML] = []
        private var root: BookXML?

        func run(_ data: Data) -> BookXML? {
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            return parser.parse() ? root : nil
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let node = BookXML(name.lowercased(), Dictionary(attributes.map { key, value in
                ((key.split(separator: ":").last.map(String.init) ?? key).lowercased(), value)
            }) { a, _ in a })
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let node = stack.popLast() else { return }
            node.text = node.pieces.joined()
            stack.last?.pieces.append(node.text)
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.pieces.append(string) }
        func parser(_ parser: XMLParser, foundCDATA block: Data) { stack.last?.pieces.append(String(decoding: block, as: UTF8.self)) }
    }
}
