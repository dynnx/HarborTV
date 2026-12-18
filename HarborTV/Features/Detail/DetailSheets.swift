import SwiftUI

/// The overlays a title or person page can present. One is shown at a time as a full-screen cover.
enum DetailSheet: Identifiable {
    case text(title: String, subtitle: String?, body: String)
    case trailer(TitleDetail.Trailer)
    case link(title: String, message: String, url: URL)
    case episode(Episode)
    case rate(Episode?)
    case facts
    case reviews
    case parentsGuide
    case ratingGrid
    /// The viewer's custom lists, to add the title to or take it out of.
    case lists
    case gallery(urls: [URL], index: Int, fit: Bool)

    var id: String {
        switch self {
        case .text(let title, _, _): return "text:\(title)"
        case .trailer(let trailer): return "trailer:\(trailer.key)"
        case .link(_, _, let url): return "link:\(url.absoluteString)"
        case .episode(let episode): return "episode:\(episode.id)"
        case .rate(let episode): return "rate:\(episode?.id ?? "")"
        case .facts: return "facts"
        case .reviews: return "reviews"
        case .parentsGuide: return "parents"
        case .ratingGrid: return "ratings"
        case .lists: return "lists"
        case .gallery(let urls, let index, _): return "gallery:\(urls.count):\(index)"
        }
    }
}

/// The dimmed backdrop and centered panel shared by the detail overlays.
struct DetailSheetPanel<Content: View>: View {
    var width: CGFloat = 1280
    @ViewBuilder var content: () -> Content
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            ZStack {
                Studio.scrim.ignoresSafeArea()
                content()
                    .environment(\.studioGrouped, true)
                    .padding(52)
                    .frame(width: width, alignment: .leading)
                    .studioPanel()
            }
        } else {
            ZStack {
                theme.canvas.opacity(0.9).ignoresSafeArea()
                content()
                    .padding(56)
                    .frame(width: width, alignment: .leading)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(theme.edgeSoft, lineWidth: 1))
            }
        }
    }
}

/// The top of an overlay that is about a title: its name and what the overlay shows.
struct DetailSheetHeader: View {
    let title: String
    let about: String
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.studioTitle(38)).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                Text(about).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(about.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                Text(title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
            }
        }
    }
}

/// Long text (synopsis, biography). Paragraphs take focus one by one so the remote can scroll through them.
struct DetailTextSheet: View {
    let title: String
    var subtitle: String? = nil
    let text: String
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Int?

    /// Paragraphs, with very long ones broken at sentence ends so each block fits on screen.
    private var blocks: [String] {
        var out: [String] = []
        for paragraph in text.components(separatedBy: .newlines) {
            let trimmed = paragraph.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            var current = ""
            trimmed.enumerateSubstrings(in: trimmed.startIndex..., options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
                let sentence = String(trimmed[range])
                if current.count + sentence.count > 520, !current.isEmpty {
                    out.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                }
                current += sentence
            }
            if !current.isEmpty { out.append(current.trimmingCharacters(in: .whitespaces)) }
        }
        return out
    }

    var body: some View {
        let blocks = blocks
        DetailSheetPanel(width: 1360) {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
                    if let subtitle { Text(subtitle).font(.harborLabel).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle) }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                            Button {} label: {
                                Text(block).font(.harborBody).lineSpacing(6).multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(DetailParagraphStyle())
                            .focused($focused, equals: index)
                        }
                    }
                    .padding(.vertical, 8)
                }
                .frame(maxHeight: 640)
                Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary))
            }
        }
        .defaultFocus($focused, 0)
    }
}

/// A block of reading text: brighter when focused, no chrome.
struct DetailParagraphStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { DetailParagraphBody(configuration: configuration) }
}

private struct DetailParagraphBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        configuration.label
            .foregroundStyle(focused ? theme.ink : theme.inkMuted)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(focused ? (Studio.on ? theme.raised : theme.elevated.opacity(0.7)) : .clear, in: RoundedRectangle(cornerRadius: Studio.on ? Studio.cardRadius : 16, style: .continuous))
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// A trailer or extra: plays in Harbor's player straight away, with a phone hand-off (QR code) when YouTube won't give
/// Harbor a playable link.
struct DetailTrailerSheet: View {
    let trailer: TitleDetail.Trailer
    let titleName: String
    @State private var failed = false
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var closeFocused: Bool

