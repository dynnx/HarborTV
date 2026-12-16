import SwiftUI

/// Connects the features to the app's seams at launch: rooms, shared destinations, gates and player hooks.
@MainActor
enum AppWiring {
    static func install() {
        rooms()
        destinations()
        gates()
        playback()
    }

    private static func rooms() {
        RoomRegistry.register(.search) { SearchRoomView() }
        RoomRegistry.register(.home) { HomeRoomView() }
        RoomRegistry.register(.discover) { DiscoverRoomView() }
        RoomRegistry.register(.movies) { MoviesRoomView() }
        RoomRegistry.register(.shows) { ShowsRoomView() }
        RoomRegistry.register(.collections) { CollectionsRoomView() }
        RoomRegistry.register(.anime) { AnimeRoomView() }
        RoomRegistry.register(.live) { LiveRoomView() }
        RoomRegistry.register(.sports) { SportsRoomView() }
        RoomRegistry.register(.manga) { MangaRoomView() }
        RoomRegistry.register(.kids) { KidsRoomView() }
        RoomRegistry.register(.calendar) { CalendarRoomView() }
        RoomRegistry.register(.library) { LibraryRoomView() }
        RoomRegistry.register(.addons) { AddonsRoomView() }
        RoomRegistry.register(.settings) { SettingsRoomView() }
        SettingsRegistry.register(id: "together", title: "Watch Together", symbol: "person.2.fill", order: 260) { TogetherSettingsSection() }
        SettingsRegistry.register(id: "remote", title: "iPhone Remote", symbol: "iphone.gen3.radiowaves.left.and.right", order: 265) { RemoteSettingsSection() }
        SettingsRegistry.register(id: "player", title: "Player", symbol: "play.rectangle.fill", order: 210) { PlayerSettingsSection() }
        SettingsRegistry.register(id: "subling", title: "Subling", symbol: "character.book.closed.fill", order: 225) { SublingSettingsSection() }
        SettingsRegistry.register(id: "live", title: "Live TV", symbol: "antenna.radiowaves.left.and.right", order: 240) { LiveSettingsSection() }
        SettingsRegistry.register(id: "home", title: "Home", symbol: "house.fill", order: 320) { HomeCustomizeView() }
    }

    private static func destinations() {
        Destinations.detail = { item in
            if item.type == .anime || item.isAnimeID { return AnyView(AnimeDetailView(item: item)) }
            return AnyView(TitleDetailView(item: item))
        }
        Destinations.person = { id, name in AnyView(PersonView(personID: id, name: name)) }
        Destinations.streams = { item, episode, episodes in
            AnyView(StreamPickerView(item: item, episode: episode, episodes: episodes))
        }
        Destinations.genre = { type, id, name in AnyView(GenrePageView(mediaType: type, genreID: id, name: name)) }
        Destinations.service = { id in AnyView(ServicePageView(serviceID: id)) }
        Destinations.collection = { id, name in AnyView(CollectionPageView(tmdbID: id, name: name)) }
        Destinations.settings = { section in AnyView(SettingsSectionView(section: section)) }
        Destinations.addon = { url in AnyView(AddonDetailView(manifestURL: url)) }
        DeepLinks.handlers.append(AddonDeepLink.handle)
        DeepLinks.handlers.append { url in MainActor.assumeIsolated { TogetherStore.shared.handleDeepLink(url) } }
    }

    private static func gates() {
        AppGates.onboarding = { finish in AnyView(OnboardingView(finish: finish)) }
        AppGates.profilePicker = { finish in AnyView(ProfilePickerView(finish: finish)) }
        AppGates.playerPresentation = { root in AnyView(root.harborPlayerPresentation()) }
        AppGates.roomAllowed = { ParentalGate.allows(room: $0) }
        AppGates.landingRoom = { StartRoom.current }
    }

