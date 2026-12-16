import SwiftUI

/// What is behind the pages. The colours are the Mac and iPhone reader's.
enum MangaReaderBackground: String, Codable, CaseIterable, Identifiable {
    case dark, gray, light
    var id: String { rawValue }
    var title: String { self == .dark ? "Black" : self == .gray ? "Gray" : "White" }
    var color: Color {
        switch self {
        case .dark: return Color(red: 0.043, green: 0.043, blue: 0.051)
        case .gray: return Color(red: 0.149, green: 0.149, blue: 0.149)
        case .light: return Color(red: 0.961, green: 0.961, blue: 0.961)
        }
    }
}

extension SettingKey where Value == MangaReaderBackground {
    static let mangaBackground = SettingKey("manga.reader.background", default: MangaReaderBackground.dark)
}

extension SettingKey where Value == Bool {
    /// Dim, warmth and dark pages only count during the night hours.
    static let mangaNightOnly = SettingKey("manga.reader.nightOnly", default: false)
    /// White paper turns black.
    static let mangaInvert = SettingKey("manga.reader.invert", default: false)
}

extension SettingKey where Value == Int {
    /// Hours of the day, 0 to 23.
    static let mangaNightStart = SettingKey("manga.reader.nightStart", default: 21)
    static let mangaNightEnd = SettingKey("manga.reader.nightEnd", default: 7)
}

enum MangaNight {
    /// Whether the softer look applies at `date`. Equal hours mean no night at all.
    @MainActor static func isOn(at date: Date = Date()) -> Bool {
        let settings = AppSettings.shared
        return !settings[.mangaNightOnly] || contains(hour: Calendar.current.component(.hour, from: date), start: settings[.mangaNightStart], end: settings[.mangaNightEnd])
    }

    static func contains(hour: Int, start: Int, end: Int) -> Bool {
        start < end ? hour >= start && hour < end : start > end && (hour >= start || hour < end)
    }

    static func name(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}
