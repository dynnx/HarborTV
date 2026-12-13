import Foundation

/// Audio languages named in a stream's text: scene tokens ("ITA", "MULTI"), flag emoji and bracketed ISO pairs.
enum StreamParserLanguages {
    private static let tokens: [String: String] = [
        "ENG": "English", "ENGLISH": "English", "ITA": "Italian", "ITALIAN": "Italian", "RUS": "Russian", "RUSSIAN": "Russian",
        "HIN": "Hindi", "HINDI": "Hindi", "ESP": "Spanish", "SPA": "Spanish", "SPANISH": "Spanish",
        "LAT": "Spanish (Latin America)", "LATINO": "Spanish (Latin America)", "LATAM": "Spanish (Latin America)",
        "CASTELLANO": "Spanish", "KOR": "Korean", "KOREAN": "Korean", "JPN": "Japanese", "JAPANESE": "Japanese", "JAP": "Japanese",
        "CHN": "Chinese", "CHI": "Chinese", "CHINESE": "Chinese", "ZHO": "Chinese", "MAN": "Chinese", "MANDARIN": "Chinese",
        "CANTONESE": "Chinese", "POR": "Portuguese", "PORTUGUESE": "Portuguese", "PTBR": "Portuguese", "DUBLADO": "Portuguese",
        "GER": "German", "GERMAN": "German", "DEU": "German", "FRA": "French", "FRENCH": "French", "FRE": "French",
        "VFF": "French", "VFQ": "French", "VOSTFR": "French", "TUR": "Turkish", "TURKISH": "Turkish", "ARA": "Arabic", "ARABIC": "Arabic",
        "TAM": "Tamil", "TAMIL": "Tamil", "TEL": "Telugu", "TELUGU": "Telugu", "CES": "Czech", "CZECH": "Czech", "CZE": "Czech",
        "DAN": "Danish", "DANISH": "Danish", "FIN": "Finnish", "FINNISH": "Finnish", "HEB": "Hebrew", "HEBREW": "Hebrew",
        "HUN": "Hungarian", "HUNGARIAN": "Hungarian", "NLD": "Dutch", "DUTCH": "Dutch", "DUT": "Dutch",
        "NOR": "Norwegian", "NORWEGIAN": "Norwegian", "POL": "Polish", "POLISH": "Polish", "RON": "Romanian", "ROMANIAN": "Romanian",
        "ROM": "Romanian", "SWE": "Swedish", "SWEDISH": "Swedish", "THA": "Thai", "THAI": "Thai", "UKR": "Ukrainian",
        "UKRAINIAN": "Ukrainian", "VIE": "Vietnamese", "VIETNAMESE": "Vietnamese",
    ]

