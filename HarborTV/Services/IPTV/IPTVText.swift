import Foundation

/// A compiled pattern. Upstream's matching rules are regular expressions, and NSRegularExpression accepts
/// the same syntax, so they are ported verbatim instead of being re-derived by hand.
struct IPTVRegex: @unchecked Sendable {
    let regex: NSRegularExpression

    init(_ pattern: String, caseInsensitive: Bool = false) {
        // Patterns are compile-time constants; an invalid one is a programming error caught on first use.
        regex = try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    func matches(_ string: String) -> Bool {
        regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil
    }

    /// Capture groups of the first match (index 0 is the whole match); nil entries are groups that did not participate.
    func groups(_ string: String) -> [String?]? {
        guard let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: string).map { String(string[$0]) }
        }
    }

    func firstRange(_ string: String) -> Range<String.Index>? {
        guard let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) else { return nil }
        return Range(match.range, in: string)
    }

    func replacing(_ string: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: string, range: NSRange(string.startIndex..., in: string), withTemplate: template)
    }

    /// Replace only the first match (JavaScript `replace` with a non-global pattern).
    func replacingFirst(_ string: String, with replacement: String) -> String {
        guard let range = firstRange(string) else { return string }
        return string.replacingCharacters(in: range, with: replacement)
    }

    func replacing(_ string: String, _ transform: ([String?]) -> String) -> String {
        let ns = string as NSString
        let all = regex.matches(in: string, range: NSRange(location: 0, length: ns.length))
        guard !all.isEmpty else { return string }
        var out = "", cursor = 0
        for match in all {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let groups: [String?] = (0..<match.numberOfRanges).map {
                let r = match.range(at: $0)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            out += transform(groups)
            cursor = match.range.location + match.range.length
        }
        return out + ns.substring(from: cursor)
    }
}

enum IPTVText {
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    /// JavaScript `encodeURIComponent`.
    static func encodeURIComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    /// Lowercased ASCII letters and digits only.
    static func alnum(_ value: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 48...57, 97...122: out.append(scalar)
            case 65...90: out.append(Unicode.Scalar(scalar.value + 32)!)
            default: continue
            }
        }
        return String(out)
    }

    // MARK: Arabic-aware matching

    static func hasArabic(_ value: String) -> Bool {
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: return true
            default: continue
            }
        }
        return false
    }

    static func isRTL(_ value: String) -> Bool {
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x0590...0x05FF, 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
            default: continue
            }
        }
        return false
    }

    /// Folds the spelling variants providers mix freely (hamza forms, taa marbuta, diacritics, Arabic digits).
    static func normalizeArabic(_ value: String) -> String {
        var out = String.UnicodeScalarView()
        var lastWasSpace = false
        for scalar in value.precomposedStringWithCompatibilityMapping.unicodeScalars {
            var s = scalar
            switch scalar.value {
            case 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF: continue
            case 0x064B...0x0652, 0x0670, 0x0640: continue
            case 0x0623, 0x0625, 0x0622, 0x0671: s = "\u{0627}"
            case 0x0629: s = "\u{0647}"
            case 0x0649, 0x0626: s = "\u{064A}"
            case 0x0624: s = "\u{0648}"
            case 0x0660...0x0669, 0x06F0...0x06F9: s = Unicode.Scalar(48 + (scalar.value & 0xF))!
            default: break
            }
            if s.properties.isWhitespace {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(s)
                lastWasSpace = false
            }
        }
        return String(out).lowercased().trimmingCharacters(in: .whitespaces)
    }

    /// Case-insensitive containment that also matches across Arabic spelling variants. `needle` must be lowercased.
    static func matches(_ haystack: String, needle: String) -> Bool {
        if haystack.lowercased().contains(needle) { return true }
        guard hasArabic(haystack) || hasArabic(needle) else { return false }
        return normalizeArabic(haystack).contains(normalizeArabic(needle))
    }

    // MARK: Credential redaction

    static let secretPlaceholder = "***"
    private static let secretParams: Set<String> = ["user", "username", "pass", "password", "passwd", "pwd", "token",
                                                    "access_token", "auth_token", "key", "apikey", "api_key"]
    private static let authority = IPTVRegex(#"^([a-z][a-z0-9+.-]*://)([^/?#]*)"#, caseInsensitive: true)

    /// Masks userinfo and credential query values; every other byte stays as typed.
    static func redactURL(_ url: String) -> String {
        let hash = url.firstIndex(of: "#")
        let beforeHash = hash.map { String(url[..<$0]) } ?? url
        let fragment = hash.map { String(url[$0...]) } ?? ""
        let question = beforeHash.firstIndex(of: "?")
        var head = question.map { String(beforeHash[..<$0]) } ?? beforeHash
        let query = question.map { String(beforeHash[beforeHash.index(after: $0)...]) }

        func mask(_ value: String) -> String { value.isEmpty || value == secretPlaceholder ? value : secretPlaceholder }
        if let parts = authority.groups(head), let whole = parts[0], let scheme = parts[1], let auth = parts[2],
           let at = auth.lastIndex(of: "@") {
            let userinfo = String(auth[..<at])
            let masked: String
            if let colon = userinfo.firstIndex(of: ":") {
                masked = mask(String(userinfo[..<colon])) + ":" + mask(String(userinfo[userinfo.index(after: colon)...]))
            } else {
                masked = mask(userinfo)
            }
            head = scheme + masked + auth[at...] + head.dropFirst(whole.count)
        }
        guard let query else { return head + fragment }
        let redacted = query.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            guard let eq = pair.firstIndex(of: "=") else { return String(pair) }
            let rawName = pair[..<eq].replacingOccurrences(of: "+", with: " ")
            let name = (rawName.removingPercentEncoding ?? rawName).lowercased()
            let value = pair[pair.index(after: eq)...]
            guard secretParams.contains(name), !value.isEmpty, value != secretPlaceholder else { return String(pair) }
            return pair[...eq] + secretPlaceholder
        }.joined(separator: "&")
        return head + "?" + redacted + fragment
    }
}
