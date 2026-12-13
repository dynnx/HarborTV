import SwiftUI
import Observation

/// Which list prompt is up (new, rename, delete) and the name being typed. One per screen that edits lists.
@MainActor
@Observable
final class LibraryListEditor {
    var name = ""
    var creating = false
    var renaming = false
    var deleting = false
    private(set) var target: CustomList?

    func create() {
        name = ""
        creating = true
    }

    func rename(_ list: CustomList) {
        target = list
        name = list.name
        renaming = true
    }

    func delete(_ list: CustomList) {
        target = list
        deleting = true
    }
}

extension View {
    /// The "New list", "Rename list" and "Delete list?" prompts. Names are typed with the system keyboard.
    /// `adding` goes straight into a list made here; `onDeleted` runs after a list is deleted.
    func libraryListPrompts(_ editor: LibraryListEditor, adding item: MediaItem? = nil, onDeleted: ((CustomList) -> Void)? = nil) -> some View {
        modifier(LibraryListPrompts(editor: editor, adding: item, onDeleted: onDeleted))
    }
}

private struct LibraryListPrompts: ViewModifier {
    @Bindable var editor: LibraryListEditor
    let adding: MediaItem?
    let onDeleted: ((CustomList) -> Void)?

    func body(content: Content) -> some View {
        content
            .alert("New list", isPresented: $editor.creating) {
                TextField("Name", text: $editor.name)
                Button("Create") { _ = CustomListsStore.shared.create(name: editor.name, adding: adding) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename list", isPresented: $editor.renaming) {
                TextField("Name", text: $editor.name)
                Button("Save") {
                    if let list = editor.target { CustomListsStore.shared.rename(list.id, to: editor.name) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Delete \(editor.target?.name ?? "this list")?", isPresented: $editor.deleting) {
                Button("Delete", role: .destructive) {
                    guard let list = editor.target else { return }
                    CustomListsStore.shared.delete(list.id)
                    onDeleted?(list)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The list goes away. Its titles stay in your library and history.")
            }
    }
}

enum LibraryRoutes {
    /// One custom list as a full page.
    static func customList(_ list: CustomList, model: LibraryRoomModel) -> Route {
        let id = list.id
        return Route(id: "library:list:\(id)") { LibraryListPage(listID: id, model: model) }
    }
}

enum LibraryListText {
    static func count(_ list: CustomList) -> String { list.items.count == 1 ? "1 title" : "\(list.items.count) titles" }
}

/// The Lists section of My Library: a "New list" action and one rail per list.
struct LibraryListsSection: View {
    let model: LibraryRoomModel
    @State private var editor = LibraryListEditor()
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        let lists = CustomListsStore.shared.lists
        VStack(alignment: .leading, spacing: 44) {
            HStack(spacing: 20) {
                Button { editor.create() } label: { Label("New list", systemImage: "plus") }
                    .buttonStyle(HarborButtonStyle(.primary, compact: true))
                if !lists.isEmpty {
                    Text(lists.count == 1 ? "1 list" : "\(lists.count) lists").font(.harborCaption).foregroundStyle(theme.inkSubtle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.gutter)
            .focusSection()

            if lists.isEmpty {
                StatusView(symbol: "list.star", title: "No lists yet",
                           message: "Make a list for anything: a weekend marathon, films to show a friend, comfort rewatches. Then open any title, choose More and Add to list.")
            }
            ForEach(lists) { list in
                LibraryListRail(list: list, entries: model.entries(in: list), narrowed: model.isNarrowed, model: model,
                                onOpen: { navigate(LibraryRoutes.customList(list, model: model)) },
                                onRename: { editor.rename(list) },
                                onDelete: { editor.delete(list) })
            }
        }
        .libraryListPrompts(editor)
    }
}

/// One list in the room: its name with Open, Rename and Delete, over a rail of its titles.
struct LibraryListRail: View {
    let list: CustomList
    let entries: [LibraryRoomEntry]
    /// The room's search or type filter is hiding some titles.
    let narrowed: Bool
    let model: LibraryRoomModel
    let onOpen: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 16) {
                Text(list.name).font(.harborRowTitle).foregroundStyle(theme.ink).lineLimit(1)
                Text(LibraryListText.count(list)).font(.harborCaption).foregroundStyle(theme.inkSubtle).lineLimit(1)
                    .padding(.trailing, 12)
                if !list.items.isEmpty {
                    Button(action: onOpen) { Label("Open", systemImage: "square.grid.2x2") }
                        .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                }
                Button(action: onRename) { Label("Rename", systemImage: "pencil") }
                    .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                Button(action: onDelete) { Label("Delete", systemImage: "trash") }
                    .buttonStyle(HarborButtonStyle(.destructive, compact: true))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.gutter)
            .focusSection()

            if entries.isEmpty {
                Text(emptyLine).font(.harborCaption).foregroundStyle(theme.inkSubtle)
                    .frame(maxWidth: 1100, alignment: .leading)
                    .padding(.horizontal, Metrics.gutter)
            } else {
                CardRow(title: nil, items: entries, id: \.id) { entry in
                    LibraryEntryCard(entry: entry, model: model)
                }
            }
        }
    }

    private var emptyLine: String {
        if list.items.isEmpty { return "Nothing here yet. Open any title, choose More, then Add to list." }
        return narrowed ? "Nothing in this list fits the search or the filter." : "Nothing here yet."
    }
}

/// A custom list as a page: every title in a grid, with Rename and Delete. Hold select on a card to remove it.
struct LibraryListPage: View {
    let listID: String
    let model: LibraryRoomModel
    @State private var editor = LibraryListEditor()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        let list = CustomListsStore.shared.list(listID)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                if let list {
                    header(list)
                    if list.items.isEmpty {
                        StatusView(symbol: "list.star", title: "This list is empty",
                                   message: "Open any title, choose More, then Add to list.")
                    } else {
                        LibraryEntryGrid(entries: model.entries(in: list, filtered: false), model: model)
                    }
                } else {
                    StatusView(symbol: "list.star", title: "This list is gone", message: "It was deleted.",
                               actionTitle: "Back") { dismiss() }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 80)
        }
        .libraryListPrompts(editor, onDeleted: { _ in dismiss() })
    }

    private func header(_ list: CustomList) -> some View {
        HStack(alignment: .bottom, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text("LIST").font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                Text(list.name).font(.harborTitle).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                Text(LibraryListText.count(list)).font(.harborCaption).foregroundStyle(theme.inkMuted)
            }
            Spacer(minLength: 20)
            Button { editor.rename(list) } label: { Label("Rename", systemImage: "pencil") }
                .buttonStyle(HarborButtonStyle(.secondary, compact: true))
            Button { editor.delete(list) } label: { Label("Delete", systemImage: "trash") }
                .buttonStyle(HarborButtonStyle(.destructive, compact: true))
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }
}
