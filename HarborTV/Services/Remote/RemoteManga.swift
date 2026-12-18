import Foundation

/// The manga side of the iPhone remote: follows and reading places kept the same on both, chapters sent here to be
/// read, and extensions installed from the links the iPhone has them from.
///
/// MangaDex and extension titles have the same id in both apps, apart from this app's "<source>::" in front. Titles from
/// a Suwayomi server are told apart by their AniList entry, since every device names its servers itself.
@MainActor
enum RemoteManga {
    private static let readingLimit = 60, followLimit = 200

    // MARK: Ids

    /// The id the iPhone knows a title or chapter by; nil when it can't know it.
    static func shared(_ id: String) -> String? {
        guard let routed = MangaID.route(id), routed.server == MangaDexProvider.sourceID || routed.server.hasPrefix(MangaExtensions.prefix) else { return nil }
        return routed.local
    }

    /// The reverse, for a source this Apple TV may or may not have.
    private static func local(_ id: String?) -> String? {
        guard let id, let source = id.firstIndex(of: MangaID.delimiter).map({ String(id[..<$0]) }),
              source == MangaDexProvider.sourceID || source.hasPrefix(MangaExtensions.prefix), id.range(of: MangaID.serverSeparator) == nil else { return nil }
        return MangaID.qualify(source, id)
    }

    private static func hasSource(_ id: String) -> Bool { MangaID.route(id).map { MangaCatalog.source($0.server) != nil } ?? false }

    // MARK: Removals

    enum List: String { case follow = "f", reading = "r" }

    private static func keys(_ list: List, _ names: [String?]) -> [String] { names.compactMap { $0.map { "\(list.rawValue)|\($0)" } } }
    private static func names(of mangaID: String) -> [String?] {
        let series = MangaTracking.shared.series(mangaID)
        return [shared(mangaID), series.hasPrefix("a:") ? series : nil]
    }

    /// Remembers that a title was taken off a list, so the iPhone's copy doesn't bring it back.
    static func noteRemoved(_ mangaID: String, from list: List) {
        var removals = AppSettings.shared[.mangaRemovals]
        for key in keys(list, names(of: mangaID)) { removals[key] = milliseconds(Date()) }
        AppSettings.shared[.mangaRemovals] = trimmed(removals)
    }
    static func forgetRemoved(_ mangaID: String, from list: List) {
        var removals = AppSettings.shared[.mangaRemovals]
        let before = removals.count
        for key in keys(list, names(of: mangaID)) { removals[key] = nil }
        if removals.count != before { AppSettings.shared[.mangaRemovals] = removals }
    }
    /// Settings have little room on tvOS.
    private static func trimmed(_ removals: [String: Double]) -> [String: Double] {
        let oldest = milliseconds(Date().addingTimeInterval(-90 * 86_400))
        let kept = removals.filter { $0.value > oldest }
        guard kept.count > 200 else { return kept }
        return Dictionary(uniqueKeysWithValues: kept.sorted { $0.value > $1.value }.prefix(200).map { ($0.key, $0.value) })
    }

