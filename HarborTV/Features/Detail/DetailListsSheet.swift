import SwiftUI

/// "Add to list" from a title page's More menu: every custom list with a tick when the title is in it.
/// Selecting a row adds or removes the title; "New list" makes a list with the title already in it.
struct DetailListsSheet: View {
    let item: MediaItem
    @State private var editor = LibraryListEditor()
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: String?

    private static let newListFocus = "detail-lists-new"
    private static let rowHeight: CGFloat = 106

    var body: some View {
        let lists = CustomListsStore.shared.lists
        DetailSheetPanel(width: 1000) {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Add to list").font(.harborTitle).foregroundStyle(theme.ink)
                    Text(item.title).font(.harborLabel).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle).lineLimit(1)
                }
                if lists.isEmpty {
                    Text("You have no lists yet. Make one and \(item.title) goes straight into it.")
                        .font(.harborBody).foregroundStyle(theme.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(lists) { list in
                                let checked = list.contains(item)
                                Button { _ = CustomListsStore.shared.toggle(item, in: list.id) } label: {
                                    ListRowLabel(symbol: "list.star", title: list.name, detail: Self.count(list), checked: checked)
                                }
                                .buttonStyle(ListRowButtonStyle(selected: checked))
                                .focused($focused, equals: list.id)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    .frame(height: min(560, CGFloat(lists.count) * Self.rowHeight + 16))
                }
                HStack(spacing: 16) {
                    Button { editor.create() } label: { Label("New list", systemImage: "plus") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .focused($focused, equals: Self.newListFocus)
                    Button("Done") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary))
                }
            }
        }
        .defaultFocus($focused, lists.first?.id ?? Self.newListFocus)
        .libraryListPrompts(editor, adding: item)
    }

    private static func count(_ list: CustomList) -> String { list.items.count == 1 ? "1 title" : "\(list.items.count) titles" }
}
