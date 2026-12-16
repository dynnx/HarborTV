import SwiftUI

/// One title on the viewer's MyAnimeList list.
struct MALListRow: Identifiable, Hashable, Sendable {
    var item: MediaItem
    var status: String
    var watched: Int
    var total: Int
    var score: Int
    var id: String { item.id }

    /// "Ep 4 of 12 · ★ 8"
    var caption: String {
        var parts: [String] = []
        if status != "completed", watched > 0 || total > 0 { parts.append(total > 0 ? "Ep \(watched) of \(total)" : "Ep \(watched)") }
        if score > 0 { parts.append("★ \(score)") }
        return parts.joined(separator: " · ")
    }
    static let statuses: [(id: String, title: String)] = [
        ("watching", "Watching"), ("plan_to_watch", "Plan to watch"), ("completed", "Completed"), ("on_hold", "On hold"), ("dropped", "Dropped"),
    ]
}

extension MALAPI {
    /// The viewer's anime list with pictures, most recently changed first.
    func libraryRows() async throws -> [MALListRow] {
        var out: [MALListRow] = []
        var offset = 0
        while offset < 20_000 {
            let page = try await request("/users/@me/animelist?fields=list_status,num_episodes,media_type,start_season&sort=list_updated_at&limit=1000&offset=\(offset)")
            for row in page["data"]?.array ?? [] {
                guard let node = row["node"], let id = node["id"]?.int, let title = node["title"]?.string, let state = row["list_status"] else { continue }
                var item = MediaItem(id: "mal:\(id)", type: .anime, title: title,
                                     poster: (node["main_picture"]?["large"]?.string ?? node["main_picture"]?["medium"]?.string).flatMap(URL.init(string:)))
                item.malID = id
                item.year = node["start_season"]?["year"]?.int
                out.append(MALListRow(item: item, status: state["status"]?.string ?? "", watched: state["num_episodes_watched"]?.int ?? 0,
                                      total: node["num_episodes"]?.int ?? 0, score: state["score"]?.int ?? 0))
            }
            guard page["paging"]?["next"]?.string?.nilIfEmpty != nil else { break }
            offset += 1000
        }
        return out
    }
}

/// My Library → MyAnimeList: the viewer's anime by status.
struct MALLibrarySection: View {
    let model: LibraryRoomModel
    @State private var rows: Loadable<[MALListRow]> = .idle
    @State private var status = "watching"

    var body: some View {
        VStack(alignment: .leading, spacing: 36) {
            switch rows {
            case .idle, .loading:
                RowSkeleton()
            case .failed(let message):
                StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load MyAnimeList", message: message, actionTitle: "Try again") {
                    Task { await load() }
                }
            case .loaded(let all):
                OutsideListChips(options: MALListRow.statuses.compactMap { option in
                    let count = all.count { $0.status == option.id }
                    return count > 0 || option.id == status ? (option.id, "\(option.title) \(count)") : nil
                }, selection: $status)
                let needle = LibraryRoomModel.fold(model.query)
                let entries = all.filter { $0.status == status && (needle.isEmpty || LibraryRoomModel.fold($0.item.title).contains(needle)) }
                if entries.isEmpty {
                    StatusView(symbol: "checklist", title: needle.isEmpty ? "Nothing here" : "No matches", message: nil)
                } else {
                    LibraryEntryGrid(entries: entries.map {
                        LibraryRoomEntry(id: "mal-list:\($0.id)", item: $0.item, origin: .outside, subtitle: $0.caption.nilIfEmpty,
                                         progress: $0.status != "completed" && $0.total > 0 && $0.watched > 0 ? Double($0.watched) / Double($0.total) : nil,
                                         isWatched: $0.status == "completed")
                    }, model: model)
                }
            }
        }
        .task { if case .loaded = rows {} else { await load() } }
    }

    private func load() async {
        rows = .loading
        do { rows = .loaded(try await MALAPI.shared.libraryRows()) }
        catch is CancellationError { rows = .idle }
        catch { rows = .failed(error.localizedDescription) }
    }
}

