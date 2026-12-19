import SwiftUI

/// "Who's watching?": one large tile per profile, a PIN pad for locked ones, and a tile to add a profile.
struct ProfilePickerView: View {
    let finish: () -> Void

    @Environment(\.theme) private var theme
    @State private var unlocking: Profile?
    @State private var editor: ProfilePickerEditorTarget?
    @State private var guarded: ProfilePickerEditorTarget?
    @FocusState private var focus: String?

    init(finish: @escaping () -> Void) { self.finish = finish }

    var body: some View {
        let settings = AppSettings.shared
        let active = settings.activeProfile
        VStack(spacing: 50) {
            VStack(spacing: 14) {
                Image(decorative: "HarborMark").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 60, height: 60).foregroundStyle(theme.addonGoodInk)
                Text("Who's watching?").font(.harborHero).foregroundStyle(theme.ink)
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 54) {
                    ForEach(settings.profiles) { profile in
                        Button { pick(profile) } label: {
                            ProfilePickerTile(name: profile.name, caption: caption(profile)) {
                                SettingsProfileAvatar(profile: profile, size: 220)
                            }
                        }
                        .buttonStyle(ProfilePickerTileStyle())
                        .focused($focus, equals: profile.id)
                        .contextMenu {
                            Button { open(.edit(profile.id), pin: profile.pin.nilIfEmpty ?? SettingsLock.parentPIN) } label: {
                                Label("Edit profile", systemImage: "pencil")
                            }
                        }
                    }
                    Button { open(.new, pin: SettingsLock.parentPIN) } label: {
                        ProfilePickerTile(name: "Add profile", caption: nil) {
                            ZStack {
                                Circle().fill(theme.raised)
                                Image(systemName: "plus").font(.system(size: Studio.on ? 60 : 80, weight: Studio.on ? .regular : .medium)).foregroundStyle(theme.inkMuted)
                            }
                            .frame(width: 220, height: 220)
                        }
                    }
                    .buttonStyle(ProfilePickerTileStyle())
                    .focused($focus, equals: "add")
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 40)
                .frame(minWidth: UIScreen.main.bounds.width, alignment: .center)
            }
            .scrollClipDisabled()
            Text("Hold the clickpad on a profile to edit it.").font(.harborCaption).foregroundStyle(theme.addonHintInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultFocus($focus, active.id)
        .onExitCommand(perform: active.pin.isEmpty ? { finish() } : nil)
        .fullScreenCover(item: $unlocking) { profile in
            SettingsPinPad(title: profile.name, subtitle: "Enter the PIN for this profile", expected: profile.pin,
                           onComplete: { _ in
                               unlocking = nil
                               enter(profile)
                           },
                           onCancel: { unlocking = nil })
                .settingsCoverChrome(theme)
        }
        .fullScreenCover(item: $guarded) { target in
            SettingsPinPad(title: "Enter the PIN", subtitle: target == .new ? "Needed to add a profile" : "Needed to edit this profile",
                           expected: target.pin(),
                           onComplete: { _ in
                               guarded = nil
                               // Present the editor once the PIN cover has gone.
                               DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { editor = target }
                           },
                           onCancel: { guarded = nil })
                .settingsCoverChrome(theme)
        }
        .fullScreenCover(item: $editor) { target in
            SettingsProfileEditor(profileID: target.profileID, onDone: { saved in
                editor = nil
                if let saved { focus = saved }
            })
            .settingsCoverChrome(theme)
        }
    }

    private func caption(_ profile: Profile) -> String? {
        if profile.isKid { return "Kids" }
        return profile.pin.isEmpty ? nil : "Locked"
    }

    private func pick(_ profile: Profile) {
        if profile.pin.isEmpty { enter(profile) } else { unlocking = profile }
    }

    private func enter(_ profile: Profile) {
        SettingsLock.shared.lock()
        AppSettings.shared.switchProfile(to: profile.id)
        finish()
    }

    private func open(_ target: ProfilePickerEditorTarget, pin: String) {
        if pin.isEmpty { editor = target } else { guarded = target }
    }
}

enum ProfilePickerEditorTarget: Identifiable, Hashable {
    case new
    case edit(String)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let id): return id
        }
    }

    var profileID: String? {
        if case .edit(let id) = self { return id } else { return nil }
    }

    /// The PIN that guards this change: the profile's own, else the grown-up PIN.
    @MainActor func pin() -> String {
        if case .edit(let id) = self, let own = AppSettings.shared.profiles.first(where: { $0.id == id })?.pin.nilIfEmpty { return own }
        return SettingsLock.parentPIN
    }
}

private struct ProfilePickerTile<Avatar: View>: View {
    let name: String
    let caption: String?
    @ViewBuilder var avatar: () -> Avatar
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: Studio.on ? 30 : 20) {
            if Studio.on {
                avatar().studioFocus(focused, radius: 110, scale: 1.08, shadow: true)
            } else {
                avatar()
                    .overlay(Circle().strokeBorder(focused ? theme.ink : .clear, lineWidth: 6))
                    .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 26, y: 16)
            }
            VStack(spacing: 4) {
                Text(name).font(Studio.on ? .studio(28, .medium) : .harborRowTitle).foregroundStyle(focused ? theme.ink : theme.inkMuted).lineLimit(1)
                Text(caption ?? " ").font(.harborCaption).foregroundStyle(theme.addonHintInk)
            }
        }
        .frame(width: 260)
    }
}

struct ProfilePickerTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ProfilePickerTileBody(configuration: configuration)
    }
}

private struct ProfilePickerTileBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isFocused) private var focused

    var body: some View {
        if Studio.on {
            // The ring and the lift are on the picture itself.
            configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
        } else {
            configuration.label
                .scaleEffect(configuration.isPressed ? 1.06 : (focused ? 1.12 : 1))
                .animation(.spring(response: 0.3, dampingFraction: 0.78), value: focused)
        }
    }
}
