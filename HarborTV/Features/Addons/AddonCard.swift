import SwiftUI

extension HarborTheme {
    /// Small words people still have to read: one step clearer in Studio.
    var addonHintInk: Color { Studio.on ? inkMuted : inkSubtle }
    /// Symbols beside a line of text: coloured in the classic look only.
    var addonSymbolInk: Color { Studio.on ? inkMuted : accent }
    /// A good result ("installed", "connected").
    var addonGoodInk: Color { Studio.on ? ink : accent }
    /// The flat card around a panel.
    var addonPanelFill: Color { surface.opacity(Studio.on ? 1 : 0.7) }
}

/// The quiet line over a title: small accent capitals in the classic look, a plain sentence in Studio.
struct AddonEyebrow: View {
    let text: String
    var tracking: CGFloat = 2.5
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            Text(text).font(.studio(Studio.metaSize, .medium)).foregroundStyle(theme.inkMuted)
        } else {
            Text(text.uppercased()).font(.harborTiny).tracking(tracking).foregroundStyle(theme.accent)
        }
    }
}

/// The number of a step in a short list of instructions.
struct AddonStepNumber: View {
    let number: Int
    var size: CGFloat = 44
    @Environment(\.theme) private var theme

    var body: some View {
        Text("\(number)")
            .font(size > 40 ? .harborLabel : .harborCaption).fontWeight(Studio.on ? .semibold : .bold)
            .foregroundStyle(Studio.on ? theme.ink : theme.onAccent)
            .frame(width: size, height: size)
            .background(Studio.on ? theme.raised : theme.accent, in: Circle())
    }
}

/// An addon's logo on a rounded tile, with a monogram when the manifest has none (or it fails to load).
struct AddonLogoView: View {
    let addon: AddonSummary
    var size: CGFloat = 84
    @Environment(\.theme) private var theme

    var body: some View {
        let studio = Studio.on
        RemoteImage(url: addon.logo, maxPixel: size * 2, contentMode: .fit) {
            ZStack {
                if !studio { LinearGradient(colors: [theme.raised, theme.elevated], startPoint: .topLeading, endPoint: .bottomTrailing) }
                Text(addon.monogram)
                    .font(.system(size: size * 0.36, weight: studio ? .semibold : .bold, design: studio ? .default : .rounded))
                    .foregroundStyle(theme.inkMuted)
            }
        }
        .frame(width: size, height: size)
        .background(studio ? theme.raised : theme.elevated)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).strokeBorder(theme.edgeSoft, lineWidth: studio ? 0 : 1))
    }
}

/// A small status pill on addon cards and rows.
struct AddonBadge: View {
    enum Kind { case installed, official, needsSetup, adult, protected, off, rising, neutral }
    let text: String
    var symbol: String? = nil
    var kind: Kind = .neutral
    @Environment(\.theme) private var theme

    private var tint: Color {
        if Studio.on { return kind == .adult ? theme.danger : (kind == .installed || kind == .needsSetup ? theme.ink : theme.inkMuted) }
        switch kind {
        case .installed, .rising: return theme.accent
        case .needsSetup: return Color(red: 0.96, green: 0.72, blue: 0.26)
        case .adult: return theme.danger
        case .official, .protected, .off, .neutral: return theme.inkMuted
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 15, weight: Studio.on ? .semibold : .bold)) }
            Text(text).font(.harborTiny).lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Studio.on ? theme.raised : tint.opacity(0.16), in: Capsule(style: .continuous))
        .fixedSize()
    }
}

/// The badges an addon earns: installed, official, needs setup, adult, switched off.
struct AddonBadgeRow: View {
    let addon: AddonSummary
    var showsRising = false

    var body: some View {
        let store = AddonStore.shared
        let copy = store.installedCopy(of: addon)
        HStack(spacing: 8) {
            if let copy {
                if store.isEnabled(copy) {
                    AddonBadge(text: "Installed", symbol: "checkmark", kind: .installed)
                } else {
                    AddonBadge(text: "Off", symbol: "pause.fill", kind: .off)
                }
            } else if addon.requiresConfiguration {
                AddonBadge(text: "Needs setup", symbol: "qrcode", kind: .needsSetup)
            }
            if addon.isOfficial || copy?.flags?.official == true {
                AddonBadge(text: "Official", symbol: "checkmark.seal.fill", kind: .official)
            }
            if addon.isAdult { AddonBadge(text: "18+", kind: .adult) }
            if showsRising, let gained = addon.recentStars, gained > 0 {
                AddonBadge(text: "+\(gained)", symbol: "arrow.up.right", kind: .rising)
            }
        }
    }
}

