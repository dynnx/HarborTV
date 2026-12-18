import SwiftUI

enum TraktListRoute {
    @MainActor static func page(_ list: TraktList) -> Route {
        .grid(GridSpec(id: "trakt-list:\(list.id)", title: list.name) { try await TraktService.shared.items(of: list, page: $0) })
    }
}

/// The Trakt lists of My Library: one rail per list.
struct TraktListsSection: View {
    let model: LibraryRoomModel

    var body: some View {
        let needle = LibraryRoomModel.fold(model.query)
        let lists = (TrackerLibrary.shared.traktLists ?? []).filter { needle.isEmpty || LibraryRoomModel.fold($0.name).contains(needle) }
        LazyVStack(alignment: .leading, spacing: Studio.on ? Metrics.rowSpacing : 44) {
            ForEach(lists) { TraktListRail(list: $0, model: model) }
            if lists.isEmpty { StatusView(symbol: "list.star", title: "No matches", message: "None of your Trakt lists has that name.") }
        }
    }
}

private struct TraktListRail: View {
    let list: TraktList
    let model: LibraryRoomModel
    @State private var items: Loadable<[MediaItem]> = .idle
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
            HStack(spacing: 16) {
                Text(list.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1)
                Text([list.count == 1 ? "1 title" : "\(list.count) titles", list.owner.map { "by \($0)" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.harborCaption).foregroundStyle(theme.quietInk).lineLimit(1).padding(.trailing, 12)
                Button { navigate(TraktListRoute.page(list)) } label: { Label("Open", systemImage: "square.grid.2x2") }
                    .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.gutter)
            .focusSection()
            switch items {
            case .idle, .loading: RowSkeleton()
            case .failed(let problem): line("Couldn't load this list. \(problem)")
            case .loaded(let titles):
                if titles.isEmpty { line("No films or shows on this list.") }
                else {
                    CardRow(title: nil, items: model.entries(forTrakt: titles, list: list), id: \.id) { LibraryEntryCard(entry: $0, model: model) }
                }
            }
        }
        .task(id: list) {
            guard items.value == nil else { return }
            items = .loading
            do { items = .loaded(try await TraktService.shared.items(of: list)) } catch { items = .failed(error.localizedDescription) }
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.harborCaption).foregroundStyle(theme.quietInk).padding(.horizontal, Metrics.gutter)
    }
}

extension LibraryRoomModel {
    fileprivate func entries(forTrakt items: [MediaItem], list: TraktList) -> [LibraryRoomEntry] {
        let store = LibraryStore.shared
        _ = store.revision
        return items.map { item in
            let record = store.record(for: item)
            return LibraryRoomEntry(id: "trakt-list:\(list.id):\(item.id)", item: item, origin: .outside, isWatched: record?.isWatchedTitle ?? false,
                                    watchedAt: record?.state.lastWatchedDate)
        }
    }
}
