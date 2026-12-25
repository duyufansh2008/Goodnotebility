import Foundation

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
        var used = Set(titles.keys)
        for (title, group) in titles where group.count > 1 {
            let stable = group.sorted { items[$0].id.uuidString < items[$1].id.uuidString }
            var number = 0
            for i in stable {
                // A student can already have a notebook called "(1) History · Notes".
                repeat {
                    number += 1
                    items[i].title = "(\(number)) " + title
                } while !used.insert(items[i].title).inserted
            }
        }
        return items
    }
}