/// "★ 1,204" for directory addons.
struct AddonStarsLabel: View {
    let stars: Int
    var font: Font = .harborCaption

    var body: some View {
        HStack(spacing: 6) {
            let star = Image(systemName: "star.fill")
            if Studio.on { star } else { star.foregroundStyle(Color(red: 0.96, green: 0.77, blue: 0.19)) }
            Text(stars.formatted())
        }
        .font(font)
        .lineLimit(1)
    }
}

/// An addon in a rail or grid: logo, name, one line of what it is, badges. Opens the addon's page unless `action` is given.
///
///     AddonCard(addon: summary)
struct AddonCard: View {
    static let defaultSize = CGSize(width: 410, height: 220)

    let addon: AddonSummary
    var size: CGSize = AddonCard.defaultSize
    /// Shows the "+N stars" badge of trending addons.
    var showsRising = false
    var onFocus: ((AddonSummary) -> Void)? = nil
    var action: (() -> Void)? = nil

    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    init(addon: AddonSummary, size: CGSize = AddonCard.defaultSize, showsRising: Bool = false,
         onFocus: ((AddonSummary) -> Void)? = nil, action: (() -> Void)? = nil) {
        self.addon = addon; self.size = size; self.showsRising = showsRising; self.onFocus = onFocus; self.action = action
    }

    init(entry: AddonIndexEntry, action: (() -> Void)? = nil) {
        self.init(addon: AddonSummary(entry: entry), action: action)
    }

    init(installed: InstalledAddon, action: (() -> Void)? = nil) {
        self.init(addon: AddonSummary(addon: installed), action: action)
    }

    var body: some View {
        Button {
            if let action { action() } else { navigate(.addon(addon.manifestURL)) }
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 18) {
                    AddonLogoView(addon: addon, size: 84)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(addon.name).font(.harborLabel).fontWeight(Studio.on ? .semibold : .bold).foregroundStyle(theme.ink).lineLimit(1)
                        if let stars = addon.stars {
                            AddonStarsLabel(stars: stars).foregroundStyle(theme.inkMuted)
                        } else {
                            Text(addon.host).font(.harborTiny).foregroundStyle(theme.addonHintInk).lineLimit(1)
                        }
                        Text(addon.providesLabels.joined(separator: " · "))
                            .font(.harborTiny).foregroundStyle(theme.addonHintInk).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                Text(addon.shortDescription)
                    .font(.harborCaption).foregroundStyle(theme.inkMuted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                AddonBadgeRow(addon: addon, showsRising: showsRising)
            }
            .padding(20)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background {
                if Studio.on {
                    theme.surface
                } else {
                    LinearGradient(colors: [theme.elevated, theme.surface], startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .buttonStyle(CardButtonStyle(focusScale: 1.06))
        .focused($focused)
        .onChange(of: focused) { _, now in if now { onFocus?(addon) } }
    }
}

/// A titled rail of addon cards.
struct AddonRail: View {
    let title: String
    var subtitle: String? = nil
    let addons: [AddonSummary]
    var showsRising = false

    var body: some View {
        CardRow(title: title, subtitle: subtitle, items: addons, id: \.id) { addon in
            AddonCard(addon: addon, showsRising: showsRising)
        }
    }
}

/// Stand-ins for a rail or grid of addon cards that is still loading.
struct AddonsLoading: View {
    var title: String? = nil

    var body: some View {
        if Studio.on {
            StudioRowSkeleton(title: title, size: AddonCard.defaultSize, showsTitles: false)
        } else {
            RowSkeleton(title: title, style: .landscape)
        }
    }
}

/// A lazy four-column grid of addon cards. Embed in a vertical ScrollView.
struct AddonGrid: View {
    let addons: [AddonSummary]
    var onReachEnd: (() -> Void)? = nil

    var body: some View {
        // Beside Studio's menu the page is narrower, and four cards still have to fit.
        let width = Studio.on ? 384 : AddonCard.defaultSize.width
        let columns = [GridItem(.adaptive(minimum: width, maximum: width), spacing: Metrics.cardSpacing, alignment: .top)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 40) {
            ForEach(Array(addons.enumerated()), id: \.element.id) { index, addon in
                AddonCard(addon: addon, size: CGSize(width: width, height: AddonCard.defaultSize.height))
                    .onAppear { if index >= addons.count - 8 { onReachEnd?() } }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}
