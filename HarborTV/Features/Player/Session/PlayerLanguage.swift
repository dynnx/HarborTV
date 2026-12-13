import Foundation

/// Language tags as tracks and addons write them ("eng", "pt-BR", "Spanish (Latin America)") reduced to one
/// comparable code, and the ranking Harbor uses to pick tracks (src/lib/subtitles/language.ts).
enum PlayerLanguage {
    private static let iso3: [String: String] = table("""
        eng:en enm:en fre:fr fra:fr ger:de deu:de spa:es ita:it jpn:ja kor:ko rus:ru por:pt chi:zh zho:zh ara:ar hin:hi \
        tha:th vie:vi tur:tr pol:pl dut:nl nld:nl swe:sv nor:no dan:da fin:fi heb:he ind:id ces:cs cze:cs ell:el gre:el \
        hun:hu rum:ro ron:ro ukr:uk tam:ta tel:te mal:ml kan:kn ben:bn mar:mr guj:gu pan:pa urd:ur ori:or ory:or asm:as \
        nep:ne sin:si msa:ms may:ms fil:tl tgl:tl mya:my bur:my khm:km lao:lo fas:fa per:fa pus:ps kur:ku aze:az kat:ka \
        geo:ka hye:hy arm:hy kaz:kk uzb:uz bul:bg srp:sr hrv:hr bos:bs slk:sk slo:sk slv:sl lit:lt lav:lv est:et isl:is \
        ice:is gle:ga cat:ca eus:eu baq:eu glg:gl cym:cy wel:cy mlt:mt sqi:sq alb:sq mkd:mk mac:mk bel:be swa:sw amh:am \
        afr:af hau:ha yor:yo ibo:ig zul:zu
        """)

    private static let names: [String: String] = table("""
        en:English es:Spanish fr:French de:German it:Italian ja:Japanese ko:Korean zh:Chinese ru:Russian pt:Portuguese \
        ar:Arabic hi:Hindi th:Thai vi:Vietnamese tr:Turkish pl:Polish nl:Dutch sv:Swedish no:Norwegian da:Danish \
        fi:Finnish he:Hebrew id:Indonesian cs:Czech el:Greek hu:Hungarian ro:Romanian uk:Ukrainian ta:Tamil te:Telugu \
        ml:Malayalam kn:Kannada bn:Bengali mr:Marathi gu:Gujarati pa:Punjabi ur:Urdu or:Odia as:Assamese ne:Nepali \
        si:Sinhala ms:Malay tl:Filipino my:Burmese km:Khmer lo:Lao fa:Persian ps:Pashto ku:Kurdish az:Azerbaijani \
        ka:Georgian hy:Armenian kk:Kazakh uz:Uzbek bg:Bulgarian sr:Serbian hr:Croatian bs:Bosnian sk:Slovak \
        sl:Slovenian lt:Lithuanian lv:Latvian et:Estonian is:Icelandic ga:Irish ca:Catalan eu:Basque gl:Galician \
        cy:Welsh mt:Maltese sq:Albanian mk:Macedonian be:Belarusian sw:Swahili am:Amharic af:Afrikaans ha:Hausa \
        yo:Yoruba ig:Igbo zu:Zulu
        """).merging(["es-419": "Spanish (Latin America)", "pt-br": "Portuguese (Brazil)"]) { a, _ in a }

    private static let nameToCode: [String: String] = {
        var map: [String: String] = [:]
        for (code, name) in names { map[name.lowercased()] = code }
        let extra = ["jp": "ja", "mandarin": "zh", "cantonese": "zh", "castellano": "es", "español": "es", "espanol": "es",
                     "français": "fr", "francais": "fr", "deutsch": "de", "português": "pt", "portugues": "pt",
                     "italiano": "it", "türkçe": "tr", "polski": "pl", "русский": "ru", "日本語": "ja", "한국어": "ko",
                     "中文": "zh", "nederlands": "nl", "svenska": "sv", "العربية": "ar", "עברית": "he", "українська": "uk"]
        return map.merging(extra) { a, _ in a }
    }()

    private static let latamAliases: Set<String> = ["es-419", "es-la", "lat", "latam", "latino", "latin american spanish",
                                                    "spanish (latin america)", "spanish latin america", "español latino", "espanol latino"]
    private static let latamRegions: Set<String> = ["mx", "ar", "co", "cl", "pe", "ve", "ec", "gt", "cu", "bo", "do", "hn",
                                                    "py", "sv", "ni", "cr", "pa", "uy", "pr", "419"]
    private static let brazilAliases: Set<String> = ["pt-br", "pt_br", "pob", "por-br", "brazilian", "brazilian portuguese",
                                                     "portuguese (brazil)", "portuguese brazil"]

    private static func table(_ text: String) -> [String: String] {
        var map: [String: String] = [:]
        for pair in text.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let parts = pair.split(separator: ":", maxSplits: 1)
            if parts.count == 2 { map[String(parts[0])] = String(parts[1]) }
        }
        return map
    }

    static func normalize(_ input: String?) -> String {
        guard let input else { return "" }
        let raw = input.trimmingCharacters(in: .whitespaces).lowercased()
        if raw.isEmpty { return "" }
        if raw == "in" { return "id" }
        if latamAliases.contains(raw) { return "es-419" }
        if brazilAliases.contains(raw) { return "pt-br" }
        if raw.count == 2, raw.allSatisfy({ $0.isASCII && $0.isLetter }) { return raw }
        if raw.count == 3, let code = iso3[raw] { return code }
        if let code = nameToCode[raw] { return code }
        if raw.contains("-") || raw.contains("_") {
            let parts = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
            if let head = parts.first {
                let code = head.count == 2 ? head : (iso3[head] ?? nameToCode[head])
                let region = parts.count > 1 ? parts[1] : ""
                if code == "es", latamRegions.contains(region) { return "es-419" }
                if code == "pt", region == "br" { return "pt-br" }
                if let code { return code }
            }
        }
        return raw
    }

    static func isKnown(_ code: String?) -> Bool { names[normalize(code)] != nil }

    static func isUndetermined(_ lang: String?) -> Bool {
        let value = (lang ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return value.isEmpty || value == "und" || value == "unknown" || value == "undetermined"
    }

    /// "English" for "eng"; the upper-cased tag when the language is not in the table.
    static func name(_ code: String?) -> String {
        guard let code, !isUndetermined(code) else { return "Unknown" }
        return names[normalize(code)] ?? code.uppercased()
    }

    /// Higher is better; -1 means the language is not wanted at all. An exact match beats a same-base match
    /// ("pt-br" for "pt"), and earlier preferences beat later ones.
    static func score(_ lang: String?, preferred: [String]) -> Int {
        if preferred.isEmpty { return 0 }
        let wanted = normalize(lang)
        func base(_ code: String) -> Substring { code.split(separator: "-").first ?? "" }
        var exact = -1, sameBase = -1
        for (index, candidate) in preferred.enumerated() {
            let code = normalize(candidate)
            if exact == -1, code == wanted { exact = index }
            if sameBase == -1, !wanted.isEmpty, base(code) == base(wanted) { sameBase = index }
        }
        if exact != -1 { return (preferred.count - exact) * 2 }
        if sameBase != -1 { return (preferred.count - sameBase) * 2 - 1 }
        return -1
    }
}
