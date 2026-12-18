import SwiftUI

// Studio: Harbor's standard look. Flat near-black surfaces, a plain sans face, white as the only accent, big calm artwork.
//
// Rules: no gradients, glows or coloured accents; cards have no borders; badges on artwork are dark translucent pills;
// one white button per view. Colours come from `@Environment(\.theme)`: the other themes only recolour this layout.
//
// Focus: whatever has focus lifts a little and gets a solid ring (`studioFocus`). Buttons also turn white. Things that can
// be chosen (chips, pills) keep their fill, because white means "chosen" there. Full-width rows turn white, without a ring.

enum Studio {
    /// The Studio layout is showing: every theme except Harbor classic, and never for kids.
    /// Reads `AppSettings`, so a view that asks is drawn again when the theme or the profile changes.
    static var on: Bool {
        let settings = AppSettings.shared
        return settings[.themeID] != HarborTheme.harbor.id && !settings.activeProfile.isKid
    }

    // Type sizes. Weights are regular, medium and semibold only.
    static let heroSize: CGFloat = 64
    static let titleSize: CGFloat = 44
    static let sectionSize: CGFloat = 32
    static let bodySize: CGFloat = 26
    static let labelSize: CGFloat = 24
    static let metaSize: CGFloat = 21
    static let microSize: CGFloat = 18

    static let cardRadius: CGFloat = 15
    static let groupRadius: CGFloat = 20
    static let panelRadius: CGFloat = 28
    /// Between cards, and between a row's title and its cards.
    static let cardGap: CGFloat = 21
    static let headerGap: CGFloat = 22
    /// Wide cards everywhere, Continue Watching too.
    static let wideSize = CGSize(width: 405, height: 228)
    /// How much a card lifts: its ring then stays inside the gap to the next card.
    static let cardLift: CGFloat = 1.03

    /// The dark pill on top of artwork, and what dims the page behind a dialog.
    static let onArt = Color.black.opacity(0.68)
    static let scrim = Color.black.opacity(0.62)

    static var reduceMotion: Bool { AppSettings.shared[.reduceMotion] || UIAccessibility.isReduceMotionEnabled }

    /// Whether cards carry the labels Studio leaves off: New, Up next, time left and scores. Every other look always has its own.
    static var cardLabels: Bool { !on || AppSettings.shared[.studioCardLabels] }
}

extension SettingKey where Value == Bool {
    /// Stays on this Apple TV, like the same setting on Google TV.
    static let studioCardLabels = SettingKey("appearance.studioCardLabels", default: false)
}

extension Font {
    static func studio(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    /// For titles: follows a theme that asks for a serif.
    static func studioTitle(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: titleDesign) }
}

extension Animation {
    /// Studio's one curve. 0.15 for focus and colour, 0.22 for tabs and pills, 0.26 for pages and panels.
    static func studio(_ duration: Double = 0.22) -> Animation? {
        Studio.reduceMotion ? nil : .timingCurve(0.16, 1, 0.3, 1, duration: duration)
    }
}

// MARK: - Focus

private struct StudioFocus: ViewModifier {
    let focused: Bool
    let pressed: Bool
    let radius: CGFloat
    let scale: CGFloat
    let shadow: Bool
    @Environment(\.theme) private var theme

    private let gap: CGFloat = 5
    private let line: CGFloat = 4

    func body(content: Content) -> some View {
        let lifted = focused && !Studio.reduceMotion
        content
            .overlay {
                RoundedRectangle(cornerRadius: radius + gap + line, style: .continuous)
                    .strokeBorder(theme.ink, lineWidth: line)
                    .padding(-gap - line)
                    .opacity(focused ? 1 : 0)
            }
            .scaleEffect(lifted ? (pressed ? 1 + (scale - 1) / 2 : scale) : (pressed ? 0.98 : 1))
            .shadow(color: .black.opacity(focused && shadow ? 0.5 : 0), radius: focused && shadow ? 22 : 0, y: focused && shadow ? 14 : 0)
            .animation(.studio(0.2), value: focused)
            .animation(.studio(0.15), value: pressed)
    }
}

extension View {
    /// Studio's focus mark: a solid ring just outside the shape, and a small lift. `radius` is the shape's own corner radius;
    /// use half the height (or anything larger) for a pill.
    func studioFocus(_ focused: Bool, pressed: Bool = false, radius: CGFloat = Studio.cardRadius, scale: CGFloat = 1.06, shadow: Bool = false) -> some View {
        modifier(StudioFocus(focused: focused, pressed: pressed, radius: radius, scale: scale, shadow: shadow))
    }

    /// Fades in and rises a few points when it first shows; `index` staggers a list. Nothing in the classic look.
    func studioRise(_ index: Int = 0) -> some View { modifier(StudioRise(index: index)) }
}

private struct StudioRise: ViewModifier {
    let index: Int
    @State private var shown = false

    func body(content: Content) -> some View {
        let still = shown || !Studio.on || Studio.reduceMotion || index > 8
        content
            .opacity(still ? 1 : 0)
            .offset(y: still ? 0 : 14)
            .onAppear { withAnimation(.studio(0.32)?.delay(Double(max(index, 0)) * 0.028)) { shown = true } }
    }
}
