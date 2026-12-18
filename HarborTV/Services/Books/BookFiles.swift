import Foundation
import CryptoKit

/// Books on this Apple TV. tvOS clears this folder when it needs room, so a missing book is fetched again.
actor BookFiles {
    static let shared = BookFiles()
    private static let keep = 8
    private let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Books", isDirectory: true)
    private var running: [String: Task<URL, Error>] = [:]

    func file(for book: BookItem, from catalog: any BookCatalog) async throws -> URL {
        let file = root.appendingPathComponent(Self.name(for: book.id) + ".epub")
        if let task = running[book.id] { return try await task.value }
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return file
        }
        let task = Task { [root] in
            try await catalog.download(book, to: file)
            Self.trim(root, keep: Self.keep)
            return file
        }
        running[book.id] = task
        defer { running[book.id] = nil }
        return try await task.value
    }

    /// The download was not a book after all; the next try starts fresh.
    func discard(_ book: BookItem) { try? FileManager.default.removeItem(at: root.appendingPathComponent(Self.name(for: book.id) + ".epub")) }

    static func name(for id: String) -> String { SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() }

    /// Removes all but the most recently used.
    static func trim(_ folder: URL, keep: Int) {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let dated = all.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(keep) { try? FileManager.default.removeItem(at: url) }
    }
}
