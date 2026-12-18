import SwiftUI

// The Kids room owns these limits; Settings writes the same stored values under its own key names so the two
// features stay independent at compile time.
extension SettingKey where Value == String {
    static let settingsKidsMaxMovieCertification = SettingKey("kids.maxMovieCertification", default: "PG")
    static let settingsKidsMaxTVCertification = SettingKey("kids.maxTVCertification", default: "TV-PG")
}

extension SettingKey where Value == Int {
    static let settingsKidsAgeBand = SettingKey("kids.ageBand", default: 7)
}

extension SettingKey where Value == [String] {
    static let settingsKidsAllowedRooms = SettingKey("kids.allowedRooms", default: [RoomID.kids.rawValue])
}

/// Adult content for grown-up profiles; age level, rating caps and rooms for kid profiles.
struct SettingsParentalSection: View {
    @Environment(\.theme) private var theme
    /// What to do once the PIN has been entered.
    @State private var guarded: GuardedChange?
    @State private var confirmAdult = false
    private var settings: AppSettings { .shared }

    private struct GuardedChange: Identifiable {
        let id = UUID()
        var subtitle: String
        var apply: () -> Void
    }

    private static let ageBands = [3, 5, 7, 9, 12]
    private static let movieCertificates = ["G", "PG", "PG-13"]
    private static let tvCertificates = ["TV-Y", "TV-G", "TV-Y7", "TV-PG", "TV-14"]

