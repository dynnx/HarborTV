import SwiftUI

/// An option in a settings list: a stored value and its display name.
struct SettingsOption: Identifiable, Hashable {
    let id: String
    let name: String
    var detail: String? = nil
}

/// A pushed list for picking one value out of many (a language, a region). Menus get unwieldy past a dozen entries.
struct SettingsChoiceScreen: View {
    let title: String
    var subtitle: String? = nil
    let options: [SettingsOption]
    let selection: Binding<String>
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @FocusState private var focus: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if Studio.on {
                    SettingsTitle(title, subtitle: subtitle)
                } else {
                    Text(title).font(.harborTitle).foregroundStyle(theme.ink)
                    if let subtitle {
                        Text(subtitle).font(.harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                    }
                    Color.clear.frame(height: 12)
                }
                // A card draws all its rows at once, so a very long list keeps loose ones.
                if Studio.on, options.count <= 80 {
                    StudioGroup { rows }
                } else {
                    rows
                }
            }
            .frame(maxWidth: 1000, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 40)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultFocus($focus, options.first(where: matches)?.id ?? options.first?.id)
    }

    private var rows: some View {
        ForEach(options) { option in
            Button {
                selection.wrappedValue = option.id
                dismiss()
            } label: {
                ListRowLabel(title: option.name, detail: option.detail, checked: matches(option))
            }
            .buttonStyle(ListRowButtonStyle(selected: matches(option)))
            .focused($focus, equals: option.id)
        }
    }

    private func matches(_ option: SettingsOption) -> Bool {
        option.id.caseInsensitiveCompare(selection.wrappedValue) == .orderedSame
    }

    static func route(id: String, title: String, subtitle: String? = nil, options: [SettingsOption], selection: Binding<String>) -> Route {
        Route(id: "settings-choice:\(id)") {
            SettingsChoiceScreen(title: title, subtitle: subtitle, options: options, selection: selection)
        }
    }
}

/// A pushed screen for an ordered pick: the chosen values on top (first wins), everything else below to add.
struct SettingsOrderedPickScreen: View {
    let title: String
    var subtitle: String? = nil
    let options: [SettingsOption]
    let selection: Binding<[String]>
    /// Keep at least this many chosen (a language list must not end up empty).
    var minimum = 0
    @Environment(\.theme) private var theme

    private var chosen: [SettingsOption] {
        selection.wrappedValue.map { id in options.first { $0.id == id } ?? SettingsOption(id: id, name: id) }
    }
    private var remaining: [SettingsOption] {
        let taken = Set(selection.wrappedValue)
        return options.filter { !taken.contains($0.id) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if Studio.on {
                    SettingsTitle(title, subtitle: subtitle)
                } else {
                    Text(title).font(.harborTitle).foregroundStyle(theme.ink)
                    if let subtitle {
                        Text(subtitle).font(.harborBody).foregroundStyle(theme.inkMuted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                SettingsHeading("In order")
                if chosen.isEmpty {
                    SettingsNote("Nothing chosen. Pick from the list below.")
                }
                if Studio.on, !chosen.isEmpty {
                    StudioGroup { chosenRows }
                } else {
                    chosenRows
                }
                if !remaining.isEmpty {
                    SettingsHeading("Add")
                    if Studio.on, remaining.count <= 80 {
                        StudioGroup { remainingRows }
                    } else {
                        remainingRows
                    }
                }
            }
            .frame(maxWidth: 1000, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 40)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var chosenRows: some View {
        ForEach(Array(chosen.enumerated()), id: \.element.id) { index, option in
            Menu {
                if index > 0 {
                    Button { move(index, by: -1) } label: { Label("Move up", systemImage: "arrow.up") }
                }
                if index < chosen.count - 1 {
                    Button { move(index, by: 1) } label: { Label("Move down", systemImage: "arrow.down") }
                }
                if chosen.count > minimum {
                    Button(role: .destructive) { remove(option.id) } label: { Label("Remove", systemImage: "minus.circle") }
                }
            } label: {
                ListRowLabel(symbol: "\(min(index + 1, 50)).circle.fill", title: option.name, detail: option.detail,
                             value: index == 0 ? "First choice" : nil, showsChevron: true)
            }
            .buttonStyle(ListRowButtonStyle(selected: !Studio.on))
        }
    }

    private var remainingRows: some View {
        ForEach(remaining) { option in
            Button { selection.wrappedValue.append(option.id) } label: {
                ListRowLabel(symbol: "plus", title: option.name, detail: option.detail)
            }
            .buttonStyle(ListRowButtonStyle())
        }
    }

    private func move(_ index: Int, by offset: Int) {
        var values = selection.wrappedValue
        let target = index + offset
        guard values.indices.contains(index), values.indices.contains(target) else { return }
        values.swapAt(index, target)
        selection.wrappedValue = values
    }

    private func remove(_ id: String) {
        selection.wrappedValue.removeAll { $0 == id }
    }

    static func route(id: String, title: String, subtitle: String? = nil, options: [SettingsOption],
                      selection: Binding<[String]>, minimum: Int = 0) -> Route {
        Route(id: "settings-ordered:\(id)") {
            SettingsOrderedPickScreen(title: title, subtitle: subtitle, options: options, selection: selection, minimum: minimum)
        }
    }
}
