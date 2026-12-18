import SwiftUI

/// "Your year": worked out on this Apple TV from the watch history Harbor already keeps for this profile.
/// Nothing is sent anywhere, and nothing here needs an account.
struct YearReview {
    var year: Int
    var titles = 0
    var hours = 0.0
    var movies = 0
    var shows = 0
    var top: [(name: String, hours: Double)] = []
    var busiestMonth: String?
    var teams: [String] = []
    var isEmpty: Bool { titles == 0 }

    /// `hours` counts the whole time Harbor recorded on a title you watched this year, so a show you started
    /// last year and kept watching includes its earlier hours too.
    @MainActor static func make(year: Int) -> YearReview {
        var r = YearReview(year: year)
        let calendar = Calendar.current
        var perMonth: [Int: Int] = [:]
        var rows: [(String, Double)] = []
        for item in LibraryStore.shared.items where !item.removed {
            guard let date = item.state.lastWatchedDate, calendar.component(.year, from: date) == year else { continue }
            let hours = Double(max(item.state.overallTimeWatched, item.state.timeWatched)) / 3_600_000
            guard hours > 0.02 || item.state.timesWatched > 0 else { continue }
            r.titles += 1
            r.hours += hours
            if item.type == "movie" { r.movies += 1 } else { r.shows += 1 }
            rows.append((item.name, hours))
            perMonth[calendar.component(.month, from: date), default: 0] += 1
        }
        r.top = rows.sorted { $0.1 > $1.1 }.prefix(5).map { (name: $0.0, hours: $0.1) }
        if let m = perMonth.max(by: { $0.value < $1.value })?.key { r.busiestMonth = calendar.monthSymbols[m - 1] }
        r.teams = SportsFavoritesStore.shared.favorites.teams.prefix(4).map(\.name)
        return r
    }
}

struct YearInReviewSection: View {
    @Environment(\.theme) private var theme
    @State private var review = YearReview.make(year: Calendar.current.component(.year, from: Date()))

    var body: some View {
        SettingsStack(spacing: 14) {
            if Studio.on {
                SettingsHeading(String(review.year))
            } else {
                Text("Your \(String(review.year))").font(.harborTitle).foregroundStyle(theme.ink)
            }
            if review.isEmpty, Studio.on {
                StudioEmpty(symbol: "film.stack", title: "Nothing watched yet this year", message: "Watch something and it shows up here. All of this stays on this Apple TV.")
                    .settingsBlock()
            } else if review.isEmpty {
                SettingsInfoRow(symbol: "film.stack", title: "Nothing watched yet this year", detail: "Watch something and it shows up here. All of this stays on this Apple TV.")
            } else {
                SettingsInfoRow(symbol: "clock.fill", title: "Time watched", detail: "Counts a title's whole recorded time if you watched it this year",
                                value: review.hours >= 10 ? "\(Int(review.hours.rounded())) hours" : String(format: "%.1f hours", review.hours))
                SettingsInfoRow(symbol: "play.rectangle.fill", title: "Titles", value: "\(review.movies) movies · \(review.shows) shows")
                if let month = review.busiestMonth { SettingsInfoRow(symbol: "calendar", title: "Busiest month", value: month) }
                ForEach(Array(review.top.enumerated()), id: \.offset) { i, t in
                    SettingsInfoRow(symbol: i == 0 ? "trophy.fill" : "\(i + 1).circle", title: t.name, value: String(format: "%.1f h", t.hours))
                }
            }
            if !review.teams.isEmpty { SettingsInfoRow(symbol: "sportscourt.fill", title: "Your teams", value: review.teams.joined(separator: ", ")) }
            if Studio.on {
                SettingsNote("Worked out only from what this Apple TV has saved. Nothing leaves it.")
            } else {
                Text("Worked out only from what this Apple TV has saved. Nothing leaves it.").font(.harborCaption).foregroundStyle(theme.inkSubtle)
            }
        }
    }
}
