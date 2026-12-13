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

    /// A followed title stays one whichever source it is opened from.
    func isFollowing(_ id: String) -> Bool {
        let tracking = MangaTracking.shared, series = tracking.series(id)
        return follows.contains { $0.id == id || tracking.series($0.id) == series }
    }

    func setFollowing(_ manga: MangaSummary, _ following: Bool) {
        let tracking = MangaTracking.shared, series = tracking.series(manga.id)
        var list = follows.filter { $0.id != manga.id && tracking.series($0.id) != series }
        if following {
            var slim = manga
            // Keep the stored list small: the title page reloads the synopsis anyway.
            slim.overview = nil
            slim.genres = Array(manga.genres.prefix(4))
            slim.followedAt = Date()
            list.insert(slim, at: 0)
            RemoteManga.forgetRemoved(manga.id, from: .follow)
        } else {
            RemoteManga.noteRemoved(manga.id, from: .follow)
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
        // One entry per series, where it was read last; what was finished in the other source stays counted.
        let tracking = MangaTracking.shared, series = tracking.series(manga.id)
        for other in history where other.id != manga.id && tracking.series(other.id) == series {
            if let number = other.chapterNumber.flatMap(Double.init) { tracking.noteRead(other.completed ? Int(number) : Int(number) - 1, series: series) }
        }
        history = Array(([entry] + history.filter { $0.id != manga.id && tracking.series($0.id) != series }).prefix(Self.historyLimit))
        AppSettings.shared[.mangaProgress] = history
        if finished, readChapters[manga.id]?.contains(chapter.id) != true { logFinished() }
        if finished { setRead(chapter, of: manga, true, push: false) }
        queuePush(entry)
    }

    func removeFromHistory(_ mangaID: String) {
        let tracking = MangaTracking.shared, series = tracking.series(mangaID)
        history.removeAll { $0.id == mangaID || tracking.series($0.id) == series }
        AppSettings.shared[.mangaProgress] = history
        tracking.forgetCarried(series)
        RemoteManga.noteRemoved(mangaID, from: .reading)
    }

    /// Takes over what the paired iPhone and this Apple TV agreed on. Nothing is sent to servers or lists: the device it
    /// was read on has done that.
    func adopt(history newHistory: [MangaProgressEntry], follows newFollows: [MangaSummary], read: [(mangaID: String, chapterID: String)]) {
        let newHistory = Array(newHistory.sorted { $0.updatedAt > $1.updatedAt }.prefix(Self.historyLimit))
        if newHistory != history {
            let kept = Set(newHistory.map { MangaTracking.shared.series($0.id) })
            for gone in history.map({ MangaTracking.shared.series($0.id) }) where !kept.contains(gone) && newHistory.count < Self.historyLimit {
                MangaTracking.shared.forgetCarried(gone)
            }
            history = newHistory
            AppSettings.shared[.mangaProgress] = history
        }
        let order = newFollows.enumerated().sorted {
            let a = $0.element.followedAt ?? .distantPast, b = $1.element.followedAt ?? .distantPast
            return a == b ? $0.offset < $1.offset : a > b
        }
        let newFollows = Array(order.map(\.element).prefix(Self.followLimit))
        if newFollows != follows {
            follows = newFollows
            AppSettings.shared[.mangaFollows] = follows
            NotificationCenter.default.post(name: .harborLibraryChanged, object: nil)
        }
        var marked = false
        for item in read where readChapters[item.mangaID]?.contains(item.chapterID) != true {
            readChapters[item.mangaID, default: []].insert(item.chapterID)
            marked = true
        }
        if marked { saveReadMarks() }
    }

    // MARK: Reading record

    static func dayKey(_ date: Date) -> String {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    private func logFinished() {
        var log = AppSettings.shared[.mangaReadingLog]
        log[Self.dayKey(Date()), default: 0] += 1
        if log.count > 120 { log.keys.sorted().prefix(log.count - 120).forEach { log[$0] = nil } }
        AppSettings.shared[.mangaReadingLog] = log
    }

    /// Days in a row with a finished chapter, up to today or yesterday.
    var readingStreak: Int {
        let log = AppSettings.shared[.mangaReadingLog], calendar = Calendar.current
        var day = Date(), count = 0
        func back() { day = calendar.date(byAdding: .day, value: -1, to: day) ?? .distantPast }
        if log[Self.dayKey(day)] == nil { back() }
        while log[Self.dayKey(day)] != nil { count += 1; back() }
        return count
    }

    // MARK: Read marks

    func isRead(_ chapter: MangaChapter, in mangaID: String) -> Bool {
        if readChapters[mangaID]?.contains(chapter.id) == true || chapter.serverRead { return true }
        // Read somewhere else, according to AniList.
        guard let number = chapter.sortNumber, let done = MangaTracking.shared.listProgress(mangaID) else { return false }
        return number <= Double(done)
    }

    /// Whether the mark is this Apple TV's own, so it can be taken back here.
    func isMarkedHere(_ chapter: MangaChapter, in mangaID: String) -> Bool { readChapters[mangaID]?.contains(chapter.id) == true }

    func readCount(in mangaID: String, of chapters: [MangaChapter]) -> Int {
        chapters.reduce(0) { $0 + (isRead($1, in: mangaID) ? 1 : 0) }
    }

    func setRead(_ chapter: MangaChapter, of manga: MangaSummary, _ read: Bool, push: Bool = true) {
        var set = readChapters[manga.id] ?? []
        guard set.contains(chapter.id) != read else { return }
        if read { set.insert(chapter.id) } else { set.remove(chapter.id) }
        readChapters[manga.id] = set.isEmpty ? nil : set
        saveReadMarks()
        // Servers and lists only ever learn "read": un-reading stays local so another device's finished chapter survives.
        guard read else { return }
        MangaTracking.shared.finished(chapter, of: manga)
        if push { Task { await MangaCatalog.pushProgress(chapter: chapter.id, page: 0, totalPages: 0, completed: true) } }
    }

    /// Marks every chapter up to and including `chapter` (in reading order) as read.
    func markRead(through chapter: MangaChapter, of chapters: [MangaChapter], in manga: MangaSummary) {
        guard let end = chapters.firstIndex(where: { $0.id == chapter.id }) else { return }
        var set = readChapters[manga.id] ?? []
        for item in chapters[...end] where set.insert(item.id).inserted && !item.serverRead {
            let id = item.id
            Task { await MangaCatalog.pushProgress(chapter: id, page: 0, totalPages: 0, completed: true) }
        }
        readChapters[manga.id] = set
        saveReadMarks()
        MangaTracking.shared.finished(chapter, of: manga)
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

    /// What a "Start / Continue" button opens.
    struct Resume {
        var chapter: MangaChapter
        var page = 0
        var title: String
        /// Chapters the source lacks between the last one read and this one.
        var gap: String?
    }

    /// The chapter in progress, the one after a finished chapter (here, in another source or on AniList, whichever is
    /// further), else the first unread one, else the first. `chapters` are in reading order.
    func resumePoint(for mangaID: String, in chapters: [MangaChapter]) -> Resume? {
        guard let first = chapters.first, let last = chapters.last else { return nil }
        func next(_ chapter: MangaChapter, after done: Double?) -> Resume {
            let gap = chapter.gap(after: done)
            return Resume(chapter: chapter, title: (gap == nil ? "Continue · " : "Skip to ") + chapter.shortLabel, gap: gap)
        }
        let entry = progress(for: mangaID), elsewhere = MangaTracking.shared.listProgress(mangaID).map(Double.init)
        // Read further elsewhere: pick up after the last chapter read anywhere.
        if let elsewhere, elsewhere > entry?.chapterNumber.flatMap(Double.init) ?? 0 {
            if let chapter = chapters.first(where: { ($0.sortNumber ?? 0) > elsewhere }) { return next(chapter, after: elsewhere) }
            return Resume(chapter: last, title: "Read \(last.shortLabel) again")
        }
        if let entry, let index = chapters.firstIndex(where: { $0.id == entry.chapterID }) {
            let chapter = chapters[index]
            if !entry.completed {
                return Resume(chapter: chapter, page: entry.page,
                              title: "Continue · \(chapter.shortLabel)" + (entry.page > 0 ? " · page \(entry.page + 1)" : ""))
            }
            return index + 1 < chapters.count ? next(chapters[index + 1], after: chapter.sortNumber)
                : Resume(chapter: chapter, title: "Read \(chapter.shortLabel) again")
        }
        if let chapter = chapters.first(where: { !isRead($0, in: mangaID) }) {
            let page = chapter.serverPage ?? 0
            let started = chapter.id != first.id || page > 0
            return Resume(chapter: chapter, page: chapter.pages > 0 ? min(page, chapter.pages - 1) : page,
                          title: (started ? "Continue · " : "Start ") + chapter.shortLabel)
        }
        return Resume(chapter: first, title: "Read again")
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
