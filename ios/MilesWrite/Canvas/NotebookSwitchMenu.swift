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
                    Text(verbatim: active).lineLimit(1).truncationMode(.middle).font(.subheadline)
                    Spacer(minLength: 0)
                }
                if width < 82 { Image(systemName: "books.vertical").font(.subheadline) }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }.padding(.horizontal, width >= 100 ? 14 : 4).frame(width: width, height: 48).deskMaterial()
        }.accessibilityLabel("切换笔记本")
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
