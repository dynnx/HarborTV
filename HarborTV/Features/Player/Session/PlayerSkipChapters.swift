import Foundation

/// Skip segments read from a file's chapters when no provider knows the title (src/lib/skip-intro/chapters.ts).
enum PlayerSkipChapters {
    private static let recap = [#"\b(recap|previously)\b"#]
    private static let intro = [#"\b(opening|op)\b"#, #"\bop\s?\d+\b"#, #"\bintro\b"#, #"\bopening\s*credits\b"#, #"\btheme\s*song\b"#]
    private static let outro = [#"\b(ending|ed)\b"#, #"\bed\s?\d+\b"#, #"\b(outro|outtro)\b"#, #"\bend\s*credits?\b"#,
                                #"\bclosing\s*credits?\b"#, #"\bcredits?\b"#]

    // Anime releases often ship the opening and ending as untitled chapters, so position and length are the only signal.
    private static let episodeMax = 35.0 * 60
    private static let themeMin = 30.0
    private static let themeMax = 110.0
    private static let idealIntro = 90.0
    private static let edgeFraction = 0.2

    private static func classify(_ title: String) -> SkipSegment.Kind? {
        guard !title.isEmpty else { return nil }
        func matches(_ patterns: [String]) -> Bool {
            patterns.contains { title.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
        }
        if matches(recap) { return .recap }
        if matches(intro) { return .intro }
        if matches(outro) { return .outro }
        return nil
    }

    static func segments(chapters: [PlayerChapter], duration: Double) -> [SkipSegment] {
        guard !chapters.isEmpty else { return [] }
        let sorted = chapters.sorted { $0.start < $1.start }
        func span(_ index: Int) -> (start: Double, end: Double) {
            let start = sorted[index].start
            if index + 1 < sorted.count { return (start, sorted[index + 1].start) }
            return (start, duration > 0 ? duration : start + idealIntro)
        }

        var named: [SkipSegment] = []
        for index in sorted.indices {
            guard let kind = classify(sorted[index].title) else { continue }
            let range = span(index)
            if range.end > range.start { named.append(SkipSegment(kind: kind, start: range.start, end: range.end)) }
        }

        var unnamed: [SkipSegment] = []
        if duration > 0, duration <= episodeMax {
            let candidates = sorted.indices.map(span).filter { range in
                let length = range.end - range.start
                guard length >= themeMin, length <= themeMax else { return false }
                return !named.contains { range.start < $0.end && $0.start < range.end }
            }
            if !named.contains(where: { $0.kind == .intro }),
               let opening = candidates.filter({ $0.start <= duration * edgeFraction })
                .min(by: { abs($0.end - $0.start - idealIntro) < abs($1.end - $1.start - idealIntro) }) {
                unnamed.append(SkipSegment(kind: .intro, start: opening.start, end: opening.end))
            }
            if !named.contains(where: { $0.kind == .outro }) {
                // One ending or none: several late chapters of theme length is a music disc, not an episode.
                let endings = candidates.filter { range in
                    range.end >= duration * (1 - edgeFraction) && !unnamed.contains { $0.start == range.start }
                }
                if endings.count == 1 { unnamed.append(SkipSegment(kind: .outro, start: endings[0].start, end: endings[0].end)) }
            }
        }
        return (named + unnamed).sorted { $0.start < $1.start }
    }
}
