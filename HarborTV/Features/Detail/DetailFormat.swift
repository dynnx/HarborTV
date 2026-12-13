import Foundation

/// Text formatting shared by the title and person pages.
enum DetailFormat {
    /// "43:10" or "1:02:03".
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "52 min left" / "1h 4m left".
    static func remaining(position: Double, duration: Double) -> String? {
        guard duration > 0, duration > position else { return nil }
        let minutes = max(1, Int(((duration - position) / 60).rounded()))
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m left" : "\(minutes) min left"
    }

    /// Upstream's fact-panel money format: "$1.2B", "$165M", "$850K".
    static func money(_ amount: Int?) -> String? {
        guard let amount, amount > 0 else { return nil }
        if amount >= 1_000_000_000 { return String(format: "$%.1fB", Double(amount) / 1_000_000_000) }
        if amount >= 1_000_000 { return "$\(Int((Double(amount) / 1_000_000).rounded()))M" }
        return "$\(Int((Double(amount) / 1000).rounded()))K"
    }

    private static let medium: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    private static let monthDay: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    /// "Mar 4, 2024"
    static func date(_ date: Date) -> String { medium.string(from: date) }

    /// For something that has not aired: "Today", "Tomorrow", "Mar 4" within the year, else the full date.
    static func upcoming(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "today" }
        if calendar.isDateInTomorrow(date) { return "tomorrow" }
        let days = calendar.dateComponents([.day], from: Date(), to: date).day ?? 0
        return days < 300 ? monthDay.string(from: date) : medium.string(from: date)
    }

    static func language(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }

    static func country(_ code: String) -> String {
        code.count == 2 ? (Locale.current.localizedString(forRegionCode: code) ?? code) : code
    }

    static func votes(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1000 { return "\(count / 1000)K" }
        return "\(count)"
    }

    static func names(_ credits: [Credit], limit: Int = 3) -> String {
        credits.prefix(limit).map(\.name).joined(separator: ", ")
    }
}
