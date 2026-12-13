import Foundation

/// The language and region lists offered in Settings (upstream's subtitle language table and region picker).
enum SettingsLocaleData {
    /// ISO 639-1 codes and English names, most used first.
    static let languages: [SettingsOption] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("it", "Italian"), ("ja", "Japanese"),
        ("ko", "Korean"), ("zh", "Chinese"), ("ru", "Russian"), ("pt", "Portuguese"), ("ar", "Arabic"), ("hi", "Hindi"),
        ("th", "Thai"), ("vi", "Vietnamese"), ("tr", "Turkish"), ("pl", "Polish"), ("nl", "Dutch"), ("sv", "Swedish"),
        ("no", "Norwegian"), ("da", "Danish"), ("fi", "Finnish"), ("he", "Hebrew"), ("id", "Indonesian"), ("cs", "Czech"),
        ("el", "Greek"), ("hu", "Hungarian"), ("ro", "Romanian"), ("uk", "Ukrainian"), ("ta", "Tamil"), ("te", "Telugu"),
        ("ml", "Malayalam"), ("kn", "Kannada"), ("bn", "Bengali"), ("mr", "Marathi"), ("gu", "Gujarati"), ("pa", "Punjabi"),
        ("ur", "Urdu"), ("or", "Odia"), ("as", "Assamese"), ("ne", "Nepali"), ("si", "Sinhala"), ("ms", "Malay"),
        ("tl", "Filipino"), ("my", "Burmese"), ("km", "Khmer"), ("lo", "Lao"), ("fa", "Persian"), ("ps", "Pashto"),
        ("ku", "Kurdish"), ("az", "Azerbaijani"), ("ka", "Georgian"), ("hy", "Armenian"), ("kk", "Kazakh"), ("uz", "Uzbek"),
        ("bg", "Bulgarian"), ("sr", "Serbian"), ("hr", "Croatian"), ("bs", "Bosnian"), ("sk", "Slovak"), ("sl", "Slovenian"),
        ("lt", "Lithuanian"), ("lv", "Latvian"), ("et", "Estonian"), ("is", "Icelandic"), ("ga", "Irish"), ("ca", "Catalan"),
        ("eu", "Basque"), ("gl", "Galician"), ("cy", "Welsh"), ("mt", "Maltese"), ("sq", "Albanian"), ("mk", "Macedonian"),
        ("be", "Belarusian"), ("sw", "Swahili"), ("am", "Amharic"), ("af", "Afrikaans"), ("ha", "Hausa"), ("yo", "Yoruba"),
        ("ig", "Igbo"), ("zu", "Zulu"),
    ].map { SettingsOption(id: $0.0, name: $0.1) }

    /// Metadata can also be asked for in a regional variant TMDB translates separately.
    static let metadataLanguages: [SettingsOption] = {
        let variants = [("pt-BR", "Portuguese (Brazil)"), ("es-MX", "Spanish (Latin America)"), ("fr-CA", "French (Canada)"),
                        ("zh-TW", "Chinese (Traditional)")].map { SettingsOption(id: $0.0, name: $0.1) }
        var list = languages
        for variant in variants {
            let base = variant.id.split(separator: "-").first.map(String.init) ?? ""
            let index = list.firstIndex { $0.id == base }.map { $0 + 1 } ?? list.count
            list.insert(variant, at: index)
        }
        return list
    }()

    static let regions: [SettingsOption] = [
        ("US", "United States"), ("CA", "Canada"), ("GB", "United Kingdom"), ("IE", "Ireland"), ("AU", "Australia"),
        ("NZ", "New Zealand"), ("DE", "Germany"), ("AT", "Austria"), ("CH", "Switzerland"), ("FR", "France"), ("BE", "Belgium"),
        ("ES", "Spain"), ("IT", "Italy"), ("NL", "Netherlands"), ("SE", "Sweden"), ("NO", "Norway"), ("DK", "Denmark"),
        ("FI", "Finland"), ("PL", "Poland"), ("CZ", "Czechia"), ("HU", "Hungary"), ("RO", "Romania"), ("GR", "Greece"),
        ("PT", "Portugal"), ("BR", "Brazil"), ("MX", "Mexico"), ("AR", "Argentina"), ("CL", "Chile"), ("CO", "Colombia"),
        ("JP", "Japan"), ("KR", "South Korea"), ("CN", "China"), ("IN", "India"), ("ID", "Indonesia"), ("TH", "Thailand"),
        ("VN", "Vietnam"), ("PH", "Philippines"), ("SG", "Singapore"), ("MY", "Malaysia"), ("TW", "Taiwan"), ("HK", "Hong Kong"),
        ("TR", "Türkiye"), ("IL", "Israel"), ("AE", "United Arab Emirates"), ("SA", "Saudi Arabia"), ("EG", "Egypt"),
        ("ZA", "South Africa"),
    ].map { SettingsOption(id: $0.0, name: $0.1, detail: $0.0) }

    static func languageName(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        if let hit = metadataLanguages.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) { return hit.name }
        let base = trimmed.split(separator: "-").first.map { $0.lowercased() } ?? trimmed.lowercased()
        if let hit = languages.first(where: { $0.id == base }) { return hit.name }
        return Locale(identifier: "en").localizedString(forLanguageCode: base) ?? (trimmed.isEmpty ? "Default" : trimmed)
    }

    static func regionName(_ code: String) -> String {
        let upper = code.trimmingCharacters(in: .whitespaces).uppercased()
        if let hit = regions.first(where: { $0.id == upper }) { return hit.name }
        return Locale(identifier: "en").localizedString(forRegionCode: upper) ?? upper
    }

    /// The list for a picker, with the stored value added when it is not one of the usual choices.
    static func options(_ list: [SettingsOption], including stored: String, name: (String) -> String) -> [SettingsOption] {
        let trimmed = stored.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !list.contains(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return list }
        return [SettingsOption(id: trimmed, name: name(trimmed))] + list
    }

    /// "English, then Spanish +1"
    static func summary(_ codes: [String]) -> String {
        guard let first = codes.first else { return "None" }
        let lead = languageName(first)
        switch codes.count {
        case 1: return lead
        case 2: return "\(lead), then \(languageName(codes[1]))"
        default: return "\(lead), then \(languageName(codes[1])) +\(codes.count - 2)"
        }
    }
}
