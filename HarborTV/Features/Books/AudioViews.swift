import SwiftUI

extension Route {
    static func audioLibrary(_ server: OwnServer) -> Route { Route(id: "audio:\(server.id)") { AudioLibraryView(server: server) } }
    static func audioItem(_ item: AudioItem) -> Route { Route(id: "audio-item:\(item.key)") { AudioDetailView(item: item) } }
}

/// A square cover of an audiobook or podcast.
struct AudioCard: View {
    let item: AudioItem
    let action: () -> Void
    static var size: CGSize { CGSize(width: Metrics.posterSize.width, height: Metrics.posterSize.width) }

    var body: some View {
        BookCard(title: item.episode?.title ?? item.title, caption: item.episode == nil ? item.author : item.title, cover: item.cover, symbol: "headphones",
                 progress: item.progress?.fraction, finished: item.progress?.finished ?? false, size: Self.size, action: action)
    }
}

/// The libraries of an Audiobookshelf server.
struct AudioLibraryView: View {
    let server: OwnServer
    @State private var libraries: [AudioLibrary] = []
    @State private var chosen: AudioLibrary?
    @State private var items: [AudioItem] = []
    @State private var results: [AudioItem]?
    @State private var query = ""
    @State private var page = 0
    @State private var more = false
    @State private var isLoading = true
    @State private var problem: String?
    @State private var attempt = 0
    @State private var loaded: String?
    @State private var state = BookOpening()
    @Environment(\.navigate) private var navigate

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 40) {
                RoomTitle(title: server.name, subtitle: chosen?.name)
                HStack(spacing: 20) {
                    if libraries.count > 1 {
                        ForEach(libraries) { library in
                            Chip(title: library.name, symbol: Studio.on ? nil : library.isPodcasts ? "mic" : "headphones", selected: library == chosen) { chosen = library; results = nil; query = "" }
                        }
                    }
                    if chosen != nil { TextField("Search \(chosen?.name ?? "")", text: $query).autocorrectionDisabled().onSubmit(search).frame(maxWidth: 700) }
                    if results != nil { Button("Clear") { results = nil; query = "" }.buttonStyle(HarborButtonStyle(.secondary)) }
                }
                .padding(.horizontal, Metrics.gutter)
                .focusSection()
                let shown = results ?? items
                if !shown.isEmpty {
                    BookGrid(items: shown, width: AudioCard.size.width, onEnd: { if results == nil, more { Task { await load(page + 1) } } }) { item in
                        AudioCard(item: item) { navigate(.audioItem(item)) }
                    }
                } else if results != nil { StatusView(symbol: "magnifyingglass", title: "Nothing found") }
                else if let problem { StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: problem, actionTitle: "Try again") { attempt += 1 } }
                else if isLoading { RowSkeleton() }
                else { StatusView(symbol: "headphones", title: "Nothing to listen to here") }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .opening(state)
        .task(id: "\(chosen?.id ?? "")#\(attempt)") {
            let key = "\(chosen?.id ?? "")#\(attempt)"
            guard loaded != key else { return }
            problem = nil
            isLoading = true
            if chosen == nil {
                do {
                    guard let client = OwnServers.audio(server.id) else { throw OwnServerError.plain("This server is no longer added.") }
                    libraries = try await client.libraries()
                    if let first = libraries.first { chosen = first; return }
                } catch { if !Task.isCancelled { problem = error.localizedDescription } }
                isLoading = false
                return
            }
            items = []
            await load(0)
            if !Task.isCancelled { loaded = key }
        }
    }

    private func load(_ number: Int) async {
        guard let library = chosen, let client = OwnServers.audio(server.id) else { return }
        isLoading = true
        more = false
        do {
            let next = try await client.items(library, page: number)
            guard library == chosen, !Task.isCancelled else { return }
            let held = Set(items.map(\.id))
            items += next.items.filter { !held.contains($0.id) }
            (page, more) = (number, next.more)
        } catch { if library == chosen, !Task.isCancelled, items.isEmpty { problem = error.localizedDescription } }
        if library == chosen { isLoading = false }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let chosen, let client = OwnServers.audio(server.id) else { results = nil; return }
        state.run { results = try await client.search(text, in: chosen) }
    }
}

struct AudioDetailView: View {
    let item: AudioItem
    @State private var detail: AudioDetail?
    @State private var problem: String?
    @State private var attempt = 0
    @State private var state = BookOpening()

    private var shown: AudioItem { detail?.item ?? item }

