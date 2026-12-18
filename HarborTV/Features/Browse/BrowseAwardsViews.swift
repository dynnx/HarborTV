import SwiftUI

enum BrowseAwards {
    /// Upstream's shelf order for the award bodies.
    static let order: [AwardType] = [.oscar, .goldenGlobe, .bafta, .emmy, .sag, .criticsChoice, .baftaTv, .annie, .spirit, .saturn,
                                     .cannes, .venice, .berlin, .cesar, .goya, .blueDragon, .baeksang, .bifa]

    /// The award bodies that have history on record, in shelf order.
    static func availableBodies() async -> [AwardInfo] {
        var out: [AwardInfo] = []
        for type in order {
            if let years = try? await AwardsService.years(type), !years.isEmpty { out.append(AwardCatalog.info(type)) }
        }
        return out
    }
}

/// Every award body on one screen.
struct BrowseAwardsHubView: View {
    @State private var bodies: Loadable<[AwardInfo]> = .idle
    @Environment(\.navigate) private var navigate

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                RoomTitle(title: "Awards", subtitle: "Every winner on record, by year and category.")
                switch bodies {
                case .idle, .loading:
                    if Studio.on { BrowseTileSkeletons() } else { LoadingView(caption: "Loading award history").frame(height: 500) }
                case .failed(let message):
                    StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load the awards", message: message, actionTitle: "Try again") {
                        Task { await load() }
                    }
                case .loaded(let bodies):
                    let columns = [GridItem(.adaptive(minimum: 400, maximum: 400), spacing: Metrics.cardSpacing, alignment: .top)]
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 44) {
                        ForEach(bodies) { info in
                            TileCard(title: info.title, subtitle: Studio.on && info.tagline.contains("since") ? info.tagline : "\(info.tagline) · since \(info.founded)", symbol: "trophy.fill",
                                     size: CGSize(width: 400, height: 225)) { navigate(BrowseRoutes.award(info.type)) }
                        }
                    }
                    .padding(.horizontal, Metrics.gutter)
                    .focusSection()
                }
            }
            .padding(.top, 60)
            .padding(.bottom, 80)
        }
        .task { if bodies.value == nil { await load() } }
    }

    private func load() async {
        bodies = .loading
        let found = await BrowseAwards.availableBodies()
        bodies = found.isEmpty ? .failed("The award history could not be downloaded. Check the connection and try again.") : .loaded(found)
    }
}

/// One award body: its ceremony years, and for the chosen year every category with its winners and nominees.
struct BrowseAwardPageView: View {
    let type: AwardType
    @State private var history: Loadable<[AwardYearResult]> = .idle
    @State private var year: Int?
    @State private var focused = FocusedTitle()
    @Environment(\.theme) private var theme

    private var info: AwardInfo { AwardCatalog.info(type) }

    var body: some View {
        VStack(spacing: 0) {
            BrowsePageHeader(focused: focused, fallback: fallback, eyebrow: "\(info.shorthand) · since \(info.founded)", title: info.title,
                             subtitle: info.description)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                    switch history {
                    case .idle, .loading:
                        RowSkeleton()
                        RowSkeleton()
                    case .failed(let message):
                        StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load \(info.title)", message: message, actionTitle: "Try again") {
                            Task { await load() }
                        }
                    case .loaded(let results):
                        yearBar(results)
                        ForEach(results.filter { $0.year == year }) { result in
                            BrowseAwardCategoryRow(result: result) { focused.set($0) }
                        }
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 120)
            }
        }
        .ignoresSafeArea(edges: .top)
        .task { if history.value == nil { await load() } }
    }

    private var fallback: MediaItem? {
        history.value?.first { $0.year == year && $0.winners.contains { $0.item != nil } }?.winners.compactMap(\.item).first
    }

    private func yearBar(_ results: [AwardYearResult]) -> some View {
        let years = Array(Set(results.map(\.year))).sorted(by: >)
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 14) {
                ForEach(years, id: \.self) { value in
                    Chip(title: String(value), selected: value == year) {
                        focused.setImmediately(nil)
                        year = value
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.vertical, 16)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func load() async {
        history = .loading
        do {
            let results = try await AwardsService.history(type)
            guard !results.isEmpty else {
                history = .failed("There is no history on record for this award.")
                return
            }
            year = year ?? results.map(\.year).max()
            history = .loaded(results)
        } catch {
            history = .failed(error.localizedDescription)
        }
    }
}

/// One category of one ceremony: the winner first, then the nominees.
struct BrowseAwardCategoryRow: View {
    let result: AwardYearResult
    let onFocus: (MediaItem) -> Void
    @Environment(\.theme) private var theme

    private struct Entry: Identifiable {
        let nominee: AwardNominee
        let item: MediaItem
        var id: String { "\(item.id)-\(nominee.recipients.joined(separator: ","))-\(nominee.won)" }
    }

    var body: some View {
        let all = result.winners + result.nominees
        let entries = all.compactMap { nominee in nominee.item.map { Entry(nominee: nominee, item: $0) } }
        let textOnly = all.filter { $0.item == nil }
        if entries.isEmpty {
            VStack(alignment: .leading, spacing: Studio.on ? 14 : 10) {
                RowHeader(title: result.category.name)
                Text(names(textOnly)).font(.harborBody).foregroundStyle(theme.inkMuted).padding(.horizontal, Metrics.gutter)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                CardRow(title: result.category.name, subtitle: textOnly.isEmpty ? nil : "Also: \(names(textOnly))", items: entries, id: \.id) { entry in
                    BrowseTitleCard(item: entry.item, subtitle: caption(entry.nominee), badge: entry.nominee.won ? "Winner" : nil,
                                    showsTitle: true, onFocus: onFocus)
                }
            }
        }
    }

    /// The people honoured, when the award went to someone rather than to the title itself.
    private func caption(_ nominee: AwardNominee) -> String? {
        let people = nominee.recipients.filter { $0 != nominee.item?.title }
        return people.isEmpty ? nil : people.prefix(2).joined(separator: ", ")
    }

    private func names(_ nominees: [AwardNominee]) -> String {
        nominees.prefix(8).map { nominee in
            let who = nominee.recipients.first { $0 != nominee.title }
            return (nominee.won ? "★ " : "") + (who.map { "\($0) (\(nominee.title))" } ?? nominee.title)
        }
        .joined(separator: " · ")
    }
}
