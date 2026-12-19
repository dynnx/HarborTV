import SwiftUI

/// The My Library room: Continue Watching, the saved library, the viewer's own lists, history and watched titles
/// from the Stremio library, plus Trakt and Simkl lists and one section per media server when those are connected.
struct LibraryRoomView: View {
    @State private var model = LibraryRoomModel()
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    var body: some View {
        let section = model.activeSection
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                if Studio.on {
                    studioHeader
                    StudioTabs(options: model.sections.map { ($0, model.title(for: $0)) },
                               selection: Binding(get: { section }, set: { model.section = $0 }))
                    studioControls(section)
                } else {
                    header
                    sectionChips(section)
                    controls(section)
                }
                content(section)
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .task { model.start() }
        .task(id: section) { await model.load(section) }
        .onReceive(NotificationCenter.default.publisher(for: .harborLibraryChanged)) { _ in model.hydrateDetails() }
        .onReceive(NotificationCenter.default.publisher(for: .harborSourcesChanged)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .harborTrackersChanged)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .harborMediaServersChanged)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .harborProfileChanged)) { _ in reload() }
    }

    private func reload() {
        model.reset()
        let section = model.activeSection
        Task { await model.load(section, force: true) }
    }

    // MARK: Header

    private var header: some View {
        let library = LibraryStore.shared
        let account = StremioAccount.shared
        return HStack(alignment: .bottom, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text("My Library").font(.harborTitle).foregroundStyle(theme.ink)
                HStack(spacing: 12) {
                    if library.isSyncing { ProgressView() }
                    Text(syncLine).font(.harborCaption)
                        .foregroundStyle(library.lastSyncError != nil && account.isSignedIn ? theme.danger : theme.inkMuted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 20)
            if AppGates.visibleRooms.contains(.books) {
                Button { NotificationCenter.default.post(name: .harborOpenRoom, object: RoomID.books.rawValue) } label: { Label("Books", systemImage: RoomID.books.symbol) }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            }
            if account.isSignedIn {
                Button {
                    Task {
                        await library.flush()
                        await library.refresh(force: true)
                    }
                } label: {
                    Label(library.isSyncing ? "Syncing" : "Sync now", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                .disabled(library.isSyncing)
            } else {
                Button { navigate(.settings("account")) } label: { Label("Sign in to Stremio", systemImage: "person.crop.circle") }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var studioHeader: some View {
        let library = LibraryStore.shared
        let account = StremioAccount.shared
        let failed = account.isSignedIn && !library.isSyncing && library.lastSyncError != nil
        return VStack(alignment: .leading, spacing: 10) {
            StudioPageHeader(title: "My Library", subtitle: failed ? countLine : syncLine) {
                if AppGates.visibleRooms.contains(.books) {
                    Button { NotificationCenter.default.post(name: .harborOpenRoom, object: RoomID.books.rawValue) } label: { Label("Books", systemImage: RoomID.books.symbol) }
                        .buttonStyle(.studio(size: .small))
                }
                if account.isSignedIn {
                    if library.isSyncing { ProgressView() }
                    Button {
                        Task {
                            await library.flush()
                            await library.refresh(force: true)
                        }
                    } label: {
                        Label(library.isSyncing ? "Syncing" : "Sync now", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.studio(size: .small))
                    .disabled(library.isSyncing)
                } else {
                    Button { navigate(.settings("account")) } label: { Label("Sign in to Stremio", systemImage: "person.crop.circle") }
                        .buttonStyle(.studio(size: .small))
                }
            }
            if failed {
                Text(syncLine).font(.studio(Studio.metaSize)).foregroundStyle(theme.danger).lineLimit(2).padding(.horizontal, Metrics.gutter)
            }
        }
        .focusSection()
    }

    private var countLine: String {
        let saved = LibraryStore.shared.watchlist.count
        return saved == 1 ? "1 saved title" : "\(saved) saved titles"
    }

    private var syncLine: String {
        let library = LibraryStore.shared
        let account = StremioAccount.shared
        let count = countLine
        guard account.isSignedIn else { return "\(count) · kept on this Apple TV only" }
        if library.isSyncing { return "Syncing with Stremio" }
        if let error = library.lastSyncError { return "Sync failed: \(error)" }
        return "\(count) · synced with \(account.email ?? "your Stremio account")"
    }

    // MARK: Chips and controls

    private func sectionChips(_ current: LibraryRoomSection) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                ForEach(model.sections) { section in
                    Chip(title: model.title(for: section), symbol: section.symbol, selected: section == current) {
                        model.section = section
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 12)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func controls(_ section: LibraryRoomSection) -> some View {
        HStack(spacing: 16) {
            TextField("Search \(model.title(for: section))", text: $model.query)
                .font(.harborLabel)
                .autocorrectionDisabled()
                .frame(width: 520)
            if section.supportsFilter {
                ForEach(LibraryRoomFilter.allCases) { filter in
                    Chip(title: filter.title, selected: model.filter == filter) { model.filter = filter }
                }
            }
            if section.supportsSort {
                Menu { sortChoices } label: {
                    Label(model.sort.title, systemImage: "arrow.up.arrow.down")
                }
                .buttonStyle(ChipButtonStyle())
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private func studioControls(_ section: LibraryRoomSection) -> some View {
        HStack(spacing: 20) {
            if section.supportsFilter {
                StudioSegments(options: LibraryRoomFilter.allCases.map { ($0, $0.title) }, selection: $model.filter)
            }
            if section.supportsSort {
                Menu { sortChoices } label: { StudioMenuLabel(title: model.sort.title, symbol: "arrow.up.arrow.down") }
                    .buttonStyle(.studio(.quiet, size: .small))
            }
            if section.supportsFilter { Spacer(minLength: 0) }
            TextField("Search \(model.title(for: section))", text: $model.query,
                      prompt: Text("Search \(model.title(for: section))").foregroundStyle(theme.inkSubtle))
                .font(.studio(Studio.labelSize))
                .autocorrectionDisabled()
                .frame(width: 420)
            if !section.supportsFilter { Spacer(minLength: 0) }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private var sortChoices: some View {
        ForEach(LibraryRoomSort.allCases) { sort in
            Button {
                model.sort = sort
            } label: {
                if sort == model.sort { Label(sort.title, systemImage: "checkmark") } else { Text(sort.title) }
            }
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ section: LibraryRoomSection) -> some View {
        if case .server(let id) = section {
            if let connection = MediaServerStore.shared.connection(id: id) {
                LibraryServerSection(model: model, connection: connection)
            }
        } else if section == .lists {
            LibraryListsSection(model: model)
        } else if section == .traktLists {
            TraktListsSection(model: model)
        } else if section == .aniList {
            AniListLibrarySection(query: model.query)
        } else if section == .myAnimeList {
            MALLibrarySection(model: model)
        } else if section == .letterboxd {
            LetterboxdLibrarySection(model: model)
        } else if let state = remoteState(section), state.loading {
            RowSkeleton(title: model.title(for: section))
            RowSkeleton().libraryRowGap()
        } else if let failure = remoteState(section)?.failure {
            StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load \(model.title(for: section))", message: failure,
                       actionTitle: "Try again") { Task { await model.load(section, force: true) } }
        } else {
            let entries = model.entries(for: section)
            if entries.isEmpty {
                emptyState(section)
            } else if section.isGroupedByDay {
                LibraryDayRails(entries: entries, model: model)
            } else {
                LibraryEntryGrid(entries: entries, landscape: section.isLandscape, model: model)
            }
            if section == .continueWatching { serverResume }
            if !section.isServer, entries.isEmpty || !isTracker(section) { LibraryConnectFooter() }
        }
    }

    private func isTracker(_ section: LibraryRoomSection) -> Bool {
        switch section {
        case .traktWatchlist, .traktHistory, .traktRecommended, .simklWatchlist, .simklWatching: return true
        default: return false
        }
    }

    private func remoteState(_ section: LibraryRoomSection) -> (loading: Bool, failure: String?)? {
        func state<T>(_ value: Loadable<T>) -> (Bool, String?) {
            switch value {
            case .idle, .loading: return (true, nil)
            case .failed(let message): return (false, message)
            case .loaded: return (false, nil)
            }
        }
        switch section {
        case .traktWatchlist: return state(model.traktWatchlist)
        case .traktHistory: return state(model.traktHistory)
        case .traktRecommended: return state(model.traktRecommended)
        case .simklWatchlist: return state(model.simklWatchlist)
        case .simklWatching: return state(model.simklWatching)
        default: return nil
        }
    }

    /// What is in progress on the media servers, under the Stremio Continue Watching cards.
    @ViewBuilder
    private var serverResume: some View {
        let needle = LibraryRoomModel.fold(model.query)
        let rows = model.serverResume.filter { entry in
            guard MediaServerStore.shared.connection(id: entry.connectionID) != nil else { return false }
            guard model.filter == .all || model.filter.accepts(entry.mediaItem) else { return false }
            return needle.isEmpty || LibraryRoomModel.fold(entry.browseTitle).contains(needle)
        }
        if !rows.isEmpty {
            CardRow(title: "On your servers", subtitle: "Plex, Jellyfin and Emby", items: rows, id: \.id) { entry in
                if let connection = MediaServerStore.shared.connection(id: entry.connectionID) {
                    MediaServerEntryCard(entry: entry, connection: connection, landscape: true)
                }
            }
            .libraryRowGap()
        }
    }

    // MARK: Empty states

    @ViewBuilder
    private func emptyState(_ section: LibraryRoomSection) -> some View {
        let signedIn = StremioAccount.shared.isSignedIn
        let filtered = !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (section.supportsFilter && model.filter != .all)
        if filtered {
            StatusView(symbol: "line.3.horizontal.decrease.circle", title: "No matches",
                       message: "Nothing in \(model.title(for: section)) fits the search or the filter.", actionTitle: "Show everything") {
                model.query = ""
                model.filter = .all
            }
        } else {
            switch section {
            case .continueWatching:
                if model.serverResume.isEmpty {
                    signInState(symbol: "play.circle", title: "Nothing in progress",
                                message: "Titles you start show up here so you can pick them up where you left off.",
                                signedOut: "Sign in to Stremio to bring over what you were watching on your other devices.", signedIn: signedIn)
                }
            case .saved:
                signInState(symbol: "bookmark", title: "Your library is empty",
                            message: "Open any movie or show and choose Add to library to keep it here.",
                            signedOut: "Sign in to Stremio to load the library you already have.", signedIn: signedIn)
            case .history:
                signInState(symbol: "clock.arrow.circlepath", title: "No history yet",
                            message: "Everything you watch is listed here by day.",
                            signedOut: "Sign in to Stremio to see what you watched on your other devices.", signedIn: signedIn)
            case .watched:
                signInState(symbol: "checkmark.circle", title: "Nothing marked watched",
                            message: "Finish a title, or hold the select button on a card and choose Mark watched.",
                            signedOut: "Sign in to Stremio to load your watched titles.", signedIn: signedIn)
            case .traktWatchlist:
                StatusView(symbol: "list.bullet", title: "Your Trakt watchlist is empty",
                           message: "Add titles to your watchlist on trakt.tv or from a title's page and they appear here.")
            case .traktHistory:
                StatusView(symbol: "clock", title: "No plays on Trakt yet",
                           message: "With scrobbling on, what you watch in Pier is recorded to Trakt and listed here.",
                           actionTitle: "Trakt settings") { navigate(.settings("integrations")) }
            case .traktRecommended:
                StatusView(symbol: "sparkles", title: "No picks yet",
                           message: "Trakt recommends titles once you have rated or watched a few.")
            case .simklWatchlist:
                StatusView(symbol: "list.bullet", title: "Your Simkl plan-to-watch list is empty",
                           message: "Add titles to Plan to Watch on simkl.com and they appear here.")
            case .simklWatching:
                StatusView(symbol: "eye", title: "Nothing on your Simkl watching list",
                           message: "Shows you are in the middle of on Simkl are listed here.")
            case .lists, .aniList, .myAnimeList, .letterboxd, .traktLists, .server:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func signInState(symbol: String, title: String, message: String, signedOut: String, signedIn: Bool) -> some View {
        if signedIn {
            StatusView(symbol: symbol, title: title, message: message)
        } else {
            StatusView(symbol: symbol, title: title, message: "\(message) \(signedOut)", actionTitle: "Sign in to Stremio") {
                navigate(.settings("account"))
            }
        }
    }
}
