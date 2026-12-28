import Combine
import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testCreationInCourseCommitsCategoryAndRejectsVanishedTarget() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.categorize(library.current, as: "Math")
        try library.create(.notebook(), title: "Week 1", category: "Math")
        let paper = library.current.id
        try library.create(Board(), title: "Week 1", category: "Math")
        let whiteboard = library.current.id
        try library.create(Board(), title: "Week 1")
        let loose = library.current.id
        XCTAssertThrowsError(try library.create(Board(), title: "Week 1", category: "Gone"))
        let reopened = Library(root: root)
        XCTAssertEqual(reopened.current.id, loose)
        XCTAssertNil(reopened.current.category)
        let math = ShelfInventory(reopened.books, selected: "Math")
        XCTAssertEqual(math.visible.count, 3)
        XCTAssertTrue(math.visibleIDs.isSuperset(of: [paper, whiteboard]))
        try reopened.categorize(reopened.current, as: "all")
        let labels = ShelfCategoryLabels(ShelfInventory(reopened.books, selected: nil), copy: .english,
                                         locale: Locale(identifier: "en"), all: "All")
        XCTAssertEqual(labels.caption(for: nil, defaultName: "All").source, HomeCopy.english.shelfCategorySystem)
        XCTAssertEqual(labels.caption(for: "all", defaultName: "").source, HomeCopy.english.shelfCategoryCustom)
        XCTAssertNil(labels.caption(for: "Math", defaultName: "").source)
    }

    @MainActor
    func testManualGroupUsesExactSnapshotsAndDoesNotPartiallyMove() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.create(.notebook(), title: "Lecture")
        let first = library.current
        try library.create(.notebook(), title: "Lecture")
        let second = library.current
        try library.categorize(second, as: "Elsewhere")
        XCTAssertThrowsError(try library.categorizeTogether([first, second], as: "Math"))
        XCTAssertNil(library.books.first { $0.id == first.id }?.category)
        XCTAssertThrowsError(try library.categorizeTogether([first, first], as: "Math"))
        try library.categorizeTogether([first, library.current], as: " Math ")
        let reopened = Library(root: root)
        XCTAssertEqual(reopened.current.id, second.id)
        XCTAssertEqual(ShelfInventory(reopened.books, selected: "Math").visibleIDs, [first.id, second.id])
    }

    @MainActor
    func testAutomaticLocalTitleRespectsManualTitlesAndWorkspace() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        try library.create(Board(), title: "")
        let bookID = library.current.id
        let block = BoardBlock(kind: .text, title: "文字", text: " 几何方法\n第二行")
        try library.nameIfNeeded([block], id: UUID())
        XCTAssertTrue(library.current.waitingForName == true)
        try library.nameIfNeeded([block], id: bookID)
        XCTAssertEqual(library.current.name, "几何方法")
        try library.rename("手动名称")
        try library.nameIfNeeded([block], id: bookID)
        XCTAssertEqual(library.current.name, "手动名称")
    }

    @MainActor
    func testCategoriesPersistAndCannotCrossWorkspaces() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let original = library.current
        try library.categorize(original, as: "  数学  ")
        let again = Library(root: root)
        XCTAssertEqual(again.categories, ["数学"])
        XCTAssertEqual(again.current.category, "数学")
        try again.categorize(again.current, as: nil)
        XCTAssertTrue(again.categories.isEmpty)
        try again.activate(subject: "other-workspace")
        XCTAssertThrowsError(try again.categorize(original, as: "English"))
    }

    @MainActor
    func testShelfRestoreKeepsCurrentEditorAndTheOriginalNotebooks() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current
        try library.create(.notebook(), title: "Other")
        let other = library.current
        try library.create(.notebook(), title: "Stay here")
        let active = library.current
        var lecture = Board.notebook()
        lecture.blocks = [BoardBlock(kind: .text, text: "Original lecture")]
        try library.create(lecture, title: "Lecture")
        try library.categorize(library.current, as: "Math")
        let original = library.current
        let bytes = try Data(contentsOf: original.store.url)
        try library.archive(original)
        let archived = try XCTUnwrap(library.books.first)
        XCTAssertEqual(archived.id, original.id)
        XCTAssertTrue(archived.archived)
        XCTAssertEqual(library.books.map(\.id), [original.id, active.id, other.id, first.id])
        XCTAssertEqual(library.current, active)
        let editorID = library.canvasID
        var currentEvents = 0
        let observer = library.$current.dropFirst().sink { _ in currentEvents += 1 }
        defer { observer.cancel() }

        try library.restoreToShelf(archived)
        XCTAssertEqual(library.current, active)
        XCTAssertEqual(library.canvasID, editorID)
        XCTAssertEqual(currentEvents, 0)
        XCTAssertEqual(library.books.map(\.id), [active.id, original.id, other.id, first.id])
        let restored = try XCTUnwrap(library.books.first { $0.id == original.id })
        XCTAssertFalse(restored.archived)
        XCTAssertEqual(restored.name, "Lecture")
        XCTAssertEqual(restored.category, "Math")
        XCTAssertEqual(try Data(contentsOf: restored.store.url), bytes)
        let reloaded = Library(root: root)
        XCTAssertEqual(reloaded.current.id, active.id)
        XCTAssertEqual(reloaded.books, library.books)

        let settled = library.books
        XCTAssertThrowsError(try library.restoreToShelf(archived))
        XCTAssertEqual(library.books, settled)
        XCTAssertEqual(library.canvasID, editorID)
        XCTAssertEqual(currentEvents, 0)

        try library.archive(restored)
        let guestRetry = try XCTUnwrap(library.books.first { $0.id == original.id })
        try library.activate(subject: "other-synthetic-workspace")
        let otherSpace = library.books
        let otherEditor = library.canvasID
        let eventsAfterSwitch = currentEvents
        XCTAssertThrowsError(try library.restoreToShelf(guestRetry))
        XCTAssertEqual(library.books, otherSpace)
        XCTAssertEqual(library.canvasID, otherEditor)
        XCTAssertEqual(currentEvents, eventsAfterSwitch)

        let lastRoot = root.appending(path: "isolated-last-notebook", directoryHint: .isDirectory)
        let last = Library(root: lastRoot)
        let only = last.current
        try only.store.save(lecture)
        let onlyBytes = try Data(contentsOf: only.store.url)
        try last.archive(only)
        let replacement = last.current
        XCTAssertNotEqual(replacement.id, only.id)
        var writtenReplacement = Board.notebook()
        writtenReplacement.blocks = [BoardBlock(kind: .text, text: "Keep work in the replacement")]
        try replacement.store.save(writtenReplacement)
        let replacementBytes = try Data(contentsOf: replacement.store.url)
        let lastEditor = last.canvasID
        let originalOrder = last.books.map(\.id)
        let removedOnly = try XCTUnwrap(last.books.first { $0.id == only.id })

        try last.restoreToShelf(removedOnly)
        XCTAssertEqual(last.books.map(\.id), originalOrder)
        XCTAssertEqual(last.current, replacement)
        XCTAssertEqual(last.canvasID, lastEditor)
        XCTAssertEqual(try Data(contentsOf: replacement.store.url), replacementBytes)
        XCTAssertEqual(try Data(contentsOf: only.store.url), onlyBytes)
        let cold = Library(root: lastRoot)
        XCTAssertEqual(cold.current.id, replacement.id)
        XCTAssertEqual(Set(cold.books.filter { !$0.archived }.map(\.id)), [replacement.id, only.id])
    }

    @MainActor
    func testShelfCategoryLabelsKeepMatchingCustomAndUncategorizedNotebooksDistinctAfterReopen() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let uncategorized = library.current
        var looseScene = Board()
        looseScene.blocks = [BoardBlock(kind: .text, text: "Ungrouped sample")]
        try uncategorized.store.save(looseScene)
        var groupedScene = Board()
        groupedScene.blocks = [BoardBlock(kind: .text, text: "Grouped sample")]
        try library.create(groupedScene, title: "Grouped notebook")
        let categorized = library.current
        let looseBytes = try Data(contentsOf: uncategorized.store.url)
        let groupedBytes = try Data(contentsOf: categorized.store.url)
        let cases: [(locale: String, systemName: String, customName: String, copy: HomeCopy)] = [
            ("zh-Hans", "未分类", "未分类", .simplified),
            ("zh-Hant-HK", "未分類", "未分類", .traditional),
            ("en", "Uncategorized", "uncategorized", .english)
        ]

        for example in cases {
            let current = try XCTUnwrap(library.books.first { $0.id == categorized.id })
            try library.categorize(current, as: example.customName)
            let reopened = Library(root: root)
            let all = ShelfInventory(reopened.books, selected: nil)
            XCTAssertEqual(all.counts[""], 1)
            XCTAssertEqual(all.counts[example.customName], 1)
            XCTAssertEqual(ShelfInventory(reopened.books, selected: "").visibleIDs, [uncategorized.id])
            XCTAssertEqual(ShelfInventory(reopened.books, selected: example.customName).visibleIDs, [categorized.id])

            let locale = Locale(identifier: example.locale)
            let labels = ShelfCategoryLabels(all, copy: example.copy, locale: locale)
            let system = labels.caption(for: "", defaultName: "")
            let custom = labels.caption(for: example.customName, defaultName: "")
            XCTAssertEqual(system.name, example.systemName)
            XCTAssertEqual(custom.name, example.customName)
            XCTAssertEqual(system.source, example.copy.shelfCategorySystem)
            XCTAssertEqual(custom.source, example.copy.shelfCategoryCustom)
            XCTAssertNotEqual(system.spokenName, custom.spokenName)
            XCTAssertNil(labels.caption(for: nil, defaultName: example.copy.boards).source)
            XCTAssertNil(labels.caption(for: "Other", defaultName: "").source)

            let original = try XCTUnwrap(reopened.books.first { $0.id == uncategorized.id })
            let grouped = try XCTUnwrap(reopened.books.first { $0.id == categorized.id })
            XCTAssertNil(original.category)
            XCTAssertEqual(grouped.category, example.customName)
            XCTAssertEqual(grouped.name, categorized.name)
            XCTAssertEqual(try Data(contentsOf: original.store.url), looseBytes)
            XCTAssertEqual(try Data(contentsOf: grouped.store.url), groupedBytes)
            let onlyCustom = ShelfCategoryLabels(ShelfInventory([grouped], selected: example.customName),
                                               copy: example.copy, locale: locale)
            XCTAssertNil(onlyCustom.caption(for: example.customName, defaultName: "").source)
        }
    }

    @MainActor
    func testShelfRenameDoesNotSwitchOrReviveAnotherBoard() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current
        try library.categorize(first, as: "音乐")
        try library.create(Board(), title: "Reading")
        let active = library.current
        try library.rename(first, to: "  乐理  ")
        XCTAssertEqual(library.current, active)
        let renamed = try XCTUnwrap(library.books.first { $0.id == first.id })
        XCTAssertEqual(renamed.name, "乐理")
        XCTAssertEqual(renamed.category, "音乐")
        XCTAssertEqual(renamed.waitingForName, false)
        try library.rename(renamed, to: "  \n ")
        let reloaded = Library(root: root)
        XCTAssertEqual(reloaded.current, active)
        XCTAssertEqual(reloaded.books.last, renamed)
        try library.archive(renamed)
        XCTAssertThrowsError(try library.rename(renamed, to: "Archived"))
        try library.activate(subject: "other-workspace")
        XCTAssertThrowsError(try library.rename(active, to: "Cross-workspace"))
    }

    #if DEBUG
    @MainActor
    func testLastNotebookArchivePublishesOnlyTheFinalShelfAndKeepsTheOldShelfOnFailure() throws {
        enum Injected: Error { case index }
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent().appending(path: "last-archive-" + UUID().uuidString,
                                                                  directoryHint: .isDirectory)
        let library = Library(root: root)
        let neighboring = library.current
        try neighboring.store.save(.notebook())
        var originalScene = Board.notebook()
        originalScene.drawing = sample()
        originalScene.blocks = [BoardBlock(kind: .text, text: "Original lesson")]
        try library.create(originalScene, title: "Only active notebook")
        try library.categorize(library.current, as: "Math")
        let original = library.current
        try library.archive(neighboring)
        let baseline = library.books
        let owner = library.canvasID
        let archivedNeighbor = try XCTUnwrap(baseline.first { $0.id == neighboring.id })
        XCTAssertTrue(archivedNeighbor.archived)
        XCTAssertEqual(baseline.filter { !$0.archived }, [original])
        let indexURL = root.appending(path: "Library.json")
        let indexBytes = try Data(contentsOf: indexURL)
        let originalBytes = try Data(contentsOf: original.store.url)
        let neighboringBytes = try Data(contentsOf: neighboring.store.url)
        let originalInk = try original.store.load().drawing.strokes.map(\.groupKey)
        XCTAssertFalse(originalInk.isEmpty)
        func bodyNames() throws -> Set<String> {
            Set(try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".mwpk") })
        }
        let baselineNames = try bodyNames()
        var shelves: [[Notebook]] = [], currents: [Notebook] = []
        let shelfObserver = library.$books.dropFirst().sink { shelves.append($0) }
        let currentObserver = library.$current.dropFirst().sink { currents.append($0) }
        defer { shelfObserver.cancel(); currentObserver.cancel(); library.beforeIndexWrite = nil }

        func assertUnchanged(_ info: StaticString = #filePath, _ line: UInt = #line) throws {
            XCTAssertEqual(library.books, baseline, file: info, line: line)
            XCTAssertEqual(library.current, original, file: info, line: line)
            XCTAssertEqual(library.canvasID, owner, file: info, line: line)
            XCTAssertTrue(shelves.isEmpty && currents.isEmpty, file: info, line: line)
            XCTAssertEqual(try Data(contentsOf: indexURL), indexBytes, file: info, line: line)
            XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes, file: info, line: line)
            XCTAssertEqual(try Data(contentsOf: neighboring.store.url), neighboringBytes, file: info, line: line)
            XCTAssertEqual(try original.store.load().drawing.strokes.map(\.groupKey), originalInk, file: info, line: line)
            let cold = Library(root: root)
            XCTAssertEqual(cold.books, baseline, file: info, line: line)
            XCTAssertEqual(cold.current, original, file: info, line: line)
            XCTAssertEqual(cold.current.category, "Math", file: info, line: line)
        }

        var proposals: [[Notebook]] = []
        var proposedReplacement: Notebook?
        library.beforeIndexWrite = { proposal in
            proposals.append(proposal)
            // On the old two-write path the first proposal would succeed and
            // publish a blank notebook; only fail the proposal archiving A.
            guard let archivedOriginal = proposal.first(where: { $0.id == original.id }),
                  archivedOriginal.archived else { return }
            var expectedOriginal = original
            expectedOriginal.archived = true
            let replacement = try XCTUnwrap(proposal.first)
            proposedReplacement = replacement
            XCTAssertNotEqual(replacement.id, original.id)
            XCTAssertFalse(replacement.archived)
            XCTAssertEqual(replacement.directory, original.directory)
            XCTAssertEqual(proposal, [replacement, expectedOriginal, archivedNeighbor])
            XCTAssertTrue(shelves.isEmpty && currents.isEmpty)
            XCTAssertEqual(try Library.index(at: root), baseline)
            XCTAssertEqual(try replacement.store.load().blocks.count, 0)
            throw Injected.index
        }
        XCTAssertThrowsError(try library.archive(original)) { XCTAssertTrue($0 is Injected) }
        XCTAssertEqual(proposals.count, 1)
        let refused = try XCTUnwrap(proposedReplacement)
        XCTAssertFalse(fm.fileExists(atPath: refused.store.url.path))
        XCTAssertEqual(try bodyNames(), baselineNames)
        try assertUnchanged()

        // Failure before a replacement body can be prepared must not reach persist.
        proposals.removeAll()
        let parked = root.deletingLastPathComponent().appending(path: UUID().uuidString)
        let blockerURL = root.deletingLastPathComponent().appending(path: root.lastPathComponent, directoryHint: .notDirectory)
        do {
            try fm.moveItem(at: root, to: parked)
            let blocker = Data("synthetic regular file".utf8)
            defer {
                if (try? Data(contentsOf: blockerURL)) == blocker { try? fm.removeItem(at: blockerURL) }
                try? fm.moveItem(at: parked, to: root)
            }
            try blocker.write(to: blockerURL, options: .withoutOverwriting)
            XCTAssertThrowsError(try library.archive(original))
            XCTAssertTrue(proposals.isEmpty)
        }
        try assertUnchanged()
        XCTAssertEqual(try bodyNames(), baselineNames)

        // A different inode put at the unpublished UUID is not ours to remove.
        let foreignBytes = Data("independent synthetic file".utf8)
        var foreignURL: URL?
        library.beforeIndexWrite = { proposal in
            let replacement = try XCTUnwrap(proposal.first)
            XCTAssertNotEqual(replacement.id, original.id)
            let path = replacement.store.url
            try fm.removeItem(at: path)
            try foreignBytes.write(to: path, options: .withoutOverwriting)
            foreignURL = path
            throw Injected.index
        }
        XCTAssertThrowsError(try library.archive(original)) { XCTAssertTrue($0 is Injected) }
        let foreign = try XCTUnwrap(foreignURL)
        XCTAssertEqual(try Data(contentsOf: foreign), foreignBytes)
        try assertUnchanged()
        try fm.removeItem(at: foreign)

        proposals.removeAll()
        library.beforeIndexWrite = { proposals.append($0) }
        try library.archive(original)
        let replacement = library.current
        let archivedOriginal = try XCTUnwrap(library.books.first { $0.id == original.id })
        XCTAssertNotEqual(replacement.id, original.id)
        XCTAssertEqual(replacement.waitingForName, true)
        XCTAssertEqual(proposals, [[replacement, archivedOriginal, archivedNeighbor]])
        XCTAssertEqual(shelves, proposals)
        XCTAssertEqual(currents, [replacement])
        XCTAssertEqual(archivedOriginal.category, "Math")
        XCTAssertTrue(archivedOriginal.archived)
        XCTAssertEqual(Library(root: root).current, replacement)
        XCTAssertEqual(try replacement.store.load().drawing.strokes.count, 0)
        XCTAssertEqual(try bodyNames(), baselineNames.union([replacement.filename]))
        var work = Board.notebook()
        work.blocks = [BoardBlock(kind: .text, text: "Keep the replacement")]
        try replacement.store.save(work)
        let replacementBytes = try Data(contentsOf: replacement.store.url)
        let replacementEditor = library.canvasID

        library.beforeIndexWrite = nil
        try library.restoreToShelf(archivedOriginal)
        XCTAssertEqual(library.current, replacement)
        XCTAssertEqual(library.canvasID, replacementEditor)
        XCTAssertEqual(currents, [replacement])
        let cold = Library(root: root)
        XCTAssertEqual(cold.current, replacement)
        XCTAssertEqual(cold.books.filter { !$0.archived }, [replacement, original])
        XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes)
        XCTAssertEqual(try Data(contentsOf: replacement.store.url), replacementBytes)

        // With two active notebooks the ordinary path does not create another.
        let withTwo = try bodyNames()
        try library.archive(original)
        XCTAssertEqual(try bodyNames(), withTwo)
        XCTAssertEqual(library.current, replacement)
        XCTAssertEqual(library.books, [replacement, archivedOriginal, archivedNeighbor])
        XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes)
        XCTAssertEqual(try Data(contentsOf: neighboring.store.url), neighboringBytes)
    }
    #endif
}
