import SwiftUI

// Pictures of a match: grounds, shots, formations, drives, win chance. Nothing here depends on either app's theme,
// so Harbor for iPhone and HarborTV share this file; colours and sizes come in through `SportsDrawStyle`.

// MARK: - Colours

struct SportsRGB: Hashable {
    var r: Double, g: Double, b: Double

    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    init?(hex: String) {
        let text = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard text.count == 6, let v = UInt32(text, radix: 16) else { return nil }
        self.init(Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }
    /// WCAG relative luminance.
    var luminance: Double {
        func f(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)
    }
    func mixed(_ other: SportsRGB, _ t: Double) -> SportsRGB {
        SportsRGB(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t)
    }
    /// The same hue, bright enough to read on a dark page.
    var readable: SportsRGB {
        var out = self
        var step = 0.0
        while out.luminance < 0.13, step < 1 { step += 0.08; out = mixed(SportsRGB(1, 1, 1), step) }
        return out
    }
    /// The same hue, dark enough for white text: white kits would otherwise wash a card out.
    var backdrop: SportsRGB {
        var out = readable
        while out.luminance > 0.2 { out = out.mixed(SportsRGB(0, 0, 0), 0.1) }
        return out
    }
    func distance(_ o: SportsRGB) -> Double {
        let mean = (r + o.r) / 2, dr = r - o.r, dg = g - o.g, db = b - o.b
        return ((2 + mean) * dr * dr + 4 * dg * dg + (3 - mean) * db * db).squareRoot()
    }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
    /// Black or white, whichever reads on top.
    var ink: Color { luminance > 0.36 ? .black.opacity(0.85) : .white }
}

/// The two teams' colours, readable on a dark page and never mistakable for each other.
struct SportsTint: Hashable {
    var home: SportsRGB
    var away: SportsRGB

    static let plain = SportsTint(home: SportsRGB(0.93, 0.66, 0.36), away: SportsRGB(0.45, 0.70, 0.95))

    init(home: SportsRGB, away: SportsRGB) { self.home = home; self.away = away }

    init(_ game: SportsGame) {
        func options(_ side: SportsSide) -> [SportsRGB] {
            let published = [side.color, side.altColor].compactMap(SportsRGB.init(hex:))
            // A near-black first colour loses to a usable second one.
            let usable = published.filter { $0.luminance >= 0.03 }
            return (usable + published).map(\.readable)
        }
        let h = options(game.home).first ?? Self.plain.home
        let choices = options(game.away) + [Self.plain.away, SportsRGB(0.86, 0.87, 0.9), Self.plain.home]
        self.init(home: h, away: choices.first { $0.distance(h) > 0.75 } ?? choices[0])
    }

    subscript(_ side: SportsTeamSide) -> SportsRGB { side == .home ? home : away }
}

struct SportsDrawStyle {
    var ink: Color
    var muted: Color
    var panel: Color
    var tint: SportsTint
    /// 1 on a phone; larger for a room.
    var scale: CGFloat = 1

    func color(_ side: SportsTeamSide?) -> Color { side.map { tint[$0].color } ?? muted }
}

// MARK: - Grounds

enum SportsGroundKind: Hashable {
    case pitch, court, rink, ballpark, gridiron

    /// Length over width with the ground on its side.
    var aspect: CGFloat {
        switch self {
        case .pitch: return 105.0 / 68
        case .court: return 94.0 / 50
        case .rink: return 200.0 / 85
        case .ballpark: return 0.98 / 0.76
        case .gridiron: return 120.0 / 53.3
        }
    }

    init?(group: String) {
        switch group {
        case "soccer": self = .pitch
        case "basketball": self = .court
        case "hockey": self = .rink
        case "baseball", "softball": self = .ballpark
        case "football": self = .gridiron
        default: return nil
        }
    }

    /// Where a stored place falls on the drawing.
    func point(_ p: SportsPoint, in size: CGSize, upright: Bool = false) -> CGPoint {
        if self == .ballpark {
            return CGPoint(x: (p.x - 0.01) / 0.98 * size.width, y: (p.y - 0.10) / 0.76 * size.height)
        }
        return upright ? CGPoint(x: p.y * size.width, y: (1 - p.x) * size.height) : CGPoint(x: p.x * size.width, y: p.y * size.height)
    }
}

/// The ground itself: lines only, over a deep tint of its usual colour.
struct SportsGround: View {
    let kind: SportsGroundKind
    var upright = false
    var homeEnd: Color? = nil
    var awayEnd: Color? = nil

