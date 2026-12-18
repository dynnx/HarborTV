import SwiftUI

/// Harbor's color tokens. The names follow the desktop app's CSS variables (--color-canvas, --color-ink …).
struct HarborTheme: Identifiable, Equatable {
    let id: String
    var name: String
    var blurb: String
    var canvas: Color
    var surface: Color
    var elevated: Color
    var raised: Color
    var ink: Color
    var inkMuted: Color
    var inkSubtle: Color
    var edge: Color
    var edgeSoft: Color
    var accent: Color
    var accentSoft: Color
    var danger: Color
    /// Optional second canvas color for a diagonal background wash.
    var canvasEnd: Color? = nil
    /// Text color that reads on top of `accent`.
    var onAccent: Color = .black
    /// Corner radius of cards, in points at 1080p.
    var cardRadius: CGFloat = 14

    /// Dark text on light pages. The player, live TV and the manga reader stay dark whatever this says.
    var isLight = false
    /// Titles in a serif face.
    var serif = false
    /// The custom theme whose picture lies behind the pages (`ThemeStore.image`), and how much the canvas covers it.
    var artID: String? = nil
    var artDim = 0.0
    /// What the viewer changed on the preset (accent, pure black, Christmas), so a change redraws the app.
    var variant = ""

    static func == (a: HarborTheme, b: HarborTheme) -> Bool { a.id == b.id && a.variant == b.variant }

    /// The background every room sits on.
    var background: some View {
        Group {
            if artID != nil {
                ThemeArt(theme: self)
            } else if let canvasEnd {
                LinearGradient(colors: [canvas, canvasEnd], startPoint: .bottomLeading, endPoint: .topTrailing)
            } else {
                canvas
            }
        }
        .ignoresSafeArea()
    }
}

