import Foundation

// MARK: - Settings

extension SettingKey where Value == String {
    /// Highest US movie certificate a kid profile may see. Upstream's kids space caps discover at "PG".
    static let kidsMaxMovieCertification = SettingKey("kids.maxMovieCertification", default: "PG")
    /// Highest US TV rating a kid profile may see when a title carries one.
    static let kidsMaxTVCertification = SettingKey("kids.maxTVCertification", default: "TV-PG")
}

extension SettingKey where Value == Int {
    /// Age level of the kids space (upstream offers 3, 5, 7, 9 and 12; 7 is its default).
    static let kidsAgeBand = SettingKey("kids.ageBand", default: 7)
}

extension SettingKey where Value == [String] {
    /// Rooms a kid profile sees (RoomID raw values). Upstream confines a kid profile to the Kids room.
    static let kidsAllowedRooms = SettingKey("kids.allowedRooms", default: [RoomID.kids.rawValue])
}

// MARK: - Gate

/// What a kid profile (`Profile.isKid`) may see. The rules are upstream's kids filters: movies capped at a US
/// certificate, Horror and Thriller excluded, adult content never, and the stricter genre rule for sources
/// that cannot be capped by certificate (Cinemeta, search results).
enum ParentalGate {
    /// TMDB genre ids upstream excludes from every kids query (`without_genres=27,53`).
    static let excludedGenreIDs = [27, 53]
    /// The same exclusion by name, for items that only carry genre names.
    static let excludedGenres: Set<String> = ["horror", "thriller"]
    /// Genres upstream refuses for Cinemeta-sourced kids rows.
    static let unsafeGenres: Set<String> = ["action", "biography", "crime", "history", "horror", "romance", "thriller", "war"]
    static let ageBands = [3, 5, 7, 9, 12]

    private static let movieOrder = ["G", "PG", "PG-13", "R", "NC-17"]
    private static let tvOrder = ["TV-Y", "TV-G", "TV-Y7", "TV-PG", "TV-14", "TV-MA"]
    /// Rough viewer age behind each US certificate, to compare against numeric certificates from other countries.
    private static let certificateAge: [String: Int] = [
        "G": 0, "PG": 9, "PG-13": 13, "R": 17, "NC-17": 18,
        "TV-Y": 0, "TV-G": 0, "TV-Y7": 7, "TV-PG": 9, "TV-14": 14, "TV-MA": 17,
    ]
    private static let alwaysAdult: Set<String> = ["NC-17", "X", "XXX", "R18", "R18+", "18+", "TV-MA", "AO", "RX"]
    private static let everyone: Set<String> = ["U", "ALL", "TP", "L", "AL", "ATP"]

    // MARK: Profile state

    /// True while the active profile is a kid profile.
    static var isActive: Bool { AppSettings.shared.activeProfile.isKid }

    /// Adult catalogs and adult search results are never shown to a kid profile, whatever "show adult" says.
    static var includeAdult: Bool { !isActive && AppSettings.shared[.showAdult] }

    /// The age level picked for the kids space, snapped to one of `ageBands`.
    static var ageBand: Int {
        get {
            let stored = AppSettings.shared[.kidsAgeBand]
            return ageBands.min { abs($0 - stored) < abs($1 - stored) } ?? 7
        }
        set { AppSettings.shared[.kidsAgeBand] = newValue }
    }

    /// The movie certificate cap in force: the parent's setting, lowered further by a young age band.
    static var maxMovieCertification: String {
        let setting = normalized(AppSettings.shared[.kidsMaxMovieCertification])
        let limit = movieOrder.firstIndex(of: setting) ?? 1
        let band: Int
        switch ageBand {
        case ..<7: band = 0
        case ..<12: band = 1
        default: band = 2
        }
        return movieOrder[min(limit, band)]
    }

    /// The TV rating cap in force.
    static var maxTVCertification: String {
        let setting = normalized(AppSettings.shared[.kidsMaxTVCertification])
        let limit = tvOrder.firstIndex(of: setting) ?? 3
        let band: Int
        switch ageBand {
        case ..<7: band = 1
        case ..<12: band = 2
        default: band = 3
        }
        return tvOrder[min(limit, band)]
    }

    /// Little kids (under 7) only get shows TMDB files under its Kids genre.
    static var kidsGenreOnlyTV: Bool { ageBand < 7 }

    // MARK: Rooms

    /// The rooms a kid profile sees, in sidebar order. Every room for other profiles.
    static var allowedRooms: [RoomID] {
        guard isActive else { return RoomID.allCases }
        let allowed = Set(AppSettings.shared[.kidsAllowedRooms])
        let rooms = RoomID.allCases.filter { allowed.contains($0.rawValue) }
        return rooms.contains(.kids) ? rooms : [.kids] + rooms
    }

