import Foundation

/// The franchises upstream features in its Collections hub (TMDB collection ids), with their shelves.
enum BrowseCollectionsCatalog {
    struct Entry: Identifiable, Hashable {
        /// TMDB collection id; 0 when upstream leaves it to a search by name.
        let tmdbID: Int
        let name: String
        let categories: [String]
        var id: String { "\(tmdbID)-\(name)" }
    }

    static let categories = ["Sagas", "Superheroes", "Action", "Adventure", "Sci-Fi", "Fantasy", "Animation", "Horror", "Comedy", "Crime"]

    private static func e(_ id: Int, _ name: String, _ categories: String...) -> Entry { Entry(tmdbID: id, name: name, categories: categories) }

    static let all: [Entry] = [
        e(10, "Star Wars", "Sagas", "Sci-Fi"),
        e(1241, "Harry Potter", "Sagas", "Fantasy"),
        e(119, "The Lord of the Rings", "Sagas", "Fantasy"),
        e(121938, "The Hobbit", "Sagas", "Fantasy"),
        e(263, "The Dark Knight Trilogy", "Superheroes", "Crime"),
        e(328, "Jurassic Park", "Adventure", "Sci-Fi"),
        e(87096, "Avatar", "Sagas", "Sci-Fi"),
        e(9485, "The Fast and the Furious", "Action"),
        e(87359, "Mission: Impossible", "Action"),
        e(645, "James Bond 007", "Action"),
        e(295, "Pirates of the Caribbean", "Adventure", "Fantasy"),
        e(2344, "The Matrix", "Sci-Fi", "Action"),
        e(404609, "John Wick", "Action"),
        e(84, "Indiana Jones", "Adventure"),
        e(8091, "Alien", "Sci-Fi", "Horror"),
        e(399, "Predator", "Sci-Fi", "Action"),
        e(528, "The Terminator", "Sci-Fi", "Action"),
        e(264, "Back to the Future", "Sci-Fi", "Adventure", "Comedy"),
        e(131635, "The Hunger Games", "Sagas", "Sci-Fi"),
        e(1575, "Rocky", "Action"),
        e(8945, "Mad Max", "Action", "Sci-Fi"),
        e(1570, "Die Hard", "Action"),
        e(86311, "The Avengers", "Superheroes"),
        e(284433, "Guardians of the Galaxy", "Superheroes", "Comedy"),
        e(448150, "Deadpool", "Superheroes", "Comedy"),
        e(556, "Spider-Man", "Superheroes"),
        e(748, "X-Men", "Superheroes"),
        e(8650, "Transformers", "Action", "Sci-Fi"),
        e(726871, "Dune", "Sagas", "Sci-Fi"),
        e(173710, "Planet of the Apes", "Sci-Fi"),
        e(31562, "The Bourne Series", "Action"),
        e(134004, "Taken", "Action"),
        e(126125, "The Expendables", "Action"),
        e(2883, "Kill Bill", "Action", "Crime"),
        e(2980, "Ghostbusters", "Comedy", "Fantasy"),
        e(86055, "Men in Black", "Sci-Fi", "Comedy"),
        e(304, "Ocean's", "Crime", "Comedy"),
        e(138101, "Sherlock Holmes", "Crime", "Adventure"),
        e(230, "The Godfather", "Crime"),
        e(8675, "The Mummy", "Adventure", "Horror"),
        e(313086, "The Conjuring Universe", "Horror"),
        e(91361, "Halloween", "Horror"),
        e(656, "Saw", "Horror"),
        e(2602, "Scream", "Horror"),
        e(8581, "A Nightmare on Elm Street", "Horror"),
        e(17255, "Resident Evil", "Horror", "Action"),
        e(720879, "Sonic the Hedgehog", "Animation", "Adventure"),
        e(10194, "Toy Story", "Animation"),
        e(468222, "The Incredibles", "Animation", "Superheroes"),
        e(137697, "Finding Nemo", "Animation"),
        e(137696, "Monsters, Inc.", "Animation"),
        e(87118, "Cars", "Animation"),
        e(386382, "Frozen", "Animation", "Fantasy"),
        e(2150, "Shrek", "Animation", "Comedy"),
        e(14890, "Madagascar", "Animation", "Comedy"),
        e(89137, "How to Train Your Dragon", "Animation", "Fantasy"),
        e(77816, "Kung Fu Panda", "Animation", "Comedy"),
        e(86066, "Despicable Me", "Animation", "Comedy"),
        e(8354, "Ice Age", "Animation", "Comedy"),
        e(420, "The Chronicles of Narnia", "Fantasy", "Adventure"),
        e(0, "Star Trek", "Sci-Fi", "Sagas"),
        e(0, "Rambo", "Action"),
        e(0, "Lethal Weapon", "Action", "Crime"),
        e(0, "Bad Boys", "Action", "Comedy"),
        e(0, "Rush Hour", "Action", "Comedy"),
        e(0, "The Equalizer", "Action"),
        e(0, "Top Gun", "Action"),
        e(0, "Creed", "Action"),
        e(0, "The Karate Kid", "Action", "Adventure"),
        e(0, "Blade", "Superheroes", "Horror"),
        e(0, "Hellboy", "Superheroes", "Fantasy"),
        e(0, "Wonder Woman", "Superheroes"),
        e(0, "Aquaman", "Superheroes"),
        e(0, "Venom", "Superheroes"),
        e(0, "Thor", "Superheroes"),
        e(0, "Captain America", "Superheroes"),
        e(0, "Iron Man", "Superheroes"),
        e(0, "Ant-Man", "Superheroes", "Comedy"),
        e(0, "Doctor Strange", "Superheroes", "Fantasy"),
        e(0, "Black Panther", "Superheroes"),
        e(0, "Fantastic Beasts", "Fantasy", "Sagas"),
        e(0, "The Maze Runner", "Sci-Fi", "Adventure"),
        e(0, "Divergent", "Sci-Fi", "Adventure"),
        e(0, "Percy Jackson", "Fantasy", "Adventure"),
        e(0, "The Twilight Saga", "Fantasy", "Sagas"),
        e(0, "Pacific Rim", "Sci-Fi", "Action"),
        e(0, "Cloverfield", "Sci-Fi", "Horror"),
        e(0, "A Quiet Place", "Horror", "Sci-Fi"),
        e(0, "The Purge", "Horror"),
        e(0, "Insidious", "Horror"),
        e(0, "Annabelle", "Horror"),
        e(0, "Final Destination", "Horror"),
        e(0, "Paranormal Activity", "Horror"),
        e(0, "Child's Play", "Horror"),
        e(0, "The Texas Chainsaw Massacre", "Horror"),
        e(0, "Evil Dead", "Horror"),
        e(0, "Underworld", "Horror", "Action"),
        e(0, "Godzilla", "Sci-Fi", "Action"),
        e(0, "Knives Out", "Crime", "Comedy"),
        e(0, "Now You See Me", "Crime"),
        e(0, "National Treasure", "Adventure"),
        e(0, "Night at the Museum", "Comedy", "Fantasy"),
        e(0, "21 Jump Street", "Comedy", "Action"),
        e(0, "Pitch Perfect", "Comedy"),
        e(0, "Mamma Mia!", "Comedy"),
        e(0, "Bridget Jones", "Comedy"),
        e(0, "Hotel Transylvania", "Animation", "Comedy"),
        e(0, "The Secret Life of Pets", "Animation", "Comedy"),
        e(0, "Sing", "Animation"),
        e(0, "Trolls", "Animation"),
        e(0, "Minions", "Animation", "Comedy"),
        e(0, "The Lego Movie", "Animation", "Comedy"),
        e(0, "Spider-Man: Spider-Verse", "Animation", "Superheroes"),
        e(0, "Kingsman", "Action", "Comedy"),
        e(0, "Sicario", "Crime", "Action"),
        e(0, "Zoolander", "Comedy"),
        e(0, "Austin Powers", "Comedy"),
        e(0, "Scary Movie", "Comedy", "Horror"),
        e(0, "The Hangover", "Comedy"),
        e(0, "Jackass", "Comedy"),
        e(0, "Magic Mike", "Comedy"),
        e(0, "Fifty Shades", "Sagas"),
        e(0, "After", "Sagas"),
        e(0, "To All the Boys", "Comedy"),
        e(0, "The Princess Diaries", "Comedy"),
    ]

    /// The collection's TMDB id, searching by name for entries that carry none.
    static func resolveID(_ entry: Entry) async -> Int? {
        if entry.tmdbID > 0 { return entry.tmdbID }
        let hits = (try? await TMDBClient.shared.searchCollections(entry.name).items) ?? []
        let wanted = entry.name.lowercased()
        return (hits.first { $0.name.lowercased().hasPrefix(wanted) } ?? hits.first)?.id
    }

    /// Poster-less summary (name, backdrop) for a tile.
    static func summary(_ entry: Entry) async -> TMDBCollection? {
        if entry.tmdbID > 0 { return try? await TMDBClient.shared.collection(id: entry.tmdbID) }
        let hits = (try? await TMDBClient.shared.searchCollections(entry.name).items) ?? []
        let wanted = entry.name.lowercased()
        return hits.first { $0.name.lowercased().hasPrefix(wanted) } ?? hits.first
    }

    static func entries(in category: String?) -> [Entry] {
        guard let category else { return all }
        return all.filter { $0.categories.contains(category) }
    }
}