    private var base: Color {
        switch kind {
        case .pitch, .gridiron, .ballpark: return Color(.sRGB, red: 0.085, green: 0.175, blue: 0.125)
        case .court: return Color(.sRGB, red: 0.20, green: 0.145, blue: 0.10)
        case .rink: return Color(.sRGB, red: 0.10, green: 0.145, blue: 0.195)
        }
    }

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(base))
            let length = upright ? size.height : size.width
            let line = GraphicsContext.Shading.color(.white.opacity(0.26))
            let width = max(1, length / 420)
            // Drawn lying down, then stood up when asked.
            var c = ctx
            var s = size
            if upright {
                c.translateBy(x: 0, y: size.height)
                c.rotate(by: .degrees(-90))
                s = CGSize(width: size.height, height: size.width)
            }
            switch kind {
            case .pitch: Self.pitch(c, s, line, width)
            case .court: Self.court(c, s, line, width)
            case .rink: Self.rink(c, s, width)
            case .ballpark: Self.ballpark(c, s, line, width)
            case .gridiron: gridiron(c, s, line, width)
            }
        }
        .accessibilityHidden(true)
    }

    private static func pitch(_ c: GraphicsContext, _ s: CGSize, _ line: GraphicsContext.Shading, _ w: CGFloat) {
        let m = s.width / 105
        for i in stride(from: 0, to: 12, by: 2) {
            c.fill(Path(CGRect(x: CGFloat(i) * s.width / 12, y: 0, width: s.width / 12, height: s.height)), with: .color(.white.opacity(0.022)))
        }
        var p = Path()
        p.addRect(CGRect(x: 0, y: 0, width: s.width, height: s.height).insetBy(dx: w / 2, dy: w / 2))
        p.move(to: CGPoint(x: s.width / 2, y: 0)); p.addLine(to: CGPoint(x: s.width / 2, y: s.height))
        let r = 9.15 * m
        p.addEllipse(in: CGRect(x: s.width / 2 - r, y: s.height / 2 - r, width: 2 * r, height: 2 * r))
        for left in [true, false] {
            for (deep, wide) in [(16.5, 40.32), (5.5, 18.32)] {
                let d = deep * m, h = wide * m
                p.addRect(CGRect(x: left ? 0 : s.width - d, y: (s.height - h) / 2, width: d, height: h))
            }
            let spot = CGPoint(x: left ? 11 * m : s.width - 11 * m, y: s.height / 2)
            let reach = acos(5.5 / 9.15)
            p.move(to: CGPoint(x: spot.x + (left ? 1 : -1) * cos(reach) * r, y: spot.y - sin(reach) * r))
            p.addArc(center: spot, radius: r, startAngle: .radians(left ? -reach : .pi + reach), endAngle: .radians(left ? reach : .pi - reach), clockwise: !left)
            c.fill(Path(ellipseIn: CGRect(x: spot.x - w, y: spot.y - w, width: 2 * w, height: 2 * w)), with: line)
            let goal = 7.32 * m
            c.fill(Path(CGRect(x: left ? 0 : s.width - 3 * w, y: (s.height - goal) / 2, width: 3 * w, height: goal)), with: .color(.white.opacity(0.75)))
        }
        c.stroke(p, with: line, lineWidth: w)
    }

    private static func court(_ c: GraphicsContext, _ s: CGSize, _ line: GraphicsContext.Shading, _ w: CGFloat) {
        let f = s.width / 94
        var p = Path()
        p.addRect(CGRect(origin: .zero, size: s).insetBy(dx: w / 2, dy: w / 2))
        p.move(to: CGPoint(x: s.width / 2, y: 0)); p.addLine(to: CGPoint(x: s.width / 2, y: s.height))
        p.addEllipse(in: CGRect(x: s.width / 2 - 6 * f, y: s.height / 2 - 6 * f, width: 12 * f, height: 12 * f))
        for left in [true, false] {
            func x(_ feet: CGFloat) -> CGFloat { left ? feet * f : s.width - feet * f }
            p.addRect(CGRect(x: min(x(0), x(19)), y: 17 * f, width: 19 * f, height: 16 * f))
            p.addEllipse(in: CGRect(x: x(19) - 6 * f, y: 19 * f, width: 12 * f, height: 12 * f))
            let hoop = CGPoint(x: x(5.25), y: s.height / 2)
            // Three-point line: straight for 14 ft, then 23.75 ft from the hoop.
            let reach = 23.75 * f, side = 22 * f
            let turn = asin(side / reach)
            p.move(to: CGPoint(x: x(0), y: hoop.y - side))
            p.addLine(to: CGPoint(x: hoop.x + (left ? 1 : -1) * cos(turn) * reach, y: hoop.y - side))
            p.addArc(center: hoop, radius: reach, startAngle: .radians(left ? -turn : .pi + turn), endAngle: .radians(left ? turn : .pi - turn), clockwise: !left)
            p.addLine(to: CGPoint(x: x(0), y: hoop.y + side))
            c.stroke(Path(ellipseIn: CGRect(x: hoop.x - 0.9 * f, y: hoop.y - 0.9 * f, width: 1.8 * f, height: 1.8 * f)), with: .color(.orange.opacity(0.9)), lineWidth: w * 1.4)
            var board = Path()
            board.move(to: CGPoint(x: x(4), y: hoop.y - 3 * f)); board.addLine(to: CGPoint(x: x(4), y: hoop.y + 3 * f))
            c.stroke(board, with: .color(.white.opacity(0.6)), lineWidth: w * 1.4)
        }
        c.stroke(p, with: line, lineWidth: w)
    }

    private static func rink(_ c: GraphicsContext, _ s: CGSize, _ w: CGFloat) {
        let f = s.width / 200
        func upright(_ x: CGFloat) -> Path { Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: s.height)) } }
        let red = GraphicsContext.Shading.color(Color(.sRGB, red: 0.85, green: 0.3, blue: 0.3).opacity(0.65))
        let blue = GraphicsContext.Shading.color(Color(.sRGB, red: 0.35, green: 0.55, blue: 0.95).opacity(0.75))
        c.stroke(upright(s.width / 2), with: red, lineWidth: w * 1.8)
        for x in [75.0, 125.0] { c.stroke(upright(x * f), with: blue, lineWidth: w * 1.8) }
        for x in [11.0, 189.0] { c.stroke(upright(x * f), with: red, lineWidth: w) }
        c.stroke(Path(ellipseIn: CGRect(x: s.width / 2 - 15 * f, y: s.height / 2 - 15 * f, width: 30 * f, height: 30 * f)), with: blue, lineWidth: w)
        for x in [31.0, 169.0] {
            for y in [20.5, 64.5] {
                c.stroke(Path(ellipseIn: CGRect(x: (x - 15) * f, y: (y - 15) * f, width: 30 * f, height: 30 * f)), with: red, lineWidth: w)
            }
        }
        for left in [true, false] {
            let x = left ? 11 * f : 189 * f
            var crease = Path()
            crease.addArc(center: CGPoint(x: x, y: s.height / 2), radius: 6 * f, startAngle: .degrees(left ? -90 : 90), endAngle: .degrees(left ? 90 : 270), clockwise: false)
            c.fill(crease, with: .color(.blue.opacity(0.35)))
            c.stroke(Path(CGRect(x: left ? x - 3.4 * f : x, y: s.height / 2 - 3 * f, width: 3.4 * f, height: 6 * f)), with: .color(.white.opacity(0.7)), lineWidth: w)
        }
    }

    private static func ballpark(_ c: GraphicsContext, _ s: CGSize, _ line: GraphicsContext.Shading, _ w: CGFloat) {
        // 625 feet across the stored square; home plate where the feed puts it.
        func at(_ feetRight: CGFloat, _ feetOut: CGFloat) -> CGPoint {
            SportsGroundKind.ballpark.point(SportsPoint(x: 0.5016 + feetRight / 625, y: 0.793 - feetOut / 625), in: s)
        }
        let home = at(0, 0)
        func fence(_ degrees: Double) -> Double { 400 - 70 * pow(abs(degrees) / 45, 2) }
        func ring(_ scale: Double) -> Path {
            Path { p in
                p.move(to: home)
                for step in -45...45 {
                    let a = Double(step) * .pi / 180, d = fence(Double(step)) * scale
                    p.addLine(to: at(sin(a) * d, cos(a) * d))
                }
                p.closeSubpath()
            }
        }
        c.fill(ring(1), with: .color(.white.opacity(0.05)))
        c.stroke(ring(1), with: line, lineWidth: w)
        c.fill(Path { p in
            p.move(to: home)
            for step in stride(from: -45, through: 45, by: 3) {
                let a = Double(step) * .pi / 180
                p.addLine(to: at(sin(a) * 150, cos(a) * 150))
            }
            p.closeSubpath()
        }, with: .color(Color(.sRGB, red: 0.42, green: 0.28, blue: 0.18).opacity(0.55)))
        let d = 90 / 2.0.squareRoot()
        let bases = [home, at(d, d), at(0, 2 * d), at(-d, d)]
        c.fill(Path { $0.addLines(bases); $0.closeSubpath() }, with: .color(Color(.sRGB, red: 0.085, green: 0.2, blue: 0.14)))
        c.stroke(Path { $0.addLines(bases); $0.closeSubpath() }, with: line, lineWidth: w)
        for b in bases {
            c.fill(Path(CGRect(x: b.x - 2 * w, y: b.y - 2 * w, width: 4 * w, height: 4 * w)), with: .color(.white.opacity(0.8)))
        }
    }

    private func gridiron(_ c: GraphicsContext, _ s: CGSize, _ line: GraphicsContext.Shading, _ w: CGFloat) {
        let yard = s.width / 120
        for (color, x) in [(homeEnd, 0.0), (awayEnd, 110.0)] {
            c.fill(Path(CGRect(x: x * yard, y: 0, width: 10 * yard, height: s.height)), with: .color((color ?? .white).opacity(color == nil ? 0.08 : 0.5)))
        }
        for n in stride(from: 0, through: 100, by: 5) {
            let x = (CGFloat(n) + 10) * yard
            c.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: s.height)) },
                     with: .color(.white.opacity(n % 10 == 0 ? 0.26 : 0.1)), lineWidth: n == 0 || n == 100 ? w * 2 : w)
            if n % 10 == 0, n > 0, n < 100 {
                let label = Text("\(n <= 50 ? n : 100 - n)").font(.system(size: s.height * 0.085, weight: .bold)).foregroundColor(.white.opacity(0.32))
                c.draw(label, at: CGPoint(x: x, y: s.height * 0.9))
                c.draw(label, at: CGPoint(x: x, y: s.height * 0.1))
            }
        }
    }
}

