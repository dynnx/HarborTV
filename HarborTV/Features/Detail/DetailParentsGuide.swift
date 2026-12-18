import SwiftUI

/// IMDb's parents' guide: how much violence, language and so on people say a title has.
struct ParentsGuideCategory: Hashable, Identifiable {
    struct Note: Hashable { var text: String; var isSpoiler: Bool }
    var id: String
    var title: String
    /// "None", "Mild", "Moderate", "Severe", or "Not rated".
    var severity: String
    var level: Int
    var votes: Int
    var notes: [Note]
}

@MainActor
enum ParentsGuide {
    private static var cache: [String: [ParentsGuideCategory]] = [:]
    private static let query = """
    query ParentsGuide($id: ID!) { title(id: $id) { parentsGuide { categories { category { id text } severity { text }
    totalSeverityVotes guideItems(first: 50) { edges { node { isSpoiler text { plainText } } } } } } } }
    """

    static func load(_ imdb: String) async throws -> [ParentsGuideCategory] {
        if let hit = cache[imdb] { return hit }
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": ["id": imdb]])
        let data = try await HTTP.send("https://api.graphql.imdb.com/",
                                       headers: ["x-imdb-client-name": "imdb-web-next-localized", "Content-Type": "application/json"], body: body)
        let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        guard answer["errors"] == nil else { throw URLError(.badServerResponse) }
        let title = (answer["data"] as? [String: Any])?["title"] as? [String: Any]
        let rows = (title?["parentsGuide"] as? [String: Any])?["categories"] as? [[String: Any]] ?? []
        let found: [ParentsGuideCategory] = rows.compactMap { row in
            guard let category = row["category"] as? [String: Any], let name = category["text"] as? String else { return nil }
            let severity = (row["severity"] as? [String: Any])?["text"] as? String
            let edges = (row["guideItems"] as? [String: Any])?["edges"] as? [[String: Any]] ?? []
            let notes: [ParentsGuideCategory.Note] = edges.compactMap { edge in
                let node = edge["node"] as? [String: Any]
                return ((node?["text"] as? [String: Any])?["plainText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                    .map { .init(text: $0, isSpoiler: node?["isSpoiler"] as? Bool == true) }
            }
            let level = severity.flatMap { ["none", "mild", "moderate", "severe"].firstIndex(of: $0.lowercased()) } ?? -1
            if level < 0, notes.isEmpty { return nil }
            return .init(id: category["id"] as? String ?? name, title: name, severity: level < 0 ? "Not rated" : severity ?? "Not rated", level: level,
                         votes: row["totalSeverityVotes"] as? Int ?? 0, notes: notes)
        }
        cache[imdb] = found
        return found
    }
}

/// The parents' guide of a title: one row per subject, opened to read the notes. Spoilers are left out of the notes.
struct DetailParentsGuideSheet: View {
    let title: String
    let imdb: String

    @State private var categories: [ParentsGuideCategory]?
    @State private var failed = false
    @State private var reading: ParentsGuideCategory?
    @State private var attempt = 0
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DetailSheetPanel(width: 1360) {
            VStack(alignment: .leading, spacing: 24) {
                DetailSheetHeader(title: title, about: "Parents' guide on IMDb")
                content.frame(maxWidth: .infinity, minHeight: 300, maxHeight: 640)
                Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary))
            }
        }
        .task(id: attempt) {
            failed = false
            do { categories = try await ParentsGuide.load(imdb) } catch { if !Task.isCancelled { failed = true } }
        }
        .fullScreenCover(item: $reading) { category in
            DetailTextSheet(title: category.title, subtitle: facts(category), text: text(category))
                .environment(\.theme, theme)
                .presentationBackground(.clear)
        }
    }

    @ViewBuilder private var content: some View {
        if let categories, !categories.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(categories) { category in
                        if Studio.on {
                            Button { reading = category } label: { StudioGuideRow(category: category) }.buttonStyle(ListRowButtonStyle())
                        } else {
                            Button { reading = category } label: { row(category) }.buttonStyle(DetailParagraphStyle())
                        }
                    }
                }
                .padding(.horizontal, Studio.on ? 14 : 0)
                .padding(.vertical, 8)
            }
        } else if categories != nil {
            StatusView(symbol: "figure.and.child.holdinghands", title: "No guide yet", message: "Nobody has written a parents' guide for this one.")
        } else if failed {
            StatusView(symbol: "wifi.exclamationmark", title: "No guide right now", message: "IMDb did not answer.", actionTitle: "Try again") { attempt += 1 }
        } else {
            LoadingView(caption: "Getting the parents' guide")
        }
    }

    private func facts(_ category: ParentsGuideCategory) -> String {
        category.votes > 0 ? "\(category.severity) · \(category.votes) votes" : category.severity
    }

    private func text(_ category: ParentsGuideCategory) -> String {
        let open = category.notes.filter { !$0.isSpoiler }.map(\.text), hidden = category.notes.count - open.count
        var lines = open.isEmpty ? ["Nobody has written a note about this that is free of spoilers."] : open
        if hidden > 0 { lines.append(hidden == 1 ? "1 note is left out because it has spoilers." : "\(hidden) notes are left out because they have spoilers.") }
        return lines.joined(separator: "\n")
    }

    private func row(_ category: ParentsGuideCategory) -> some View {
        HStack(spacing: 20) {
            Text(category.title).font(.harborLabel).lineLimit(1)
            Spacer()
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { step in
                    Capsule().fill(step < category.level ? theme.accent : theme.edge).frame(width: 40, height: 8)
                }
            }
            Text(category.severity).font(.harborCaption).frame(width: 180, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A subject of the guide: name, three thin steps, and the word for them.
private struct StudioGuideRow: View {
    let category: ParentsGuideCategory
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    private var fill: Color {
        if focused { return theme.canvas }
        return category.level >= 3 ? theme.danger : theme.ink
    }

    var body: some View {
        HStack(spacing: 24) {
            Text(category.title).font(.studio(Studio.labelSize, .medium)).lineLimit(1)
            Spacer(minLength: 16)
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { step in
                    Capsule().fill(step < category.level ? fill : (focused ? theme.canvas.opacity(0.2) : theme.ink.opacity(0.16)))
                        .frame(width: 44, height: 5)
                }
            }
            .accessibilityHidden(true)
            Text(category.severity).font(.studio(Studio.metaSize))
                .foregroundStyle(focused ? theme.canvas.opacity(0.7) : theme.inkMuted)
                .frame(width: 150, alignment: .trailing)
        }
    }
}
