import SwiftUI

extension Route {
    static func liveGuideMatch(_ channel: IPTVChannel) -> Route {
        Route(id: "live-guide-match:\(channel.id)") { LiveGuideMatchView(channel: channel) }
    }
}

/// Picks the guide entry of a channel whose listings are missing or wrong.
struct LiveGuideMatchView: View {
    let channel: IPTVChannel

    @State private var guide = IPTVEPGStore.shared
    @State private var store = IPTVStore.shared
    @State private var query = ""
    @State private var directory: [IPTVGuideChannel] = []
    @State private var results: [IPTVGuideChannel] = []
    @State private var loaded = false
    @Environment(\.theme) private var theme

    private var picked: String? { guide.matches[channel.id] }
    private var loading: Bool { guide.isLoading(channel.playlistID) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                header
                if directory.isEmpty {
                    if loading || !loaded {
                        if Studio.on {
                            LiveRowsSkeleton(caption: "Loading the guide's channels")
                        } else {
                            LoadingView(caption: "Loading the guide's channels").frame(maxWidth: .infinity).padding(.top, 60)
                        }
                    } else {
                        StatusView(symbol: "calendar.badge.exclamationmark", title: "No guide to choose from",
                                   message: guide.errors[channel.playlistID] ?? "This playlist has no guide with a list of channels. Add a guide address in Sources.",
                                   actionTitle: "Try again") { store.reloadGuide(of: channel.playlistID) }
                    }
                } else {
                    TextField("Search the guide", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(maxWidth: 900)
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(results) { row($0) }
                        if results.isEmpty {
                            Text("Nothing in the guide matches. Try one word of the channel's name.").font(.harborLabel).foregroundStyle(theme.inkMuted)
                        }
                    }
                    .focusSection()
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 50)
            .padding(.bottom, 100)
        }
        .onAppear {
            store.start()
            if query.isEmpty { query = channel.name }
        }
        .task(id: loading) { await load() }
        .task(id: "\(query)|\(directory.count)") {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let directory = self.directory, query = self.query
            let found = await Task.detached(priority: .userInitiated) { IPTVGuideDirectory.search(query, in: directory) }.value
            if !Task.isCancelled { results = found }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 36) {
            LiveLogoTile(channel: channel, padding: 24)
                .frame(width: 280, height: 158)
                .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
            VStack(alignment: .leading, spacing: 12) {
                Text("Guide for \(channel.name)").font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2)
                Text("Pick the guide entry with this channel's programmes.").font(.harborBody).foregroundStyle(theme.inkMuted)
                Label(state, systemImage: picked == nil ? "wand.and.stars" : "hand.point.up.left.fill").font(.harborLabel).foregroundStyle(Studio.on ? theme.ink : theme.accent)
                if let now = guide.now(for: channel) {
                    Text("On now: \(now.title)").font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1)
                }
                if picked != nil {
                    Button {
                        guide.setMatch(nil, for: channel)
                    } label: {
                        Label("Use the automatic match", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    .padding(.top, 4)
                }
            }
        }
        .focusSection()
    }

    private var state: String {
        if let picked { return loading ? "You picked \(name(picked)). Loading its programmes." : "You picked \(name(picked))." }
        if let automatic = guide.automaticMatch(for: channel) { return "Harbor found \(name(automatic))." }
        return "No guide entry found yet."
    }

    private func name(_ id: String) -> String { directory.first { $0.id == id }?.title ?? id }

    private func row(_ entry: IPTVGuideChannel) -> some View {
        let current = picked ?? guide.automaticMatch(for: channel)
        return Button {
            if guide.setMatch(entry.id, for: channel) { store.reloadGuide(of: channel.playlistID) }
        } label: {
            ListRowLabel(title: entry.title,
                         detail: entry.sample?.nilIfEmpty.map { "On now: \($0)" } ?? (entry.name == nil ? nil : entry.id),
                         value: entry.id == picked ? "Your pick" : nil, checked: entry.id == current)
        }
        .buttonStyle(ListRowButtonStyle(selected: entry.id == current))
    }

    private func load() async {
        let id = channel.playlistID
        let list = await Task.detached(priority: .userInitiated) { IPTVGuideDirectory.load(id) }.value
        guard !Task.isCancelled else { return }
        directory = list
        // A guide saved before Harbor kept this list: load it once more.
        if list.isEmpty, !loaded, !loading { store.reloadGuide(of: id) }
        loaded = true
    }
}