    var body: some View {
        DetailSheetPanel(width: 1400) {
            HStack(alignment: .center, spacing: 56) {
                VStack(alignment: .leading, spacing: 22) {
                    RemoteImage(url: trailer.thumbnail, maxPixel: 1280) { ArtPlaceholder(symbol: "play.rectangle") }
                        .frame(width: 720, height: 405)
                        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        if Studio.on {
                            Text("\(trailer.type) · \(titleName)").font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted).lineLimit(1)
                        } else {
                            Text("\(trailer.type.uppercased()) · \(titleName.uppercased())").font(.harborTiny).tracking(2).foregroundStyle(theme.accent).lineLimit(1)
                        }
                        Text(trailer.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(2)
                    }
                    Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary)).focused($closeFocused)
                }
                VStack(spacing: 22) {
                    if failed {
                        if let url = trailer.watchURL { QRCodeView(string: url.absoluteString, size: 340) }
                        Text("Scan to watch on your phone").font(.harborLabel).foregroundStyle(theme.ink)
                        Text("YouTube didn't let Harbor play this video here.")
                            .font(.harborCaption).foregroundStyle(theme.inkMuted).multilineTextAlignment(.center).frame(maxWidth: 400)
                    } else {
                        ProgressView().scaleEffect(1.6)
                        Text("Loading the \(trailer.type.lowercased())…").font(.harborLabel).foregroundStyle(theme.ink)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .defaultFocus($closeFocused, true)
        .task {
            do {
                try await PlayActions.playYouTube(trailer.key, title: trailer.name, subtitle: titleName)
                dismiss()
            } catch {
                failed = true
            }
        }
    }
}

/// A web link handed to a phone as a QR code ("Watch on" providers, home pages).
struct DetailLinkSheet: View {
    let title: String
    let message: String
    let url: URL
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var closeFocused: Bool

    var body: some View {
        DetailSheetPanel(width: 1100) {
            HStack(alignment: .center, spacing: 56) {
                QRCodeView(string: url.absoluteString, size: 320)
                VStack(alignment: .leading, spacing: 18) {
                    Text(title).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.6)
                    Text(message).font(.harborBody).foregroundStyle(theme.inkMuted).lineSpacing(4)
                    Text(url.host ?? url.absoluteString).font(.harborCaption).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle).lineLimit(1)
                    Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary)).focused($closeFocused).padding(.top, 10)
                }
                Spacer(minLength: 0)
            }
        }
        .defaultFocus($closeFocused, true)
    }
}

/// Every fact about a title in two columns.
struct DetailFactsSheet: View {
    let title: String
    let rows: [DetailFactRow]
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var closeFocused: Bool

    var body: some View {
        DetailSheetPanel(width: 1500) {
            VStack(alignment: .leading, spacing: 30) {
                DetailSheetHeader(title: title, about: "Details")
                if Studio.on {
                    let half = (rows.count + 1) / 2
                    HStack(alignment: .top, spacing: 64) {
                        DetailFactColumn(rows: Array(rows.prefix(half)), lines: 2)
                        DetailFactColumn(rows: Array(rows.dropFirst(half)), lines: 2)
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 48, alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                              alignment: .leading, spacing: 22) {
                        ForEach(rows) { row in
                            LabeledFact(label: row.label, value: row.value).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary)).focused($closeFocused)
            }
        }
        .defaultFocus($closeFocused, true)
    }
}

/// Upstream's "Rate this" dialog, writing the score to the viewer's Trakt account.
struct DetailRateSheet: View {
    let item: MediaItem
    var episode: Episode? = nil
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var score: Int?
    @State private var loaded = false
    @State private var busy = false
    @State private var failure: String?
    @FocusState private var focused: Int?

    private var subtitle: String {
        episode.map { "\(item.title) · \($0.code) · \($0.title)" } ?? item.title
    }

