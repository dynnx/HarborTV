import Foundation
import Observation

/// The active profile's manga library: followed titles, reading history ("continue reading") and per-chapter read marks.
/// Follows and history are small and live in settings; read marks can grow and live in the Caches folder, with the
/// Suwayomi server's own read flags as the durable copy.
@MainActor
@Observable
final class MangaLibraryStore {
    static let shared = MangaLibraryStore()

    static let historyLimit = 60
    static let continueReadingLimit = 24
    private static let followLimit = 200
    private static let pushDelay: Duration = .milliseconds(1500)

    private(set) var follows: [MangaSummary] = []
    /// Newest first, one entry per title.
    private(set) var history: [MangaProgressEntry] = []
    /// Manga id → ids of chapters read to the end.
    private(set) var readChapters: [String: Set<String>] = [:]

    @ObservationIgnored private var pendingPushes: [String: (entry: MangaProgressEntry, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var readWrite: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        reload()
        observer = NotificationCenter.default.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    private var readFile: String { AppSettings.shared.profileFile("manga-read") }

    private func reload() {
        flush()
        follows = AppSettings.shared[.mangaFollows]
        history = AppSettings.shared[.mangaProgress]
        let stored = DiskCache.data.load([String: [String]].self, readFile) ?? [:]
        readChapters = stored.mapValues(Set.init)
    }

    // MARK: Follows

    func isFollowing(_ id: String) -> Bool { follows.contains { $0.id == id } }

    func setFollowing(_ manga: MangaSummary, _ following: Bool) {
        var list = follows.filter { $0.id != manga.id }
        if following {
            var slim = manga
            // Keep the stored list small: the title page reloads the synopsis anyway.
            slim.overview = nil
            slim.genres = Array(manga.genres.prefix(4))
            list.insert(slim, at: 0)
        }
        follows = Array(list.prefix(Self.followLimit))
        AppSettings.shared[.mangaFollows] = follows
        NotificationCenter.default.post(name: .harborLibraryChanged, object: nil)
        Task { await MangaCatalog.setInServerLibrary(manga.id, following) }
    }

    func toggleFollow(_ manga: MangaSummary) { setFollowing(manga, !isFollowing(manga.id)) }

    // MARK: History

    func progress(for mangaID: String) -> MangaProgressEntry? { history.first { $0.id == mangaID } }

    /// Titles to resume, newest first.
    var continueReading: [MangaProgressEntry] { Array(history.prefix(Self.continueReadingLimit)) }

    /// Records the page the viewer is on. Reaching the last page marks the chapter read.
    func record(manga: MangaSummary, chapter: MangaChapter, page: Int, totalPages: Int) {
        guard totalPages > 0 else { return }
        let clamped = max(0, min(totalPages - 1, page))
        let finished = clamped >= totalPages - 1
        let entry = MangaProgressEntry(id: manga.id, title: manga.title, cover: manga.cover, chapterID: chapter.id,
                                       chapterNumber: chapter.number, chapterLabel: chapter.label, page: clamped,
                                       totalPages: totalPages, updatedAt: Date(), completed: finished)
        history = Array(([entry] + history.filter { $0.id != manga.id }).prefix(Self.historyLimit))
        AppSettings.shared[.mangaProgress] = history
        if finished { setRead(chapter.id, in: manga.id, true, push: false) }
        queuePush(entry)
    }

    func removeFromHistory(_ mangaID: String) {
        history.removeAll { $0.id == mangaID }
        AppSettings.shared[.mangaProgress] = history
    }

    // MARK: Read marks

    func isRead(_ chapter: MangaChapter, in mangaID: String) -> Bool {
        readChapters[mangaID]?.contains(chapter.id) == true || chapter.serverRead
    }

    func readCount(in mangaID: String, of chapters: [MangaChapter]) -> Int {
        chapters.reduce(0) { $0 + (isRead($1, in: mangaID) ? 1 : 0) }
    }

    func setRead(_ chapterID: String, in mangaID: String, _ read: Bool, push: Bool = true) {
        var set = readChapters[mangaID] ?? []
        guard set.contains(chapterID) != read else { return }
        if read { set.insert(chapterID) } else { set.remove(chapterID) }
        readChapters[mangaID] = set.isEmpty ? nil : set
        saveReadMarks()
        // The server only ever learns "read": un-reading stays local so another device's finished chapter survives.
        if read, push {
            Task { await MangaCatalog.pushProgress(chapter: chapterID, page: 0, totalPages: 0, completed: true) }
        }
    }

    /// Marks every chapter up to and including `chapter` (in reading order) as read.
    func markRead(through chapter: MangaChapter, of chapters: [MangaChapter], in mangaID: String) {
        guard let end = chapters.firstIndex(where: { $0.id == chapter.id }) else { return }
        var set = readChapters[mangaID] ?? []
        for item in chapters[...end] where set.insert(item.id).inserted && !item.serverRead {
            let id = item.id
            Task { await MangaCatalog.pushProgress(chapter: id, page: 0, totalPages: 0, completed: true) }
        }
        readChapters[mangaID] = set
        saveReadMarks()
    }

    private func saveReadMarks() {
        readWrite?.cancel()
        let file = readFile
        let snapshot = readChapters.mapValues(Array.init)
        readWrite = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { DiskCache.data.save(file, snapshot) }
        }
    }

    // MARK: Resume

    /// The chapter and page a "Start / Continue" button should open: the chapter in progress, the one after a finished
    /// chapter, else the first unread chapter (server progress included), else the first chapter.
    func resumePoint(for mangaID: String, in chapters: [MangaChapter]) -> (chapter: MangaChapter, page: Int)? {
        guard !chapters.isEmpty else { return nil }
        if let entry = progress(for: mangaID), let index = chapters.firstIndex(where: { $0.id == entry.chapterID }) {
            if !entry.completed { return (chapters[index], entry.page) }
            if index + 1 < chapters.count { return (chapters[index + 1], 0) }
            return (chapters[index], 0)
        }
        if let next = chapters.first(where: { !isRead($0, in: mangaID) }) {
            let page = next.serverPage ?? 0
            return (next, next.pages > 0 ? min(page, next.pages - 1) : page)
        }
        return (chapters[0], 0)
    }

    // MARK: Server write-back

    private func queuePush(_ entry: MangaProgressEntry) {
        pendingPushes[entry.chapterID]?.task.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(for: Self.pushDelay)
            guard !Task.isCancelled else { return }
            self?.pendingPushes[entry.chapterID] = nil
            await MangaCatalog.pushProgress(chapter: entry.chapterID, page: entry.page, totalPages: entry.totalPages, completed: entry.completed)
        }
        pendingPushes[entry.chapterID] = (entry, task)
    }

    /// Sends any debounced progress now (the reader calls this when it closes).
    func flush() {
        let pending = pendingPushes
        pendingPushes.removeAll()
        for (_, item) in pending {
            item.task.cancel()
            let entry = item.entry
            Task { await MangaCatalog.pushProgress(chapter: entry.chapterID, page: entry.page, totalPages: entry.totalPages, completed: entry.completed) }
        }
    }
}