    var body: some View {
        let shown = shown, progress = shown.progress
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 40) {
                BookHeader(title: shown.title, subtitle: shown.author, facts: facts(shown), about: shown.about, cover: shown.cover, symbol: "headphones",
                           coverSize: CGSize(width: 420, height: 420)) {
                    HStack(spacing: 20) {
                        if shown.isPodcast {
                            if let next = detail?.episodes.first(where: { $0.progress.map { !$0.finished && $0.position > 0 } ?? false }) ?? detail?.episodes.first {
                                Button { play(next) } label: { Label(next.progress?.position ?? 0 > 0 ? "Keep listening" : "Play newest", systemImage: "play.fill") }.buttonStyle(HarborButtonStyle(.primary))
                            }
                        } else {
                            let started = (progress?.position ?? 0) > 0 && progress?.finished != true
                            Button { play(nil) } label: { Label(started ? "Keep listening" : "Play", systemImage: "play.fill") }.buttonStyle(HarborButtonStyle(.primary))
                            if started { Button("From the start") { play(nil, at: 0) }.buttonStyle(HarborButtonStyle(.secondary)) }
                            Button(progress?.finished == true ? "Mark as not finished" : "Mark as finished") { mark(nil, progress?.finished != true) }.buttonStyle(HarborButtonStyle(.secondary))
                        }
                    }
                    .focusSection()
                }
                if let problem { StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load", message: problem, actionTitle: "Try again") { attempt += 1 } }
                else if detail == nil, Studio.on { ReadingRowsSkeleton(count: 4) }
                if let detail, detail.item.isPodcast { rows(detail.episodes) { episode in
                    Button { play(episode) } label: {
                        ListRowLabel(title: episode.title, detail: [episode.published?.formatted(date: .abbreviated, time: .omitted), time(episode.duration)].compactMap { $0 }.joined(separator: " · "),
                                     value: episode.progress.flatMap { $0.finished ? "Finished" : $0.position > 0 ? "\(Int($0.fraction * 100))%" : nil })
                    }
                    .contextMenu { Button(episode.progress?.finished == true ? "Mark as not finished" : "Mark as finished") { mark(episode, episode.progress?.finished != true) } }
                } } else if let chapters = detail?.chapters, !chapters.isEmpty {
                    let current = progress.flatMap { p in p.finished || p.position <= 0 ? nil : chapters.last { $0.start <= p.position }?.id }
                    RowHeader(title: "Chapters", subtitle: "\(chapters.count)")
                    rows(chapters) { chapter in
                        Button { play(nil, at: chapter.start) } label: { ListRowLabel(title: chapter.title, value: time(chapter.end - chapter.start), checked: chapter.id == current) }
                    }
                }
            }
            .padding(.top, 60)
            .padding(.bottom, 80)
        }
        .opening(state)
        .task(id: attempt) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .harborAudioProgress)) { _ in Task { try? await Task.sleep(for: .seconds(1)); await load() } }
    }

    private func rows<T: Identifiable, R: View>(_ items: [T], @ViewBuilder _ row: @escaping (T) -> R) -> some View {
        LazyVStack(spacing: 12) { ForEach(items) { row($0).buttonStyle(ListRowButtonStyle()) } }.padding(.horizontal, Metrics.gutter).focusSection()
    }

    private func facts(_ item: AudioItem) -> [String] {
        [item.narrator.map { "Read by \($0)" }, item.series, item.year, item.isPodcast ? detail.map { "\($0.episodes.count) episodes" } : time(item.duration),
         item.progress.flatMap { $0.finished ? "Finished" : $0.position > 0 ? "\(Int($0.fraction * 100))% heard" : nil }].compactMap { $0 }
    }

    private func time(_ seconds: Double) -> String? {
        guard seconds >= 1 else { return nil }
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : minutes > 0 ? "\(minutes) min" : "\(Int(seconds)) s"
    }

    private func load() async {
        guard let client = OwnServers.audio(item.serverId) else { problem = "The server this came from is no longer added."; return }
        do { detail = try await client.detail(item.id); problem = nil } catch { if !Task.isCancelled, detail == nil { problem = error.localizedDescription } }
    }

    private func play(_ episode: AudioEpisode?, at position: Double? = nil) {
        let item = shown
        state.run { try await AudiobookPlayer.start(item, episode: episode, at: position) }
    }

    private func mark(_ episode: AudioEpisode?, _ finished: Bool) {
        let item = shown
        state.run {
            guard let client = OwnServers.audio(item.serverId) else { return }
            let length = episode?.duration ?? item.duration
            guard await client.mark(item, episode: episode, position: finished ? length : 0, duration: length, finished: finished) else { throw OwnServerError.unreachable }
            await load()
        }
    }
}
