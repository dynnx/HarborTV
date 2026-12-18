import SwiftUI

/// A channel with its videos, or a playlist.
struct VideoSiteListView: View {
    let site: String
    let item: ForeignSiteItem
    @State private var about: ForeignSiteItem?
    @State private var feed = VideoSiteFeed()
    @State private var attempt = 0

    var body: some View {
        let shown = about ?? item
        if let held = VideoSites.site(site) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 40) {
                    BookHeader(title: shown.name, subtitle: shown.kind == .playlist ? "Playlist on \(held.name)" : "Channel on \(held.name)", facts: shown.facts, about: shown.about?.nilIfEmpty,
                               cover: shown.picture ?? item.picture, symbol: shown.kind == .playlist ? "list.and.film" : "person.fill",
                               coverSize: shown.kind == .playlist ? CGSize(width: 400, height: 225) : CGSize(width: 240, height: 240)) { EmptyView() }
                    VideoSiteFeedView(site: held, feed: feed, empty: "There are no videos here.") { attempt += 1 }
                }
                .padding(.top, 60)
                .padding(.bottom, 80)
            }
            .task(id: attempt) {
                let runner = VideoSites.runner(held), url = item.url, isList = item.kind == .playlist
                if !isList, about == nil { about = try? await runner.channel(url) }
                await feed.load("\(attempt)") { try await isList ? runner.playlist(url) : runner.channelVideos(url) }
            }
        }
    }
}