extension Color {
    /// "#rrggbb" or "#rrggbbaa".
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        let r, g, b, a: Double
        if s.count == 8 {
            r = Double((value >> 24) & 0xff) / 255; g = Double((value >> 16) & 0xff) / 255
            b = Double((value >> 8) & 0xff) / 255; a = Double(value & 0xff) / 255
        } else {
            r = Double((value >> 16) & 0xff) / 255; g = Double((value >> 8) & 0xff) / 255
            b = Double(value & 0xff) / 255; a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    /// OKLCH, as used by the desktop theme tokens. `l` 0…1, `c` chroma, `h` hue in degrees.
    init(oklch l: Double, _ c: Double, _ h: Double, alpha: Double = 1) {
        let hr = h * .pi / 180
        let a = c * cos(hr), b = c * sin(hr)
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let l3 = l_ * l_ * l_, m3 = m_ * m_ * m_, s3 = s_ * s_ * s_
        let lr = 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3
        let lg = -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3
        let lb = -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
        func gamma(_ x: Double) -> Double {
            let v = max(0, min(1, x))
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        self.init(.sRGB, red: gamma(lr), green: gamma(lg), blue: gamma(lb), opacity: alpha)
    }
}

extension HarborTheme {
    /// Harbor's standard look: near black with a breath of blue, flat, white as the only accent.
    /// `inkSubtle` stays above 4.5:1 up to `elevated`, so it can be read from a sofa.
    static let studio = HarborTheme(
        id: "studio", name: "Studio", blurb: "Near black, with big artwork.",
        canvas: Color(hex: "#0c0d10"), surface: Color(hex: "#14161a"), elevated: Color(hex: "#1d1f25"),
        raised: Color(hex: "#282b32"), ink: Color(hex: "#f5f6f8"), inkMuted: Color(hex: "#abafb9"),
        inkSubtle: Color(hex: "#9094a0"), edge: .white.opacity(0.10), edgeSoft: .white.opacity(0.06),
        accent: Color(hex: "#ffffff"), accentSoft: .white.opacity(0.14), danger: Color(hex: "#e5484d"),
        onAccent: Color(hex: "#0c0d10"))

    /// The same look in the neutral grey it had at first.
    static let studioGrey = HarborTheme(
        id: "studio-grey", name: "Studio grey", blurb: "The same look in neutral dark grey.",
        canvas: Color(hex: "#1a1a1a"), surface: Color(hex: "#212121"), elevated: Color(hex: "#2b2b2b"),
        raised: Color(hex: "#353535"), ink: Color(hex: "#f2f2f2"), inkMuted: Color(hex: "#b0b0b0"),
        inkSubtle: Color(hex: "#949494"), edge: .white.opacity(0.10), edgeSoft: .white.opacity(0.06),
        accent: Color(hex: "#f2f2f2"), accentSoft: .white.opacity(0.10), danger: Color(hex: "#e5484d"),
        onAccent: Color(hex: "#1a1a1a"))

    /// The old standard look, "Harbor classic". Its layout is the old one too (`Studio.on` is false).
    static let harbor = HarborTheme(
        id: "cool-grey", name: "Harbor classic", blurb: "Harbor's original look.",
        canvas: Color(oklch: 0.18, 0.004, 260), surface: Color(oklch: 0.22, 0.004, 260),
        elevated: Color(oklch: 0.27, 0.004, 260), raised: Color(oklch: 0.32, 0.004, 260),
        ink: Color(oklch: 0.97, 0.003, 260), inkMuted: Color(oklch: 0.72, 0.003, 260),
        inkSubtle: Color(oklch: 0.50, 0.003, 260),
        edge: Color(oklch: 0.36, 0.004, 260, alpha: 0.55), edgeSoft: Color(oklch: 0.36, 0.004, 260, alpha: 0.25),
        accent: Color(oklch: 0.78, 0.13, 60), accentSoft: Color(oklch: 0.78, 0.13, 60, alpha: 0.18),
        danger: Color(oklch: 0.55, 0.18, 25))

    static let nord = HarborTheme(
        id: "nord", name: "Nord", blurb: "Cool grey-blue. Arctic and crisp.",
        canvas: Color(hex: "#2e3440"), surface: Color(hex: "#353a47"), elevated: Color(hex: "#3b4252"),
        raised: Color(hex: "#434c5e"), ink: Color(hex: "#eceff4"), inkMuted: Color(hex: "#d8dee9"),
        inkSubtle: Color(hex: "#8b95a4"), edge: Color(hex: "#4c566a8c"), edgeSoft: Color(hex: "#4c566a40"),
        accent: Color(hex: "#88c0d0"), accentSoft: Color(hex: "#88c0d02e"), danger: Color(hex: "#bf616a"))

    static let stremio = HarborTheme(
        id: "stremio", name: "Stremio", blurb: "Purple accent on an indigo gradient.",
        canvas: Color(hex: "#0c0b11"), surface: Color(hex: "#181434"), elevated: Color(hex: "#1f1b3f"),
        raised: Color(hex: "#2a2358"), ink: .white.opacity(0.9), inkMuted: .white.opacity(0.6),
        inkSubtle: .white.opacity(0.35), edge: .white.opacity(0.14), edgeSoft: .white.opacity(0.06),
        accent: Color(hex: "#7b5bf5"), accentSoft: Color(hex: "#7b5bf5").opacity(0.18), danger: Color(hex: "#dc2626"),
        canvasEnd: Color(hex: "#1a173e"), onAccent: .white)

    static let crunchy = HarborTheme(
        id: "crunch", name: "Crunchy", blurb: "Charcoal with a spice-orange accent. Bold and clean.",
        canvas: Color(hex: "#000000"), surface: Color(hex: "#151515"), elevated: Color(hex: "#272727"),
        raised: Color(hex: "#414141"), ink: .white, inkMuted: Color(hex: "#bbbbbb"), inkSubtle: Color(hex: "#8c8c8c"),
        edge: .white.opacity(0.10), edgeSoft: .white.opacity(0.05),
        accent: Color(hex: "#ff640a"), accentSoft: Color(hex: "#ff640a").opacity(0.18), danger: Color(hex: "#c13937"),
        cardRadius: 4)

    static let royal = HarborTheme(
        id: "tokyo-night", name: "Royal", blurb: "Deep navy with a warm orange accent.",
        canvas: Color(hex: "#0c1118"), surface: Color(hex: "#141a24"), elevated: Color(hex: "#1c2230"),
        raised: Color(hex: "#262d3d"), ink: Color(hex: "#f5f6fa"), inkMuted: Color(hex: "#b8bcca"),
        inkSubtle: Color(hex: "#6d7384"), edge: Color(hex: "#2e3647a0"), edgeSoft: Color(hex: "#2e36474d"),
        accent: Color(hex: "#f08032"), accentSoft: Color(hex: "#f080322e"), danger: Color(hex: "#ef5a5a"))

    static let dracula = HarborTheme(
        id: "dracula", name: "Dracula", blurb: "Violet on graphite, bold accents. Easy on the eyes.",
        canvas: Color(hex: "#282a36"), surface: Color(hex: "#21222c"), elevated: Color(hex: "#44475a"),
        raised: Color(hex: "#565969"), ink: Color(hex: "#f8f8f2"), inkMuted: Color(hex: "#d6d6d0"),
        inkSubtle: Color(hex: "#6272a4"), edge: Color(hex: "#6272a48c"), edgeSoft: Color(hex: "#6272a440"),
        accent: Color(hex: "#bd93f9"), accentSoft: Color(hex: "#bd93f92e"), danger: Color(hex: "#ff5555"))

    static let forest = HarborTheme(
        id: "forest", name: "Forest", blurb: "Greens, low saturation.",
        canvas: Color(oklch: 0.18, 0.018, 145), surface: Color(oklch: 0.22, 0.020, 145),
        elevated: Color(oklch: 0.26, 0.024, 145), raised: Color(oklch: 0.31, 0.026, 145),
        ink: Color(oklch: 0.97, 0.012, 140), inkMuted: Color(oklch: 0.74, 0.020, 140),
        inkSubtle: Color(oklch: 0.52, 0.022, 140),
        edge: Color(oklch: 0.38, 0.028, 145, alpha: 0.55), edgeSoft: Color(oklch: 0.38, 0.028, 145, alpha: 0.25),
        accent: Color(oklch: 0.80, 0.15, 145), accentSoft: Color(oklch: 0.80, 0.15, 145, alpha: 0.18),
        danger: Color(oklch: 0.58, 0.20, 25))

    static let noir = HarborTheme(
        id: "noir", name: "Noir", blurb: "Pure black. Clean.",
        canvas: .black, surface: Color(hex: "#070707"), elevated: Color(hex: "#0e0e0e"), raised: Color(hex: "#1a1a1a"),
        ink: Color(hex: "#f5f5f5"), inkMuted: Color(hex: "#9a9a9a"), inkSubtle: Color(hex: "#555555"),
        edge: .white.opacity(0.08), edgeSoft: .white.opacity(0.03),
        accent: .white, accentSoft: .white.opacity(0.10), danger: Color(hex: "#b94545"), cardRadius: 6)

    static let aurora = HarborTheme(
        id: "aurora", name: "Aurora", blurb: "Sky blue light over a midnight sea.",
        canvas: Color(hex: "#06112a"), surface: Color(hex: "#101b33"), elevated: Color(hex: "#172239"),
        raised: Color(hex: "#212b41"), ink: Color(hex: "#f4f9ff"), inkMuted: Color(hex: "#c7d8ee"),
        inkSubtle: Color(hex: "#7d96bd"), edge: .white.opacity(0.18), edgeSoft: .white.opacity(0.08),
        accent: Color(hex: "#7cd6ff"), accentSoft: Color(hex: "#7cd6ff2e"), danger: Color(hex: "#f87171"),
        canvasEnd: Color(hex: "#13233f"))

    static let minui = HarborTheme(
        id: "minui", name: "MinUI", blurb: "Quiet charcoal with a teal accent.",
        canvas: Color(hex: "#101014"), surface: Color(hex: "#17171c"), elevated: Color(hex: "#1e1e25"),
        raised: Color(hex: "#26262e"), ink: Color(hex: "#f4f4f5"), inkMuted: Color(hex: "#a1a1aa"),
        inkSubtle: Color(hex: "#73737c"), edge: .white.opacity(0.12), edgeSoft: .white.opacity(0.06),
        accent: Color(hex: "#14b8a6"), accentSoft: Color(hex: "#14b8a62e"), danger: Color(hex: "#ef4444"), cardRadius: 10)

    static let midnight = HarborTheme(
        id: "midnight", name: "Midnight", blurb: "Ink blue with a soft violet glow.",
        canvas: Color(hex: "#090b14"), surface: Color(hex: "#10131f"), elevated: Color(hex: "#181c2c"),
        raised: Color(hex: "#22273b"), ink: Color(hex: "#f2f3fa"), inkMuted: Color(hex: "#b3b7cc"),
        inkSubtle: Color(hex: "#686d86"), edge: Color(hex: "#30364fa0"), edgeSoft: Color(hex: "#30364f4d"),
        accent: Color(hex: "#8ea2ff"), accentSoft: Color(hex: "#8ea2ff2e"), danger: Color(hex: "#f0616d"))

    static let velvet = HarborTheme(
        id: "velvet", name: "Velvet", blurb: "Deep plum, candlelight gold.",
        canvas: Color(hex: "#160c1b"), surface: Color(hex: "#1f1226"), elevated: Color(hex: "#2b1934"),
        raised: Color(hex: "#382242"), ink: Color(hex: "#f6efe3"), inkMuted: Color(hex: "#c4b6a2"),
        inkSubtle: Color(hex: "#8d7f74"), edge: Color(hex: "#d4b5622e"), edgeSoft: Color(hex: "#d4b56214"),
        accent: Color(hex: "#d4b562"), accentSoft: Color(hex: "#d4b5622e"), danger: Color(hex: "#e5484d"))

    static let presets: [HarborTheme] = [studio, studioGrey, harbor, nord, stremio, crunchy, royal, dracula, forest, noir, aurora, minui, velvet, midnight]

    /// The theme chosen in Settings for the active profile, as its pages show it.
    static var current: HarborTheme { dressed(named(AppSettings.shared[.themeID])) }

    /// The same, but always dark and without a background picture: for the player, live TV and the manga reader.
    static func preset(_ id: String) -> HarborTheme {
        var theme = named(id)
        if theme.isLight {
            let chosen = theme
            theme = standard
            theme.accent = chosen.accent; theme.accentSoft = chosen.accentSoft; theme.onAccent = chosen.onAccent
            theme.variant = "dark:" + chosen.id
        }
        theme.artID = nil
        return dressed(theme)
    }

    /// Studio, or Harbor classic where Studio doesn't show (the classic theme and kids).
    static var standard: HarborTheme { Studio.on ? studio : harbor }

    /// A built-in or custom theme with the colours it came with; the standard one when the id belongs to a theme that is gone.
    static func named(_ id: String) -> HarborTheme {
        if id == studio.id || id == studioGrey.id, AppSettings.shared.activeProfile.isKid { return harbor }
        if let preset = presets.first(where: { $0.id == id }) { return preset }
        return MainActor.assumeIsolated { ThemeStore.shared.customThemes.first { $0.id == id } }.map(HarborTheme.init) ?? standard
    }

    /// Whether this app has the theme. One it lacks (from a newer app's backup) shows as Studio.
    static func isKnown(_ id: String) -> Bool { named(id).id == id }

    /// With the viewer's own accent and pure black, or in Christmas colours in season.
    private static func dressed(_ theme: HarborTheme) -> HarborTheme {
        let settings = AppSettings.shared
        var theme = theme
        if Festive.themeOn {
            theme.wearChristmas()
        } else if let accent = HarborAccent.color(settings[.accentID]) {
            theme.accent = accent
            theme.accentSoft = accent.opacity(0.18)
            theme.onAccent = accent.isBright ? .black : .white
            theme.variant += "accent:" + settings[.accentID]
        }
        if settings[.pureBlack] {
            if theme.isLight { theme.wearDark() }
            theme.canvas = .black
            theme.canvasEnd = nil
            theme.artID = nil
            theme.variant += "|black"
        }
        if Studio.on {
            theme.cardRadius = Studio.cardRadius
            theme.variant += "|studio"
        }
        return theme
    }

    /// The standard surfaces and text, for a light theme on a black page. The accent stays.
    private mutating func wearDark() {
        let dark = HarborTheme.standard
        surface = dark.surface; elevated = dark.elevated; raised = dark.raised
        ink = dark.ink; inkMuted = dark.inkMuted; inkSubtle = dark.inkSubtle
        edge = dark.edge; edgeSoft = dark.edgeSoft
        isLight = false
    }

    /// Deep pine, snow-white text, gold edges and a cranberry accent.
    private mutating func wearChristmas() {
        canvas = Color(oklch: 0.17, 0.028, 165); surface = Color(oklch: 0.21, 0.032, 165)
        elevated = Color(oklch: 0.255, 0.036, 165); raised = Color(oklch: 0.30, 0.04, 165)
        ink = Color(oklch: 0.97, 0.012, 90); inkMuted = Color(oklch: 0.79, 0.022, 120); inkSubtle = Color(oklch: 0.70, 0.024, 130)
        edge = Color(oklch: 0.62, 0.09, 85, alpha: 0.40); edgeSoft = Color(oklch: 0.62, 0.09, 85, alpha: 0.18)
        accent = Color(oklch: 0.62, 0.21, 27); accentSoft = Color(oklch: 0.62, 0.21, 27, alpha: 0.18)
        canvasEnd = nil
        artID = nil
        isLight = false
        onAccent = .white
        variant += "christmas"
    }
}

/// The accent colour the viewer picked instead of the theme's own: a named one, or any "#rrggbb".
enum HarborAccent {
    static let options: [(id: String, name: String, color: Color)] = [
        ("amber", 60.0), ("coral", 35), ("rose", 5), ("violet", 300), ("ocean", 250), ("teal", 200), ("mint", 165), ("lime", 125),
    ].map { (id: $0.0, name: $0.0.capitalized, color: Color(oklch: 0.78, 0.13, $0.1)) }

    static func color(_ id: String) -> Color? {
        if let option = options.first(where: { $0.id == id }) { return option.color }
        return normalized(id).map { Color(hex: $0) }
    }

    static func name(_ id: String) -> String {
        if let option = options.first(where: { $0.id == id }) { return option.name }
        return normalized(id)?.uppercased() ?? "From the theme"
    }

    /// "#rrggbb" for what someone typed ("FF8800", "#ff8800", "f80"), or nil when it is no colour.
    static func normalized(_ text: String) -> String? {
        var hex = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + hex
    }
}

extension Color {
    /// Whether dark text reads better on this colour than white text.
    var isBright: Bool {
        let c = resolve(in: EnvironmentValues())
        return 0.2126 * c.linearRed + 0.7152 * c.linearGreen + 0.0722 * c.linearBlue > 0.3
    }
}

private struct HarborThemeKey: EnvironmentKey {
    static var defaultValue: HarborTheme { .standard }
}

extension EnvironmentValues {
    /// Read with `@Environment(\.theme) private var theme`.
    var theme: HarborTheme {
        get { self[HarborThemeKey.self] }
        set { self[HarborThemeKey.self] = newValue }
    }
}

/// Layout constants for the ten-foot UI (points on a 1920×1080 canvas).
enum Metrics {
    /// Horizontal inset of room content; rows scroll edge to edge and use this as their content margin.
    static let gutter: CGFloat = 80
    /// Margin a room keeps from the screen's left and right edges; backdrops overflow it to bleed.
    static let roomInset: CGFloat = 24
    static var rowSpacing: CGFloat { Studio.on ? 64 : 44 }
    static var cardSpacing: CGFloat { Studio.on ? Studio.cardGap : 36 }
    static var posterSize: CGSize { Studio.on ? CGSize(width: 225, height: 338) : CGSize(width: 220, height: 330) }
    static var landscapeSize: CGSize { Studio.on ? Studio.wideSize : CGSize(width: 400, height: 225) }
    static let heroHeight: CGFloat = 620
}

/// Harbor's type scale.
extension Font {
    static var harborHero: Font { .system(size: Studio.on ? Studio.heroSize : 76, weight: Studio.on ? .semibold : .heavy, design: titleDesign) }
    static var harborTitle: Font { .system(size: Studio.on ? Studio.titleSize : 50, weight: Studio.on ? .semibold : .bold, design: titleDesign) }
    static var harborRowTitle: Font { .system(size: 32, weight: .semibold, design: titleDesign) }
    /// Set by the root with the theme, so titles follow a theme that asks for a serif.
    static var titleDesign: Font.Design = .default
    static let harborBody = Font.system(size: 27, weight: .regular)
    static let harborLabel = Font.system(size: 24, weight: .medium)
    static let harborCaption = Font.system(size: 21, weight: .medium)
    static let harborTiny = Font.system(size: 18, weight: .semibold)
}

extension View {
    /// The theme's accent for everything the system draws. Studio and Studio grey leave the system its own colours: alerts
    /// write their buttons in the tint, and white would vanish on the white button that has focus.
    @MainActor func themeTint(_ theme: HarborTheme) -> some View {
        let chosen = HarborTheme.named(AppSettings.shared[.themeID]).id
        let isStudio = chosen == HarborTheme.studio.id || chosen == HarborTheme.studioGrey.id
        return tint(isStudio ? nil : theme.accent)
    }
}