// MARK: - Shots and hits

/// Every published shot where it was taken. Filled means it counted, a ring means it did not.
struct SportsShotMap: View {
    let kind: SportsGroundKind
    let shots: [SportsPlay]
    let style: SportsDrawStyle
    var selected: String? = nil
    var onPick: ((SportsPlay) -> Void)? = nil

    private var radius: CGFloat { (shots.count > 70 ? 3.2 : kind == .ballpark ? 4.2 : 5) * style.scale }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                SportsGround(kind: kind)
                Canvas { ctx, _ in
                    // Scores go on top of misses, the picked one on top of everything.
                    let ordered = shots.filter { !counts($0) } + shots.filter(counts)
                    for shot in ordered where shot.id != selected { draw(shot, ctx, size, picked: false) }
                    if let shot = shots.first(where: { $0.id == selected }) { draw(shot, ctx, size, picked: true) }
                }
            }
            #if os(iOS)
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                guard let onPick else { return }
                func gap(_ s: SportsPlay) -> CGFloat {
                    let p = kind.point(s.place!, in: size)
                    return hypot(p.x - location.x, p.y - location.y)
                }
                if let near = shots.filter({ $0.place != nil }).min(by: { gap($0) < gap($1) }), gap(near) < 34 { onPick(near) }
            }
            #endif
        }
        .aspectRatio(kind.aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: (kind == .rink ? 26 : 10) * style.scale, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(summary)
    }

    private func counts(_ s: SportsPlay) -> Bool { s.kind.isScore || s.kind == .hit }

    private var summary: String {
        let scored = shots.filter(counts).count
        return kind == .ballpark ? "Hit map: \(scored) hits, \(shots.count - scored) outs" : "Shot map: \(shots.count) shots, \(scored) scored"
    }

    private func draw(_ shot: SportsPlay, _ ctx: GraphicsContext, _ size: CGSize, picked: Bool) {
        guard let place = shot.place else { return }
        let p = kind.point(place, in: size)
        let color = style.color(shot.side)
        let big = (shot.kind == .goal && kind != .court) || shot.title.lowercased().contains("home run")
        let r = radius * (picked ? 1.7 : big ? 1.35 : 1)
        if picked, kind == .pitch || kind == .ballpark {
            // Where it went: the published end of a soccer shot, or the path from the plate.
            let from = kind == .ballpark ? kind.point(SportsPoint(x: 0.5016, y: 0.793), in: size) : p
            let to = kind == .ballpark ? p : shot.end.map { kind.point($0, in: size) } ?? p
            ctx.stroke(Path { $0.move(to: from); $0.addLine(to: to) }, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 1.4 * style.scale, dash: [4 * style.scale, 3 * style.scale]))
        }
        let dot = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        if counts(shot) {
            ctx.fill(dot, with: .color(color))
            ctx.stroke(dot, with: .color(.white), lineWidth: (picked ? 2.4 : big ? 1.8 : 0.8) * style.scale)
        } else {
            if shot.kind == .onTarget { ctx.fill(dot, with: .color(color.opacity(0.5))) } else { ctx.fill(dot, with: .color(.black.opacity(0.25))) }
            ctx.stroke(dot, with: .color(picked ? .white : color), lineWidth: (picked ? 2.4 : 1.5) * style.scale)
        }
    }
}

