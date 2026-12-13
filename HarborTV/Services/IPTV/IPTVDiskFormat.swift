import Foundation

/// Compact binary snapshots of parsed playlists and guides for `DiskCache.data`.
/// JSON through Codable takes seconds for a 100k-channel playlist; this length-prefixed layout
/// reads and writes the same data in a few tens of milliseconds and is about half the size.
enum IPTVDiskFormat {
    private static let magic: UInt32 = 0x48425456 // "HBTV"
    private static let version: UInt8 = 3

    struct Header {
        var signature: String
        var savedAt: Date
    }

    static func channelsKey(_ playlistID: String) -> String { "iptv-channels-\(playlistID)" }
    static func epgKey(_ playlistID: String) -> String { "iptv-epg-\(playlistID)" }
    static func vodKey(_ playlistID: String) -> String { "iptv-vod-\(playlistID)" }

    // MARK: Channels

    static func encode(channels: [IPTVChannel], signature: String, savedAt: Date, epgURL: String?) -> Data {
        var w = Writer(capacity: channels.count * 160)
        w.header(signature: signature, savedAt: savedAt)
        w.optional(epgURL)
        // Group names repeat thousands of times; store each once and reference it by index.
        var groupIndex: [String: Int] = [:]
        var groups: [String] = []
        for channel in channels {
            if let group = channel.group, groupIndex[group] == nil { groupIndex[group] = groups.count; groups.append(group) }
        }
        w.varint(groups.count)
        for group in groups { w.string(group) }
        w.varint(channels.count)
        for channel in channels {
            w.string(channel.id)
            w.optional(channel.tvgID)
            w.string(channel.name)
            w.optional(channel.logo)
            w.varint(channel.group.flatMap { groupIndex[$0] }.map { $0 + 1 } ?? 0)
            w.string(channel.url)
            w.optional(channel.catchupSource)
            w.varint(max(0, channel.duration ?? 0))
            w.varint(channel.attrs.count)
            for (key, value) in channel.attrs { w.string(key); w.string(value) }
        }
        return w.data
    }

    static func decodeChannels(_ data: Data) -> (header: Header, epgURL: String?, channels: [IPTVChannel])? {
        var r = Reader(data)
        guard let header = r.header() else { return nil }
        let epgURL = r.optional()
        guard let groupCount = r.varint() else { return nil }
        var groups: [String] = []
        groups.reserveCapacity(groupCount)
        for _ in 0..<groupCount { guard let group = r.string() else { return nil }; groups.append(group) }
        guard let count = r.varint() else { return nil }
        var channels: [IPTVChannel] = []
        channels.reserveCapacity(count)
        for _ in 0..<count {
            guard let id = r.string() else { return nil }
            let tvgID = r.optional()
            guard let name = r.string() else { return nil }
            let logo = r.optional()
            guard let groupRef = r.varint(), groupRef <= groups.count, let url = r.string() else { return nil }
            let catchup = r.optional()
            guard let duration = r.varint(), let attrCount = r.varint() else { return nil }
            var attrs: [String: String] = [:]
            for _ in 0..<attrCount {
                guard let key = r.string(), let value = r.string() else { return nil }
                attrs[key] = value
            }
            channels.append(IPTVChannel(id: id, tvgID: tvgID, name: name, logo: logo, group: groupRef == 0 ? nil : groups[groupRef - 1],
                                        url: url, catchupSource: catchup, duration: duration > 0 ? duration : nil, attrs: attrs))
        }
        return r.failed ? nil : (header, epgURL, channels)
    }

    // MARK: Guide

    static func encode(epg: IPTVEPGIndex) -> Data {
        var w = Writer(capacity: epg.programmeCount * 96)
        w.header(signature: epg.signature, savedAt: epg.fetchedAt)
        w.varint(epg.byChannel.count)
        for (key, programmes) in epg.byChannel {
            w.string(key)
            let meta = epg.channelMeta[key]
            w.optional(meta?.displayName)
            w.optional(meta?.icon)
            w.varint(programmes.count)
            for programme in programmes {
                w.string(programme.title)
                w.optional(programme.summary)
                w.optional(programme.category)
                w.optional(programme.icon)
                w.varint(max(0, Int(programme.start.timeIntervalSince1970)))
                w.varint(max(0, Int(programme.end.timeIntervalSince1970 - programme.start.timeIntervalSince1970)))
            }
        }
        return w.data
    }

