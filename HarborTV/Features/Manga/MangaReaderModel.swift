import SwiftUI
import Observation

/// What the reader is asked to open.
struct MangaReaderSession: Identifiable, Hashable {
    let manga: MangaSummary
    /// Reading order (oldest first).
    let chapters: [MangaChapter]
    let chapterID: String
    /// Zero-based page to open at; nil resumes from the saved or server position.
    var page: Int? = nil

    var id: String { "\(chapterID)#\(page ?? -1)" }
}

/// State of the full-screen reader: the open chapter, its pages, the current position, and page turning.
@MainActor
@Observable
final class MangaReaderModel {
    enum Phase: Equatable { case loading, ready, failed(String) }
    private enum Landing { case page(Int), first, last, resume }

    let manga: MangaSummary
    let chapters: [MangaChapter]

    private(set) var chapterIndex: Int
    private(set) var pages: [MangaPageRef] = []
    private(set) var phase: Phase = .loading
    /// Zero-based index of the page being read (the first page of the spread in double mode).
    private(set) var page = 0
    /// Height ÷ width of each decoded page, known once it has loaded.
    private(set) var aspects: [Int: CGFloat] = [:]
    /// Top edge of the viewport inside the long strip, in points.
    private(set) var stripY: CGFloat = 0
    private(set) var stripAnimated = false
    /// A short message shown over the page ("Chapter 13", "End of chapter").
    private(set) var toast: String?
    var hudVisible = false

    private(set) var mode: MangaReaderMode { didSet { modeChanged(from: oldValue) } }
    /// Switching direction in a manhwa or manhua is for this reading only: they read left to right, unlike the usual setting.
    var rtl: Bool { didSet { if !MangaLayout.readsLeftToRight(manga.id) { AppSettings.shared[.mangaReaderRTL] = rtl } } }
    var autoNext: Bool { didSet { AppSettings.shared[.mangaAutoNextChapter] = autoNext } }
    var singleCover: Bool { didSet { AppSettings.shared[.mangaSingleCover] = singleCover } }

    @ObservationIgnored private var stripWidth: CGFloat = 1100
    @ObservationIgnored private var viewport: CGFloat = 1080
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var armedForNextChapter = false
    @ObservationIgnored private var preloading = Set<Int>()
    @ObservationIgnored private var warmedNextChapter: String?

    private static let unknownAspect: CGFloat = 1.42
    private static let preloadAhead = 4
    private static let scrollStep: CGFloat = 0.72

    init(session: MangaReaderSession) {
        manga = session.manga
        chapters = session.chapters
        chapterIndex = session.chapters.firstIndex { $0.id == session.chapterID } ?? 0
        let settings = AppSettings.shared
        mode = MangaLayout.mode(for: session.manga.id)
        rtl = settings[.mangaReaderRTL] && !MangaLayout.readsLeftToRight(session.manga.id)
        autoNext = settings[.mangaAutoNextChapter]
        singleCover = settings[.mangaSingleCover]
        open(chapterIndex, landing: session.page.map(Landing.page) ?? .resume)
    }

    var chapter: MangaChapter? { chapters.indices.contains(chapterIndex) ? chapters[chapterIndex] : nil }
    var hasNextChapter: Bool { chapterIndex + 1 < chapters.count }
    var hasPreviousChapter: Bool { chapterIndex > 0 }
    var pageCount: Int { pages.count }

    // MARK: Chapters