// MARK: - Formation

/// Both starting elevens where their formations put them. Built from the published formation, not from tracking.
struct SportsFormationPitch: View {
    let home: [SportsFormationSpot]
    let away: [SportsFormationSpot]
    let style: SportsDrawStyle
    var upright = true
    var onPick: ((SportsMatchPlayer) -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack {
                SportsGround(kind: .pitch, upright: upright)
                ForEach(home) { spot in marker(spot, .home, geo.size) }
                ForEach(away) { spot in marker(spot, .away, geo.size) }
            }
        }
        .aspectRatio(upright ? 0.66 : SportsGroundKind.pitch.aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12 * style.scale, style: .continuous))
    }

    @ViewBuilder
    private func marker(_ spot: SportsFormationSpot, _ side: SportsTeamSide, _ size: CGSize) -> some View {
        let own = SportsPoint(x: 0.03 + spot.x * 0.425, y: 0.04 + spot.y * 0.92)
        let p = SportsGroundKind.pitch.point(side == .home ? own : own.turned, in: size, upright: upright)
        let cell = SportsFormationMarker(player: spot.player, tint: style.tint[side], scale: style.scale)
        Group {
            if let onPick { Button { onPick(spot.player) } label: { cell }.buttonStyle(.plain) } else { cell }
        }
        .position(x: p.x, y: p.y)
    }
}

