import SwiftUI

/// "Watch on" chips for the viewer's region. A known service opens its catalog; anything else hands the
/// JustWatch page to a phone.
struct TitleDetailWatchOnRow: View {
    let title: String
    let providers: [TMDBWatchProvider]
    let present: (DetailSheet) -> Void
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Studio.on ? Studio.headerGap : 18) {
            RowHeader(title: "Watch on", subtitle: "Streaming in \(DetailFormat.country(AppSettings.shared[.region]))")
            ScrollView(.horizontal) {
                LazyHStack(spacing: 18) {
                    ForEach(providers) { provider in
                        let service = StreamingServiceCatalog.service(forProviderID: provider.id)
                        Button {
                            if let service {
                                navigate(.service(service.id))
                            } else if let link = provider.link {
                                present(linkSheet(provider, link))
                            }
                        } label: {
                            HStack(spacing: 14) {
                                RemoteImage(url: provider.logo, maxPixel: 120) { theme.raised }
                                    .frame(width: 44, height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Text(provider.name)
                            }
                        }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .contextMenu {
                            if let link = provider.link {
                                Button { present(linkSheet(provider, link)) } label: { Label("Open on your phone", systemImage: "qrcode") }
                            }
                        }
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .padding(.vertical, -20)
        }
        .focusSection()
    }

    private func linkSheet(_ provider: TMDBWatchProvider, _ link: URL) -> DetailSheet {
        .link(title: "\(title) on \(provider.name)", message: "Scan to see where \(title) is streaming and open it on your phone.", url: link)
    }
}

/// Files on the viewer's Plex, Jellyfin or Emby servers; selecting one plays it directly.
struct TitleDetailServerRow: View {
    let copies: [MediaServerCopy]
    var episode: Episode?
    let onPlay: (MediaServerCopy) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        CardRow(title: "On your servers", subtitle: episode.map { "\($0.code) · \($0.title)" }, items: copies, id: \.id) { copy in
            Button { onPlay(copy) } label: {
                HStack(spacing: 20) {
                    Image(systemName: "server.rack").font(.system(size: Studio.on ? 34 : 40, weight: Studio.on ? .regular : .light))
                        .foregroundStyle(Studio.on ? theme.inkMuted : theme.accent)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(copy.title.nilIfEmpty ?? "Play").font(.harborLabel).fontWeight(Studio.on ? .medium : .semibold).foregroundStyle(theme.ink).lineLimit(1)
                        Text(copy.detail).font(Studio.on ? .studio(20) : .harborTiny).foregroundStyle(theme.inkMuted).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(24)
                .frame(width: 520, height: 140, alignment: .leading)
                .background(theme.surface)
            }
            .buttonStyle(CardButtonStyle(focusScale: 1.05))
        }
    }
}

/// Cast and crew as round portraits. Name-only credits (no TMDB key) still open the Person page, which looks them up.
struct TitleDetailPeopleRow: View {
    let title: String?
    let people: [Credit]
    @Environment(\.navigate) private var navigate

    var body: some View {
        CardRow(title: title, items: people, id: \.id) { credit in
            PersonCard(credit: credit) { navigate(.person(credit.id, name: credit.name)) }
        }
    }

    /// Billing order without repeats, capped for the rail.
    static func unique(_ credits: [Credit], limit: Int = 30) -> [Credit] {
        var seen = Set<Int>()
        return Array(credits.filter { seen.insert($0.id).inserted }.prefix(limit))
    }

    /// Directors, creators and writers with their job as the role line.
    static func crew(of detail: TitleDetail) -> [Credit] {
        func labelled(_ credits: [Credit], _ job: String) -> [Credit] {
            credits.map { Credit(id: $0.id, name: $0.name, role: job, photo: $0.photo) }
        }
        return unique(labelled(detail.directors, "Director") + labelled(detail.creators, "Creator") + labelled(detail.writers, "Writer"), limit: 12)
    }
}

/// Trailers, teasers and featurettes. Each plays in Harbor's player (see `DetailTrailerSheet`).
struct TitleDetailVideosRow: View {
    let videos: [TitleDetail.Trailer]
    let present: (DetailSheet) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        CardRow(title: "Trailers & extras", subtitle: nil, items: videos, id: \.id) { video in
            if Studio.on {
                StudioWideCard(title: video.name, detail: video.type, image: video.thumbnail) { present(.trailer(video)) }
            } else {
                classic(video)
            }
        }
    }

    private func classic(_ video: TitleDetail.Trailer) -> some View {
        let size = Metrics.landscapeSize
        return VStack(alignment: .leading, spacing: 14) {
            Button { present(.trailer(video)) } label: {
                ZStack {
                    RemoteImage(url: video.thumbnail, maxPixel: size.width * 2) { ArtPlaceholder(symbol: "play.rectangle") }
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                    Image(systemName: "qrcode").font(.system(size: 30, weight: .semibold)).foregroundStyle(.white)
                        .padding(12).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12)
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
            VStack(alignment: .leading, spacing: 4) {
                Text(video.name).font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1)
                Text(video.type).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
            }
            .frame(width: size.width, alignment: .leading)
        }
    }
}

/// A rail of artwork that opens the full-screen viewer.
struct TitleDetailGalleryRow: View {
    enum Shape { case wide, tall, logo }
    let title: String
    let urls: [URL]
    let shape: Shape
    let present: (DetailSheet) -> Void
    @Environment(\.theme) private var theme

    private var size: CGSize {
        switch shape {
        case .wide: return Metrics.landscapeSize
        case .tall: return Metrics.posterSize
        case .logo: return CGSize(width: 360, height: 200)
        }
    }

    var body: some View {
        let shown = Array(urls.prefix(40))
        CardRow(title: title, subtitle: "\(shown.count)", items: Array(shown.enumerated()), id: \.offset) { entry in
            Button { present(.gallery(urls: shown, index: entry.offset, fit: shape == .logo)) } label: {
                Group {
                    if shape == .logo {
                        ZStack {
                            theme.surface
                            RemoteImage(url: entry.element, maxPixel: 720, contentMode: .fit) { Color.clear }.padding(28)
                        }
                    } else {
                        RemoteImage(url: entry.element, maxPixel: size.width * 2)
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            .buttonStyle(CardButtonStyle())
        }
    }
}

/// The films of a collection, led by a tile that opens the collection page.
struct TitleDetailCollectionRow: View {
    let collection: TMDBCollection
    let parts: [MediaItem]
    let currentID: String
    @Environment(\.navigate) private var navigate

    private enum Entry: Identifiable {
        case open
        case part(Int, MediaItem)
        var id: String {
            switch self {
            case .open: return "open"
            case .part(let index, let item): return "\(index):\(item.id)"
            }
        }
    }

    var body: some View {
        let entries: [Entry] = [.open] + parts.enumerated().map { .part($0.offset, $0.element) }
        CardRow(title: collection.name, subtitle: "\(parts.count) titles", items: entries, id: \.id) { entry in
            switch entry {
            case .open:
                TileCard(title: "Open collection", subtitle: collection.name, symbol: "square.stack.fill", image: collection.backdrop,
                         size: CGSize(width: 330, height: Metrics.posterSize.height)) {
                    navigate(.collection(collection.id, name: collection.name))
                }
            case .part(_, let item):
                PosterCard(item: item, badge: item.id == currentID ? "This title" : nil, showsTitle: true) { navigate(.detail(item)) }
            }
        }
    }
}

/// The line under the hero that says what a TMDB key would add, or why the page is thin.
struct TitleDetailNoteRow: View {
    let note: DetailNote
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 24) {
            switch note {
            case .needsTMDBKey:
                Image(systemName: "key.fill").font(.system(size: Studio.on ? 26 : 30)).foregroundStyle(Studio.on ? theme.inkMuted : theme.accent)
                Text("Add a TMDB key in Settings to see cast photos, crew, artwork, trailers and recommendations.")
                    .font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(2)
                Button("Open Settings") { navigate(.settings("keys")) }.buttonStyle(HarborButtonStyle(.secondary, compact: true))
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: Studio.on ? 26 : 30)).foregroundStyle(theme.danger)
                Text("Details could not be loaded. \(message)").font(.harborLabel).foregroundStyle(theme.inkMuted).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}
