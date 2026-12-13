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
    private var settings: AppSettings { .shared }

    var body: some View {
        let current = settings[.themeID]
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(280), spacing: 30), count: columns), alignment: .leading, spacing: 34) {
            ForEach(HarborTheme.presets) { preset in
                Button {
                    if settings[.reduceMotion] {
                        settings[.themeID] = preset.id
                    } else {
                        withAnimation(.easeInOut(duration: 0.35)) { settings[.themeID] = preset.id }
                    }
                } label: {
                    SettingsThemeSwatch(theme: preset, selected: preset.id == current)
                }
                .buttonStyle(CardButtonStyle(radius: 18, focusScale: 1.06))
            }
        }
        .padding(.vertical, 16).padding(.horizontal, 10)
        .focusSection()
    }
}

/// Theme, motion and which rooms the sidebar lists.
struct SettingsAppearanceSection: View {
    @Environment(\.theme) private var theme
    private var settings: AppSettings { .shared }

    private var rooms: [RoomID] {
        RoomID.allCases.filter { $0 != .settings && RoomRegistry.views[$0] != nil }
    }

    var body: some View {
        let current = HarborTheme.preset(settings[.themeID])
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading("Theme")
            Text("\(current.name). \(current.blurb)").font(.harborBody).foregroundStyle(theme.inkMuted)
            SettingsThemeGrid()

            SettingsHeading("Motion")
            ToggleRow(symbol: "wind", title: "Reduce motion", detail: "Fewer moving backdrops, fades instead of slides",
                      isOn: settings.binding(.reduceMotion))

            SettingsHeading("Sidebar")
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
