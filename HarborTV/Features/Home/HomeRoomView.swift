import SwiftUI

/// The Home room: hero, Continue Watching, Top 10 and the catalog rails (or, in Classic Stremio mode, Continue Watching
/// followed by every installed addon catalog).
struct HomeRoomView: View {
    /// Continue Watching is re-pulled this often while Home is on screen, as upstream polls it.
    private static let continueWatchingPoll: Duration = .seconds(30)
    private static let continueWatchingCards = 16

    @State private var model = HomeModel.shared
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    init() {}

    var body: some View {
        let settings = AppSettings.shared
        let sections = model.sections
        let resume = HomeLayout.isHidden(HomeRowID.continueWatching)
            ? [] : Array(WatchingItem.current(LibraryStore.shared.continueWatching).prefix(Self.continueWatchingCards))
        let needsKey = !MetadataService.hasTMDB
        let needsAccount = !StremioAccount.shared.isSignedIn
        let showBanner = (needsKey || needsAccount) && !settings[.homeSetupBannerDismissed]

        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                header
                if showBanner {
                    HomeSetupBanner(needsKey: needsKey, needsAccount: needsAccount)
                }
                if Festive.homeOn {
                    SeasonBanner(season: .christmas)
                } else if Festive.spooktoberOn {
                    SeasonBanner(season: .spooktober)
                }
                if !resume.isEmpty {
                    HomeContinueWatchingRow(items: resume)
                }
                if ParentalGate.allows(room: .manga), !HomeLayout.isHidden(HomeRowID.continueReading) {
                    ContinueReadingRow()
                }
                if ParentalGate.allows(room: .sports), !HomeLayout.isHidden(HomeRowID.sports) {
                    HomeSportsRow()
                }
                if !model.newEpisodes.isEmpty {
                    HomeNewEpisodesRow(episodes: model.newEpisodes)
                }
                if ParentalGate.allows(room: .manga), !HomeLayout.isHidden(HomeRowID.newChapters) {
                    MangaUpdatesRail()
                }
                if Festive.homeOn {
                    SeasonHomeRow(season: .christmas)
                } else if Festive.spooktoberOn {
                    SeasonHomeRow(season: .spooktober)
                }
                ForEach(sections) { section in
                    Group {
                        if let items = section.items {
                            HomeRail(section: section, items: items)
                        } else {
                            RowSkeleton(title: section.title, style: .poster)
                        }
                    }
                    .onAppear { model.request(section.id) }
                }
                if sections.isEmpty, model.hasContent || model.failed {
                    emptyState(hasResume: !resume.isEmpty)
                }
                footer
            }
            .padding(.bottom, 80)
        }
        .ignoresSafeArea(edges: .top)
        .task {
            // Looks for new manga chapters while Harbor is open, after Home has loaded.
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, ParentalGate.allows(room: .manga), !HomeLayout.isHidden(HomeRowID.newChapters) else { return }
            await MangaUpdates.shared.checkIfStale()
        }
        .task {
            model.start()
            while !Task.isCancelled {
                await LibraryStore.shared.refresh()
                await AniListLibrary.shared.refreshIfStale()
                try? await Task.sleep(for: Self.continueWatchingPoll)
            }
        }
    }

    @ViewBuilder
    private var header: some View {
        if model.isClassic {
            RoomTitle(title: "Home", subtitle: "Classic Stremio: your addon catalogs")
                .padding(.top, 70)
        } else if !model.hero.isEmpty {
            HomeHeroView(slides: model.hero)
        } else if !model.hasContent {
            HomeHeroSkeleton()
        } else {
            RoomTitle(title: "Home").padding(.top, 70)
        }
    }

    @ViewBuilder
    private func emptyState(hasResume: Bool) -> some View {
        if model.failed {
            StatusView(symbol: "wifi.exclamationmark", title: "Couldn't load your catalogs",
                       message: "Harbor couldn't reach the catalog servers. Check the connection and try again.",
                       actionTitle: "Try again") { model.retry() }
        } else if model.isClassic, model.specs.isEmpty {
            StatusView(symbol: "puzzlepiece.extension", title: "No addon catalogs yet",
                       message: "Classic mode shows the catalogs of your installed addons. Install an addon with catalogs, or switch back to Harbor's own rows.",
                       actionTitle: "Browse addons") {
                // `.harborOpenRoom`, spelled out because the app shell is not part of this feature's typecheck set.
                NotificationCenter.default.post(name: Notification.Name("harbor.openRoom"), object: RoomID.addons.rawValue)
            }
        } else if !hasResume {
            StatusView(symbol: "eye.slash", title: "Every row is hidden",
                       message: "Bring rows back in Customize Home.")
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button {
                navigate(Route(id: "home-customize") { HomeCustomizeView() })
            } label: {
                Label("Customize Home", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(HarborButtonStyle(.ghost, compact: true))
            Spacer()
        }
        .padding(.top, 20)
        .focusSection()
    }
}
