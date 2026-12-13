import Foundation

/// One video of a series as the watched bitfield needs it.
struct StremioVideoRef: Codable, Hashable {
    var id: String
    var season: Int
    var number: Int
    /// Seconds since 1970; nil when the release date is unknown.
    var released: Double?

    init(_ episode: Episode) {
        id = episode.id; season = episode.season; number = episode.number
        released = episode.released?.timeIntervalSince1970
    }

    var isReleased: Bool { released.map { $0 <= Date().timeIntervalSince1970 } ?? true }
}

/// Stremio's per-episode watched state: one bit per video, zlib-compressed and base64-encoded, stored as
/// "<anchor video id>:<anchor length>:<base64>". Bit i belongs to the i-th video in (season, episode, released) order;
/// the anchor (the last watched video and its 1-based position) re-aligns the bits when the video list grows or shifts.
enum StremioWatchedBitfield {
    /// The order stremio-core indexes the bitfield by. It must match exactly or ticks land on the wrong episode in other clients.
    static func canonicalOrder(_ videos: [StremioVideoRef]) -> [StremioVideoRef] {
        videos.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.season != y.season { return x.season < y.season }
            if x.number != y.number { return x.number < y.number }
            let rx = x.released ?? -.infinity, ry = y.released ?? -.infinity
            if rx != ry { return rx < ry }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// The watched video ids. Empty when the field is missing, malformed, or its anchor video is not in `videos`.
    static func decode(_ field: String?, videos: [StremioVideoRef]) -> Set<String> {
        guard let field, !field.isEmpty, !videos.isEmpty else { return [] }
        let parts = field.components(separatedBy: ":")
        guard parts.count >= 3, let anchorLength = Int(parts[parts.count - 2]), anchorLength > 0,
              let packed = Data(base64Encoded: parts[parts.count - 1]), let bytes = inflate(packed) else { return [] }
        let anchorID = parts.dropLast(2).joined(separator: ":")
        let sorted = canonicalOrder(videos)
        guard let anchorIndex = sorted.firstIndex(where: { $0.id == anchorID }) else { return [] }
        let offset = anchorLength - anchorIndex - 1
        var out = Set<String>()
        for (index, video) in sorted.enumerated() {
            let bit = index + offset
            guard bit >= 0, bit < bytes.count * 8 else { continue }
            if bytes[bit >> 3] & (1 << UInt8(bit & 7)) != 0 { out.insert(video.id) }
        }
        return out
    }

    /// Nil when there are no videos or compression fails.
    static func encode(_ watched: Set<String>, videos: [StremioVideoRef]) -> String? {
        guard !videos.isEmpty else { return nil }
        let sorted = canonicalOrder(videos)
        var bytes = [UInt8](repeating: 0, count: (sorted.count + 7) / 8)
        var lastWatched = -1
        for (index, video) in sorted.enumerated() where watched.contains(video.id) {
            bytes[index >> 3] |= 1 << UInt8(index & 7)
            lastWatched = index
        }
        guard let packed = deflate(Data(bytes)) else { return nil }
        let anchorIndex = max(0, lastWatched)
        return "\(sorted[anchorIndex].id):\(anchorIndex + 1):\(packed.base64EncodedString())"
    }

    // MARK: zlib (RFC 1950) around Foundation's raw DEFLATE

    private static func inflate(_ data: Data) -> [UInt8]? {
        // Header (2 bytes) and Adler-32 trailer (4 bytes) wrap the raw stream NSData understands.
        guard data.count > 6, data[data.startIndex] & 0x0F == 8 else { return nil }
        let raw = data.subdata(in: data.startIndex + 2 ..< data.endIndex - 4)
        guard let out = try? (raw as NSData).decompressed(using: .zlib) else { return nil }
        return [UInt8](out as Data)
    }

    private static func deflate(_ data: Data) -> Data? {
        var out = Data([0x78, 0x9C])
        if data.isEmpty {
            out.append(contentsOf: [0x03, 0x00])
        } else {
            guard let raw = try? (data as NSData).compressed(using: .zlib) else { return nil }
            out.append(raw as Data)
        }
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        let checksum = (b << 16) | a
        out.append(contentsOf: [UInt8(checksum >> 24), UInt8((checksum >> 16) & 0xFF), UInt8((checksum >> 8) & 0xFF), UInt8(checksum & 0xFF)])
        return out
    }
}