/// One video: playing it, its quality, who made it, and more like it.
struct VideoSiteVideoView: View {
    let site: String
    let item: ForeignSiteItem
    @State private var video: ForeignSiteVideo?
    @State private var loadedAt = Date.distantPast
    @State private var problem: String?
    @State private var quality: String?
    @State private var related = VideoSiteFeed()
    @State private var showsRelated = false
    @State private var attempt = 0
    @State private var state = BookOpening()
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let shown = video?.item ?? item
        if let held = VideoSites.site(site) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 44) {
                    BookHeader(title: shown.name, subtitle: shown.person?.name, facts: facts(shown, held), about: shown.about?.nilIfEmpty, cover: shown.picture ?? item.picture,
                               symbol: "play.rectangle", coverSize: CGSize(width: 640, height: 360)) { actions(shown, held) }
                    if showsRelated {
                        VStack(alignment: .leading, spacing: 18) {
                            RowHeader(title: "More like this")
                            VideoSiteFeedView(site: held, feed: related, empty: "Nothing more to show.") { Task { await loadRelated(held, again: true) } }
                        }
                    }
                }
                .padding(.top, 60)
                .padding(.bottom, 80)
            }
            .opening(state)
            .task(id: attempt) {
                guard video == nil else { return }
                problem = nil
                do { try await load(held) } catch { if !Task.isCancelled { problem = error.localizedDescription } }
                if !Task.isCancelled { await loadRelated(held) }
            }
        }
    }

    private func facts(_ shown: ForeignSiteItem, _ held: ForeignSite) -> [String] {
        [held.name] + (shown.person == nil ? shown.facts : Array(shown.facts.dropFirst())) + [shown.isLive ? "Live now" : shown.duration.map { DetailFormat.clock($0) },
            video?.likes.flatMap { $0 > 0 ? LiveFormat.count($0, "like") : nil }].compactMap { $0 }
    }

    @ViewBuilder private func actions(_ shown: ForeignSiteItem, _ held: ForeignSite) -> some View {
        if let problem = problem ?? video?.problem { Text(problem).font(.harborBody).foregroundStyle(theme.inkMuted) }
        HStack(spacing: 20) {
            if let choice = video?.choices.first(where: { $0.label == quality }) ?? video?.choices.first {
                Button { state.run { try await play(held) } } label: {
                    Label(choice.isLive ? "Watch live" : choice.isSound ? "Listen" : "Play", systemImage: "play.fill")
                }
                .buttonStyle(HarborButtonStyle(.primary))
                if let choices = video?.choices, choices.count > 1 {
                    Menu {
                        ForEach(choices) { one in
                            Button { quality = one.label } label: { if one == choice { Label(one.label, systemImage: "checkmark") } else { Text(one.label) } }
                        }
                    } label: { Label("Quality: \(choice.label)", systemImage: "slider.horizontal.3") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                }
            } else if problem != nil || video != nil {
                Button("Try again") { video = nil; attempt += 1 }.buttonStyle(HarborButtonStyle(.primary))
            } else {
                // Holds the focus while the page loads.
                Button {} label: { HStack(spacing: 14) { ProgressView(); Text("Loading") } }.buttonStyle(HarborButtonStyle(.secondary))
            }
            if let person = shown.person, let channel = person.channel {
                Button { navigate(.videoSiteChannel(site, channel)) } label: { Label(person.name, systemImage: "person.crop.circle") }.buttonStyle(HarborButtonStyle(.secondary))
            }
        }
        .focusSection()
    }

    private func load(_ held: ForeignSite) async throws {
        let found = try await VideoSites.runner(held).video(item.url)
        guard !Task.isCancelled else { return }
        (video, loadedAt, problem) = (found, Date(), nil)
    }

    private func loadRelated(_ held: ForeignSite, again: Bool = false) async {
        let runner = VideoSites.runner(held)
        guard (try? await runner.abilities())?.related == true, !Task.isCancelled else { return }
        showsRelated = true
        await related.load(again ? "\(Date())" : "") { try await runner.related(item.url) }
    }

    private func play(_ held: ForeignSite) async throws {
        // A site's addresses stop working after a while.
        if Date().timeIntervalSince(loadedAt) > 300 { try await load(held) }
        guard let video, let choice = video.choices.first(where: { $0.label == quality }) ?? video.choices.first else { throw ForeignError(message: video?.problem ?? "The site gave no video to play here.") }
        PlayerPresenter.shared.play(PlaybackRequest(
            kind: choice.isLive ? .live : .video, url: choice.url, audioURL: choice.sound, artwork: video.item.picture.flatMap { URL(string: $0) }, headers: choice.headers,
            title: video.item.name, subtitle: video.item.person?.name, externalSubtitles: choice.isLive ? [] : await subtitles(video, held),
            sourceLabel: "\(held.name) · \(choice.label)"))
    }

    /// Most sites give addresses for their subtitles. The rest are asked for now, as the player can't.
    private func subtitles(_ video: ForeignSiteVideo, _ held: ForeignSite) async -> [SubtitleOffer] {
        let runner = VideoSites.runner(held)
        var offers: [SubtitleOffer] = [], inside: [ForeignSiteSubtitle] = []
        for s in video.subtitles {
            guard let url = s.url else { inside.append(s); continue }
            if let host = URL(string: url)?.host, url.hasPrefix("http"), ForeignWeb.isPublic(host: host) { offers.append(SubtitleOffer(id: "site-\(s.id)", url: url, lang: s.language, label: s.name)) }
        }
        guard !inside.isEmpty else { return offers }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("video-site-subtitles")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The viewer's languages first: a site can have a hundred.
        let wanted = Set(AppSettings.shared[.subtitleLanguages].map(PlayerLanguage.normalize))
        let first = inside.filter { wanted.contains(PlayerLanguage.normalize($0.language)) } + inside.filter { !wanted.contains(PlayerLanguage.normalize($0.language)) }
        for s in first.prefix(8) {
            guard let text = try? await runner.subtitle(s.id, of: video), !text.isEmpty else { continue }
            let file = folder.appendingPathComponent("\(s.id).\(s.fileType)")
            if (try? Data(text.utf8).write(to: file)) != nil { offers.append(SubtitleOffer(id: "site-\(s.id)", url: file.path, lang: s.language, label: s.name)) }
        }
        return offers
    }
}
