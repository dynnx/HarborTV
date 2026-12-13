import Foundation

/// The award bodies Harbor knows. Raw values match upstream's data files.
enum AwardType: String, Codable, Hashable, CaseIterable, Sendable {
    case oscar, emmy
    case goldenGlobe = "golden_globe"
    case bafta
    case baftaTv = "bafta_tv"
    case sag
    case criticsChoice = "critics_choice"
    case cannes, venice, berlin, annie, spirit, saturn, cesar, goya
    case blueDragon = "blue_dragon"
    case baeksang, bifa, other
}

struct AwardCategory: Codable, Hashable, Identifiable, Sendable {
    var key: String
    var name: String
    var id: String { key }
}

/// Editorial facts about one award body, for the award page header.
struct AwardInfo: Hashable, Identifiable, Sendable {
    var type: AwardType
    var title: String
    var shorthand: String
    var tagline: String
    var description: String
    var founded: Int
    var categories: [AwardCategory]
    var id: AwardType { type }
}

enum AwardCatalog {
    /// The award pages in the order upstream lists them ("other" has no page).
    static let featured: [AwardType] = AwardType.allCases.filter { $0 != .other }

    static func info(_ type: AwardType) -> AwardInfo { all[type] ?? all[.other]! }

    /// The categories whose winners are titles (films or shows), per award. The rest honour people.
    static let titleCategories: [AwardType: [String]] = [
        .oscar: ["best_picture"],
        .emmy: ["outstanding_drama_series", "outstanding_comedy_series", "outstanding_limited_series"],
        .goldenGlobe: ["best_picture_drama", "best_picture_musical_comedy", "best_tv_drama", "best_tv_musical_comedy"],
        .bafta: ["best_film"],
        .sag: ["outstanding_cast_motion_picture", "outstanding_drama_ensemble", "outstanding_comedy_ensemble"],
        .criticsChoice: ["best_picture", "best_drama_series", "best_comedy_series"],
        .cannes: ["palme_dor"],
        .venice: ["golden_lion"],
        .berlin: ["golden_bear"],
        .baftaTv: ["best_drama_series", "best_scripted_comedy", "best_international"],
        .annie: ["best_animated_feature", "best_tv_production"],
        .spirit: ["best_film", "best_first_film"],
        .saturn: ["best_scifi_film", "best_fantasy_film", "best_horror_film"],
        .cesar: ["best_film"],
        .goya: ["best_film"],
        .blueDragon: ["best_film"],
        .baeksang: ["best_film", "best_drama"],
        .bifa: ["best_film"],
    ]

    /// The name an award body's entries carry in a title's award list ("Academy Award: Best Picture").
    static let entryPrefix: [AwardType: String] = [
        .oscar: "Academy Award", .bafta: "BAFTA Award", .goldenGlobe: "Golden Globe Award", .emmy: "Primetime Emmy Award",
        .sag: "Screen Actors Guild Award", .criticsChoice: "Critics' Choice Award", .cannes: "Cannes Film Festival",
        .venice: "Venice Film Festival", .berlin: "Berlin International Film Festival", .baftaTv: "BAFTA Television Award",
        .annie: "Annie Award", .spirit: "Independent Spirit Award", .saturn: "Saturn Award", .cesar: "César Award",
        .goya: "Goya Award", .blueDragon: "Blue Dragon Film Award", .baeksang: "Baeksang Arts Award",
        .bifa: "British Independent Film Award",
    ]

