import SwiftUI

/// A theme shown in its own colors: canvas, a poster shelf, the accent pill and its name.
struct SettingsThemeSwatch: View {
    let theme: HarborTheme
    let selected: Bool
    var size = CGSize(width: 280, height: 190)

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            theme.background
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    ForEach([theme.surface, theme.elevated, theme.raised], id: \.self) { tone in
                        RoundedRectangle(cornerRadius: min(theme.cardRadius, 8), style: .continuous).fill(tone)
                            .frame(width: 44, height: 62)
                            .overlay(RoundedRectangle(cornerRadius: min(theme.cardRadius, 8), style: .continuous).strokeBorder(theme.edge, lineWidth: 1))
                    }
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(theme.accent)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                .frame(height: 62)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Capsule().fill(theme.accent).frame(width: 46, height: 14)
                    Capsule().fill(theme.inkSubtle).frame(width: 30, height: 14)
                }
                Text(theme.name).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(1)
            }
            .padding(18)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// The theme presets as a grid of swatches. Selecting one repaints the whole app at once.
struct SettingsThemeGrid: View {
    var columns = 4

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(280), spacing: 30), count: columns), alignment: .leading, spacing: 34) {
            ForEach(HarborTheme.presets) { SettingsThemeButton(theme: $0) }
        }
        .padding(.vertical, 16).padding(.horizontal, 10)
        .focusSection()
    }
}

/// One theme to pick. Custom themes can be deleted with a long press.
struct SettingsThemeButton: View {
    let theme: HarborTheme
    var isCustom = false
    @State private var deleting = false

    var body: some View {
        Button {
            if AppSettings.shared[.reduceMotion] {
                ThemeStore.shared.use(theme.id)
            } else {
                withAnimation(.easeInOut(duration: 0.35)) { _ = ThemeStore.shared.use(theme.id) }
            }
        } label: {
            SettingsThemeSwatch(theme: theme, selected: theme.id == AppSettings.shared[.themeID])
        }
        .buttonStyle(CardButtonStyle(radius: 18, focusScale: 1.06))
        .contextMenu {
            if isCustom {
                Button(role: .destructive) { deleting = true } label: { Label("Delete theme", systemImage: "trash") }
            }
        }
        .alert("Delete \(theme.name)?", isPresented: $deleting) {
            Button("Delete", role: .destructive) { ThemeStore.shared.remove(theme.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It is removed from this Apple TV.")
        }
    }
}

/// Themes made in Harbor on a computer or an iPhone.
private struct SettingsCustomThemes: View {
    private var store: ThemeStore { .shared }

    var body: some View {
        SettingsHeading("Your themes")
        if store.customThemes.isEmpty {
            SettingsNote("Themes you make in Harbor on your computer or iPhone come here through the Harbor app on your iPhone.")
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(280), spacing: 30), count: 4), alignment: .leading, spacing: 34) {
                ForEach(store.customThemes) { SettingsThemeButton(theme: HarborTheme($0), isCustom: true) }
            }
            .padding(.vertical, 16).padding(.horizontal, 10)
            .focusSection()
            SettingsNote("Colors and background. The layout stays this app's own. Hold a theme to delete it.")
        }
        ToggleRow(symbol: "appletv.and.iphone", title: "Use the same theme on all devices",
                  detail: "This Apple TV follows when you change the theme on a linked device",
                  isOn: Binding(get: { store.followsOthers }, set: { store.followsOthers = $0 }))
    }
}

/// The theme's own accent, eight others, or any colour by its code.
private struct SettingsAccentRows: View {
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    private static var spec: SettingsValueSpec {
        SettingsValueSpec(
            id: "accent", title: "Your own accent color",
            blurb: "Type a color code, like #ff8800. A color picker on your phone or computer shows the code of any color.",
            fieldLabel: "Color code", placeholder: "#ff8800", isSecret: false,
            current: { HarborAccent.normalized(AppSettings.shared[.accentID]) ?? "" },
            save: { value in
                if value.isEmpty { AppSettings.shared[.accentID] = "" } else if let hex = HarborAccent.normalized(value) { AppSettings.shared[.accentID] = hex }
            },
            check: { HarborAccent.normalized($0) == nil ? .failed("That is not a color code. It has six digits or letters from a to f.") : .ok("This is your accent color now.") })
    }

