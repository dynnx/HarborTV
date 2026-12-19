import SwiftUI

/// What one novel source has: its popular list, and searching it.
struct NovelSourceView: View {
    let source: any NovelSource
    @State private var query = ""
    @State private var searched = ""
    @State private var novels: [NovelSummary] = []
    @State private var page = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var problem: String?
    @State private var attempt = 0
    @State private var loaded: String?
    @Environment(\.navigate) private var navigate

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 40) {
                RoomTitle(title: source.name, subtitle: searched.isEmpty ? "Popular" : "Results for \u{201C}\(searched)\u{201D}")
                TextField("Search \(source.name)", text: $query).autocorrectionDisabled()
                    .onSubmit { searched = query.trimmingCharacters(in: .whitespaces) }
                    .padding(.horizontal, Metrics.gutter).frame(maxWidth: 1300, alignment: .leading).focusSection()
                if !novels.isEmpty {
                    BookGrid(items: novels, onEnd: { Task { await more() } }) { novel in
                        BookCard(title: novel.title, caption: novel.author, cover: novel.cover, symbol: "text.book.closed") { navigate(.novel(novel)) }
                    }
                    if isLoading { ProgressView().frame(maxWidth: .infinity).padding(30) }
                } else if let problem {
                    StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: problem, actionTitle: "Try again") { attempt += 1 }
                } else if isLoading || loaded == nil { RowSkeleton() } else { StatusView(symbol: "magnifyingglass", title: "Nothing found") }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task(id: "\(searched)#\(attempt)") {
            let key = "\(searched)#\(attempt)"
            guard loaded != key else { return }
            (novels, page, hasMore, problem, isLoading) = ([], 0, true, nil, false)
            await more()
            if !Task.isCancelled { loaded = key }
        }
    }

    private func more() async {
        guard !isLoading, hasMore else { return }
        isLoading = true
        let text = searched
        defer { if text == searched { isLoading = false } }
        do {
            let next = text.isEmpty ? try await source.popular(page: page + 1) : try await source.search(text, page: page + 1)
            guard text == searched, !Task.isCancelled else { return }
            let held = Set(novels.map(\.id)), fresh = next.filter { !held.contains($0.id) }
            novels += fresh
            page += 1
            hasMore = !fresh.isEmpty
        } catch {
            guard text == searched, !Task.isCancelled else { return }
            if novels.isEmpty { problem = error.localizedDescription } else { hasMore = false }
        }
    }
}

struct NovelDetailView: View {
    @State var novel: NovelSummary
    @State private var chapters: [NovelChapter] = []
    @State private var problem: String?
    @State private var isLoading = true
    @State private var attempt = 0
    @State private var newestFirst = false
    @State private var settings = AppSettings.shared

    private let from: BookFrom?
    /// Called when this source fails and another one has the novel.
    private let failed: (() -> Void)?

    init(novel: NovelSummary, from: BookFrom? = nil, failed: (() -> Void)? = nil) {
        _novel = State(initialValue: novel)
        self.from = from
        self.failed = failed
    }

    var body: some View {
        let saved = settings[.bookShelf].first { $0.id == novel.id }
        let source = NovelSources.shared.source(novel.sourceId)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 40) {
                BookHeader(title: novel.title, subtitle: novel.author, facts: [from == nil ? source?.name : nil, novel.status, novel.genres?.prefix(5).joined(separator: ", ")].compactMap { $0 },
                           about: novel.about, cover: novel.cover, symbol: "text.book.closed") {
                    HStack(spacing: 20) {
                        Button { open(nil) } label: { Label(saved == nil ? "Read" : "Keep reading", systemImage: "book") }
                            .buttonStyle(HarborButtonStyle(.primary)).disabled(chapters.isEmpty)
                        if chapters.count > 1 {
                            Button(newestFirst ? "Newest first" : "Oldest first") { newestFirst.toggle() }.buttonStyle(HarborButtonStyle(.secondary))
                        }
                    }
                    .focusSection()
                    if let from { from }
                }
                if let problem {
                    StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load the chapters", message: problem, actionTitle: "Try again") { attempt += 1 }
                } else if isLoading { if Studio.on { ReadingRowsSkeleton() } else { RowSkeleton() } } else if chapters.isEmpty { StatusView(symbol: "text.book.closed", title: "No chapters yet") } else {
                    LazyVStack(spacing: 12) {
                        ForEach(newestFirst ? chapters.reversed() : chapters) { chapter in
                            Button { open(chapter.key) } label: {
                                ListRowLabel(title: chapter.title, value: chapter.publishedAt?.formatted(date: .abbreviated, time: .omitted), checked: saved?.place.href == chapter.key)
                            }
                            .buttonStyle(ListRowButtonStyle())
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
            }
            .padding(.top, 60)
            .padding(.bottom, 80)
        }
        .task(id: attempt) {
            guard chapters.isEmpty else { return }
            guard let source else { problem = "The source this novel came from is no longer added."; return }
            isLoading = true
            problem = nil
            if let full = try? await source.detail(novel) { novel = full }
            do { chapters = try await source.chapters(novel) } catch { if !Task.isCancelled { if let failed { failed(); return }; problem = error.localizedDescription } }
            isLoading = false
        }
    }

    private func open(_ key: String?) {
        guard let source = NovelSources.shared.source(novel.sourceId) else { return }
        BookActions.read(novel, source: source, chapters: chapters, at: key)
    }
}