    static func decodeEPG(_ data: Data) -> IPTVEPGIndex? {
        var r = Reader(data)
        guard let header = r.header(), let channelCount = r.varint() else { return nil }
        var byChannel: [String: [IPTVProgramme]] = [:]
        var meta: [String: IPTVEPGChannelMeta] = [:]
        byChannel.reserveCapacity(channelCount)
        for _ in 0..<channelCount {
            guard let key = r.string() else { return nil }
            let displayName = r.optional(), icon = r.optional()
            if displayName != nil || icon != nil { meta[key] = IPTVEPGChannelMeta(displayName: displayName, icon: icon) }
            guard let count = r.varint() else { return nil }
            var programmes: [IPTVProgramme] = []
            programmes.reserveCapacity(count)
            for _ in 0..<count {
                guard let title = r.string() else { return nil }
                let summary = r.optional(), category = r.optional(), icon = r.optional()
                guard let start = r.varint(), let length = r.varint() else { return nil }
                programmes.append(IPTVProgramme(channelKey: key, title: title, summary: summary, category: category, icon: icon,
                                                start: Date(timeIntervalSince1970: TimeInterval(start)),
                                                end: Date(timeIntervalSince1970: TimeInterval(start + length))))
            }
            byChannel[key] = programmes
        }
        guard !r.failed else { return nil }
        return IPTVEPGIndex(sanitized: byChannel, channelMeta: meta, fetchedAt: header.savedAt, signature: header.signature)
    }

    // MARK: Primitives

    private struct Writer {
        var data: Data

        init(capacity: Int) {
            data = Data()
            data.reserveCapacity(max(1024, capacity))
        }

        mutating func header(signature: String, savedAt: Date) {
            withUnsafeBytes(of: IPTVDiskFormat.magic.littleEndian) { data.append(contentsOf: $0) }
            data.append(IPTVDiskFormat.version)
            string(signature)
            withUnsafeBytes(of: savedAt.timeIntervalSince1970.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }

        mutating func varint(_ value: Int) {
            var v = UInt64(max(0, value))
            while v >= 0x80 {
                data.append(UInt8(v & 0x7F) | 0x80)
                v >>= 7
            }
            data.append(UInt8(v))
        }

        mutating func string(_ value: String) {
            var copy = value
            copy.withUTF8 { utf8 in
                varint(utf8.count)
                data.append(utf8)
            }
        }

        /// Length 0 means nil; otherwise length + 1 precedes the bytes, so empty strings survive.
        mutating func optional(_ value: String?) {
            guard var copy = value else { data.append(0); return }
            copy.withUTF8 { utf8 in
                varint(utf8.count + 1)
                data.append(utf8)
            }
        }
    }

    private struct Reader {
        private let bytes: [UInt8]
        private var offset = 0
        private(set) var failed = false

        init(_ data: Data) { bytes = [UInt8](data) }

        mutating func header() -> Header? {
            guard bytes.count >= 5 else { return nil }
            let found = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            guard found == IPTVDiskFormat.magic, bytes[4] == IPTVDiskFormat.version else { return nil }
            offset = 5
            guard let signature = string(), offset + 8 <= bytes.count else { return nil }
            var bits: UInt64 = 0
            for index in 0..<8 { bits |= UInt64(bytes[offset + index]) << (8 * UInt64(index)) }
            offset += 8
            return Header(signature: signature, savedAt: Date(timeIntervalSince1970: Double(bitPattern: bits)))
        }

        mutating func varint() -> Int? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while offset < bytes.count, shift < 64 {
                let byte = bytes[offset]
                offset += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result > UInt64(Int.max) ? fail() : Int(result) }
                shift += 7
            }
            return fail()
        }

        private mutating func fail<T>() -> T? { failed = true; return nil }

        private mutating func take(_ length: Int) -> String? {
            guard length >= 0, offset + length <= bytes.count else { return fail() }
            defer { offset += length }
            return bytes.withUnsafeBufferPointer { String(decoding: UnsafeBufferPointer(rebasing: $0[offset..<(offset + length)]), as: UTF8.self) }
        }

        mutating func string() -> String? {
            guard let length = varint() else { return nil }
            return take(length)
        }

        mutating func optional() -> String? {
            guard let length = varint(), length > 0 else { return nil }
            return take(length - 1)
        }
    }
}
