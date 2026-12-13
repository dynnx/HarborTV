import Foundation

/// Subtitle language codes as providers spell them, reduced to one form: ISO 639-1 where one exists,
/// plus "es-419" (Latin American Spanish) and "pt-br" (Brazilian Portuguese).
enum SubtitleLanguage {
    private static let latamAliases: Set<String> = [
        "es-419", "es-la", "lat", "latam", "latino", "latin american spanish", "spanish (latin america)",
        "spanish latin america", "español latino", "espanol latino", "español latinoamericano",
    ]
    private static let latamRegions: Set<String> = [
        "mx", "ar", "co", "cl", "pe", "ve", "ec", "gt", "cu", "bo", "do", "hn", "py", "sv", "ni", "cr", "pa", "uy", "pr", "419",
    ]
    private static let brazilAliases: Set<String> = [
        "pt-br", "pt_br", "pob", "por-br", "brazilian", "brazilian portuguese", "portuguese (brazil)", "portuguese brazil",
        "português (brasil)", "portugues (brasil)", "português brasil", "portugues brasil",
    ]
    /// Bibliographic and legacy three-letter codes Foundation does not map, and upstream's special cases.
    private static let iso3Overrides: [String: String] = [
        "enm": "en", "fre": "fr", "ger": "de", "chi": "zh", "dut": "nl", "cze": "cs", "gre": "el", "rum": "ro", "per": "fa",
        "slo": "sk", "alb": "sq", "arm": "hy", "baq": "eu", "bur": "my", "geo": "ka", "ice": "is", "mac": "mk", "may": "ms",
        "tib": "bo", "wel": "cy", "scc": "sr", "scr": "hr",
    ]
    private static let extraNames: [String: String] = [
        "jp": "ja", "mandarin": "zh", "cantonese": "zh", "العربية": "ar", "عربي": "ar", "русский": "ru", "español": "es",
        "espanol": "es", "castellano": "es", "français": "fr", "francais": "fr", "deutsch": "de", "português": "pt",
        "portugues": "pt", "italiano": "it", "türkçe": "tr", "turkce": "tr", "polski": "pl", "日本語": "ja", "한국어": "ko",
        "中文": "zh", "हिन्दी": "hi", "bahasa": "id", "tiếng việt": "vi", "tieng viet": "vi", "עברית": "he", "فارسی": "fa",
        "українська": "uk", "nederlands": "nl", "svenska": "sv",
    ]

    /// English language names ("french") to two-letter codes, built once from the system's language table.
    private static let nameToCode: [String: String] = {
        var map: [String: String] = [:]
        let english = Locale(identifier: "en_US")
        for language in Locale.LanguageCode.isoLanguageCodes {
            guard let code = language.identifier(.alpha2), let name = english.localizedString(forLanguageCode: code) else { continue }
            map[name.lowercased()] = code
        }
        for (name, code) in extraNames { map[name] = code }
        return map
    }()

    private static func iso3(_ code: String) -> String? {
        if let override = iso3Overrides[code] { return override }
        return Locale.LanguageCode(code).identifier(.alpha2)
    }

    private static func isTwoLetters(_ value: String) -> Bool {
        value.count == 2 && value.unicodeScalars.allSatisfy { $0.value >= 97 && $0.value <= 122 }
    }

    static func normalize(_ input: String?) -> String {
        guard let input else { return "" }
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if raw.isEmpty { return "" }
        if raw == "in" { return "id" }
        if latamAliases.contains(raw) { return "es-419" }
        if brazilAliases.contains(raw) { return "pt-br" }
        if isTwoLetters(raw) { return raw }
        if raw.count == 3, let code = iso3(raw) { return code }
        if let code = nameToCode[raw] { return code }
        if raw.contains("-") || raw.contains("_") {
            let parts = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
            let head = parts.first ?? ""
            let region = parts.count > 1 ? parts[1] : nil
            let headCode = isTwoLetters(head) ? head : (iso3(head) ?? nameToCode[head])
            if headCode == "es", let region, latamRegions.contains(region) { return "es-419" }
            if headCode == "pt", region == "br" { return "pt-br" }
            if let headCode { return headCode }
        }
        return raw
    }

    /// "French", "Spanish (Latin America)"; the upper-cased input when the code is unknown.
    static func name(_ code: String) -> String {
        let normalized = normalize(code)
        switch normalized {
        case "es-419": return "Spanish (Latin America)"
        case "pt-br": return "Portuguese (Brazil)"
        case "": return "Unknown"
        default: break
        }
        if isTwoLetters(normalized), let name = Locale(identifier: "en_US").localizedString(forLanguageCode: normalized) { return name }
        return code.uppercased()
    }

    /// Filters out error text and other junk an addon may put in the `lang` field.
    static func isPlausible(_ raw: String?) -> Bool {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return false }
        if value.range(of: #"[=<>{}\[\]|\\]|\berror\b|\binvalid\b|\btimed?\s*out\b|\bfailed\b|\brequest\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil { return false }
        if value.count <= 24 { return true }
        // A translating addon's offer label ("Make Spanish (Latin America)") legitimately runs longer.
        return value.count <= 64 && value.range(of: #"^make\s+\S"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Upstream `langScore`: an exact match with the n-th preferred language scores highest, a same-base match
    /// (es vs es-419) one less, anything else -1; 0 when no preference is set.
    static func score(_ language: String, preferred: [String]) -> Int {
        guard !preferred.isEmpty else { return 0 }
        let normalized = normalize(language)
        func base(_ code: String) -> String { code.split(separator: "-").first.map(String.init) ?? code }
        var exact = -1, sameBase = -1
        for (index, candidate) in preferred.enumerated() {
            let wanted = normalize(candidate)
            if exact == -1, wanted == normalized { exact = index }
            if sameBase == -1, base(wanted) == base(normalized) { sameBase = index }
        }
        if exact != -1 { return (preferred.count - exact) * 2 }
        if sameBase != -1 { return (preferred.count - sameBase) * 2 - 1 }
        return -1
    }
}
