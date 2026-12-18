import CryptoKit
import Foundation
import Observation

/// Keeps this Apple TV's choices the same as on paired iPhones. The iPhone asks; this answers with what is newer here.
///
/// What is kept in sync is listed in `LinkSyncTable`, how it is merged in `LinkSync`. A paired iPhone belongs to one
/// profile, and nothing is written down for a profile until an iPhone keeps in sync with it.
@MainActor
final class RemoteSync {
    static let shared = RemoteSync()

    /// Stores load a new profile's things a moment after the switch. Looking in between would take the last one's for its.
    private static let profileSettles: TimeInterval = 1.5
    private static let identityName = "identity"

    private let keys = LinkPlaylistKeys { RemoteSync.shared.changed() }
    private lazy var choices = LinkTable(LinkSyncTable.lines(held: { RemoteSync.shared.books?.choices.items[$0]?.v }, playlists: keys))
    private lazy var sealed = LinkTable(LinkSyncTable.sealedLines(keys))
    private lazy var desk = LinkVaultDesk(own: { Self.identity })
    private var books: (profile: String, choices: LinkBook, sealed: LinkBook)?
    private var switchedAt = Date()
    private var looking: Task<Void, Never>?
    private var watched = false
    private var installed = false

    private init() {}

    func install() {
        guard !installed else { return }
        installed = true
        let center = NotificationCenter.default
        center.addObserver(forName: .harborProfileChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { RemoteSync.shared.changeProfile() }
        }
        for name in [Notification.Name.harborThemesChanged, .harborLibraryChanged, .harborSourcesChanged] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    if name == .harborThemesChanged { LinkSyncTable.forgetArtStamps() }
                    RemoteSync.shared.changed()
                }
            }
        }
        changed()
    }

    // MARK: Whose

    private static var profile: String { AppSettings.shared.activeProfileID }
    /// The profile a newly paired iPhone belongs to; nil when that is still open, and the first sync decides.
    static var profileToPair: String? { AppGates.isPastGates && !ParentalGate.isActive ? profile : nil }
    private static func owner(_ device: RemoteDevice) -> String? {
        device.profile.flatMap { id in AppSettings.shared.profiles.contains { $0.id == id } ? id : nil }
    }

    /// This Apple TV's own key, shown to an iPhone while pairing. It never leaves the device.
    private static var identity: LinkVaultBox.Private {
        if let held = secrets.read(identityName).flatMap({ Data(base64Encoded: $0) }), let key = try? LinkVaultBox.Private(rawRepresentation: held) { return key }
        let key = LinkVaultBox.Private()
        secrets.write(identityName, key.rawRepresentation.base64EncodedString())
        return key
    }
    static var identityText: String { LinkVaultBox.text(identity) }

    private static let secrets = LinkSecrets()

    // MARK: The books

    /// UserDefaults is the only place tvOS never clears. It has little room, so the book is packed.
    private static func bookKey(_ profile: String) -> String { "harbor.p.\(profile).link.book" }

    private func open() -> (choices: LinkBook, sealed: LinkBook) {
        let profile = Self.profile, now = LinkSync.now
        if let books, books.profile == profile { return (books.choices, books.sealed) }
        let choices = LinkBook(data: UserDefaults.standard.data(forKey: Self.bookKey(profile))?.unpacked, now: now)
        let sealed = LinkBook(data: Self.secrets.read("book." + profile).map { Data($0.utf8) }, now: now)
        books = (profile, choices, sealed)
        return (choices, sealed)
    }

    private func save() {
        guard let books else { return }
        if let data = books.choices.takeChanges() { UserDefaults.standard.set(data.packed, forKey: Self.bookKey(books.profile)) }
        // Holds no key, only what tells whether one has changed. Still nobody else's business.
        if let data = books.sealed.takeChanges() { Self.secrets.write("book." + books.profile, String(decoding: data, as: UTF8.self)) }
    }

    private func changeProfile() {
        looking?.cancel()
        looking = nil
        books = nil
        watched = false
        switchedAt = Date()
        CloudSync.shared.profileChanged()
        Task {
            try? await Task.sleep(for: .seconds(Self.profileSettles + 0.2))
            changed()
        }
    }

    // MARK: Changes here

    private var isSteady: Bool { AppGates.isPastGates && !ParentalGate.isActive && Date().timeIntervalSince(switchedAt) > Self.profileSettles }

    /// Something in one of the stores may have changed. It is noted right away, so the moment is right even when the
    /// iPhone asks for it much later.
    func changed() {
        guard looking == nil else { return }
        looking = Task {
            // A title on screen moves all the time.
            try? await Task.sleep(for: .seconds(PlayerPresenter.shared.current == nil ? 1 : 20))
            guard !Task.isCancelled else { return }
            looking = nil
            // Who is watching isn't known yet.
            guard isSteady else { return retry() }
            let books = open()
            let shares = !books.choices.lines.isEmpty || CloudSync.shared.isSignedIn
            let seals = !books.sealed.lines.isEmpty || CloudSync.shared.isSealReady
            guard shares || seals else { return }
            if shares { lookAtChoices(books.choices) }
            if seals { lookAtSealed(books.sealed) }
            save()
            watch()
        }
    }

    private func lookAtChoices(_ book: LinkBook) {
        let before = book.items
        LinkSync.look(book, choices, now: LinkSync.now)
        if book.items != before { CloudSync.shared.changed() }
    }
    private func lookAtSealed(_ book: LinkBook) {
        let before = book.items
        LinkSync.look(book, sealed, now: LinkSync.now)
        if book.items != before, CloudSync.shared.isSealReady { CloudSync.shared.changed() }
    }

    // MARK: The Harbor account

    /// Nothing can be read or written yet: nobody is picked, or their things are still loading.
    var isSettling: Bool { !AppGates.isPastGates || Date().timeIntervalSince(switchedAt) <= Self.profileSettles }
    /// The open profile's choices as they are right now, for GitHub. Never the sealed ones.
    func openForCloud() -> (book: LinkBook, table: LinkTable) {
        let book = open().choices
        lookAtChoices(book)
        return (book, choices)
    }
    /// Keys, sign-ins, the PIN and addons as they are right now, for the sealed file on GitHub.
    func openSealedForCloud() -> (book: LinkBook, table: LinkTable) {
        let book = open().sealed
        LinkSync.look(book, sealed, now: LinkSync.now)
        return (book, sealed)
    }
    func closeForCloud() {
        save()
        watch()
    }

    private func retry() {
        guard !ParentalGate.isActive else { return }
        Task {
            try? await Task.sleep(for: .seconds(5))
            changed()
        }
    }

    /// `@Observable` stores say once that something that was read has changed, so this asks again after every look.
    private func watch() {
        guard !watched else { return }
        watched = true
        withObservationTracking {
            for line in choices.lines + sealed.lines { _ = line.read() }
        } onChange: {
            Task { @MainActor in
                RemoteSync.shared.watched = false
                RemoteSync.shared.changed()
            }
        }
    }

    // MARK: Answering

    private func refusal(_ device: RemoteDevice) -> PhoneLinkHTTPResponse? {
        guard AppGates.isPastGates else { return .json(409, ["error": "profile", "message": "Choose a profile on the Apple TV first."]) }
        guard !ParentalGate.isActive else { return .json(403, ["error": "kids", "message": "The Apple TV is on a kids profile, which is not kept in sync."]) }
        guard device.sync != false else { return .json(403, ["error": "sync-off"]) }
        if let owner = Self.owner(device), owner != Self.profile { return .json(409, ["error": "profile", "message": "Another profile is open there."]) }
        return isSteady ? nil : .json(503, ["error": "busy"])
    }

    private static func reply(_ status: Int, _ body: LinkValue) -> PhoneLinkHTTPResponse {
        PhoneLinkHTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: body.data)
    }

    func answer(_ data: Data, from device: RemoteDevice) -> PhoneLinkHTTPResponse {
        if let refusal = refusal(device) { return refusal }
        guard let body = LinkValue(data: data) else { return .json(400, ["error": "invalid"]) }
        let host = LinkSync.Host(book: open().choices, table: choices, stremio: StremioAccount.shared.isSignedIn)
        let before = host.book.items
        let given = LinkSync.answer(host, body)
        if host.book.items != before { CloudSync.shared.changed() }
        save()
        if given.status == 200 {
            RemoteDevices.update(device.id) { $0.profile = Self.profile; $0.syncedAt = Date() }
            watch()
        }
        return Self.reply(given.status, given.body)
    }

    /// Channel lists and keys. GET hands out a one-time key, POST exchanges sealed boxes.
    func vault(_ request: PhoneLinkHTTPRequest, from device: RemoteDevice) async -> PhoneLinkHTTPResponse {
        if let refusal = refusal(device) { return refusal }
        guard device.key != nil else { return .json(403, ["error": "key"]) }
        guard request.method == .post else { return .json(["pub": desk.offer(device.id)]) }
        let token = (request.header("authorization") ?? "").dropFirst(7).trimmingCharacters(in: .whitespaces)
        guard let body = LinkValue(data: request.body), let opened = desk.take(device.id, phoneKey: device.key, token: token, body: body) else {
            return .json(403, ["error": "sealed"])
        }
        let profile = Self.profile
        await keys.prepare(LinkSyncTable.playlistIdentities)
        // Working the keys out takes a moment, in which someone may have switched profile or forgotten the iPhone.
        guard let current = RemoteDevices.all.first(where: { $0.id == device.id && $0.tokenDigest == device.tokenDigest }) else { return .json(401, ["error": "pair"]) }
        guard profile == Self.profile else { return .json(503, ["error": "busy"]) }
        if let refusal = refusal(current) { return refusal }
        let host = LinkSync.Host(book: open().sealed, table: sealed, secret: true, first: current.met != true, gives: current.gives == true)
        let given = LinkSync.answer(host, opened.text)
        save()
        guard given.status == 200 else { return Self.reply(given.status, given.body) }
        if current.met != true { RemoteDevices.update(device.id) { $0.met = true } }
        return Self.reply(200, .object(opened.box.seal(.answer, given.body.data)))
    }
}

/// This device's key and the book about channel lists and keys, in the Keychain.
private struct LinkSecrets {
    private func item(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.dynnx.harbor.link", kSecAttrAccount: account]
    }
    func read(_ account: String) -> String? {
        var query = item(account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func write(_ account: String, _ value: String) {
        SecItemDelete(item(account) as CFDictionary)
        var new = item(account)
        new[kSecValueData] = Data(value.utf8)
        new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(new as CFDictionary, nil)
    }
}
