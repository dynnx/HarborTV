import SwiftUI

/// Seven columns of day cells for the month on screen. Every day of the month is focusable, so moving around the grid
/// is predictable; days outside the month are dimmed and skipped.
struct CalendarMonthGrid: View {
    let model: CalendarRoomModel
    var focusedDay: FocusState<String?>.Binding
    let open: (CalendarRoomCell, [CalendarEntry]) -> Void

    @Environment(\.theme) private var theme

    private static let spacing: CGFloat = 14
    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: 7) }

    var body: some View {
        let byDay = model.visibleByDay
        let today = model.todayISO
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: columns, spacing: Self.spacing) {
                ForEach(model.weekdayNames, id: \.self) { name in
                    Text(Studio.on ? name : name.uppercased()).font(Studio.on ? .studio(Studio.metaSize, .medium) : .harborTiny)
                        .tracking(Studio.on ? 0 : 2).foregroundStyle(theme.quietInk)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 14)
                }
            }
            LazyVGrid(columns: columns, spacing: Self.spacing) {
                ForEach(model.cells) { cell in
                    if cell.inMonth {
                        let entries = byDay[cell.id] ?? []
                        Button { open(cell, entries) } label: {
                            CalendarDayCellLabel(cell: cell, entries: entries, isToday: cell.id == today)
                        }
                        .buttonStyle(CardButtonStyle(radius: Studio.on ? Studio.cardRadius : 16, focusScale: 1.06))
                        .focused(focusedDay, equals: cell.id)
                    } else {
                        CalendarOutsideCell(cell: cell)
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}

/// A day of the month: its number, a few small posters and how many releases it holds.
private struct CalendarDayCellLabel: View {
    let cell: CalendarRoomCell
    let entries: [CalendarEntry]
    let isToday: Bool
    @Environment(\.theme) private var theme

    static let height: CGFloat = 176
    private static let posterSize = CGSize(width: 50, height: 75)
    private static let posterLimit = 3

    /// One poster per title: a show airing two episodes on a day is still one picture.
    private var posters: [MediaItem] {
        var seen = Set<String>()
        return entries.map(\.item).filter { seen.insert($0.id).inserted }
    }

    private var background: AnyShapeStyle {
        if Studio.on { return AnyShapeStyle(theme.surface.opacity(entries.isEmpty ? 0.5 : 1)) }
        return isToday ? AnyShapeStyle(theme.accentSoft) : AnyShapeStyle(theme.surface.opacity(entries.isEmpty ? 0.45 : 0.9))
    }

    private var studioNumber: some View {
        Text("\(cell.dayNumber)")
            .font(.studio(Studio.labelSize, isToday ? .semibold : .medium))
            .foregroundStyle(isToday ? theme.canvas : (entries.isEmpty ? theme.inkMuted : theme.ink))
            .frame(minWidth: 38, minHeight: 38)
            .background(isToday ? theme.ink : .clear, in: Circle())
    }

    var body: some View {
        let titles = posters
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                if Studio.on {
                    studioNumber
                } else {
                    Text("\(cell.dayNumber)")
                        .font(.harborLabel).fontWeight(.bold)
                        .foregroundStyle(isToday ? theme.onAccent : (entries.isEmpty ? theme.inkSubtle : theme.ink))
                        .padding(.horizontal, isToday ? 12 : 0).padding(.vertical, isToday ? 3 : 0)
                        .background(isToday ? theme.accent : .clear, in: Capsule())
                    if isToday { Text("Today").font(.harborTiny).foregroundStyle(theme.accent) }
                }
                Spacer(minLength: 4)
                if Studio.on {
                    if !entries.isEmpty { Text("\(entries.count)").font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted) }
                } else if !entries.isEmpty {
                    Text("\(entries.count)")
                        .font(.harborTiny).foregroundStyle(theme.ink)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(theme.raised, in: Capsule())
                }
            }
            HStack(spacing: 6) {
                ForEach(titles.prefix(Self.posterLimit)) { item in
                    RemoteImage(url: item.poster, maxPixel: 180) { PosterFallbackTile() }
                        .frame(width: Self.posterSize.width, height: Self.posterSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                if titles.count > Self.posterLimit {
                    Text("+\(titles.count - Self.posterLimit)").font(.harborTiny).foregroundStyle(theme.inkMuted).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .topLeading)
        .background(background)
        .accessibilityLabel("\(isToday ? "Today, " : "")\(CalendarRoomText.longDay(cell.id)), \(entries.count == 1 ? "1 release" : "\(entries.count) releases")")
    }
}

private struct PosterFallbackTile: View {
    @Environment(\.theme) private var theme
    var body: some View { theme.raised }
}

/// A leading or trailing day that belongs to the neighbouring month.
private struct CalendarOutsideCell: View {
    let cell: CalendarRoomCell
    @Environment(\.theme) private var theme

    var body: some View {
        Text("\(cell.dayNumber)")
            .font(.harborLabel).foregroundStyle(theme.inkSubtle.opacity(0.5))
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: CalendarDayCellLabel.height, maxHeight: CalendarDayCellLabel.height, alignment: .topLeading)
            .background(theme.surface.opacity(0.15), in: RoundedRectangle(cornerRadius: Studio.on ? Studio.cardRadius : 16, style: .continuous))
    }
}
