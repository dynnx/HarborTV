import SwiftUI
import Observation

/// One block of a guide lane. Lanes are contiguous: a stretch without listings is a cell with no programme.
struct LiveGuideCell: Identifiable, Hashable {
    var start: Date
    var end: Date
    var programme: IPTVProgramme?
    var id: String { programme?.id ?? "gap|\(Int(start.timeIntervalSince1970))" }
}

/// The guide's cursor and window. Nothing here builds views: the screen asks for the cells of the handful of
/// rows it shows, inside the time span it shows, each time the cursor moves.
///
/// Geometry follows upstream's ten-foot guide: a half-hour slot is 14% of the width (capped at 232 pt), the
/// window opens an hour before now, and a block wider than the screen pins to its start.
@MainActor
@Observable
final class LiveGuideModel {
    enum Filter: Hashable {
        case all, favorites, group(String)

        var key: String {
            switch self {
            case .all: return ""
            case .favorites: return "fav"
            case .group(let name): return "g:\(name)"
            }
        }
        init(key: String) {
            if key == "fav" { self = .favorites } else if key.hasPrefix("g:") { self = .group(String(key.dropFirst(2))) } else { self = .all }
        }
    }

    static let slot: TimeInterval = 30 * 60
    static let slotWidth: CGFloat = 232
    static let pointsPerSecond = slotWidth / CGFloat(slot)
    static let columnWidth: CGFloat = 330
    static let rowHeight: CGFloat = 104
    static let rulerHeight: CGFloat = 52
    static let pastPad: TimeInterval = 60 * 60
    /// "A few hours" for the jump buttons.
    static let jump: TimeInterval = 3 * 60 * 60
    /// The guide never reaches further than this around now, whatever the XMLTV file claims.
    static let maxPast: TimeInterval = 7 * 86_400
    static let maxFuture: TimeInterval = 14 * 86_400
    /// Longest listing-free stretch drawn as one block.
    static let gapChunk: TimeInterval = 60 * 60

    private(set) var filter: Filter = .all
    private(set) var channels: [IPTVChannel] = []
    private(set) var row = 0
    private(set) var firstRow = 0
    /// The instant the cursor sits on. Moving up or down keeps it, so the cursor stays in the same time column.
    private(set) var anchor = Date()
    private(set) var viewStart = Date()
    private(set) var rangeStart = Date()
    private(set) var rangeEnd = Date()
    private(set) var days: [Date] = []

    var laneWidth: CGFloat = 1500
    var rowsVisible = 5 { didSet { if rowsVisible != oldValue { keepRowVisible() } } }

    var visibleSpan: TimeInterval { TimeInterval(max(200, laneWidth) / Self.pointsPerSecond) }
    var viewEnd: Date { viewStart.addingTimeInterval(visibleSpan) }
    var channel: IPTVChannel? { channels.indices.contains(row) ? channels[row] : nil }
    var scope: LiveChannelScope {
        switch filter {
        case .all: return .all
        case .favorites: return .favorites
        case .group(let name): return .group(name)
        }
    }

    // MARK: Setup

    func open() {
        filter = Filter(key: AppSettings.shared[.liveGuideFilter])
        reloadChannels(keeping: nil)
        if channels.isEmpty, filter != .all {
            filter = .all
            reloadChannels(keeping: nil)
        }
        updateRange()
        goNow()
    }

    func setFilter(_ next: Filter) {
        guard next != filter else { return }
        filter = next
        AppSettings.shared[.liveGuideFilter] = next.key
        reloadChannels(keeping: nil)
    }

    /// Re-read the channel list after the lineup changed, staying on the same channel when it is still there.
    func reloadChannels(keeping current: IPTVChannel?) {
        channels = scope.channels
        if let current, let index = channels.firstIndex(where: { $0.id == current.id }) { row = index } else { row = 0 }
        firstRow = 0
        keepRowVisible()
    }

    /// The span worth browsing: from the earliest to the latest listing of the loaded guides, bounded around now.
    func updateRange() {
        let now = Date()
        var earliest = now, latest = now
        for index in IPTVEPGStore.shared.indexes.values {
            for programmes in index.byChannel.values {
                if let first = programmes.first, first.start < earliest { earliest = first.start }
                if let last = programmes.last, last.end > latest { latest = last.end }
            }
        }
        let offset = AppSettings.shared[.iptvEPGOffsetHours] * 3600
        let floor = Self.floorToSlot(now.addingTimeInterval(-Self.pastPad))
        rangeStart = min(floor, Self.floorToSlot(max(earliest.addingTimeInterval(offset), now.addingTimeInterval(-Self.maxPast))))
        rangeEnd = max(floor.addingTimeInterval(6 * 3600), min(latest.addingTimeInterval(offset), now.addingTimeInterval(Self.maxFuture)))
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: rangeStart)
        var out: [Date] = []
        while day < rangeEnd, out.count < 22 {
            out.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        days = out
        clampView()
    }