    private static func milliseconds(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1000).rounded() }

    // MARK: Sync

    /// Takes in what the iPhone has and answers with the result. Whatever happened last wins, so it doesn't matter how
    /// often or in which order devices ask.
    static func sync(_ body: [String: Any]) -> [String: Any] {
        let library = MangaLibraryStore.shared, tracking = MangaTracking.shared
        let now = milliseconds(Date())

        var removals = AppSettings.shared[.mangaRemovals]
        for (key, at) in (body["removed"] as? [String: Any] ?? [:]).prefix(400) where key.count <= 300 && (key.hasPrefix("f|") || key.hasPrefix("r|")) {
            guard let at = RemoteServer.number(at) else { continue }
            removals[key] = max(removals[key] ?? 0, min(at, now))
        }
        removals = trimmed(removals)
        func isRemoved(_ list: List, _ names: [String?], at: Double) -> Bool { keys(list, names).contains { (removals[$0] ?? -1) >= at } }

        var history = library.history.filter { !isRemoved(.reading, names(of: $0.id), at: milliseconds($0.updatedAt)) }
        var follows = library.follows.filter { !isRemoved(.follow, names(of: $0.id), at: $0.followedAt.map(milliseconds) ?? 0) }
        var read: [(mangaID: String, chapterID: String)] = []

        for raw in (body["reading"] as? [Any] ?? []).prefix(readingLimit) {
            guard let item = Item(raw), let chapter = item.reading else { continue }
            let at = min(item.at, now)
            guard !isRemoved(.reading, item.names, at: at) else { continue }
            let held = history.firstIndex { item.isSame($0.id) }
            // Half a second either way is the same moment, rounded.
            if let held, milliseconds(history[held].updatedAt) + 500 >= at { continue }
            guard let id = item.place(hasChapter: chapter.id != nil) else { continue }
            if let al = item.anilistID { tracking.adopt(al, malID: item.malID, title: item.title, for: id) }
            let entry = MangaProgressEntry(id: id, title: item.title, cover: item.cover ?? held.flatMap { history[$0].cover },
                                           chapterID: local(chapter.id) ?? "", chapterNumber: chapter.number, chapterLabel: chapter.label,
                                           page: chapter.page, totalPages: chapter.pages, updatedAt: Date(timeIntervalSince1970: at / 1000),
                                           completed: chapter.isDone)
            if let held { history.remove(at: held) }
            history.append(entry)
            if chapter.isDone, !entry.chapterID.isEmpty { read.append((id, entry.chapterID)) }
            if item.anilistID != nil, let number = chapter.number.flatMap(Double.init) {
                tracking.noteRead(chapter.isDone ? Int(number) : Int(number) - 1, series: tracking.series(id))
            }
        }
        for raw in (body["follows"] as? [Any] ?? []).prefix(followLimit) {
            guard let item = Item(raw) else { continue }
            let at = min(item.at, now)
            guard !isRemoved(.follow, item.names, at: at), !follows.contains(where: { item.isSame($0.id) }), let id = item.place(hasChapter: true) else { continue }
            if let al = item.anilistID { tracking.adopt(al, malID: item.malID, title: item.title, for: id) }
            var manga = MangaSummary(id: id, title: item.title, cover: item.cover)
            manga.anilistID = item.anilistID
            manga.malID = item.malID
            manga.followedAt = Date(timeIntervalSince1970: at / 1000)
            follows.append(manga)
        }
        if removals != AppSettings.shared[.mangaRemovals] { AppSettings.shared[.mangaRemovals] = removals }
        library.adopt(history: history, follows: follows, read: read)

        return [
            "reading": library.history.compactMap { entry -> [String: Any]? in
                guard var out = describe(entry.id, title: entry.title, cover: entry.cover, at: entry.updatedAt) else { return nil }
                out["chapterId"] = shared(entry.chapterID)
                out["chapter"] = entry.chapterNumber
                out["label"] = entry.chapterLabel
                out["page"] = entry.page
                out["pages"] = entry.totalPages
                out["done"] = entry.completed
                return out
            },
            "follows": library.follows.compactMap { describe($0.id, title: $0.title, cover: $0.cover, at: $0.followedAt ?? Date(timeIntervalSince1970: 0)) },
            "removed": removals,
            "extensions": extensionIDs,
        ]
    }

    private static func describe(_ id: String, title: String, cover: URL?, at: Date) -> [String: Any]? {
        let link = MangaTracking.shared.links[id], series = MangaTracking.shared.series(id)
        let anilistID = series.hasPrefix("a:") ? Int(series.dropFirst(2)) : nil, known = shared(id)
        guard known != nil || anilistID != nil else { return nil }
        var out: [String: Any] = ["title": title, "at": milliseconds(at)]
        out["id"] = known
        out["al"] = anilistID
        out["mal"] = link?.malID
        // Suwayomi covers come from the viewer's own server and can carry its password.
        out["cover"] = cover.flatMap { known != nil || id.hasPrefix("anilist-") ? $0.absoluteString : nil }
        return out
    }

    /// One title as the iPhone sends it.
    @MainActor
    struct Item {
        struct Reading { var id: String?; var number: String?; var label: String; var page: Int; var pages: Int; var isDone: Bool }
        var id: String?
        var anilistID: Int?
        var malID: Int?
        var title: String
        var cover: URL?
        var at: Double
        var reading: Reading?

        init?(_ raw: Any) {
            guard let raw = raw as? [String: Any], let title = RemoteServer.text(raw["title"], max: 200) else { return nil }
            func whole(_ key: String, _ range: ClosedRange<Double>) -> Int? {
                RemoteServer.number(raw[key]).flatMap { range.contains($0) ? Int($0) : nil }
            }
            self.title = title
            id = RemoteServer.text(raw["id"], max: 400).flatMap { RemoteManga.local($0) == nil ? nil : $0 }
            anilistID = whole("al", 1...100_000_000)
            malID = whole("mal", 1...100_000_000)
            guard id != nil || anilistID != nil else { return nil }
            cover = RemoteServer.text(raw["cover"], max: 600).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.user == nil && $0.password == nil ? $0 : nil }
            at = max(0, RemoteServer.number(raw["at"]) ?? 0)
            let number = RemoteServer.text(raw["chapter"], max: 12).flatMap { n in Double(n).map { (0..<100_000).contains($0) } == true ? n : nil }
            if let label = RemoteServer.text(raw["label"], max: 160) ?? number.map({ "Chapter \($0)" }) {
                let pages = whole("pages", 0...5000) ?? 0
                reading = Reading(id: RemoteServer.text(raw["chapterId"], max: 800).flatMap { RemoteManga.local($0) == nil ? nil : $0 }, number: number, label: label,
                                  page: min(whole("page", 0...5000) ?? 0, pages > 0 ? pages - 1 : 5000), pages: pages, isDone: raw["done"] as? Bool ?? false)
            }
        }

        var names: [String?] { [id, anilistID.map { "a:\($0)" }] }

        func isSame(_ mangaID: String) -> Bool {
            if let id, RemoteManga.shared(mangaID) == id { return true }
            return anilistID.map { MangaTracking.shared.series(mangaID) == "a:\($0)" } ?? false
        }

        /// The id to keep the title under here: its own when this Apple TV has the source, else its AniList entry, whose
        /// page finds it in the sources there are.
        func place(hasChapter: Bool) -> String? {
            if hasChapter, let id = RemoteManga.local(id), RemoteManga.hasSource(id) { return id }
            return anilistID.map { "anilist-\($0)" }
        }
    }

    // MARK: Reading here

    /// The chapter the iPhone asked for, from the source it uses there or else from the best one here.
    static func session(for item: Item) async -> Result<MangaReaderSession, RemoteOpener.Reason> {
        func open(_ manga: MangaSummary, _ chapters: [MangaChapter]) -> MangaReaderSession? {
            let chapters = chapters.filter { $0.externalURL == nil }
            guard !chapters.isEmpty else { return nil }
            guard let wanted = item.reading else {
                return MangaLibraryStore.shared.resumePoint(for: manga.id, in: chapters)
                    .map { MangaReaderSession(manga: manga, chapters: chapters, chapterID: $0.chapter.id, page: $0.page) }
            }
            let number = wanted.number.flatMap(Double.init)
            guard let chapter = chapters.first(where: { $0.id == local(wanted.id) }) ?? chapters.first(where: { number != nil && $0.sortNumber == number }) else { return nil }
            return MangaReaderSession(manga: manga, chapters: chapters, chapterID: chapter.id, page: wanted.page, pagesThere: wanted.pages)
        }
        let tracking = MangaTracking.shared
        // A source that sends its pages shuffled is only used for what nothing else can find.
        if let id = local(item.id), hasSource(id), item.anilistID == nil || !MangaOrder.isShuffled(MangaID.route(id)?.server ?? ""), let chapters = try? await MangaCatalog.chapters(id) {
            if let al = item.anilistID { tracking.adopt(al, malID: item.malID, title: item.title, for: id) }
            if let session = open(MangaSummary(id: id, title: item.title, cover: item.cover), chapters) { return .success(session) }
        }
        var listing: AniListEntry?
        if let al = item.anilistID { listing = await MangaTracking.full(al) }
        else { listing = (try? await AniListAPI.search(item.title, .manga))?.first { $0.matches(title: item.title) } }
        guard !Task.isCancelled else { return .failure(.init(message: "Cancelled")) }
        guard let listing else { return .failure(.init(message: "No source on this Apple TV has “\(item.title)”.")) }

        let sources = MangaSourcesModel()
        let search = Task { await sources.load(listing, known: tracking.known(listing.id)) }
        defer { search.cancel() }
        let start = Date()
        while Date().timeIntervalSince(start) < 40, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            if !sources.rows.isEmpty, sources.isSettled { break }
            // A slow source doesn't hold up the ones that have it.
            if let first = sources.firstHit, sources.hasOwnLanguage, Date().timeIntervalSince(first) > 4 { break }
        }
        let hits = ([sources.best] + sources.rows.map(\.hit)).compactMap { $0 }
        for hit in hits {
            guard !Task.isCancelled else { break }
            guard let chapters = try? await MangaCatalog.chapters(hit.id), let session = open(hit, chapters) else { continue }
            tracking.attach(listing, to: hit.id)
            return .success(session)
        }
        guard !hits.isEmpty else { return .failure(.init(message: "No source on this Apple TV has “\(item.title)”.")) }
        return .failure(.init(message: "\(item.reading?.number.map { "Chapter \($0)" } ?? "That chapter") of “\(item.title)” isn't in this Apple TV's sources."))
    }

    // MARK: Extensions

    /// Everything this Apple TV has: Seanime's manga extensions and video sites by their own id, the others by `ForeignEntry.key`.
    private static var extensionIDs: [String] {
        MangaExtensions.installed.map(\.id) + ForeignAddons.installed.map(\.id) + VideoSites.added.map(\.id)
    }

    /// An extension of another app as the iPhone sends it. One address can hold a whole list, so it says which one it means.
    struct Sent {
        var url: String, format: String, id: String, name: String?
        @MainActor init?(_ raw: Any) {
            guard let raw = raw as? [String: Any], let url = raw["url"] as? String, (1...4000).contains(url.count),
                  let format = RemoteServer.text(raw["format"], max: 40), let id = raw["id"] as? String, (1...400).contains(id.count) else { return nil }
            (self.url, self.format, self.id, name) = (url, format, id, RemoteServer.text(raw["name"], max: 120))
        }
    }

    /// Installs extensions the iPhone's owner added there: Seanime's manga ones from their manifests' addresses, the others
    /// from where the iPhone has them. A video site only waits here, as this Apple TV first shows what it may reach.
    static func install(_ addresses: [String], _ others: [Sent] = []) async -> [String: Any] {
        var added: [String] = [], failed: [[String: Any]] = [], waiting: [String] = []
        for address in addresses {
            do {
                guard let url = URL(string: address), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else {
                    throw MangaExtensions.Failure(message: "That isn't a web address.")
                }
                let found = try await MangaExtensions.lookUp(address)
                guard found.count == 1 else { throw MangaExtensions.Failure(message: "That link is a list, not one extension.") }
                try await MangaExtensions.install(found[0])
                added.append(found[0].name)
            } catch {
                failed.append(["url": address, "message": error.localizedDescription])
            }
        }
        for one in others {
            do {
                if one.format == "grayjay" {
                    guard let address = await ForeignAddons.formats.address(one.url), address.hasPrefix("https://") else { throw ForeignError(message: "That isn't a web address.") }
                    ExtensionInbox.shared.hold(.init(name: one.name ?? address, address: address, about: nil, icon: nil))
                    waiting.append(one.name ?? address)
                } else {
                    let (entry, list) = try await ForeignAddons.formats.sent(one.url, format: one.format, id: one.id, web: ForeignAddons.webForLinks)
                    guard ParentalGate.includeAdult || !entry.nsfw else { throw ForeignError(message: "Adult extensions are hidden on this Apple TV.") }
                    try await ForeignAddons.add(entry, from: list)
                    added.append(entry.name)
                }
            } catch {
                failed.append(["url": one.url, "id": one.id, "message": error.localizedDescription])
            }
        }
        return ["added": added, "waiting": waiting, "failed": failed, "extensions": extensionIDs]
    }
}

extension SettingKey where Value == [String: Double] {
    /// What was taken off a list and when, so the paired iPhone takes it off too.
    static let mangaRemovals = SettingKey("manga.removals", default: [:])
}
