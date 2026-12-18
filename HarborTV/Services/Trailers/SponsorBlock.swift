import CryptoKit
import Foundation

/// SponsorBlock (https://sponsor.ajay.app): spans of a YouTube video that viewers marked as a sponsor read, a plug for
/// the channel itself, or a "like and subscribe" reminder. The database is made by the SponsorBlock community and is
/// licensed CC BY-NC-SA 4.0; Harbor is free and non-commercial, and credits it in Settings and THIRD_PARTY.md.
/// Only the first 4 characters of the video id's SHA-256 are sent, so the server never learns which video is played.
/// Any failure just means no spans. The same file is used by the iPhone and Apple TV apps.
enum SponsorBlock {
    struct Span: Hashable { var start: Double; var end: Double; var category: String }

    static let categories = ["sponsor", "selfpromo", "interaction"]
    private static let maxSpanSeconds = 600.0

    /// With the setting off (SponsorBlock.isOn, in each app's SponsorBlockSettings.swift) nothing is looked up at all.
    static func spans(videoID: String) async -> [Span] {
        guard isOn else { return [] }
        guard videoID.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else { return [] }
        let digest = SHA256.hash(data: Data(videoID.utf8))
        let prefix = digest.map { String(format: "%02x", $0) }.joined().prefix(4)
        let cats = "[" + categories.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        var components = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments/\(prefix)")!
        components.queryItems = [.init(name: "categories", value: cats), .init(name: "actionTypes", value: "[\"skip\"]")]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Harbor (unofficial port; non-commercial)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let videos = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return parse(videos, videoID: videoID)
    }

    /// The spans for `videoID` from the answer to a hash-prefix lookup, which holds every video that shares the prefix.
    static func parse(_ videos: [[String: Any]], videoID: String) -> [Span] {
        guard let mine = videos.first(where: { $0["videoID"] as? String == videoID }),
              let rows = mine["segments"] as? [[String: Any]] else { return [] }
        var out: [Span] = []
        for row in rows {
            guard let range = row["segment"] as? [Double], range.count == 2, range[1] > range[0],
                  range[1] - range[0] <= maxSpanSeconds,
                  let category = row["category"] as? String, categories.contains(category),
                  (row["actionType"] as? String ?? "skip") == "skip" else { continue }
            out.append(Span(start: range[0], end: range[1], category: category))
        }
        return out.sorted { $0.start < $1.start }
    }

    static let credit = "Skipping of sponsor spans in YouTube videos uses SponsorBlock (sponsor.ajay.app), a community database under CC BY-NC-SA 4.0."
}