struct SportsFormationMarker: View {
    let player: SportsMatchPlayer
    let tint: SportsRGB
    var scale: CGFloat = 1

    private var surname: String { player.name.split(separator: " ").last.map(String.init) ?? player.name }

    var body: some View {
        VStack(spacing: 2 * scale) {
            Text(player.jersey.isEmpty ? "•" : player.jersey)
                .font(.system(size: 12 * scale, weight: .bold)).monospacedDigit()
                .foregroundStyle(tint.ink)
                .frame(width: 26 * scale, height: 26 * scale)
                .background(tint.color, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: scale))
                .overlay(alignment: .topTrailing) { badges.offset(x: 9 * scale, y: -4 * scale) }
                .overlay(alignment: .bottomTrailing) {
                    if player.substitutedOut {
                        Image(systemName: "arrow.down.circle.fill").font(.system(size: 11 * scale))
                            .symbolRenderingMode(.palette).foregroundStyle(.white, .red).offset(x: 6 * scale, y: 3 * scale)
                    }
                }
            Text(surname).font(.system(size: 10 * scale, weight: .semibold)).foregroundStyle(.white)
                .lineLimit(1).shadow(color: .black.opacity(0.8), radius: 2)
        }
        .frame(width: 74 * scale)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var badges: some View {
        HStack(spacing: 1 * scale) {
            if player.goals > 0 {
                HStack(spacing: 0) {
                    Image(systemName: "soccerball")
                    if player.goals > 1 { Text("\(player.goals)") }
                }
                .font(.system(size: 9 * scale, weight: .bold)).foregroundStyle(.black)
                .padding(1.5 * scale).background(.white, in: Capsule())
            }
            if player.redCards > 0 || player.yellowCards > 0 {
                RoundedRectangle(cornerRadius: 1).fill(player.redCards > 0 ? .red : .yellow).frame(width: 7 * scale, height: 10 * scale)
            }
        }
    }

