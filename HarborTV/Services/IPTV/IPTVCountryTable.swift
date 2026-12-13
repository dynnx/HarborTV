import Foundation

/// Country names and the aliases providers use for them in group titles (upstream's country-detect tables).
enum IPTVCountryTable {
    static let names: [String: String] = [
        "US": "United States", "GB": "United Kingdom", "CA": "Canada", "AU": "Australia",
        "IE": "Ireland", "NZ": "New Zealand", "FR": "France", "DE": "Germany",
        "ES": "Spain", "IT": "Italy", "PT": "Portugal", "NL": "Netherlands",
        "BE": "Belgium", "CH": "Switzerland", "AT": "Austria", "SE": "Sweden",
        "NO": "Norway", "DK": "Denmark", "FI": "Finland", "PL": "Poland",
        "CZ": "Czechia", "SK": "Slovakia", "HU": "Hungary", "RO": "Romania",
        "BG": "Bulgaria", "GR": "Greece", "TR": "Turkey", "RU": "Russia",
        "UA": "Ukraine", "RS": "Serbia", "HR": "Croatia", "BR": "Brazil",
        "MX": "Mexico", "AR": "Argentina", "CO": "Colombia", "CL": "Chile",
        "PE": "Peru", "VE": "Venezuela", "IN": "India", "PK": "Pakistan",
        "BD": "Bangladesh", "PH": "Philippines", "ID": "Indonesia", "MY": "Malaysia",
        "TH": "Thailand", "VN": "Vietnam", "CN": "China", "JP": "Japan",
        "KR": "South Korea", "SA": "Saudi Arabia", "AE": "UAE", "EG": "Egypt",
        "MA": "Morocco", "IL": "Israel", "ZA": "South Africa", "NG": "Nigeria",
        "DZ": "Algeria", "LATINO": "Latino", "EXYU": "Ex-Yugoslavia", "ARABIC": "Arabic",
        "NORDIC": "Nordic", "AFRICA": "Africa",
    ]

    static let shorts: [String: String] = [
        "GB": "UK", "LATINO": "LAT", "EXYU": "YU", "ARABIC": "ARB", "NORDIC": "NOR", "AFRICA": "AFR",
    ]

