import SwiftUI

// The library orders recently opened notebooks first. Keep the current one
// and its two neighbours within one tap of the menu, even on a large shelf.
struct NotebookSwitchMenu<Actions: View>: View {
    let books: [Notebook]
    let current: Notebook
    let width: CGFloat
    let open: (Notebook) -> Void
    let lookupOwner: UInt64?
    let beginLookup: () -> UInt64?
    let openLookup: (Notebook, UInt64) -> Void
    @ViewBuilder let actions: () -> Actions
    @Environment(\.locale) private var locale
    private struct Lookup: Identifiable {
        let id = UUID()
        let owner: UInt64
    }
    @State private var lookup: Lookup?
    @State private var chosen: (book: Notebook, owner: UInt64)?

    var body: some View {
        let entries = NotebookSwitchEntry.choices(books, copy: .active, locale: locale)
        let active = entries.first { $0.id == current.id }?.title ?? current.name
        Menu {
            rows(entries.prefix(3))
            Divider()
            actions()
            if entries.count > 3 {
                Divider()
                if NotebookSwitchEntry.needsLookup(entries.count, owner: lookupOwner) {
                    Button("切换笔记本", systemImage: "magnifyingglass") {
                        guard let owner = beginLookup() else { return }
                        chosen = nil
                        lookup = Lookup(owner: owner)
                    }
                    .accessibilityIdentifier("notebook-switch-others")
                } else {
                    // When presenting a second surface is unsafe (e.g. a Live
                    // session), preserve the existing direct menu path.
                    rows(entries.dropFirst(3))
                }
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
        .sheet(item: $lookup, onDismiss: {
            let selection = chosen
            chosen = nil
            if let selection, lookupOwner == selection.owner {
                openLookup(selection.book, selection.owner)
            }
        }) { request in
            NotebookSwitchLookup(entries: entries, current: current) { item in
                guard lookupOwner == request.owner,
                      let target = NotebookSwitchEntry.lookupDestination(item.book, current: current, in: books)
                else { lookup = nil; return }
                // Dismiss the search surface before any recording confirmation
                // or editor change from the existing departure path.
                chosen = (target, request.owner)
                lookup = nil
            }
            .privacySensitive()
        }
        .onChange(of: lookupOwner) { _, next in
            if let request = lookup, request.owner != next { lookup = nil; chosen = nil }
            if let selection = chosen, selection.owner != next { chosen = nil }
        }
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

private struct NotebookSwitchLookup: View {
    let entries: [NotebookSwitchEntry]
    let current: Notebook
    let choose: (NotebookSwitchEntry) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let matches = NotebookSwitchEntry.lookupMatches(entries, current: current, query: query)
        NavigationStack {
            List(matches) { item in
                let selected = item.id == current.id
                Button { choose(item) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.title).foregroundStyle(.primary)
                            if item.title == item.book.name, let category = item.book.category {
                                Text(verbatim: category).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .disabled(selected)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("notebook-lookup-" + item.id.uuidString)
            }
            .overlay {
                if matches.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("搜索"))
            .navigationTitle("切换笔记本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("notebook-lookup-cancel")
                }
            }
        }
    }
}

struct NotebookSwitchEntry: Identifiable {
    let book: Notebook
    var title: String
    var id: UUID { book.id }

    static func needsLookup(_ count: Int, owner: UInt64?) -> Bool { count > 8 && owner != nil }

    static func matching(_ entries: [Self], query: String) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace).map { String($0) }
        guard !words.isEmpty else { return entries }
        return entries.filter { item in
            words.allSatisfy { word in
                item.title.localizedStandardContains(word) ||
                item.book.name.localizedStandardContains(word) ||
                item.book.category?.localizedStandardContains(word) == true
            }
        }
    }

    // Keep the blank chooser focused on older books. Once a student types
    // a word, search the entire accessible shelf, including the recent three.
    static func lookupMatches(_ entries: [Self], current: Notebook, query: String) -> [Self] {
        let scope = query.allSatisfy(\.isWhitespace) ? Array(entries.dropFirst(3)) : entries
        return matching(scope.filter { !$0.book.archived && $0.book.directory == current.directory }, query: query)
    }

    static func lookupDestination(_ selected: Notebook, current: Notebook, in books: [Notebook]) -> Notebook? {
        guard selected.id != current.id, selected.directory == current.directory else { return nil }
        return destination(selected, in: books)
    }

    static func destination(_ selected: Notebook, in books: [Notebook]) -> Notebook? {
        // The searchable snapshot is not authority to reopen an archived
        // or replaced notebook, even if it still has the same visible title.
        books.first {
            $0.id == selected.id && $0.filename == selected.filename &&
            $0.directory == selected.directory && !$0.archived
        }
    }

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