    private var label: String {
        var parts = [player.name]
        if !player.position.isEmpty { parts.append(player.position) }
        if player.goals > 0 { parts.append("\(player.goals) goals") }
        if player.redCards > 0 { parts.append("sent off") } else if player.yellowCards > 0 { parts.append("booked") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Pressure

/// Who was on top, five minutes at a time: home above the line, away below.
struct SportsPressureChart: View {
    let bars: [SportsPressureBar]
    let goals: [SportsPlay]
    let style: SportsDrawStyle

    var body: some View {
        Canvas { ctx, size in
            let top = max(1, bars.map { max($0.home, $0.away) }.max() ?? 1)
            let slots = CGFloat(max(18, bars.count))
            let step = size.width / slots, mid = size.height / 2, reach = mid - 12 * style.scale
            for bar in bars {
                let x = CGFloat(bar.minute / 5) * step
                for (value, side) in [(bar.home, SportsTeamSide.home), (bar.away, .away)] where value > 0 {
                    let h = max(3, reach * value / top)
                    let rect = CGRect(x: x + step * 0.12, y: side == .home ? mid - h : mid + 1, width: step * 0.76, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 2 * style.scale), with: .color(style.color(side)))
                }
            }
            ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: mid)); $0.addLine(to: CGPoint(x: size.width, y: mid)) }, with: .color(style.muted.opacity(0.5)), lineWidth: 1)
            let half = 9 * step
            ctx.stroke(Path { $0.move(to: CGPoint(x: half, y: 0)); $0.addLine(to: CGPoint(x: half, y: size.height)) },
                       with: .color(style.muted.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            for goal in goals {
                guard let minute = goal.minute, let side = goal.side else { continue }
                let x = min(size.width - 7, max(7, CGFloat(minute) / 5 * step))
                ctx.draw(Text(Image(systemName: "soccerball")).font(.system(size: 10 * style.scale)).foregroundColor(style.ink),
                         at: CGPoint(x: x, y: side == .home ? 6 * style.scale : size.height - 6 * style.scale))
            }
        }
        .frame(height: 92 * style.scale)
        .accessibilityElement()
        .accessibilityLabel("Pressure through the match")
    }
}

// MARK: - Win chance

/// The home team's chance of winning after every play.
struct SportsWinChart: View {
    let points: [SportsWinPoint]
    let style: SportsDrawStyle
    var marker: Int? = nil

    var body: some View {
        Canvas { ctx, size in
            guard points.count > 1 else { return }
            let mid = size.height / 2
            func at(_ i: Int) -> CGPoint {
                CGPoint(x: size.width * CGFloat(i) / CGFloat(points.count - 1), y: size.height * (1 - points[i].home))
            }
            var curve = Path()
            curve.move(to: at(0))
            for i in points.indices.dropFirst() { curve.addLine(to: at(i)) }
            var area = curve
            area.addLine(to: CGPoint(x: size.width, y: mid)); area.addLine(to: CGPoint(x: 0, y: mid)); area.closeSubpath()
            for (side, rect) in [(SportsTeamSide.home, CGRect(x: 0, y: 0, width: size.width, height: mid)),
                                 (.away, CGRect(x: 0, y: mid, width: size.width, height: mid))] {
                var half = ctx
                half.clip(to: Path(rect))
                half.fill(area, with: .color(style.color(side).opacity(0.32)))
                half.stroke(curve, with: .color(style.color(side)), style: StrokeStyle(lineWidth: 2 * style.scale, lineJoin: .round))
            }
            for (y, dash) in [(mid, false), (size.height * 0.25, true), (size.height * 0.75, true)] {
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                           with: .color(style.muted.opacity(dash ? 0.2 : 0.5)), style: StrokeStyle(lineWidth: 1, dash: dash ? [3, 4] : []))
            }
            let i = min(points.count - 1, max(0, marker ?? points.count - 1))
            let p = at(i)
            if marker != nil {
                ctx.stroke(Path { $0.move(to: CGPoint(x: p.x, y: 0)); $0.addLine(to: CGPoint(x: p.x, y: size.height)) }, with: .color(style.ink.opacity(0.5)), lineWidth: 1)
            }
            let r = 4.5 * style.scale
            let dot = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            ctx.fill(dot, with: .color(style.color(points[i].home >= 0.5 ? .home : .away)))
            ctx.stroke(dot, with: .color(.white), lineWidth: 1.5 * style.scale)
        }
        .accessibilityElement()
        .accessibilityLabel("Win chance")
        .accessibilityValue(points.last.map { "Home \(Int(($0.home * 100).rounded())) percent" } ?? "")
    }
}

// MARK: - American football

/// The field with the ball, the first-down line and the current possession. Home attacks to the right.
struct SportsGridironView: View {
    let game: SportsGame
    let situation: SportsFootballSituation?
    let drive: SportsDrive?
    let style: SportsDrawStyle

