import Foundation

/// Read-only metadata for one rendering of the shelf, never cached across
/// notebook or workspace changes. Category counts never need grouped notebooks.
struct ShelfInventory {
    let categories: [String]
    let counts: [String: Int]
    let total: Int
    let visible: [Notebook]
    let visibleIDs: Set<UUID>

    init(_ books: [Notebook], selected: String?) {
        var categories = Set<String>()
        var counts = [String: Int]()
        var total = 0
        var visible = [Notebook]()
        var visibleIDs = Set<UUID>()
        for book in books where !book.archived {
            let label = book.category ?? ""
            if let category = book.category { categories.insert(category) }
            counts[label, default: 0] += 1
            total += 1
            if selected == nil || selected == label {
                visible.append(book)
                visibleIDs.insert(book.id)
            }
        }
        self.categories = categories.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.counts = counts
        self.total = total
        self.visible = visible
        self.visibleIDs = visibleIDs
    }

    static func canSelect(_ category: String, in books: [Notebook]) -> Bool {
        // Without an explicit category the shelf shows no category filters.
        var hasCategory = false
        var hasMatch = false
        for book in books where !book.archived {
            hasCategory = hasCategory || book.category != nil
            hasMatch = hasMatch || (book.category ?? "") == category
            if hasCategory && hasMatch { return true }
        }
        return false
    }
}

/// Distinguishes same-name filters without changing their persisted category keys.
struct ShelfCategoryLabels {
    struct Caption: Equatable {
        let name: String
        let source: String?
        var spokenName: String { source.map { "\(name), \($0)" } ?? name }
    }

    private let uncategorized: String
    private let copy: HomeCopy
    private let locale: Locale
    private let hasCollision: Bool

    private let all: String
    private let hasAllCollision: Bool

    init(_ inventory: ShelfInventory, copy: HomeCopy, locale: Locale, all: String = String(localized: "全部")) {
        self.all = all
        hasAllCollision = inventory.categories.contains { Self.matches($0, all, locale: locale) }
        uncategorized = copy.shelfUncategorized
        self.copy = copy
        self.locale = locale
        hasCollision = inventory.counts[""] != nil
            && inventory.categories.contains { Self.matches($0, copy.shelfUncategorized, locale: locale) }
    }

    func caption(for filter: String?, defaultName: String) -> Caption {
        guard let filter else {
            return Caption(name: defaultName, source: hasAllCollision && defaultName == all ? copy.shelfCategorySystem : nil)
        }
        if filter.isEmpty {
            return Caption(name: uncategorized, source: hasCollision ? copy.shelfCategorySystem : nil)
        }
        let isCollision = (hasCollision && Self.matches(filter, uncategorized, locale: locale))
            || (hasAllCollision && Self.matches(filter, all, locale: locale))
        return Caption(name: filter, source: isCollision ? copy.shelfCategoryCustom : nil)
    }

    private static func matches(_ lhs: String, _ rhs: String, locale: Locale) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .widthInsensitive], locale: locale) == .orderedSame
    }
}