    static func floorToSlot(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / slot).rounded(.down) * slot)
    }

    // MARK: Cells

    /// The gapless cells of a channel that overlap `from ..< to`.
    func cells(for channel: IPTVChannel, from: Date, to: Date) -> [LiveGuideCell] {
        let programmes = IPTVEPGStore.shared.programmes(for: channel, from: from, to: to)
        var out: [LiveGuideCell] = []
        var cursor = from
        func fill(until end: Date) {
            while cursor < end {
                // Break listing-free time on the hour so there is something to step through.
                let boundary = Date(timeIntervalSince1970: ((cursor.timeIntervalSince1970 / Self.gapChunk).rounded(.down) + 1) * Self.gapChunk)
                let stop = min(end, boundary)
                out.append(LiveGuideCell(start: cursor, end: stop, programme: nil))
                cursor = stop
            }
        }
        for programme in programmes where programme.end > cursor && programme.start < to {
            if programme.start > cursor { fill(until: programme.start) }
            out.append(LiveGuideCell(start: programme.start, end: programme.end, programme: programme))
            cursor = programme.end
        }
        fill(until: to)
        return out
    }

    private func neighbourhood(of row: Int) -> [LiveGuideCell] {
        guard channels.indices.contains(row) else { return [] }
        let from = max(rangeStart, anchor.addingTimeInterval(-12 * 3600))
        let to = min(rangeEnd, anchor.addingTimeInterval(12 * 3600))
        guard to > from else { return [] }
        return cells(for: channels[row], from: from, to: to)
    }

    private static func index(in cells: [LiveGuideCell], at date: Date) -> Int? {
        guard !cells.isEmpty else { return nil }
        return cells.lastIndex { $0.start <= date } ?? 0
    }

    /// The cell under the cursor.
    var focusedCell: LiveGuideCell? {
        let cells = neighbourhood(of: row)
        return Self.index(in: cells, at: anchor).map { cells[$0] }
    }

    // MARK: Moving

    func canMove(_ direction: LiveRemoteMove) -> Bool {
        switch direction {
        case .up: return row > 0
        case .down: return !channels.isEmpty
        case .left:
            guard let cell = focusedCell else { return false }
            return cell.start > rangeStart
        case .right: return !channels.isEmpty
        }
    }

    func move(_ direction: LiveRemoteMove) {
        switch direction {
        case .up:
            if row > 0 { row -= 1; keepRowVisible() }
        case .down:
            if row < channels.count - 1 { row += 1; keepRowVisible() }
        case .left, .right:
            let cells = neighbourhood(of: row)
            guard let at = Self.index(in: cells, at: anchor) else { return }
            let target = direction == .left ? at - 1 : at + 1
            guard cells.indices.contains(target) else { return }
            let cell = cells[target]
            anchor = min(max(cell.start, rangeStart), rangeEnd.addingTimeInterval(-1))
            reveal(cell)
        }
    }

    /// Upstream's `viewStartFor`: scroll just enough to show the cell, pinning a too-wide cell to its start.
    private func reveal(_ cell: LiveGuideCell) {
        var next = viewStart
        if cell.start < viewStart {
            next = cell.start
        } else if cell.end > viewEnd {
            next = min(cell.start, cell.end.addingTimeInterval(-visibleSpan))
        }
        viewStart = next
        clampView()
    }

    private func clampView() {
        let last = max(rangeStart, rangeEnd.addingTimeInterval(-visibleSpan))
        viewStart = min(max(viewStart, rangeStart), last)
        anchor = min(max(anchor, rangeStart), max(rangeStart, rangeEnd.addingTimeInterval(-1)))
    }

    private func keepRowVisible() {
        let visible = max(1, rowsVisible)
        if row < firstRow { firstRow = row }
        if row >= firstRow + visible { firstRow = row - visible + 1 }
        firstRow = max(0, min(firstRow, max(0, channels.count - visible)))
    }

    // MARK: Jumps

    func goNow() {
        let now = Date()
        anchor = now
        viewStart = Self.floorToSlot(now.addingTimeInterval(-Self.pastPad))
        clampView()
    }

    func jump(by seconds: TimeInterval) {
        anchor = anchor.addingTimeInterval(seconds)
        viewStart = viewStart.addingTimeInterval(seconds)
        clampView()
        if anchor < viewStart || anchor >= viewEnd { anchor = viewStart.addingTimeInterval(min(Self.pastPad, visibleSpan / 2)) }
    }

    /// Jump to `day`, at the same time of day the cursor is on now. Today goes to now.
    func jump(toDay day: Date) {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) {
            goNow()
            return
        }
        let time = calendar.dateComponents([.hour, .minute], from: anchor)
        let target = calendar.date(bySettingHour: time.hour ?? 20, minute: time.minute ?? 0, second: 0, of: day) ?? day
        anchor = target
        viewStart = Self.floorToSlot(target.addingTimeInterval(-Self.pastPad))
        clampView()
    }

    var anchorDay: Date { Calendar.current.startOfDay(for: anchor) }
}