    var body: some View {
        let profile = settings.activeProfile
        let parentPIN = SettingsLock.parentPIN
        SettingsStack {
            if profile.isKid {
                kidLimits(profile)
            } else {
                SettingsHeading("Adult content")
                Button { toggleAdult(parentPIN) } label: {
                    ListRowLabel(symbol: "eye.slash", title: "Show adult content",
                                 detail: parentPIN.isEmpty ? "Adult addons, catalogs and search results" : "Changing this asks for the PIN",
                                 isOn: settings[.showAdult])
                }
                .buttonStyle(ListRowButtonStyle())

                SettingsHeading("PIN")
                SettingsLinkRow(symbol: profile.pin.isEmpty ? "lock.open" : "lock.fill", title: "PIN for \(profile.name)",
                                detail: "Protects this profile, this switch and Settings in kid profiles",
                                value: profile.pin.isEmpty ? "No PIN" : "PIN set") { SettingsProfileEditor.route(profile.id) }

                if profile.pin.isEmpty {
                    SettingsNote("With a PIN you can also lock Harbor each time it comes back, and Settings.")
                } else {
                    guardedToggle(.lockOnReturn, symbol: "lock.rotation", title: "Lock Harbor when it comes back",
                                  detail: "Opening Harbor always asks for the PIN. This also asks after a visit to the Home Screen, and closes what was playing.")
                    guardedToggle(.lockSettings, symbol: "gearshape.fill", title: "Lock Settings", detail: "Asks for the PIN before Settings opens")
                    SettingsActionRow(symbol: "lock", title: "Lock now") { AppLock.shared.lock() }
                }

                SettingsHeading("Hide from this profile")
                guardedToggle(.hideLiveTV, symbol: RoomID.live.symbol, title: "Hide Live TV", detail: Studio.on ? "Its room leaves the menu" : "Its room leaves the sidebar")
                guardedToggle(.hideAnimeAndManga, symbol: RoomID.anime.symbol, title: "Hide anime and manga", detail: "Their rooms, rows on Home and search results")

                SettingsHeading("Kids")
                let kids = settings.profiles.filter(\.isKid)
                SettingsLinkRow(symbol: "figure.and.child.holdinghands", title: "Kid profiles",
                                detail: "Add a kid profile, or mark an existing one as a kid profile",
                                value: kids.isEmpty ? "None" : kids.map(\.name).joined(separator: ", ")) { .settingsSection("profiles") }
                SettingsNote("Each kid profile keeps its own age level, rating caps and rooms. To change them, switch to the kid profile, open Settings with your PIN and come back to this page.")
                if !kids.isEmpty && parentPIN.isEmpty {
                    SettingsOutcomeLine(outcome: .failed("No grown-up profile has a PIN, so a kid can open Settings and switch profiles freely."))
                }
            }
        }
        .fullScreenCover(item: $guarded) { change in
            SettingsPinPad(title: "Enter the PIN", subtitle: change.subtitle, expected: parentPIN,
                           onComplete: { _ in guarded = nil; change.apply() },
                           onCancel: { guarded = nil })
                .settingsCoverChrome(theme)
        }
        .alert("Show adult content?", isPresented: $confirmAdult) {
            Button("Show") {
                settings[.showAdult] = true
                NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Adult addons, catalogs and search results appear for this profile. Only turn this on if you are an adult.")
        }
    }

    /// A switch that asks for the PIN, when there is one, before it changes.
    private func guardedToggle(_ key: SettingKey<Bool>, symbol: String, title: String, detail: String) -> some View {
        Button {
            let apply = {
                settings[key].toggle()
                NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
            }
            if SettingsLock.parentPIN.isEmpty { apply() } else { guarded = GuardedChange(subtitle: "Needed to change this", apply: apply) }
        } label: {
            ListRowLabel(symbol: symbol, title: title, detail: detail, isOn: settings[key])
        }
        .buttonStyle(ListRowButtonStyle())
    }

    private func toggleAdult(_ parentPIN: String) {
        if !parentPIN.isEmpty {
            guarded = GuardedChange(subtitle: "Needed to change adult content") {
                settings[.showAdult].toggle()
                NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
            }
        } else if settings[.showAdult] {
            settings[.showAdult] = false
            NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
        } else {
            confirmAdult = true
        }
    }

    @ViewBuilder
    private func kidLimits(_ profile: Profile) -> some View {
        let rooms = RoomID.allCases.filter { $0 != .settings && $0 != .kids && $0 != .videos && RoomRegistry.views[$0] != nil }
        Text("\(profile.name) is a kid profile. Adult content is always hidden, and titles are limited to the ratings below.")
            .font(Studio.on ? .studio(Studio.labelSize) : .harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
            .settingsBlock()

        SettingsHeading("Limits")
        PickerRow(symbol: "birthday.cake", title: "Age level", detail: "Younger levels tighten the rating caps further",
                  options: Self.ageBands, selection: changing(.settingsKidsAgeBand)) { "\($0) and up" }
        PickerRow(symbol: "film", title: "Movies up to", options: Self.movieCertificates,
                  selection: changing(.settingsKidsMaxMovieCertification)) { $0 }
        PickerRow(symbol: "tv", title: "Shows up to", options: Self.tvCertificates,
                  selection: changing(.settingsKidsMaxTVCertification)) { $0 }

        SettingsHeading("Rooms this profile can open")
        SettingsInfoRow(symbol: RoomID.kids.symbol, title: RoomID.kids.title, value: "Always")
        ForEach(rooms) { room in
            ToggleRow(symbol: room.symbol, title: room.title, isOn: Binding(
                get: { settings[.settingsKidsAllowedRooms].contains(room.rawValue) },
                set: { allowed in
                    var list = settings[.settingsKidsAllowedRooms].filter { $0 != room.rawValue }
                    if allowed { list.append(room.rawValue) }
                    if !list.contains(RoomID.kids.rawValue) { list.insert(RoomID.kids.rawValue, at: 0) }
                    settings[.settingsKidsAllowedRooms] = list
                    NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
                }))
        }
        SettingsNote(SettingsLock.parentPIN.isEmpty
            ? "Set a PIN on a grown-up profile to keep this page, and Settings, out of a kid's reach."
            : "Settings in this profile stay behind the grown-up PIN.")
        SettingsActionRow(symbol: "lock", title: "Lock Settings again") { SettingsLock.shared.lock() }
    }

    private func changing<V: Equatable>(_ key: SettingKey<V>) -> Binding<V> {
        Binding(get: { settings[key] }, set: { value in
            guard value != settings[key] else { return }
            settings[key] = value
            NotificationCenter.default.post(name: .harborSourcesChanged, object: nil)
        })
    }
}