    private func open(_ index: Int, landing: Landing) {
        guard chapters.indices.contains(index) else { return }
        loadTask?.cancel()
        chapterIndex = index
        let chapter = chapters[index]
        phase = .loading
        pages = []
        aspects = [:]
        preloading = []
        page = 0
        stripY = 0
        armedForNextChapter = false
        loadTask = Task { [weak self] in
            do {
                let refs = try await MangaCatalog.pages(chapter: chapter.id)
                guard !Task.isCancelled, let self else { return }
                guard !refs.isEmpty else { self.phase = .failed("This chapter has no pages. Its source may have removed it."); return }
                self.pages = refs
                self.phase = .ready
                self.land(landing, chapter: chapter)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self?.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func land(_ landing: Landing, chapter: MangaChapter) {
        let last = pages.count - 1
        let target: Int
        switch landing {
        case .page(let page): target = page
        case .first: target = 0
        case .last: target = last
        case .resume:
            // A saved local position wins over the server's; a finished chapter restarts from its first page.
            if let entry = MangaLibraryStore.shared.progress(for: manga.id), entry.chapterID == chapter.id, !entry.completed {
                target = entry.page
            } else if let serverPage = chapter.serverPage, !chapter.serverRead, serverPage < last {
                target = serverPage
            } else {
                target = 0
            }
        }
        page = max(0, min(last, target))
        if mode == .double { page = spread(containing: page).first ?? page }
        stripAnimated = false
        stripY = clampStrip(stripTop(of: page))
        positionChanged()
    }

    func retry() { open(chapterIndex, landing: .resume) }

    func openNextChapter() {
        guard hasNextChapter else { flash("You are caught up"); return }
        open(chapterIndex + 1, landing: .first)
        flash(chapters[chapterIndex].label)
    }

    func openPreviousChapter(atEnd: Bool = false) {
        guard hasPreviousChapter else { return }
        open(chapterIndex - 1, landing: atEnd ? .last : .first)
        flash(chapters[chapterIndex].label)
    }

    // MARK: Layout facts

    /// Changes the layout of this title, for good.
    func pick(_ new: MangaReaderMode) {
        MangaLayout.pick(new, for: manga.id)
        mode = new
    }

    /// Pages several times taller than wide are a webtoon's strips, whatever AniList says or doesn't.
    private func noticeWebtoon() {
        guard mode != .strip, MangaLayout.isOpen(for: manga.id) else { return }
        let seen = aspects.values
        guard seen.count >= 3, seen.filter({ $0 > 2.2 }).count * 2 > seen.count else { return }
        MangaLayout.noteWebtoon(manga.id)
        mode = .strip
    }

    func setAspect(_ index: Int, size: CGSize) {
        guard size.width > 0, size.height > 0, aspects[index] == nil else { return }
        let before = stripTop(of: page)
        aspects[index] = size.height / size.width
        // A page above the reading position just changed height: keep the same content under the viewer's eyes.
        if mode == .strip, index < page {
            stripAnimated = false
            stripY = clampStrip(stripY + stripTop(of: page) - before)
        }
        noticeWebtoon()
    }

    func setViewport(stripWidth: CGFloat, height: CGFloat) {
        guard stripWidth > 0, height > 0, stripWidth != self.stripWidth || height != viewport else { return }
        self.stripWidth = stripWidth
        viewport = height
        stripAnimated = false
        stripY = clampStrip(stripTop(of: page))
    }

    func stripHeight(of index: Int) -> CGFloat { stripWidth * (aspects[index] ?? Self.unknownAspect) }

    private func stripTop(of index: Int) -> CGFloat {
        (0..<max(0, min(index, pages.count))).reduce(0) { $0 + stripHeight(of: $1) }
    }
    private var stripTotal: CGFloat { stripTop(of: pages.count) }
    private func clampStrip(_ y: CGFloat) -> CGFloat { max(0, min(max(0, stripTotal - viewport), y)) }

    /// Whether a strip page is close enough to the reading position to hold its image.
    func isNear(_ index: Int) -> Bool { index >= page - 2 && index <= page + Self.preloadAhead }

    // MARK: Spreads

    /// Groups of one or two page indices. Only two measured portrait pages are paired; a wide image or an
    /// unmeasured page stays alone.
    var spreads: [[Int]] {
        var groups: [[Int]] = []
        let smart = AppSettings.shared[.mangaSmartSpreads]
        func solo(_ i: Int) -> Bool { smart && !((aspects[i] ?? 0) > 0.95) }
        var i = 0
        while i < pages.count {
            if (singleCover && i == 0) || solo(i) || i + 1 >= pages.count || solo(i + 1) {
                groups.append([i]); i += 1
            } else {
                groups.append([i, i + 1]); i += 2
            }
        }
        return groups
    }

    private func spread(containing page: Int) -> [Int] { spreads.first { $0.contains(page) } ?? [page] }

    /// Pages on screen, in physical left-to-right order.
    var visiblePages: [Int] {
        guard mode == .double else { return pages.indices.contains(page) ? [page] : [] }
        let group = spread(containing: page)
        return rtl ? group.reversed() : group
    }

    /// "12" or "12–13".
    var pageLabel: String {
        let shown = (mode == .double ? spread(containing: page) : [page]).map { $0 + 1 }
        return shown.count > 1 ? "\(shown.first ?? 1)–\(shown.last ?? 1)" : "\(shown.first ?? 1)"
    }

    // MARK: Input

    func move(_ direction: MoveCommandDirection) {
        guard phase == .ready else { return }
        switch (mode, direction) {
        case (.strip, .down): scrollStrip(forward: true)
        case (.strip, .up): scrollStrip(forward: false)
        case (.strip, .right): jumpStrip(forward: true)
        case (.strip, .left): jumpStrip(forward: false)
        case (_, .left): turn(forward: rtl)
        case (_, .right): turn(forward: !rtl)
        case (_, .down): turn(forward: true)
        case (_, .up): turn(forward: false)
        default: break
        }
    }

    private func turn(forward: Bool) {
        let groups = mode == .double ? spreads : pages.indices.map { [$0] }
        guard let position = groups.firstIndex(where: { $0.contains(page) }) else { return }
        let target = position + (forward ? 1 : -1)
        if groups.indices.contains(target) {
            armedForNextChapter = false
            page = groups[target][0]
            positionChanged()
        } else if forward {
            chapterEnd()
        } else if hasPreviousChapter {
            openPreviousChapter(atEnd: true)
        }
    }

    private func scrollStrip(forward: Bool) {
        let limit = max(0, stripTotal - viewport)
        if forward, stripY >= limit - 2 { chapterEnd(); return }
        if !forward, stripY <= 2 {
            if hasPreviousChapter { openPreviousChapter(atEnd: true) }
            return
        }
        armedForNextChapter = false
        stripAnimated = true
        stripY = clampStrip(stripY + (forward ? 1 : -1) * viewport * Self.scrollStep)
        syncStripPage()
    }

    private func jumpStrip(forward: Bool) {
        let target = page + (forward ? 1 : -1)
        if target >= pages.count { chapterEnd(); return }
        guard target >= 0 else { return }
        armedForNextChapter = false
        stripAnimated = true
        stripY = clampStrip(stripTop(of: target))
        page = target
        positionChanged()
    }

    /// The page under the middle of the viewport is the one being read; at the very bottom it is the last page.
    private func syncStripPage() {
        let limit = max(0, stripTotal - viewport)
        var index = pages.count - 1
        if stripY < limit - 2 {
            let center = stripY + viewport / 2
            var top: CGFloat = 0
            for i in pages.indices {
                let height = stripHeight(of: i)
                if center < top + height { index = i; break }
                top += height
            }
        }
        if index != page { page = index }
        positionChanged()
    }

    private func chapterEnd() {
        guard hasNextChapter else { flash("Last chapter. You are caught up"); return }
        if autoNext || armedForNextChapter {
            openNextChapter()
        } else {
            armedForNextChapter = true
            flash("End of chapter. Press again for \(chapters[chapterIndex + 1].shortLabel)")
        }
    }

    private func modeChanged(from old: MangaReaderMode) {
        guard old != mode, phase == .ready else { return }
        if mode == .double { page = spread(containing: page).first ?? page }
        stripAnimated = false
        stripY = clampStrip(stripTop(of: page))
        positionChanged()
    }

    // MARK: Progress and preloading

    private func positionChanged() {
        guard phase == .ready, let chapter else { return }
        let furthest = mode == .double ? (spread(containing: page).last ?? page) : page
        MangaLibraryStore.shared.record(manga: manga, chapter: chapter, page: furthest, totalPages: pages.count)
        preload(from: furthest)
    }

    private func preload(from index: Int) {
        let wanted = (max(0, index - 1)...min(pages.count - 1, index + Self.preloadAhead)).filter { aspects[$0] == nil && !preloading.contains($0) }
        let chapterID = chapter?.id
        for i in wanted {
            preloading.insert(i)
            let ref = pages[i]
            Task { [weak self] in
                let image = await MangaPageLoader.shared.load(ref)
                guard let self, self.chapter?.id == chapterID else { return }
                self.preloading.remove(i)
                if let image { self.setAspect(i, size: image.size) }
            }
        }
        // Near the end, fetch the next chapter's page list and its first pages so the hand-over is instant.
        if index >= pages.count - 3, hasNextChapter {
            let next = chapters[chapterIndex + 1].id
            guard warmedNextChapter != next else { return }
            warmedNextChapter = next
            Task.detached(priority: .utility) {
                guard let refs = try? await MangaCatalog.pages(chapter: next) else { return }
                MangaPageLoader.shared.prefetch(Array(refs.prefix(3)))
            }
        }
    }

    private func flash(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    func close() {
        loadTask?.cancel()
        MangaLibraryStore.shared.flush()
    }
}