/// My Library → Letterboxd: the public watchlist and liked films.
struct LetterboxdLibrarySection: View {
    let model: LibraryRoomModel
    @State private var list = Letterboxd.List.watchlist.rawValue
    @State private var films: [String: Loadable<[MediaItem]>] = [:]
    @State private var loadingMore = false
    @State private var ended: Set<String> = []

    private var current: Letterboxd.List { Letterboxd.List(rawValue: list) ?? .watchlist }

    var body: some View {
        VStack(alignment: .leading, spacing: 36) {
            OutsideListChips(options: Letterboxd.List.allCases.map { ($0.rawValue, $0.title) }, selection: $list)
            switch films[list] ?? .idle {
            case .idle, .loading:
                RowSkeleton()
            case .failed(let message):
                StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load Letterboxd", message: message, actionTitle: "Try again") {
                    films[list] = nil
                    Task { await load() }
                }
            case .loaded(let all):
                let needle = LibraryRoomModel.fold(model.query)
                let shown = all.filter { needle.isEmpty || LibraryRoomModel.fold($0.title).contains(needle) }
                if shown.isEmpty {
                    StatusView(symbol: "film", title: needle.isEmpty ? "Nothing here" : "No matches",
                               message: needle.isEmpty ? "Letterboxd shows nothing in this list. It may be empty or private." : nil)
                } else {
                    LibraryEntryGrid(entries: shown.enumerated().map {
                        LibraryRoomEntry(id: "letterboxd:\($0.offset):\($0.element.id)", item: $0.element, origin: .outside, subtitle: $0.element.year.map(String.init))
                    }, model: model)
                    if needle.isEmpty, !ended.contains(list) {
                        Button(loadingMore ? "Loading…" : "Show more") { Task { await more(all) } }
                            .buttonStyle(HarborButtonStyle(.secondary))
                            .disabled(loadingMore)
                            .padding(.horizontal, Metrics.gutter)
                    }
                }
            }
        }
        .task(id: list) { await load() }
    }

    private func load() async {
        let list = current
        if case .loaded = films[list.rawValue] { return }
        films[list.rawValue] = .loading
        do {
            let found = try await Letterboxd.films(list, name: AppSettings.shared[.letterboxdName])
            if found.count < Letterboxd.pageSize { ended.insert(list.rawValue) }
            films[list.rawValue] = .loaded(found)
        } catch {
            films[list.rawValue] = Task.isCancelled ? nil : .failed(error.localizedDescription)
        }
    }

    private func more(_ all: [MediaItem]) async {
        let list = current
        loadingMore = true
        defer { loadingMore = false }
        guard let next = try? await Letterboxd.films(list, name: AppSettings.shared[.letterboxdName], skip: all.count) else { return }
        let known = Set(all.map(\.id))
        let fresh = next.filter { !known.contains($0.id) }
        if fresh.isEmpty || next.count < Letterboxd.pageSize { ended.insert(list.rawValue) }
        films[list.rawValue] = .loaded(all + fresh)
    }
}

private struct OutsideListChips: View {
    let options: [(id: String, title: String)]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                ForEach(options, id: \.id) { option in
                    Chip(title: option.title, selected: option.id == selection) { selection = option.id }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 14)
        }
        .scrollClipDisabled()
        .padding(.vertical, -14)
        .focusSection()
    }
}

struct SettingsLetterboxdRow: View {
    var body: some View {
        let spec = SettingsValueSpec(
            id: "letterboxd", title: "Letterboxd", blurb: "Type your Letterboxd name to see your watchlist and liked films in My Library. Harbor reads your public lists through Stremboxd and never asks for your password.",
            fieldLabel: "Letterboxd name", placeholder: "name", isSecret: false,
            current: { AppSettings.shared[.letterboxdName] },
            save: { AppSettings.shared[.letterboxdName] = Letterboxd.cleaned($0) },
            check: { name in
                do {
                    let found = try await Letterboxd.films(.watchlist, name: Letterboxd.cleaned(name))
                    return .ok(found.isEmpty ? "Connected, but the watchlist is empty or private." : "Found your watchlist.")
                } catch { return .failed("Letterboxd did not answer for that name.") }
            })
        SettingsLinkRow(symbol: "film.stack", title: "Letterboxd name", detail: "Your public watchlist and liked films in My Library", value: spec.rowValue) { spec.route }
    }
}
