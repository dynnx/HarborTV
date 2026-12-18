import Foundation
import Compression

/// Reads files out of a zip (EPUB and CBZ are zips). Reading only, one entry at a time.
struct ZipArchive: Sendable {
    struct Entry: Sendable, Hashable {
        var name: String
        fileprivate var method: UInt16
        fileprivate var packed: Int
        var size: Int
        fileprivate var offset: Int
        fileprivate var locked: Bool
    }

    /// No page or chapter is anywhere near this; a file that claims more is broken or made to fill the memory.
    private static let largest = 300 << 20

    let entries: [Entry]
    private let data: Data
    private let byName: [String: Int]

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    init?(data: Data) {
        let data = data.startIndex == 0 ? data : Data(data)
        guard data.count >= 22 else { return nil }
        // The directory is at the end, after a comment of up to 64 KB.
        var end = data.count - 22
        let stop = max(0, end - 65_535)
        while end >= stop, data.u32(end) != 0x0605_4b50 { end -= 1 }
        guard end >= stop else { return nil }
        var count = Int(data.u16(end + 10)), at = Int(data.u32(end + 16))
        if count == 0xffff || at == 0xffff_ffff, end >= 20, data.u32(end - 20) == 0x0706_4b50, let big = data.int64(end - 12),
           big >= 0, big <= data.count - 56, data.u32(big) == 0x0606_4b50, let n = data.int64(big + 32), let o = data.int64(big + 48) {
            count = n; at = o
        }
        var found: [Entry] = [], names: [String: Int] = [:]
        for _ in 0..<min(count, 200_000) {
            guard at >= 0, at <= data.count - 46, data.u32(at) == 0x0201_4b50 else { break }
            let flags = data.u16(at + 8), nameLength = Int(data.u16(at + 28)), extraLength = Int(data.u16(at + 30)), noteLength = Int(data.u16(at + 32))
            guard at + 46 + nameLength + extraLength <= data.count else { break }
            let raw = data.subdata(in: (at + 46)..<(at + 46 + nameLength))
            let name = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
            var entry = Entry(name: name.replacingOccurrences(of: "\\", with: "/"), method: data.u16(at + 10), packed: Int(data.u32(at + 20)),
                              size: Int(data.u32(at + 24)), offset: Int(data.u32(at + 42)), locked: flags & 1 == 1)
            // Files over 4 GB keep their numbers in an extra field.
            var x = at + 46 + nameLength
            let extraEnd = x + extraLength
            while x + 4 <= extraEnd {
                let id = data.u16(x), length = Int(data.u16(x + 2))
                if id == 1 {
                    var v = x + 4
                    for path in [\Entry.size, \Entry.packed, \Entry.offset] where entry[keyPath: path] == 0xffff_ffff && v + 8 <= min(extraEnd, x + 4 + length) {
                        entry[keyPath: path] = data.int64(v) ?? -1
                        v += 8
                    }
                }
                x += 4 + length
            }
            if !entry.name.hasSuffix("/"), entry.size >= 0, entry.packed >= 0 {
                names[entry.name.lowercased()] = found.count
                found.append(entry)
            }
            at += 46 + nameLength + extraLength + noteLength
        }
        guard !found.isEmpty else { return nil }
        self.data = data
        entries = found
        byName = names
    }

    func read(_ name: String) -> Data? { byName[name.lowercased()].flatMap { read(entries[$0]) } }
    func size(_ name: String) -> Int? { byName[name.lowercased()].map { entries[$0].size } }
    func has(_ name: String) -> Bool { byName[name.lowercased()] != nil }

    func read(_ entry: Entry) -> Data? {
        let o = entry.offset
        guard !entry.locked, entry.size <= Self.largest, o >= 0, o <= data.count - 30, data.u32(o) == 0x0403_4b50 else { return nil }
        let start = o + 30 + Int(data.u16(o + 26)) + Int(data.u16(o + 28))
        guard start <= data.count, entry.packed <= data.count - start else { return nil }
        if entry.size == 0 { return Data() }
        let body = data.subdata(in: start..<(start + entry.packed))
        switch entry.method {
        case 0: return body
        case 8:
            var out = Data(count: entry.size)
            let written = out.withUnsafeMutableBytes { to in
                body.withUnsafeBytes { from -> Int in
                    guard let a = to.bindMemory(to: UInt8.self).baseAddress, let b = from.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(a, entry.size, b, body.count, nil, COMPRESSION_ZLIB)
                }
            }
            return written == entry.size ? out : nil
        default: return nil
        }
    }
}

private extension Data {
    func u16(_ at: Int) -> UInt16 { UInt16(self[at]) | UInt16(self[at + 1]) << 8 }
    func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(u16(at + 2)) << 16 }
    func int64(_ at: Int) -> Int? {
        guard at >= 0, at + 8 <= count else { return nil }
        return Int(exactly: UInt64(u32(at)) | UInt64(u32(at + 4)) << 32)
    }
}
