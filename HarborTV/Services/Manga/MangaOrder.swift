import Foundation

/// Sources caught sending pages in the wrong order. They can be read from, but are never picked by themselves.
enum MangaOrder {
    static func isShuffled(_ sourceID: String) -> Bool {
        MangaRecommendation.shuffled.contains(sourceID) || AppSettings.shared[.mangaShuffled].contains(sourceID)
    }

    /// Pages named by number that don't come in that order. Names that aren't numbers say nothing either way.
    static func note(_ pages: [URL], from sourceID: String) {
        let names = pages.compactMap { Int($0.deletingPathExtension().lastPathComponent) }
        guard !isShuffled(sourceID), names.count == pages.count, names.count >= 8, Set(names).count == names.count,
              let low = names.min(), let high = names.max(), high - low == names.count - 1,
              zip(names, names.dropFirst()).filter({ $0 > $1 }).count > names.count / 4 else { return }
        AppSettings.shared[.mangaShuffled].append(sourceID)
    }
}

extension SettingKey where Value == [String] {
    static let mangaShuffled = SettingKey("manga.shuffled", default: [], scope: .global)
}
