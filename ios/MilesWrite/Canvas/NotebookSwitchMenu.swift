import SwiftUI

// The library orders recently opened notebooks first. Keep the current one
// and its two neighbours within one tap of the menu, even on a large shelf.
struct NotebookSwitchMenu<Actions: View>: View {
    let books: [Notebook]
    let current: UUID
    let open: (Notebook) -> Void
    @ViewBuilder let actions: () -> Actions
    @Environment(\.locale) private var locale

    var body: some View {
        let entries = NotebookSwitchEntry.choices(books, copy: .active, locale: locale)
        rows(entries.prefix(3))
        Divider()
        actions()
        if entries.count > 3 {
            Divider()
            rows(entries.dropFirst(3))
        }
    }

    private func rows(_ items: ArraySlice<NotebookSwitchEntry>) -> some View {
        ForEach(items) { item in
            Button { open(item.book) } label: {
                if item.id == current {
                    Label { Text(verbatim: item.title) } icon: { Image(systemName: "checkmark") }
                } else {
                    Text(verbatim: item.title)
                }
            }
        }
    }
}

struct NotebookSwitchEntry: Identifiable {
    let book: Notebook
    var title: String
    var id: UUID { book.id }

    static func choices(_ books: [Notebook], copy: HomeCopy, locale: Locale) -> [Self] {
        var items = books.filter { !$0.archived }.map { Self(book: $0, title: $0.name) }
        let names = Dictionary(grouping: items.indices, by: { items[$0].title })
        guard names.count < items.count else { return items }

        let labels = ShelfCategoryLabels(ShelfInventory(books, selected: nil), copy: copy, locale: locale)
        for group in names.values where group.count > 1 {
            for i in group {
                let course = items[i].book.category ?? ""
                let caption = labels.caption(for: course, defaultName: course)
                items[i].title = caption.spokenName + " · " + items[i].book.name
            }
        }

        // Identical names in the same course still need distinct choices.
        // A switch reorders the shelf. Keep numbers stable across that move.
        let titles = Dictionary(grouping: items.indices, by: { items[$0].title })
        for group in titles.values where group.count > 1 {
            let stable = group.sorted { items[$0].id.uuidString < items[$1].id.uuidString }
            for (index, i) in stable.enumerated() { items[i].title = "(\(index + 1)) " + items[i].title }
        }
        return items
    }
}