    private var side: SportsTeamSide? {
        if let id = situation?.possessionTeamID { return id == game.home.id ? .home : id == game.away.id ? .away : drive?.side }
        return drive?.side
    }

    var body: some View {
        ZStack {
            SportsGround(kind: .gridiron, homeEnd: style.color(.home), awayEnd: style.color(.away))
            Canvas { ctx, size in
                let yard = size.width / 120
                func x(_ y: Double) -> CGFloat { (CGFloat(min(100, max(0, y))) + 10) * yard }
                for (name, at, turn) in [(game.home.shortName, 5.0, -90.0), (game.away.shortName, 115.0, 90.0)] {
                    var c = ctx
                    c.translateBy(x: at * yard, y: size.height / 2)
                    c.rotate(by: .degrees(turn))
                    c.draw(Text(name.uppercased()).font(.system(size: 6.2 * yard, weight: .heavy)).foregroundColor(.white.opacity(0.9)), at: .zero)
                }
                let forward: CGFloat = side == .away ? -1 : 1
                let color = style.color(side)
                let y = size.height / 2
                let ball = situation?.yard ?? drive?.endYard
                if let start = drive?.startYard, let ball {
                    let a = min(x(start), x(ball)), b = max(x(start), x(ball))
                    ctx.fill(Path(CGRect(x: a, y: 0, width: b - a, height: size.height)), with: .color(color.opacity(0.22)))
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x(start), y: 0)); $0.addLine(to: CGPoint(x: x(start), y: size.height)) },
                               with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: 1.5 * style.scale, dash: [4, 3]))
                }
                if let ball {
                    if let distance = situation?.distance, situation?.down ?? 0 > 0 {
                        let first = x(ball + Double(forward) * Double(distance))
                        ctx.stroke(Path { $0.move(to: CGPoint(x: first, y: 0)); $0.addLine(to: CGPoint(x: first, y: size.height)) }, with: .color(.yellow), lineWidth: 2 * style.scale)
                    }
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x(ball), y: 0)); $0.addLine(to: CGPoint(x: x(ball), y: size.height)) }, with: .color(.white.opacity(0.9)), lineWidth: 1.5 * style.scale)
                    let tip = x(ball) + forward * 22 * style.scale
                    ctx.stroke(Path { p in
                        p.move(to: CGPoint(x: x(ball) + forward * 10 * style.scale, y: y)); p.addLine(to: CGPoint(x: tip, y: y))
                        p.move(to: CGPoint(x: tip - forward * 5 * style.scale, y: y - 4 * style.scale)); p.addLine(to: CGPoint(x: tip, y: y))
                        p.addLine(to: CGPoint(x: tip - forward * 5 * style.scale, y: y + 4 * style.scale))
                    }, with: .color(.white), style: StrokeStyle(lineWidth: 2 * style.scale, lineCap: .round, lineJoin: .round))
                    let w = 15 * style.scale, h = 9 * style.scale
                    let oval = Path(ellipseIn: CGRect(x: x(ball) - w / 2, y: y - h / 2, width: w, height: h))
                    ctx.fill(oval, with: .color(Color(.sRGB, red: 0.6, green: 0.33, blue: 0.17)))
                    ctx.stroke(oval, with: .color(.white), lineWidth: 1.2 * style.scale)
                }
            }
        }
        .aspectRatio(SportsGroundKind.gridiron.aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10 * style.scale, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(situation?.text ?? "Football field")
    }
}

/// One possession as an arrow along a hundred yards.
struct SportsDriveBar: View {
    let drive: SportsDrive
    let style: SportsDrawStyle

    var body: some View {
        Canvas { ctx, size in
            let y = size.height / 2
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: y - 2 * style.scale, width: size.width, height: 4 * style.scale), cornerRadius: 2), with: .color(style.muted.opacity(0.22)))
            for n in [25.0, 50, 75] {
                ctx.fill(Path(CGRect(x: size.width * n / 100, y: 0, width: 1, height: size.height)), with: .color(style.muted.opacity(n == 50 ? 0.5 : 0.25)))
            }
            guard let start = drive.startYard, let end = drive.endYard else { return }
            let a = size.width * start / 100
            let b = size.width * (drive.result.lowercased().contains("touchdown") ? (drive.side == .away ? 0 : 100) : end) / 100
            let color = style.color(drive.side)
            ctx.stroke(Path { $0.move(to: CGPoint(x: a, y: y)); $0.addLine(to: CGPoint(x: b, y: y)) }, with: .color(color), style: StrokeStyle(lineWidth: 6 * style.scale, lineCap: .round))
            let r = (drive.isScore ? 6 : 4.5) * style.scale
            let c = CGPoint(x: min(size.width - r, max(r, b)), y: y)
            let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            ctx.fill(dot, with: .color(drive.isScore ? .white : color))
            ctx.stroke(dot, with: .color(drive.isScore ? color : .white.opacity(0.7)), lineWidth: 2 * style.scale)
        }
        .frame(height: 16 * style.scale)
        .accessibilityHidden(true)
    }
}

