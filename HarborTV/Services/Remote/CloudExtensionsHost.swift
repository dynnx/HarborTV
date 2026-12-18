import Foundation

/// This Apple TV's extensions, for `CloudExtensions`.
@MainActor
struct ExtensionHost: CloudExtensionHost {
    static let placer = CloudExtensionPlacer(ExtensionHost())

    private typealias Manga = MangaExtensions
    private typealias Foreign = ForeignAddons

    var owner: String { AppSettings.shared.activeProfileID }
    var entries: [CloudExtensions.Entry]? {
        guard !Manga.isBlocked, !Foreign.isBlocked else { return nil }
        return Manga.installed.map { .init(format: CloudExtensions.seanime, id: $0.id, url: $0.manifest.manifestURI ?? "", off: !$0.isEnabled) }
            + Foreign.installed.map { .init(format: $0.entry.format, id: $0.entry.id, url: $0.home ?? "", off: !$0.isOn) }
    }
    func install(_ entry: CloudExtensions.Entry) async throws {
        if entry.format == CloudExtensions.seanime {
            guard let found = try await Manga.lookUp(entry.url).first(where: { $0.id.lowercased() == entry.id.lowercased() }) else {
                throw MangaExtensions.Failure(message: "That extension isn't at its address any more.")
            }
            try await Manga.install(found)
            return
        }
        let (found, list) = try await ForeignAddons.formats.sent(entry.url, format: entry.format, id: entry.id, web: ForeignAddons.webForLinks)
        guard ParentalGate.includeAdult || !found.nsfw else { throw ForeignError(message: "Adult extensions are hidden on this Apple TV.") }
        try await Foreign.add(found, from: list)
    }
    func remove(_ entry: CloudExtensions.Entry) {
        if entry.format == CloudExtensions.seanime { Manga.installed.filter { same($0, entry) }.forEach { Manga.remove($0.id) } }
        else { Foreign.installed.filter { same($0, entry) }.forEach { Foreign.remove($0.id) } }
    }
    func setOn(_ entry: CloudExtensions.Entry, _ on: Bool) {
        if entry.format == CloudExtensions.seanime { Manga.installed.filter { same($0, entry) }.forEach { Manga.setEnabled($0.id, on) } }
        else { Foreign.installed.filter { same($0, entry) }.forEach { Foreign.setOn($0.id, on) } }
    }
    private func same(_ a: MangaExtension, _ b: CloudExtensions.Entry) -> Bool { a.id == b.id }
    private func same(_ a: ForeignAddon, _ b: CloudExtensions.Entry) -> Bool { a.entry.format == b.format && a.entry.id == b.id }
}