    static let all: [AwardType: AwardInfo] = [
        .oscar: AwardInfo(type: .oscar, title: "Academy Awards", shorthand: "The Oscars", tagline: "The Academy of Motion Picture Arts and Sciences · since 1929",
            description: "The most-watched film awards in the world. Voted on by ~10,000 working members of the film industry across 17 branches, from cinematographers to actors to costume designers.",
            founded: 1929, categories: [.init(key: "best_picture", name: "Best Picture"), .init(key: "best_director", name: "Best Director"), .init(key: "best_actor", name: "Best Actor"), .init(key: "best_actress", name: "Best Actress"), .init(key: "best_supporting_actor", name: "Best Supporting Actor"), .init(key: "best_supporting_actress", name: "Best Supporting Actress"), .init(key: "best_animated_feature", name: "Best Animated Feature"), .init(key: "best_international_feature", name: "Best International Feature"), .init(key: "best_adapted_screenplay", name: "Best Adapted Screenplay"), .init(key: "best_original_screenplay", name: "Best Original Screenplay")]),
        .emmy: AwardInfo(type: .emmy, title: "Primetime Emmy Awards", shorthand: "The Emmys", tagline: "Television Academy · since 1949",
            description: "Television's highest honor. Presented annually by the Television Academy for excellence in primetime programming, with categories spanning drama, comedy, limited series, and acting.",
            founded: 1949, categories: [.init(key: "outstanding_drama_series", name: "Outstanding Drama Series"), .init(key: "outstanding_comedy_series", name: "Outstanding Comedy Series"), .init(key: "outstanding_limited_series", name: "Outstanding Limited Series"), .init(key: "lead_actor_drama", name: "Lead Actor · Drama"), .init(key: "lead_actress_drama", name: "Lead Actress · Drama"), .init(key: "lead_actor_comedy", name: "Lead Actor · Comedy"), .init(key: "lead_actress_comedy", name: "Lead Actress · Comedy")]),
        .goldenGlobe: AwardInfo(type: .goldenGlobe, title: "Golden Globe Awards", shorthand: "Golden Globes", tagline: "Golden Globe Foundation · since 1944",
            description: "A sprawling celebration of both film and television. Famously loose, often the season's first major signal, and the only major awards that drink at the ceremony.",
            founded: 1944, categories: [.init(key: "best_picture_drama", name: "Best Motion Picture · Drama"), .init(key: "best_picture_musical_comedy", name: "Best Motion Picture · Musical or Comedy"), .init(key: "best_tv_drama", name: "Best Television Series · Drama"), .init(key: "best_tv_musical_comedy", name: "Best Television Series · Musical or Comedy"), .init(key: "best_director", name: "Best Director"), .init(key: "best_actor_drama", name: "Best Actor · Drama"), .init(key: "best_actress_drama", name: "Best Actress · Drama")]),
        .bafta: AwardInfo(type: .bafta, title: "BAFTA Awards", shorthand: "BAFTAs", tagline: "British Academy of Film and Television Arts · since 1947",
            description: "Britain's answer to the Oscars, with a separate Television ceremony. Voted on by BAFTA's working membership of film and television professionals, often a strong predictor of Oscar outcomes.",
            founded: 1947, categories: [.init(key: "best_film", name: "Best Film"), .init(key: "best_director", name: "Best Director"), .init(key: "best_actor", name: "Best Actor in a Leading Role"), .init(key: "best_actress", name: "Best Actress in a Leading Role")]),
        .sag: AwardInfo(type: .sag, title: "Screen Actors Guild Awards", shorthand: "SAG Awards", tagline: "SAG-AFTRA · since 1995",
            description: "The actors' awards: voted entirely by performers in the Screen Actors Guild union. Famous for the Outstanding Cast trophy, the closest thing in awards season to a 'Best Picture by performers' verdict.",
            founded: 1995, categories: [.init(key: "outstanding_cast_motion_picture", name: "Outstanding Cast in a Motion Picture"), .init(key: "outstanding_drama_ensemble", name: "Outstanding Ensemble · Drama Series"), .init(key: "outstanding_comedy_ensemble", name: "Outstanding Ensemble · Comedy Series"), .init(key: "lead_actor_motion_picture", name: "Outstanding Male Actor in a Leading Role"), .init(key: "lead_actress_motion_picture", name: "Outstanding Female Actor in a Leading Role")]),
        .criticsChoice: AwardInfo(type: .criticsChoice, title: "Critics' Choice Awards", shorthand: "Critics' Choice", tagline: "Critics Choice Association · since 1995",
            description: "Voted by ~600 working film and television critics across the US and Canada. Typically tracks closely with eventual Oscar and Emmy outcomes, and announces a couple of weeks before either.",
            founded: 1995, categories: [.init(key: "best_picture", name: "Best Picture"), .init(key: "best_director", name: "Best Director"), .init(key: "best_actor", name: "Best Actor"), .init(key: "best_actress", name: "Best Actress"), .init(key: "best_drama_series", name: "Best Drama Series"), .init(key: "best_comedy_series", name: "Best Comedy Series")]),
        .cannes: AwardInfo(type: .cannes, title: "Cannes Film Festival", shorthand: "Cannes", tagline: "Festival de Cannes · since 1946",
            description: "Held every May on the French Riviera. The Palme d'Or is arguably the most prestigious single film prize in cinema, decided by a small jury of filmmakers and actors.",
            founded: 1946, categories: [.init(key: "palme_dor", name: "Palme d'Or"), .init(key: "grand_prix", name: "Grand Prix"), .init(key: "best_director", name: "Best Director")]),
        .venice: AwardInfo(type: .venice, title: "Venice Film Festival", shorthand: "Venice", tagline: "Mostra Internazionale d'Arte Cinematografica · since 1932",
            description: "The world's oldest film festival. The Golden Lion launches the autumn awards season every year and has become a reliable bellwether for the Oscars in the streaming era.",
            founded: 1932, categories: [.init(key: "golden_lion", name: "Golden Lion"), .init(key: "silver_lion_director", name: "Silver Lion · Best Director")]),
        .berlin: AwardInfo(type: .berlin, title: "Berlin International Film Festival", shorthand: "Berlinale", tagline: "Berlin International Film Festival · since 1951",
            description: "The most political of the big three European festivals. The Golden Bear has gone to bold, often confrontational films from across the world for over seventy years.",
            founded: 1951, categories: [.init(key: "golden_bear", name: "Golden Bear"), .init(key: "silver_bear_director", name: "Silver Bear for Best Director")]),
        .baftaTv: AwardInfo(type: .baftaTv, title: "BAFTA Television Awards", shorthand: "BAFTA TV", tagline: "British Academy of Film and Television Arts · since 1955",
            description: "Britain's biggest night in television. A separate ceremony from the film BAFTAs, honoring the best drama, comedy, and performances on British screens, plus the standout international shows of the year.",
            founded: 1955, categories: [.init(key: "best_drama_series", name: "Best Drama Series"), .init(key: "best_scripted_comedy", name: "Best Scripted Comedy"), .init(key: "best_actor", name: "Best Actor"), .init(key: "best_actress", name: "Best Actress"), .init(key: "best_international", name: "Best International Programme")]),
        .annie: AwardInfo(type: .annie, title: "Annie Awards", shorthand: "The Annies", tagline: "ASIFA-Hollywood · since 1972",
            description: "Animation's own awards night, presented by the Hollywood branch of the International Animated Film Association. The Best Animated Feature Annie is the genre's most telling prize outside the Oscars.",
            founded: 1972, categories: [.init(key: "best_animated_feature", name: "Best Animated Feature"), .init(key: "best_tv_production", name: "Best Animated Television Production")]),
        .spirit: AwardInfo(type: .spirit, title: "Independent Spirit Awards", shorthand: "Spirit Awards", tagline: "Film Independent · since 1985",
            description: "The beach-tent celebration of independent film, held the Saturday before the Oscars. Honors films made outside the studio system, and has crowned many eventual Best Picture winners first.",
            founded: 1985, categories: [.init(key: "best_film", name: "Best Feature"), .init(key: "best_director", name: "Best Director"), .init(key: "best_first_film", name: "Best First Feature")]),
        .saturn: AwardInfo(type: .saturn, title: "Saturn Awards", shorthand: "Saturns", tagline: "Academy of Science Fiction, Fantasy and Horror Films · since 1973",
            description: "The genre awards: science fiction, fantasy, and horror get their own night. For fifty years the Saturns have honored the films the mainstream ceremonies overlooked.",
            founded: 1973, categories: [.init(key: "best_scifi_film", name: "Best Science Fiction Film"), .init(key: "best_fantasy_film", name: "Best Fantasy Film"), .init(key: "best_horror_film", name: "Best Horror Film")]),
        .cesar: AwardInfo(type: .cesar, title: "César Awards", shorthand: "Césars", tagline: "Académie des Arts et Techniques du Cinéma · since 1976",
            description: "France's national film awards, voted by over four thousand members of the French film academy. The César for Best Film is the highest honor in French cinema.",
            founded: 1976, categories: [.init(key: "best_film", name: "Best Film"), .init(key: "best_director", name: "Best Director")]),
        .goya: AwardInfo(type: .goya, title: "Goya Awards", shorthand: "Goyas", tagline: "Academia de Cine de España · since 1987",
            description: "Spain's premier film awards, named after the painter Francisco de Goya. The bronze bust of Goya is Spanish cinema's most coveted prize.",
            founded: 1987, categories: [.init(key: "best_film", name: "Best Film"), .init(key: "best_director", name: "Best Director")]),
        .blueDragon: AwardInfo(type: .blueDragon, title: "Blue Dragon Film Awards", shorthand: "Blue Dragons", tagline: "Sports Chosun · since 1963",
            description: "South Korea's most prestigious film awards, held in Seoul every year. The Blue Dragon for Best Film has crowned the giants of Korean cinema from Oldboy to Parasite.",
            founded: 1963, categories: [.init(key: "best_film", name: "Best Film"), .init(key: "best_director", name: "Best Director")]),
        .baeksang: AwardInfo(type: .baeksang, title: "Baeksang Arts Awards", shorthand: "Baeksang", tagline: "Ilgan Sports · since 1965",
            description: "Korea's only major awards honoring both film and television. The Baeksang Grand Prize is the crowning achievement in Korean entertainment, and its TV categories are K-drama's biggest honors.",
            founded: 1965, categories: [.init(key: "best_film", name: "Best Film"), .init(key: "best_drama", name: "Best Drama")]),
        .bifa: AwardInfo(type: .bifa, title: "British Independent Film Awards", shorthand: "BIFAs", tagline: "British Independent Film Awards · since 1998",
            description: "The celebration of British filmmaking outside the studio system. BIFA wins regularly launch films and careers straight into the BAFTA and Oscar conversation.",
            founded: 1998, categories: [.init(key: "best_film", name: "Best British Independent Film")]),
        .other: AwardInfo(type: .other, title: "Other Awards", shorthand: "Awards", tagline: "",
            description: "Various honors recognized in this title's award history.",
            founded: 0, categories: []),
    ]
}
