import Foundation
import Observation

// MARK: - Versions

/// A Harbor version: `1.3.0` (public) or `1.3.0-beta.2` (beta). Betas come before the public version of the same number:
/// 1.3.0-beta.1 < 1.3.0-beta.2 < 1.3.0 < 1.3.1-beta.1. This file is the same in the iPhone and Apple TV apps.
struct HarborVersion: Comparable, Hashable, CustomStringConvertible {
    let major: Int, minor: Int, patch: Int
    /// The N of `-beta.N`; nil for a public version.
    let beta: Int?

    var isBeta: Bool { beta != nil }
    var description: String { "\(major).\(minor).\(patch)" + (beta.map { "-beta.\($0)" } ?? "") }

    /// "1.2.0" or "1.3.0-beta.2". Anything else (a "v", another suffix, missing parts) is not a version.
    init?(_ text: String) {
        let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 3, numbers.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let major = Int(numbers[0]), let minor = Int(numbers[1]), let patch = Int(numbers[2]) else { return nil }
        var beta: Int?
        if parts.count == 2 {
            let suffix = parts[1]
            guard suffix.hasPrefix("beta."), case let n = suffix.dropFirst(5), !n.isEmpty,
                  n.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(n) else { return nil }
            beta = number
        }
        self.major = major; self.minor = minor; self.patch = patch; self.beta = beta
    }

    /// A release tag: "v1.2.0" or "v1.3.0-beta.2". Tags without the "v" are ignored.
    init?(tag: String) {
        guard tag.hasPrefix("v") else { return nil }
        self.init(String(tag.dropFirst()))
    }