    private static let tokenRx = StreamRx.i(#"\b(ENG(?:LISH)?|ITA(?:LIAN)?|RUS(?:SIAN)?|HIN(?:DI)?|ESP|SPA(?:NISH)?|LAT(?:INO|AM)?|CASTELLANO|KOR(?:EAN)?|JPN|JAPANESE|JAP|CHN|CHI(?:NESE)?|ZHO|MAN(?:DARIN)?|CANTONESE|POR(?:TUGUESE)?|PTBR|DUBLADO|GER(?:MAN)?|DEU|FRA|FRENCH|FRE|VFF|VFQ|VOSTFR|TUR(?:KISH)?|ARA(?:BIC)?|TAM(?:IL)?|TEL(?:UGU)?|CES|CZECH|CZE|DAN(?:ISH)?|FIN(?:NISH)?|HEB(?:REW)?|HUN(?:GARIAN)?|NLD|DUTCH|DUT|NOR(?:WEGIAN)?|POL(?:ISH)?|RON|ROM|ROMANIAN|SWE(?:DISH)?|THA|THAI|UKR(?:AINIAN)?|VIE(?:TNAMESE)?|MULTI|DUAL)\b"#)

    private static let flags: [String: String] = [
        "US": "English", "GB": "English", "CA": "English", "AU": "English", "NZ": "English", "IE": "English",
        "ES": "Spanish", "MX": "Spanish", "AR": "Spanish", "CO": "Spanish", "PE": "Spanish", "CL": "Spanish",
        "IT": "Italian", "DE": "German", "AT": "German", "CH": "German", "FR": "French", "BE": "French", "LU": "French",
        "JP": "Japanese", "KR": "Korean", "KP": "Korean", "CN": "Chinese", "HK": "Chinese", "TW": "Chinese", "SG": "Chinese",
        "PT": "Portuguese", "BR": "Portuguese", "RU": "Russian", "BY": "Russian", "IN": "Hindi", "PK": "Hindi",
        "SA": "Arabic", "AE": "Arabic", "EG": "Arabic", "IQ": "Arabic", "JO": "Arabic", "KW": "Arabic", "LB": "Arabic",
        "MA": "Arabic", "QA": "Arabic", "SY": "Arabic", "TN": "Arabic", "IL": "Hebrew", "TR": "Turkish", "NL": "Dutch",
        "NO": "Norwegian", "PL": "Polish", "RO": "Romanian", "MD": "Romanian", "SE": "Swedish", "DK": "Danish", "FI": "Finnish",
        "CZ": "Czech", "HU": "Hungarian", "TH": "Thai", "UA": "Ukrainian", "VN": "Vietnamese", "GR": "Greek",
        "ID": "Indonesian", "MY": "Malay", "PH": "Tagalog", "IR": "Persian",
    ]

    // Case-sensitive on purpose: lower-case "it", "de", "no" are words, not language tags.
    private static let pairRx = StreamRx(#"(?:^|[\.\-_\s\[(])(EN|FR|ES|IT|DE|PT|RU|JA|JP|KO|KR|ZH|CN|HI|AR|TR|NL|PL|RO|SV|SE|DA|FI|CS|CZ|HU|TH|UK|UA|VI|GB|US|MX|BR|CA|AU|NZ|TW|HK|IL|HE|SA|AE|EG|GR|ID|MY|PH|IR|FA)(?:[\.\-_\s\])]|$)"#)
    private static let pairs: [String: String] = [
        "EN": "English", "GB": "English", "US": "English", "CA": "English", "AU": "English", "NZ": "English",
        "ES": "Spanish", "MX": "Spanish", "IT": "Italian", "DE": "German", "FR": "French", "PT": "Portuguese", "BR": "Portuguese",
        "RU": "Russian", "JA": "Japanese", "JP": "Japanese", "KO": "Korean", "KR": "Korean", "ZH": "Chinese", "CN": "Chinese",
        "TW": "Chinese", "HK": "Chinese", "HI": "Hindi", "AR": "Arabic", "SA": "Arabic", "AE": "Arabic", "EG": "Arabic",
        "TR": "Turkish", "NL": "Dutch", "PL": "Polish", "RO": "Romanian", "SV": "Swedish", "SE": "Swedish", "DA": "Danish",
        "FI": "Finnish", "CS": "Czech", "CZ": "Czech", "HU": "Hungarian", "TH": "Thai", "UK": "Ukrainian", "UA": "Ukrainian",
        "VI": "Vietnamese", "IL": "Hebrew", "HE": "Hebrew", "GR": "Greek", "ID": "Indonesian", "MY": "Malay",
        "PH": "Tagalog", "IR": "Persian", "FA": "Persian",
    ]

    static func parse(_ text: String) -> [String] {
        var found: [String] = []
        var multi = false
        func add(_ language: String) { if !found.contains(language) { found.append(language) } }

        for m in tokenRx.all(text) {
            let upper = (m[1] ?? "").uppercased()
            if let mapped = tokens[upper] { add(mapped) }
            else if upper == "MULTI" || upper == "DUAL" { multi = true }
        }

        var previous: UInt32?
        for scalar in text.unicodeScalars {
            guard (0x1F1E6...0x1F1FF).contains(scalar.value) else { previous = nil; continue }
            if let first = previous {
                let code = String(UnicodeScalar(UInt8(first - 0x1F1E6 + 65))) + String(UnicodeScalar(UInt8(scalar.value - 0x1F1E6 + 65)))
                if let language = flags[code] { add(language) }
                previous = nil
            } else {
                previous = scalar.value
            }
        }

        for m in pairRx.all(text) {
            guard let code = m[1], let language = pairs[code] else { continue }
            // "8.1 GB" is a file size, not British English.
            if code == "GB", text.streamPrefix(utf16: m.location).last?.isNumber == true { continue }
            add(language)
        }

        if found.count > 1 { return ["Multi"] + found }
        if found.count == 1 { return found }
        return multi ? ["Multi"] : []
    }

    /// English names for the ISO 639-1 codes the app stores in `SettingKey.audioLanguages`.
    private static let namesByCode: [String: String] = [
        "en": "English", "es": "Spanish", "it": "Italian", "de": "German", "fr": "French", "pt": "Portuguese",
        "ru": "Russian", "ja": "Japanese", "ko": "Korean", "zh": "Chinese", "hi": "Hindi", "ar": "Arabic",
        "tr": "Turkish", "nl": "Dutch", "pl": "Polish", "ro": "Romanian", "sv": "Swedish", "da": "Danish",
        "fi": "Finnish", "cs": "Czech", "hu": "Hungarian", "th": "Thai", "uk": "Ukrainian", "vi": "Vietnamese",
        "he": "Hebrew", "el": "Greek", "id": "Indonesian", "ms": "Malay", "tl": "Tagalog", "fa": "Persian",
        "no": "Norwegian", "nb": "Norwegian", "ta": "Tamil", "te": "Telugu",
    ]

    /// The language name the parser would report for an ISO code ("pt-BR" → "Portuguese"); names pass through.
    static func name(forCode code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let base = trimmed.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        if let name = namesByCode[base] { return name }
        return trimmed.count > 3 ? trimmed : Locale(identifier: "en").localizedString(forLanguageCode: base)
    }
}