    static func allows(room: RoomID) -> Bool {
        let settings = AppSettings.shared
        if room == .live, settings[.hideLiveTV] { return false }
        if room == .anime || room == .manga, hidesAnime { return false }
        return !isActive || allowedRooms.contains(room)
    }

    /// Anime and manga are switched off for this profile: their rooms, rows and search results.
    static var hidesAnime: Bool { AppSettings.shared[.hideAnimeAndManga] }

    /// Leaves out what the profile does not want to see in rows that mix everything.
    static func visible(_ items: [MediaItem]) -> [MediaItem] {
        hidesAnime ? items.filter { $0.type != .anime && !$0.isAnimeID } : items
    }

    // MARK: Titles

    /// Whether the active profile may see `item`. Always true outside a kid profile.
    static func allows(_ item: MediaItem) -> Bool {
        guard isActive else { return true }
        return isKidSafe(item)
    }

    /// `allows` plus upstream's rule for sources without certificates: no unsafe genre, and the title must be
    /// Family (or Kids), or Animation that is also Comedy.
    static func allowsStrictly(_ item: MediaItem) -> Bool {
        guard isActive else { return true }
        return isKidSafe(item) && hasKidGenres(item)
    }

    static func filter(_ items: [MediaItem]) -> [MediaItem] {
        guard isActive else { return items }
        return items.filter(isKidSafe)
    }

    /// The profile-independent rule behind `allows`, used by the Kids room for every profile.
    static func isKidSafe(_ item: MediaItem) -> Bool {
        let genres = Set(item.genres.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        if !genres.isDisjoint(with: excludedGenres) { return false }
        if genres.contains("adult") || genres.contains("erotica") || genres.contains("hentai") { return false }
        guard let raw = item.certification?.nilIfEmpty else { return true }
        return certificate(raw, isWithinCapFor: item.type)
    }

    /// Upstream's `dropUnsafeCinemetaKids` genre test.
    static func hasKidGenres(_ item: MediaItem) -> Bool {
        let genres = Set(item.genres.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        guard genres.isDisjoint(with: unsafeGenres) else { return false }
        return genres.contains("family") || genres.contains("kids") || (genres.contains("animation") && genres.contains("comedy"))
    }

    /// Upstream's `dropUnreleased`: nothing dated after today, nothing from a future year.
    static func isReleased(_ item: MediaItem, now: Date = Date()) -> Bool {
        if let date = item.releaseDate { return date <= now }
        guard let year = item.year else { return true }
        return year <= Calendar(identifier: .gregorian).component(.year, from: now)
    }

    static func certificate(_ raw: String, isWithinCapFor type: MediaType) -> Bool {
        let cert = normalized(raw)
        if alwaysAdult.contains(cert) { return false }
        if everyone.contains(cert) { return true }
        if let index = movieOrder.firstIndex(of: cert) {
            return index <= (movieOrder.firstIndex(of: maxMovieCertification) ?? 1)
        }
        if let index = tvOrder.firstIndex(of: cert) {
            return index <= (tvOrder.firstIndex(of: maxTVCertification) ?? 3)
        }
        let cap = type == .movie ? maxMovieCertification : maxTVCertification
        let capAge = certificateAge[cap] ?? 9
        let digits = cert.drop { !$0.isNumber }.prefix { $0.isNumber }
        if let age = Int(digits) { return age <= max(capAge, 6) }
        // "NR", "Unrated" and unknown schemes say nothing; upstream never checks a card's own certificate.
        return true
    }

    private static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().replacingOccurrences(of: "TV ", with: "TV-")
    }

    // MARK: Queries

    /// Applies upstream's kids caps to a TMDB discover query: US certificate ceiling for movies, Horror and
    /// Thriller excluded, adult off.
    static func applyKidCaps(to query: inout TMDBDiscoverQuery, kind: TMDBKind) {
        query.includeAdult = false
        for id in excludedGenreIDs where !query.excludedGenres.contains(id) { query.excludedGenres.append(id) }
        if kind == .movie {
            query.extra["certification_country"] = "US"
            query.extra["certification.lte"] = maxMovieCertification
        } else if kidsGenreOnlyTV, !query.genres.contains(10762) {
            query.genres.append(10762)
            query.matchAnyGenre = false
        }
    }

    // MARK: PIN

    /// The PIN that guards parental actions: the active profile's own, else the first adult profile's that has one.
    static var parentPIN: String {
        let settings = AppSettings.shared
        if let own = settings.activeProfile.pin.nilIfEmpty { return own }
        return settings.profiles.first { !$0.isKid && !$0.pin.isEmpty }?.pin ?? ""
    }

    static var hasParentPIN: Bool { !parentPIN.isEmpty }
}
