import SwiftUI
import Observation

@MainActor
@Observable
final class DiscoveryQueueModel {
    private(set) var deck: [BrowseQueuePool.Entry] = []
    private(set) var index = 0
    private(set) var isLoading = true
    private(set) var isExtending = false
    /// "Skipped", "Added to watchlist": shown briefly after a remote press.
    private(set) var notice: String?
    @ObservationIgnored private var extendPage = 1
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    var current: BrowseQueuePool.Entry? { index < deck.count ? deck[index] : nil }
    var next: BrowseQueuePool.Entry? { index + 1 < deck.count ? deck[index + 1] : nil }
    var remaining: Int { max(0, deck.count - index - 1) }

    func load() async {
        guard deck.isEmpty else { return }
        isLoading = true
        deck = BrowseQueuePool.playable(await BrowseQueuePool.build())
        index = 0
        isLoading = false
    }

    /// Left: not now. The card stays away for two weeks.
    func skip() {
        guard let current else { return }
        BrowseQueuePool.snooze(current.item)
        flash("Skipped")
        advance()
    }

    /// Right: save it and move on.
    func addToWatchlist() {
        guard let current else { return }
        BrowseLibraryActions.addToLibrary(current.item)
        flash("Added to watchlist")
        advance()
    }

    private func advance() {
        withAnimation(browseMotion(0.3)) { index += 1 }
        if remaining < 6 { Task { await extend() } }
    }

    private func extend() async {
        guard !isExtending, BrowseTMDB.hasKey else { return }
        isExtending = true
        extendPage += 1
        let known = Set(deck.map(\.id))
        let more = BrowseQueuePool.playable(await BrowseQueuePool.extend(page: extendPage)).filter { !known.contains($0.id) }
        deck.append(contentsOf: more)
        isExtending = false
    }

    private func flash(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { notice = nil }
        }
    }
}

/// The Discovery Queue: one title at a time, full screen. Left skips, right saves to the watchlist,
/// select opens the detail page and play/pause goes straight to playback.
struct DiscoveryQueueView: View {
    @State private var model = DiscoveryQueueModel()
    @FocusState private var cardFocused: Bool
    @Environment(\.theme) private var theme
    @Environment(\.navigate) private var navigate

    init() {}

    var body: some View {
        ZStack {
            if let entry = model.current {
                card(entry)
            } else if model.isLoading || model.isExtending {
                LoadingView(caption: "Shuffling the deck")
            } else {
                StatusView(symbol: "checkmark.seal", title: "You're all caught up",
                           message: BrowseTMDB.hasKey
                               ? "Nothing new to suggest right now. Skipped titles come back after two weeks."
                               : "That was every pick Cinemeta has. Add a TMDB key for an endless queue.",
                           actionTitle: BrowseTMDB.hasKey ? nil : "Add a TMDB key") { navigate(.settings("keys")) }
            }
        }
        .ignoresSafeArea()
        .task {
            await model.load()
            cardFocused = true
        }
    }

    private func card(_ entry: BrowseQueuePool.Entry) -> some View {
        ZStack(alignment: .bottomLeading) {
            HeroBackdrop(url: entry.item.backdrop ?? entry.item.poster, height: 1080)
            VStack(alignment: .leading, spacing: 34) {
                HeroInfo(item: entry.item, eyebrow: entry.tag, overviewLines: 4).id(entry.id).transition(.opacity)
                // The whole card is one focus target: the remote's directions are the queue's actions.
                Button { navigate(.detail(entry.item)) } label: { Label("Details", systemImage: "info.circle") }
                    .buttonStyle(HarborButtonStyle(.primary))
                    .focused($cardFocused)
                    .onMoveCommand { direction in
                        switch direction {
                        case .left: model.skip()
                        case .right: model.addToWatchlist()
                        default: break
                        }
                    }
                    .onPlayPauseCommand { BrowsePlayAction.play(entry.item, navigate: navigate) }
                    .contextMenu { BrowseTitleMenu(item: entry.item) { navigate(.detail(entry.item)) } }
                HStack(spacing: 36) {
                    hint("arrow.left", "Skip")
                    hint("arrow.right", "Add to watchlist")
                    hint("playpause.fill", "Play")
                    if let next = model.next {
                        Text("Next: \(next.item.title)").font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter + (Studio.on ? Metrics.roomInset : 0))
            .padding(.bottom, 90)
            if let notice = model.notice {
                Text(notice)
                    .font(.harborLabel).foregroundStyle(Studio.on ? .white : theme.onAccent)
                    .padding(.horizontal, 28).padding(.vertical, 14)
                    .background(Studio.on ? Studio.onArt : theme.accent, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 90).padding(.trailing, Metrics.gutter)
                    .transition(.opacity)
            }
        }
        .animation(browseMotion(0.25), value: model.notice)
    }

    private func hint(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 20, weight: Studio.on ? .medium : .bold)).foregroundStyle(theme.ink)
                .frame(width: 44, height: 44).background(Studio.on ? theme.elevated : theme.raised.opacity(0.85), in: Circle())
            Text(text).font(.harborCaption).foregroundStyle(theme.inkMuted)
        }
    }
}