// MARK: - Baseball

/// Who is on base, and the count.
struct SportsDiamondView: View {
    let diamond: SportsDiamond
    let style: SportsDrawStyle

    var body: some View {
        HStack(spacing: 22 * style.scale) {
            ZStack {
                base(diamond.second).offset(y: -18 * style.scale)
                base(diamond.third).offset(x: -20 * style.scale, y: 2 * style.scale)
                base(diamond.first).offset(x: 20 * style.scale, y: 2 * style.scale)
            }
            .frame(width: 70 * style.scale, height: 62 * style.scale)
            VStack(alignment: .leading, spacing: 6 * style.scale) {
                count("B", diamond.balls, of: 4, .green)
                count("S", diamond.strikes, of: 3, .yellow)
                count("O", diamond.outs, of: 3, .red)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(diamond.balls) balls, \(diamond.strikes) strikes, \(diamond.outs) outs")
    }

    private func base(_ on: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3 * style.scale)
            .fill(on ? Color.yellow : Color.clear)
            .strokeBorder(on ? Color.yellow : style.muted, lineWidth: 2 * style.scale)
            .frame(width: 20 * style.scale, height: 20 * style.scale)
            .rotationEffect(.degrees(45))
    }

    private func count(_ label: String, _ value: Int, of total: Int, _ color: Color) -> some View {
        HStack(spacing: 5 * style.scale) {
            Text(label).font(.system(size: 12 * style.scale, weight: .bold)).foregroundStyle(style.muted).frame(width: 14 * style.scale)
            ForEach(0..<total, id: \.self) { i in
                Circle().fill(i < value ? color : style.muted.opacity(0.25)).frame(width: 9 * style.scale, height: 9 * style.scale)
            }
        }
    }
}

// MARK: - Side-by-side numbers

struct SportsCompareBar: View {
    let row: SportsComparison
    let style: SportsDrawStyle

    var body: some View {
        VStack(spacing: 6 * style.scale) {
            HStack {
                Text(row.home).fontWeight(row.homeValue > row.awayValue ? .bold : .regular)
                    .foregroundStyle(row.homeValue >= row.awayValue ? style.ink : style.muted)
                Spacer()
                Text(row.label).foregroundStyle(style.muted)
                Spacer()
                Text(row.away).fontWeight(row.awayValue > row.homeValue ? .bold : .regular)
                    .foregroundStyle(row.awayValue >= row.homeValue ? style.ink : style.muted)
            }
            .font(.system(size: 14 * style.scale)).monospacedDigit()
            GeometryReader { geo in
                let gap = 3 * style.scale
                let room = geo.size.width - gap
                let empty = row.homeValue + row.awayValue <= 0
                HStack(spacing: gap) {
                    Capsule().fill(empty ? style.muted.opacity(0.25) : style.color(.home)).frame(width: max(0, room * (empty ? 0.5 : row.homeShare)))
                    Capsule().fill(empty ? style.muted.opacity(0.25) : style.color(.away))
                }
            }
            .frame(height: 6 * style.scale)
        }
        .accessibilityElement()
        .accessibilityLabel("\(row.label): \(row.home) to \(row.away)")
    }
}

/// W D L squares, newest last.
struct SportsFormStrip: View {
    let games: [SportsFormGame]
    var size: CGFloat = 24

    var body: some View {
        HStack(spacing: size * 0.2) {
            ForEach(games) { game in
                Text(game.result.rawValue).font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(game.result == .win ? Color(.sRGB, red: 0.16, green: 0.55, blue: 0.33)
                                : game.result == .loss ? Color(.sRGB, red: 0.70, green: 0.24, blue: 0.24) : Color(white: 0.38),
                                in: RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Form: " + games.map { $0.result == .win ? "won" : $0.result == .loss ? "lost" : "drew" }.joined(separator: ", "))
    }
}
