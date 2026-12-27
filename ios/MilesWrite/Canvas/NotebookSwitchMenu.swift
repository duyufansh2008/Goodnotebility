import SwiftUI

// The library orders recently opened notebooks first. Keep the current one
// and its two neighbours within one tap of the menu, even on a large shelf.
struct NotebookSwitchMenu<Actions: View>: View {
    let books: [Notebook]
    let current: Notebook
    let width: CGFloat
    let open: (Notebook) -> Void
    @ViewBuilder let actions: () -> Actions
    @Environment(\.locale) private var locale

    var body: some View {
        let entries = NotebookSwitchEntry.choices(books, copy: .active, locale: locale)
        let active = entries.first { $0.id == current.id }?.title ?? current.name
        Menu {
            rows(entries.prefix(3))
            Divider()
            actions()
            if entries.count > 3 {
                Divider()
                rows(entries.dropFirst(3))
            }
        } label: {
            HStack(spacing: 5) {
                if width >= 82 {
                    Text(verbatim: active).lineLimit(1).truncationMode(.middle)
                        .font(.subheadline.weight(.semibold))
                }
                if width < 82 { Image(systemName: "books.vertical").font(.subheadline) }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .padding(.horizontal, width >= 100 ? 14 : 4)
            .frame(minWidth: 44, maxWidth: width, minHeight: 48, maxHeight: 48)
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Capsule()).deskMaterial()
        }.help(Text(verbatim: active)).accessibilityLabel("切换笔记本")
         .accessibilityValue(Text(verbatim: active)).accessibilityIdentifier("board-picker")
    }

    private func rows(_ items: ArraySlice<NotebookSwitchEntry>) -> some View {
        ForEach(items) { item in
            Button { open(item.book) } label: {
                if item.id == current.id {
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