    private static func playback() {
        PlaybackCoordinator.install()
        SublingPlayback.install()
        PlayerLibraryHooks.isEpisodeWatched = PlaybackCoordinator.isEpisodeWatched
        LivePlaybackCoordinator.install()
        LiveSetupHooks.phonePanel = {
            AnyView(PhoneLinkPanel(title: "Add it from your phone", message: "Scan to paste a playlist link or Xtream login on your phone."))
        }
        // Episodes of a playlist's own series are resolved by Live TV; everything else goes to the stream addons.
        let nextEpisode = PlayerHooks.nextEpisode
        PlayerHooks.nextEpisode = { request in
            if await MainActor.run(body: { LiveVODPlayback.handles(request) }) {
                return await MainActor.run { LiveVODPlayback.nextEpisode(after: request) }
            }
            return await nextEpisode(request)
        }
        let requestForEpisode = PlayerHooks.requestForEpisode
        PlayerHooks.requestForEpisode = { request, episode in
            if await MainActor.run(body: { LiveVODPlayback.handles(request) }) {
                return await MainActor.run { LiveVODPlayback.request(for: episode, of: request) }
            }
            return await requestForEpisode(request, episode)
        }
        phoneLink()
        RemoteServer.shared.install()
        RemoteSync.shared.install()
        Task {
            await AniListLibrary.shared.refreshIfStale()
            await MangaExtensions.checkForUpdates()
        }
        #if DEBUG
        // Development aid: `HARBOR_TEST_URL=<video url>` in the environment opens the player on launch.
        if let raw = ProcessInfo.processInfo.environment["HARBOR_TEST_URL"], let url = URL(string: raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                // `HARBOR_TEST_LIVE=1`: as a live channel. `HARBOR_MADE=<language>`: with Subling on, learning that
                // language, and subtitles made from the sound (SublingPlayback reads it).
                let environment = ProcessInfo.processInfo.environment
                PlayerPresenter.shared.play(PlaybackRequest(kind: environment["HARBOR_TEST_LIVE"] != nil ? .live : .video, url: url, title: "Playback test",
                                                            startAt: environment["HARBOR_TEST_START"].flatMap(Double.init)))
            }
        }
        // `HARBOR_TEST_YOUTUBE=<video id>` plays that YouTube video the way a trailer plays.
        if let id = ProcessInfo.processInfo.environment["HARBOR_TEST_YOUTUBE"] {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                do { try await PlayActions.playYouTube(id, title: "Trailer test") } catch { print("[Trailer] failed: \(error)") }
            }
        }
        // `HARBOR_TEST_M3U=<playlist url>` adds a Live TV playlist once.
        if let m3u = ProcessInfo.processInfo.environment["HARBOR_TEST_M3U"], IPTVStore.shared.playlists.isEmpty {
            _ = IPTVStore.shared.addPlaylist(.m3u(name: "Test playlist", url: m3u))
        }
        // `HARBOR_TEST_ADDON=<manifest url>` installs that addon.
        if let manifest = ProcessInfo.processInfo.environment["HARBOR_TEST_ADDON"] {
            Task { _ = try? await AddonStore.shared.install(manifestURL: manifest) }
        }
        PlayerDebugRoutes.run()
        LiveDebug.install()
        // `HARBOR_OPEN_ROOM=<room id>` opens that room on launch.
        if let room = ProcessInfo.processInfo.environment["HARBOR_OPEN_ROOM"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NotificationCenter.default.post(name: .harborOpenRoom, object: room)
            }
        }
        #endif
    }

    /// What the phone companion page can do on this TV.
    private static func phoneLink() {
        PhoneLinkHandlers.installAddon = { link in
            do {
                let addon = try await AddonStore.shared.install(manifestURL: link)
                return .success("Installed \(addon.manifest.name)", title: addon.manifest.name, imageURL: addon.manifest.logo)
            } catch {
                return .failure(error.localizedDescription)
            }
        }
        PhoneLinkHandlers.installMangaExtension = { link in
            guard !MangaExtensions.isBlocked else { return .failure("Extensions are off in a kid profile.") }
            do {
                let found = try await MangaExtensions.lookUp(link)
                guard let only = found.first else { return .failure("There is no manga extension at that link.") }
                guard found.count == 1 else {
                    MangaExtensionInbox.shared.found = found
                    return .success("Found \(found.count) extensions. Choose on the TV: Manga, Sources, Extensions.")
                }
                try await MangaExtensions.install(only)
                return .success("Added \(only.name)", title: only.name, imageURL: only.icon)
            } catch {
                return .failure(error.localizedDescription)
            }
        }
        PhoneLinkHandlers.setKey = { name, value in
            guard let key = PhoneLinkKey(rawValue: name) else { return .failure("Unknown key.") }
            let settings = AppSettings.shared
            switch key {
            case .tmdb: settings[.tmdbKey] = value
            case .rpdb: settings[.rpdbKey] = value
            case .omdb: settings[.omdbKey] = value
            case .fanart: settings[.fanartKey] = value
            case .mdblist: settings[.mdblistKey] = value
            case .realDebrid: DebridAccounts.shared.setKey(value, for: .realDebrid)
            case .torBox: DebridAccounts.shared.setKey(value, for: .torBox)
            case .allDebrid: DebridAccounts.shared.setKey(value, for: .allDebrid)
            case .premiumize: DebridAccounts.shared.setKey(value, for: .premiumize)
            case .debridLink: DebridAccounts.shared.setKey(value, for: .debridLink)
            }
            NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
            return .success(value.isEmpty ? "Removed the \(key.label) key" : "Saved the \(key.label) key")
        }
        PhoneLinkHandlers.addPlaylist = { playlist in
            switch playlist.source {
            case .m3u(let url, let epgURL):
                _ = IPTVStore.shared.addPlaylist(.m3u(name: playlist.name, url: url, epgURL: epgURL))
            case .xtream(let server, let username, let password):
                _ = IPTVStore.shared.addPlaylist(.xtream(name: playlist.name, server: server, username: username, password: password))
            }
            return .success("Added \(playlist.name)", title: playlist.name)
        }
    }
}