    /// Uppercased, punctuation-free tag → country code.
    static let aliases: [String: String] = [
        "US": "US", "USA": "US", "UNITEDSTATES": "US", "AMERICA": "US", "AMERICAN": "US",
        "UK": "GB", "GB": "GB", "UNITEDKINGDOM": "GB", "ENGLAND": "GB", "BRITAIN": "GB",
        "BRITISH": "GB", "CA": "CA", "CAN": "CA", "CANADA": "CA", "CANADIAN": "CA",
        "AU": "AU", "AUS": "AU", "AUSTRALIA": "AU", "IE": "IE", "IRELAND": "IE",
        "IRISH": "IE", "NZ": "NZ", "NEWZEALAND": "NZ", "FR": "FR", "FRA": "FR",
        "FRANCE": "FR", "FRENCH": "FR", "DE": "DE", "GER": "DE", "DEU": "DE",
        "GERMANY": "DE", "GERMAN": "DE", "DEUTSCHLAND": "DE", "ES": "ES", "ESP": "ES",
        "SPAIN": "ES", "SPANISH": "ES", "ESPANA": "ES", "IT": "IT", "ITA": "IT",
        "ITALY": "IT", "ITALIAN": "IT", "ITALIA": "IT", "PT": "PT", "POR": "PT",
        "PORTUGAL": "PT", "PORTUGUESE": "PT", "NL": "NL", "NED": "NL", "NETHERLANDS": "NL",
        "DUTCH": "NL", "HOLLAND": "NL", "BE": "BE", "BELGIUM": "BE", "BELGIE": "BE",
        "BELGIQUE": "BE", "CH": "CH", "SWISS": "CH", "SWITZERLAND": "CH", "AT": "AT",
        "AUSTRIA": "AT", "OSTERREICH": "AT", "SE": "SE", "SWE": "SE", "SWEDEN": "SE",
        "SWEDISH": "SE", "NO": "NO", "NOR": "NO", "NORWAY": "NO", "NORWEGIAN": "NO",
        "DK": "DK", "DEN": "DK", "DENMARK": "DK", "DANISH": "DK", "FI": "FI",
        "FIN": "FI", "FINLAND": "FI", "PL": "PL", "POL": "PL", "POLAND": "PL",
        "POLISH": "PL", "POLSKA": "PL", "CZ": "CZ", "CZECH": "CZ", "CESKO": "CZ",
        "SK": "SK", "SLOVAKIA": "SK", "HU": "HU", "HUN": "HU", "HUNGARY": "HU",
        "RO": "RO", "ROM": "RO", "ROMANIA": "RO", "ROMANIAN": "RO", "BG": "BG",
        "BULGARIA": "BG", "GR": "GR", "GRE": "GR", "GREECE": "GR", "GREEK": "GR",
        "HELLAS": "GR", "TR": "TR", "TUR": "TR", "TURKEY": "TR", "TURKISH": "TR",
        "TURKIYE": "TR", "RU": "RU", "RUS": "RU", "RUSSIA": "RU", "RUSSIAN": "RU",
        "UA": "UA", "UKR": "UA", "UKRAINE": "UA", "RS": "RS", "SERBIA": "RS",
        "SRBIJA": "RS", "HR": "HR", "CROATIA": "HR", "HRVATSKA": "HR", "BR": "BR",
        "BRA": "BR", "BRAZIL": "BR", "BRASIL": "BR", "BRAZILIAN": "BR", "MX": "MX",
        "MEX": "MX", "MEXICO": "MX", "MEXICAN": "MX", "ARG": "AR", "ARGENTINA": "AR",
        "CO": "CO", "COL": "CO", "COLOMBIA": "CO", "CL": "CL", "CHILE": "CL",
        "PE": "PE", "PERU": "PE", "VE": "VE", "VENEZUELA": "VE", "IN": "IN",
        "IND": "IN", "INDIA": "IN", "INDIAN": "IN", "HINDI": "IN", "PK": "PK",
        "PAK": "PK", "PAKISTAN": "PK", "BD": "BD", "BANGLADESH": "BD", "BANGLA": "BD",
        "PH": "PH", "PHIL": "PH", "PHILIPPINES": "PH", "FILIPINO": "PH", "ID": "ID",
        "INDONESIA": "ID", "MY": "MY", "MALAYSIA": "MY", "TH": "TH", "THAILAND": "TH",
        "VN": "VN", "VIETNAM": "VN", "CN": "CN", "CHINA": "CN", "CHINESE": "CN",
        "JP": "JP", "JAPAN": "JP", "JAPANESE": "JP", "KR": "KR", "KOREA": "KR",
        "KOREAN": "KR", "SOUTHKOREA": "KR", "SA": "SA", "KSA": "SA", "SAUDI": "SA",
        "SAUDIARABIA": "SA", "AE": "AE", "UAE": "AE", "EMIRATES": "AE", "DUBAI": "AE",
        "EG": "EG", "EGYPT": "EG", "DZ": "DZ", "ALGERIA": "DZ", "ALGERIE": "DZ",
        "ALGERIAN": "DZ", "MA": "MA", "MOROCCO": "MA", "MAROC": "MA", "IL": "IL",
        "ISRAEL": "IL", "ZA": "ZA", "SOUTHAFRICA": "ZA", "NG": "NG", "NIGERIA": "NG",
        "LATINO": "LATINO", "LATIN": "LATINO", "LATAM": "LATINO", "EXYU": "EXYU", "YU": "EXYU",
        "YUGO": "EXYU", "YUGOSLAVIA": "EXYU", "BALKAN": "EXYU", "BALKANS": "EXYU", "AR": "ARABIC",
        "ARABIC": "ARABIC", "ARAB": "ARABIC", "ARABIA": "ARABIC", "NORDIC": "NORDIC", "SCANDINAVIA": "NORDIC",
        "SCANDINAVIAN": "NORDIC", "AFRICA": "AFRICA", "AFRICAN": "AFRICA",
    ]
}