    var body: some View {
        let chosen = settings[.accentID]
        let own = HarborTheme.named(settings[.themeID]).accent
        SettingsHeading("Accent color")
        Text(HarborAccent.name(chosen)).font(.harborBody).foregroundStyle(theme.inkMuted)
        HStack(spacing: 30) {
            swatch(own, selected: HarborAccent.color(chosen) == nil, symbol: "paintpalette.fill", name: "From the theme") { settings[.accentID] = "" }
            ForEach(HarborAccent.options, id: \.id) { option in
                swatch(option.color, selected: option.id == chosen, name: option.name) { settings[.accentID] = option.id }
            }
        }
        .padding(.vertical, 16).padding(.horizontal, 10)
        .focusSection()
        SettingsLinkRow(symbol: "eyedropper", title: "Your own color", value: HarborAccent.normalized(chosen)?.uppercased() ?? "Not set") { Self.spec.route }
    }

    private func swatch(_ color: Color, selected: Bool, symbol: String? = nil, name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                color
                if selected || symbol != nil {
                    Image(systemName: selected ? "checkmark" : symbol ?? "").font(.system(size: 30, weight: .bold))
                        .foregroundStyle(color.isBright ? .black : .white)
                }
            }
            .frame(width: 84, height: 84)
        }
        .buttonStyle(CardButtonStyle(radius: 42, focusScale: 1.12))
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Theme, seasons, motion, where Harbor opens and which rooms the sidebar lists.
struct SettingsAppearanceSection: View {
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    private var rooms: [RoomID] {
        RoomID.allCases.filter { $0 != .settings && RoomRegistry.views[$0] != nil }
    }

    var body: some View {
        let current = HarborTheme.named(settings[.themeID])
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading("Theme")
            Text(Festive.themeOn ? "Christmas colors are on. \(current.name) comes back after the season." : "\(current.name). \(current.blurb)")
                .font(.harborBody).foregroundStyle(theme.inkMuted)
            SettingsThemeGrid()
            SettingsCustomThemes()
            SettingsAccentRows()
            ToggleRow(symbol: "circle.lefthalf.filled", title: "Pure black", detail: "A black background under any theme, for OLED screens",
                      isOn: settings.binding(.pureBlack))

            FestiveSettingsRows()

            SettingsHeading("Motion")
            ToggleRow(symbol: "wind", title: "Reduce motion", detail: "Fewer moving backdrops, fades instead of slides",
                      isOn: settings.binding(.reduceMotion))

            SettingsHeading("Rooms")
            PickerRow(symbol: "door.left.hand.open", title: "Open Harbor on", options: [""] + StartRoom.choices.map(\.rawValue),
                      selection: settings.binding(.startRoom)) { raw in
                RoomID(rawValue: raw)?.title ?? (settings.activeProfile.isKid ? "Kids" : "Home")
            }
            if rooms.isEmpty {
                SettingsNote("No rooms are registered in this build.")
            }
            ForEach(rooms) { room in
                ToggleRow(symbol: room.symbol, title: room.title, isOn: Binding(
                    get: { !settings[.hiddenRooms].contains(room.rawValue) },
                    set: { shown in
                        var hidden = settings[.hiddenRooms].filter { $0 != room.rawValue }
                        if !shown { hidden.append(room.rawValue) }
                        settings[.hiddenRooms] = hidden
                    }))
            }
            SettingsNote("Rooms turned off leave the sidebar for this profile. Settings always stays.")
        }
    }
}

extension SettingKey where Value == String {
    /// The room Harbor opens on (a `RoomID`); empty is Home, or Kids in a kid profile.
    static let startRoom = SettingKey("general.startRoom", default: "")
}

/// Which room opens first.
enum StartRoom {
    private static var standard: RoomID { AppSettings.shared.activeProfile.isKid ? .kids : .home }

    /// Rooms the viewer can see, other than the usual one, which is listed as the empty choice.
    static var choices: [RoomID] { AppGates.visibleRooms.filter { $0 != standard && $0 != .settings && $0 != .search } }

    /// The viewer's choice while it is still in the sidebar.
    static var current: RoomID {
        guard let room = RoomID(rawValue: AppSettings.shared[.startRoom]), AppGates.visibleRooms.contains(room) else { return standard }
        return room
    }
}
