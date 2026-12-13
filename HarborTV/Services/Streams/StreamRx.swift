import Foundation

/// A compiled regular expression with JavaScript-like helpers. Offsets are UTF-16, as in the upstream parser.
struct StreamRx: @unchecked Sendable {
    struct Match {
        let groups: [String?]
        let location: Int
        let length: Int
        subscript(index: Int) -> String? { index < groups.count ? groups[index] : nil }
        var text: String { groups[0] ?? "" }
        var end: Int { location + length }
    }

    let regex: NSRegularExpression

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        // Patterns are compile-time constants ported from upstream; a typo is a programmer error.
        regex = try! NSRegularExpression(pattern: pattern, options: options)
    }

    /// Case-insensitive.
    static func i(_ pattern: String) -> StreamRx { StreamRx(pattern, [.caseInsensitive]) }
    /// Case-insensitive, `^`/`$` match at line breaks.
    static func im(_ pattern: String) -> StreamRx { StreamRx(pattern, [.caseInsensitive, .anchorsMatchLines]) }

    func test(_ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    func first(_ text: String) -> Match? {
        let ns = text as NSString
        guard let result = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Self.match(result, ns)
    }

    func all(_ text: String) -> [Match] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { Self.match($0, ns) }
    }

    func replacing(_ text: String, with template: String = "") -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length),
                                       withTemplate: template)
    }

    private static func match(_ result: NSTextCheckingResult, _ ns: NSString) -> Match {
        var groups: [String?] = []
        groups.reserveCapacity(result.numberOfRanges)
        for index in 0..<result.numberOfRanges {
            let range = result.range(at: index)
            groups.append(range.location == NSNotFound ? nil : ns.substring(with: range))
        }
        return Match(groups: groups, location: result.range.location, length: result.range.length)
    }
}

extension String {
    /// The first `count` UTF-16 units, never splitting a surrogate pair.
    func streamPrefix(utf16 count: Int) -> String {
        let ns = self as NSString
        guard count < ns.length else { return self }
        guard count > 0 else { return "" }
        return ns.substring(with: ns.rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: count)))
    }
}