    var body: some View {
        DetailSheetPanel(width: 1240) {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rate this").font(.harborTitle).foregroundStyle(theme.ink)
                    Text(subtitle).font(.harborLabel).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle).lineLimit(1)
                }
                HStack(spacing: 18) {
                    ForEach(1...10, id: \.self) { value in
                        Button { Task { await rate(value) } } label: {
                            Text("\(value)").font(Studio.on ? .studio(Studio.bodySize, .semibold) : .harborRowTitle).monospacedDigit().frame(width: 40)
                        }
                        .buttonStyle(ChipButtonStyle(selected: score == value))
                        .focused($focused, equals: value)
                        .disabled(busy)
                    }
                }
                .focusSection()
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").font(.harborLabel).foregroundStyle(theme.danger)
                } else {
                    Text(score.map { "Your rating on Trakt: \($0)/10" } ?? (loaded ? "Pick a score. It is saved to your Trakt account." : "Checking your Trakt rating…"))
                        .font(.harborCaption).foregroundStyle(theme.inkMuted)
                }
                HStack(spacing: 16) {
                    Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary))
                    if score != nil {
                        Button("Remove rating") { Task { await remove() } }.buttonStyle(HarborButtonStyle(.ghost)).disabled(busy)
                    }
                }
                .focusSection()
            }
        }
        // Upstream seeds focus on the existing score, or on 8.
        .defaultFocus($focused, 8)
        .task {
            score = await DetailTraktRatings.rating(for: item, episode: episode)
            loaded = true
            if let score { focused = score }
        }
    }

    private func rate(_ value: Int) async {
        busy = true
        failure = nil
        let ok = await DetailTraktRatings.rate(item, episode: episode, rating: value)
        busy = false
        if ok {
            score = value
            dismiss()
        } else {
            failure = "Trakt did not accept the rating. Try again in a moment."
        }
    }

    private func remove() async {
        busy = true
        failure = nil
        let ok = await DetailTraktRatings.remove(item, episode: episode)
        busy = false
        if ok {
            score = nil
            dismiss()
        } else {
            failure = "Trakt did not remove the rating. Try again in a moment."
        }
    }
}

/// Full-screen artwork viewer; left and right step through the set.
struct DetailGalleryViewer: View {
    let urls: [URL]
    let fit: Bool
    @State private var index: Int
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    init(urls: [URL], index: Int, fit: Bool) {
        self.urls = urls
        self.fit = fit
        _index = State(initialValue: min(max(0, index), max(0, urls.count - 1)))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            if urls.indices.contains(index) {
                RemoteImage(url: urls[index], maxPixel: 1920, contentMode: .fit) { ProgressView() }
                    .id(urls[index])
                    .padding(fit ? 160 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
            HStack(spacing: 18) {
                Image(systemName: "chevron.left").opacity(index > 0 ? 1 : 0.25)
                Text("\(index + 1) of \(urls.count)").monospacedDigit()
                Image(systemName: "chevron.right").opacity(index < urls.count - 1 ? 1 : 0.25)
            }
            .font(.harborLabel)
            .foregroundStyle(.white)
            .padding(.horizontal, 26).padding(.vertical, 12)
            .background(Studio.on ? Studio.onArt : .black.opacity(0.6), in: Capsule())
            .padding(.bottom, 50)
        }
        .focusable()
        .focused($focused)
        .onMoveCommand { direction in
            switch direction {
            case .left: step(-1)
            case .right: step(1)
            default: break
            }
        }
        .defaultFocus($focused, true)
        .onChange(of: index) { _, now in
            // Warm the neighbours so stepping feels immediate.
            let next = [now + 1, now - 1].filter { urls.indices.contains($0) }.map { urls[$0] }
            ImageLoader.shared.prefetch(next, maxPixel: 1920)
        }
    }

    private func step(_ delta: Int) {
        let next = index + delta
        guard urls.indices.contains(next) else { return }
        if AppSettings.shared[.reduceMotion] { index = next } else { withAnimation(.easeInOut(duration: 0.25)) { index = next } }
    }
}
