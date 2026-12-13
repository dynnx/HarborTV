import Foundation
import Observation

/// Community manga extensions Harbor suggests. Each one found popular and lesser-known titles, listed their chapters up to
/// the latest and loaded pages quickly when it was tried (December 2026). Nothing is added until the user asks.
struct MangaRecommendation: Identifiable, Hashable {
    /// The id in the extension's own manifest.
    let id: String
    let name: String
    let pitch: String
    let languages: String
    private let path: String
    private let iconFile: String

    private static let repository = "https://raw.githubusercontent.com/Seanime-contributions/Seanime-Providers/refs/heads/main/"
    var manifest: String { Self.repository + path }
    var icon: String { Self.repository + iconFile }

    static let all: [MangaRecommendation] = [
        .init(id: "atsumaru", name: "Atsumaru", pitch: "The best all-rounder: a huge library, and the fastest to load.",
              languages: "English", path: "src/manga/atsumaru/manifest.json", iconFile: "public/atsumaru.ico"),
        .init(id: "dipland-mangafire", name: "MangaFire", pitch: "The one for other languages. Follows your chapter language.",
              languages: "English, French, Spanish, Portuguese, Japanese", path: "src/manga/mangafire/manifest.json", iconFile: "public/mangafire.png"),
        .init(id: "chikari", name: "Chikari", pitch: "Sharp covers and pages. A good backup for the other two.",
              languages: "English", path: "src/manga/chikari/manifest.json", iconFile: "public/chikari.png"),
    ]
}

/// Adds recommendations and remembers whether the suggestion was turned down.
@MainActor
@Observable
final class MangaRecommendations {
    static let shared = MangaRecommendations()
    private(set) var adding: Set<String> = []
    private(set) var failures: [String: String] = [:]
    var isDismissed: Bool {
        get { AppSettings.shared[.mangaRecommendedDismissed] }
        set { AppSettings.shared[.mangaRecommendedDismissed] = newValue }
    }

    var missing: [MangaRecommendation] { MangaRecommendation.all.filter { !MangaExtensions.isInstalled($0.id) } }

    func add(_ r: MangaRecommendation) async {
        guard adding.insert(r.id).inserted else { return }
        defer { adding.remove(r.id) }
        failures[r.id] = nil
        do {
            guard let m = try await MangaExtensions.lookUp(r.manifest).first(where: { $0.id == r.id }) else {
                throw MangaExtensions.Failure(message: "It isn't at its usual address any more.")
            }
            try await MangaExtensions.install(m)
        } catch { failures[r.id] = error.localizedDescription }
    }

    func addAll() async {
        for r in missing { await add(r) }
    }
}