    static func < (a: HarborVersion, b: HarborVersion) -> Bool {
        if (a.major, a.minor, a.patch) != (b.major, b.minor, b.patch) { return (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
        switch (a.beta, b.beta) {
        case let (x?, y?): return x < y
        case (_?, nil): return true
        default: return false
        }
    }

    /// This app's own version, from Info.plist `HarborVersion` (build setting `HARBOR_VERSION`), else the marketing version.
    static var current: HarborVersion {
        let info = Bundle.main.infoDictionary
        let text = (info?["HarborVersion"] as? String).flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
            ?? info?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        return HarborVersion(text) ?? HarborVersion("0.0.0")!
    }
}

// MARK: - Releases

enum UpdateChannel: String, CaseIterable, Identifiable, Codable {
    case `public`, beta
    var id: String { rawValue }
    var title: String { self == .public ? "Public" : "Beta" }
    var detail: String { self == .public ? "Tested releases only" : "New things first, more often, a little rougher" }
}

/// One GitHub release of this app.
struct UpdateRelease: Codable, Equatable, Identifiable {
    var tag: String
    var title: String
    var notes: String
    /// The release page on GitHub.
    var page: URL
    /// The app file attached to the release, if there is one.
    var asset: URL?
    var assetSize: Int?
    var prerelease: Bool
    var published: Date?

    var id: String { tag }
    var version: HarborVersion? { HarborVersion(tag: tag) }
    var isBeta: Bool { prerelease || version?.isBeta == true }
}

/// The GitHub release as the API sends it.
private struct GitHubRelease: Decodable {
    struct Asset: Decodable { let name: String; let browser_download_url: URL; let size: Int? }
    let tag_name: String
    let name: String?
    let body: String?
    let html_url: URL
    let draft: Bool
    let prerelease: Bool
    let published_at: Date?
    let assets: [Asset]
}

enum UpdateFeed {
    #if os(tvOS)
    static let repo = "pier-apple-tv", assetName = "Pier-AppleTV.ipa", oldAssetName = "HarborTV.ipa"
    #else
    static let repo = "pier-ios", assetName = "Pier-iOS.ipa", oldAssetName = "Harbor-iOS.ipa"
    #endif
    static var releasesURL: URL {
        #if DEBUG
        // `-debugUpdatesFeed <url>`: read releases from somewhere else (a local file server) to try the notice.
        if let raw = UserDefaults.standard.string(forKey: "debugUpdatesFeed"), let url = URL(string: raw) { return url }
        #endif
        return URL(string: "https://api.github.com/repos/dynnx/\(repo)/releases?per_page=20")!
    }
    static var releasesPage: URL { URL(string: "https://github.com/dynnx/\(repo)/releases")! }

    /// The releases in a GitHub API answer, drafts and tags that are not versions left out.
    static func parse(_ data: Data) throws -> [UpdateRelease] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([GitHubRelease].self, from: data).compactMap { release in
            guard !release.draft, HarborVersion(tag: release.tag_name) != nil else { return nil }
            // Releases up to 1.3.2 carry the file under the app's earlier name.
            let asset = release.assets.first { $0.name == assetName } ?? release.assets.first { $0.name == oldAssetName }
            return UpdateRelease(tag: release.tag_name, title: release.name?.blankAsNil ?? release.tag_name,
                                 notes: release.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                 page: release.html_url, asset: asset?.browser_download_url, assetSize: asset?.size,
                                 prerelease: release.prerelease, published: release.published_at)
        }
    }

    /// The newest release someone on `channel` may get: public users only public releases, beta users the newest of both.
    static func newest(_ releases: [UpdateRelease], channel: UpdateChannel) -> UpdateRelease? {
        releases.filter { channel == .beta || !$0.isBeta }
            .compactMap { release in release.version.map { (release, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    /// The release to offer, if it is newer than `current`.
    static func update(in releases: [UpdateRelease], channel: UpdateChannel, current: HarborVersion) -> UpdateRelease? {
        guard let newest = newest(releases, channel: channel), let version = newest.version, current < version else { return nil }
        return newest
    }
}

private extension String {
    var blankAsNil: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

// MARK: - Checker

/// Looks for a newer Harbor on GitHub. Sideloaded apps cannot install themselves, so this only tells the person:
/// the iPhone offers AltStore, SideStore or the .ipa, the Apple TV shows a QR code of the release page.
@MainActor
@Observable
final class UpdateChecker {
    static let shared = UpdateChecker()

    enum Status: Equatable {
        case idle, checking, upToDate, available, failed(String)
    }

    /// How often the launch check may go to GitHub.
    static let interval: TimeInterval = 6 * 60 * 60

    private enum Key {
        static let channel = "updates.channel", lastCheck = "updates.lastCheck"
        static let dismissed = "updates.dismissed", found = "updates.found"
    }
    private let defaults: UserDefaults
    private let fetch: (URLRequest) async throws -> (Data, URLResponse)

    let current: HarborVersion
    var channel: UpdateChannel {
        didSet {
            guard channel != oldValue else { return }
            defaults.set(channel.rawValue, forKey: Key.channel)
            found = nil
            Task { await check(manual: false, force: true) }
        }
    }
    private(set) var status: Status = .idle
    private(set) var lastCheck: Date?
    /// The newer release found by the last check, kept until the app is updated or a check finds nothing newer.
    private(set) var found: UpdateRelease? {
        didSet { defaults.set(found.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.found) }
    }
    /// The release to show now (the sheet on iPhone, the notice on Apple TV). Cleared by `close()`.
    var offer: UpdateRelease?

    init(defaults: UserDefaults = .standard, current: HarborVersion = .current,
         fetch: @escaping (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }) {
        self.defaults = defaults
        self.fetch = fetch
        self.current = current
        channel = defaults.string(forKey: Key.channel).flatMap(UpdateChannel.init) ?? .public
        lastCheck = defaults.object(forKey: Key.lastCheck) as? Date
        let kept = defaults.data(forKey: Key.found).flatMap { try? JSONDecoder().decode(UpdateRelease.self, from: $0) }
        found = kept.flatMap { release in release.version.map { current < $0 } == true ? release : nil }
        status = found == nil ? .idle : .available
    }

    /// The version "Later" was pressed for; it is not offered again until a newer one comes out.
    var dismissed: String? { defaults.string(forKey: Key.dismissed) }

    /// At launch and when the app comes back: goes to GitHub at most every 6 hours.
    func checkIfDue() async {
        if let lastCheck, Date().timeIntervalSince(lastCheck) < Self.interval, lastCheck <= Date() { return }
        await check(manual: false)
    }

    /// "Check now" (manual) shows what it finds even if that version was put off with "Later".
    func check(manual: Bool, force: Bool = false) async {
        if status == .checking && !force { return }
        status = .checking
        var request = URLRequest(url: UpdateFeed.releasesURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Harbor", forHTTPHeaderField: "User-Agent")
        let asked = channel
        do {
            let (data, response) = try await fetch(request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: http.statusCode == 403
                    ? "GitHub is limiting requests. Try again in a while." : "GitHub answered \(http.statusCode)."])
            }
            let releases = try UpdateFeed.parse(data)
            guard asked == channel else { return }
            lastCheck = Date()
            defaults.set(lastCheck, forKey: Key.lastCheck)
            found = UpdateFeed.update(in: releases, channel: channel, current: current)
            status = found == nil ? .upToDate : .available
            if let found, manual || found.tag != dismissed { offer = found }
        } catch {
            guard asked == channel else { return }
            status = .failed((error as? URLError)?.userInfo[NSLocalizedDescriptionKey] as? String ?? error.localizedDescription)
        }
    }

    /// Shows the found release again (the Settings row).
    func showFound() { offer = found }

    /// "Later", or the sheet closed: that version is not offered again by itself.
    func close() {
        if let offer { defaults.set(offer.tag, forKey: Key.dismissed) }
        offer = nil
    }

    /// One line for Settings.
    var summary: String {
        switch status {
        case .checking: return "Checking…"
        case .available: return found.map { "\($0.version?.description ?? $0.tag) is ready" } ?? "Up to date"
        case .upToDate: return "Up to date"
        case .failed: return "Couldn't check"
        case .idle: return "Version \(current)"
        }
    }
}

// MARK: - Self-test

#if DEBUG
/// Version order and channel rules, with made-up releases; no network. iPhone: `-debugRoute updatetest`,
/// Apple TV: `-debugUpdateTest YES`. Prints "[UpdateTest] done: N passed, M failed".
@MainActor
enum UpdateSelfTest {
    @discardableResult
    static func run() async -> Int {
        var passed = 0, failed = 0
        func check(_ ok: Bool, _ what: String) {
            if ok { passed += 1 } else { failed += 1; print("[UpdateTest] FAILED: \(what)") }
        }
        let v = { (text: String) in HarborVersion(text)! }

        // Ordering.
        let ordered = ["0.9.9", "1.2.0", "1.3.0-beta.1", "1.3.0-beta.2", "1.3.0-beta.10", "1.3.0", "1.3.1-beta.1", "1.3.1", "1.10.0-beta.1", "2.0.0"]
        for (a, b) in zip(ordered, ordered.dropFirst()) { check(v(a) < v(b), "\(a) < \(b)"); check(!(v(b) < v(a)), "not \(b) < \(a)") }
        check(v("1.3.0") == v("1.3.0"), "equal")
        check(v("1.3.0-beta.2").description == "1.3.0-beta.2", "description")
        // Parsing.
        for bad in ["1.3", "1.3.0.1", "v1.3.0", "1.3.0-rc.1", "1.3.0-beta", "1.3.0-beta.", "1.3.0-beta.x", "1.3.0-alpha.1", "", "a.b.c", "1.3.0-beta.1-x"] {
            check(HarborVersion(bad) == nil, "\"\(bad)\" is not a version")
        }
        check(HarborVersion(tag: "v1.3.0-beta.2") == v("1.3.0-beta.2"), "tag with v")
        check(HarborVersion(tag: "1.3.0") == nil, "tag without v ignored")

        // Channels.
        func release(_ tag: String, pre: Bool, draft: Bool = false, asset: Bool = true) -> String {
            let assets = asset ? #"[{"name":"\#(UpdateFeed.assetName)","browser_download_url":"https://example.com/\#(tag).ipa","size":5},{"name":"other.zip","browser_download_url":"https://example.com/o.zip"}]"# : "[]"
            return #"{"tag_name":"\#(tag)","name":"Harbor \#(tag)","body":"Notes for \#(tag)","html_url":"https://example.com/\#(tag)","draft":\#(draft),"prerelease":\#(pre),"published_at":"2026-12-17T10:00:00Z","assets":\#(assets)}"#
        }
        let feed = "[" + [release("v1.4.0-beta.1", pre: true, draft: true), release("v1.3.1-beta.1", pre: true), release("v1.3.0", pre: false),
                          release("v1.3.0-beta.2", pre: true), release("nightly", pre: true), release("v1.2.9-rc.1", pre: false),
                          release("v1.2.0", pre: false, asset: false)].joined(separator: ",") + "]"
        let releases = (try? UpdateFeed.parse(Data(feed.utf8))) ?? []
        check(releases.map(\.tag) == ["v1.3.1-beta.1", "v1.3.0", "v1.3.0-beta.2", "v1.2.0"], "drafts and odd tags skipped: \(releases.map(\.tag))")
        check(releases.first { $0.tag == "v1.3.0" }?.asset?.absoluteString == "https://example.com/v1.3.0.ipa", "asset by name")
        check(releases.first { $0.tag == "v1.2.0" }?.asset == nil, "no asset")
        check(releases.first?.notes == "Notes for v1.3.1-beta.1", "notes")
        check(UpdateFeed.newest(releases, channel: .public)?.tag == "v1.3.0", "public sees public only")
        check(UpdateFeed.newest(releases, channel: .beta)?.tag == "v1.3.1-beta.1", "beta sees newest of both")
        check(UpdateFeed.update(in: releases, channel: .public, current: v("1.3.0")) == nil, "public up to date")
        check(UpdateFeed.update(in: releases, channel: .public, current: v("1.3.0-beta.2"))?.tag == "v1.3.0", "beta build to public")
        check(UpdateFeed.update(in: releases, channel: .public, current: v("1.3.1-beta.1")) == nil, "newer beta not downgraded")
        check(UpdateFeed.update(in: releases, channel: .beta, current: v("1.2.0"))?.tag == "v1.3.1-beta.1", "beta update")
        // A public release tagged like a beta, or a beta tag not marked pre-release, still counts as beta.
        let odd = (try? UpdateFeed.parse(Data(("[" + release("v1.5.0-beta.1", pre: false) + "," + release("v1.4.0", pre: true) + "]").utf8))) ?? []
        check(UpdateFeed.newest(odd, channel: .public) == nil, "beta-looking releases hidden from public")

        // The checker: Later, the 6-hour gap, channel switch.
        let suite = "harbor.updatetest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        var calls = 0
        let checker = UpdateChecker(defaults: defaults, current: v("1.3.0")) { request in
            calls += 1
            check(request.value(forHTTPHeaderField: "User-Agent") == "Harbor", "User-Agent sent")
            return (Data(feed.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        check(checker.channel == .public, "public by default")
        await checker.checkIfDue()
        check(calls == 1 && checker.status == .upToDate && checker.offer == nil, "public 1.3.0 up to date")
        await checker.checkIfDue()
        check(calls == 1, "second launch within 6 h skips GitHub")
        checker.channel = .beta
        for _ in 0..<50 where calls < 2 { try? await Task.sleep(for: .milliseconds(20)) }
        for _ in 0..<50 where checker.status == .checking { try? await Task.sleep(for: .milliseconds(20)) }
        check(calls == 2 && checker.offer?.tag == "v1.3.1-beta.1", "switching to beta checks again and offers the beta")
        checker.close()
        check(checker.dismissed == "v1.3.1-beta.1" && checker.offer == nil, "Later remembers the version")
        await checker.check(manual: false)
        check(checker.offer == nil && checker.status == .available, "a put-off version is not offered by itself")
        await checker.check(manual: true)
        check(checker.offer?.tag == "v1.3.1-beta.1", "Check now shows it anyway")
        let again = UpdateChecker(defaults: defaults, current: v("1.3.0")) { _ in throw URLError(.notConnectedToInternet) }
        check(again.channel == .beta && again.status == .available && again.summary.contains("1.3.1-beta.1"), "channel and found release kept")
        await again.check(manual: true)
        check(again.status != .available && again.status != .checking, "a failed check reports it")
        let updated = UpdateChecker(defaults: defaults, current: v("1.3.1-beta.1")) { _ in throw URLError(.notConnectedToInternet) }
        check(updated.status == .idle, "found release dropped once installed")
        defaults.removePersistentDomain(forName: suite)

        print("[UpdateTest] done: \(passed) passed, \(failed) failed")
        return failed
    }
}
#endif
