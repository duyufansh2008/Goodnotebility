import Foundation
import XCTest
@testable import MilesWrite

extension AssistantTests {
    private func bookGroupChoices(_ count: Int) -> [LiveBookChoice] {
        (0..<count).map { index in
            let name = index.isMultiple(of: 2) ? "Physics \(index)" : "Chemistry \(index)"
            let note = Notebook(id: UUID(), name: name, filename: UUID().uuidString + ".mwpk",
                                directory: .temporaryDirectory)
            return LiveBookChoice(book: note)
        }
    }

    @MainActor
    func testLiveBookGroupsDoNotRepeatOrLoseFourSixAndSevenCandidates() {
        for count in [4, 6, 7] {
            let choices = bookGroupChoices(count)
            let session = LiveSession()
            session.replaceBookChoices(choices)
            session.choosingBook = true
            let expectedGroups = count / 3 + (count % 3 == 0 ? 0 : 1)
            var seen = [UUID]()
            for page in 0..<expectedGroups {
                let group = session.bookChoiceGroup
                XCTAssertEqual(group.index, page)
                XCTAssertEqual(group.count, expectedGroups)
                XCTAssertEqual(group.visible.map(\.id), Array(choices[(page * 3)..<min((page + 1) * 3, count)]).map(\.id))
                for (number, choice) in group.visible.enumerated() {
                    XCTAssertEqual(group.absoluteIndex(for: number), page * 3 + number)
                    XCTAssertEqual(group.absoluteIndex(for: number, expectedID: choice.id), page * 3 + number)
                }
                seen += group.visible.map(\.id)
                XCTAssertNil(group.absoluteIndex(for: group.visible.count))
                XCTAssertNil(group.absoluteIndex(for: -1))
                XCTAssertEqual(session.moveBookChoiceGroup(.next), page + 1 < expectedGroups)
            }
            XCTAssertEqual(seen, choices.map(\.id))
            XCTAssertEqual(Set(seen).count, count)
            XCTAssertEqual(session.choices.map(\.id), choices.map(\.id))
            XCTAssertEqual(session.candidates, choices.map(\.book.id))
            XCTAssertEqual(session.candidateIndex, 0, "Paging is not opening a document.")
            for page in stride(from: expectedGroups - 1, through: 0, by: -1) {
                XCTAssertEqual(session.bookChoiceGroup.index, page)
                XCTAssertEqual(session.moveBookChoiceGroup(.previous), page > 0)
            }
            session.resetChoices()
            XCTAssertTrue(session.choices.isEmpty)
            XCTAssertTrue(session.bookChoiceGroup.visible.isEmpty)
            XCTAssertEqual(session.choiceGroupIndex, 0)
            XCTAssertFalse(session.moveBookChoiceGroup(.next))
        }
    }

    @MainActor
    func testLiveBookNumbersFollowVisibleGroupAndStaleTapsDoNotSelectAnotherFile() throws {
        let choices = bookGroupChoices(7)
        let session = LiveSession()
        let voice = RecordingSession()
        let scope = TutorCanvasShortcutScope(generation: 1, workspace: "synthetic", book: choices[0].book.id, canvas: "test")
        session.begin(at: nil, voice: voice, scope: scope, typing: true)
        defer { session.end() }
        session.replaceBookChoices(choices)
        session.choosingBook = true

        let originalFirst = session.bookChoiceGroup
        let replacement = Array(choices.prefix(3)) + bookGroupChoices(1)
        session.replaceBookChoices(replacement)
        // The same visible first three rows do not make an old navigation
        // control own the replacement list's different tail.
        XCTAssertEqual(session.bookChoiceGroup.visible.map(\.id), originalFirst.visible.map(\.id))
        session.submitBookGroup(.next, from: originalFirst)
        XCTAssertNil(session.turn)
        session.replaceBookChoices(choices)

        let first = session.bookChoiceGroup
        session.submitBookGroup(.next, from: first)
        XCTAssertEqual(session.turn?.text, "下一组")
        session.interrupt()
        XCTAssertTrue(session.moveBookChoiceGroup(.next))
        XCTAssertEqual(session.bookChoiceGroup.index, 1)
        let second = session.bookChoiceGroup
        XCTAssertEqual(second.absoluteIndex(for: try XCTUnwrap(LiveIntent.choice("第二份"))), 4)
        XCTAssertEqual(second.absoluteIndex(for: try XCTUnwrap(LiveIntent.choice("打开第三份"))), 5)
        session.submitBookChoice(position: 0, expectedID: choices[0].id, groupIndex: first.index)
        XCTAssertNil(session.turn, "A row tap from group one cannot choose a group two item.")
        session.submitBookGroup(.next, from: first)
        XCTAssertNil(session.turn, "A stale navigation tap cannot skip a group.")
        session.submitBookChoice(position: 1, expectedID: choices[4].id, groupIndex: second.index)
        XCTAssertEqual(session.turn?.text, "2")
        XCTAssertEqual(second.absoluteIndex(for: try XCTUnwrap(LiveIntent.choice(session.turn?.text ?? ""))), 4)
        session.interrupt()

        XCTAssertTrue(session.moveBookChoiceGroup(.next))
        let final = session.bookChoiceGroup
        XCTAssertEqual(final.visible.map(\.id), [choices[6].id])
        XCTAssertNil(final.absoluteIndex(for: try XCTUnwrap(LiveIntent.choice("第二份"))))
        XCTAssertFalse(session.moveBookChoiceGroup(.next))
        session.submitBookGroup(.next, from: final)
        XCTAssertNil(session.turn)

        // A new narrowed result set starts at group one; previously rendered
        // commands cannot open an item that has inherited the old row number.
        let narrowed = LiveBookChoice.narrowed(choices, by: "Chemistry")
        XCTAssertEqual(narrowed.map(\.id), [choices[1].id, choices[3].id, choices[5].id])
        session.replaceBookChoices(narrowed)
        XCTAssertEqual(session.bookChoiceGroup.index, 0)
        XCTAssertEqual(session.candidateIndex, 0)
        XCTAssertEqual(session.bookChoiceGroup.visible.map(\.id), narrowed.map(\.id))
        session.submitBookChoice(position: 0, expectedID: choices[6].id, groupIndex: final.index)
        XCTAssertNil(session.turn)
        session.submitBookChoice(position: 0, expectedID: choices[0].id, groupIndex: first.index)
        XCTAssertNil(session.turn, "Same numeric index with a different candidate ID is also stale.")
        session.submitBookChoice(position: 0, expectedID: narrowed[0].id, groupIndex: 0)
        XCTAssertEqual(session.turn?.text, "1")
        XCTAssertEqual(session.bookChoiceGroup.absoluteIndex(for: try XCTUnwrap(LiveIntent.choice(session.turn?.text ?? ""))), 0)
    }

    @MainActor
    func testLiveBookGroupRetainsAbsoluteSelectionOnlyAcrossPlannedWorkspaceLocalOpen() throws {
        let choices = bookGroupChoices(7)
        let voice = RecordingSession()
        let session = LiveSession()
        let first = TutorCanvasShortcutScope(generation: 1, workspace: "synthetic", book: choices[0].book.id, canvas: "first")
        session.begin(at: nil, voice: voice, scope: first, typing: true)
        defer { session.end() }
        session.replaceBookChoices(choices)
        session.choosingBook = true
        XCTAssertTrue(session.moveBookChoiceGroup(.next))
        let selected = try XCTUnwrap(session.bookChoiceGroup.absoluteIndex(for: 1))
        XCTAssertEqual(selected, 4)
        // These are the same state changes openLiveBook performs after its
        // real source, desk ownership and save guards have succeeded.
        session.candidateIndex = selected
        session.choosingBook = false
        let selectedBook = choices[selected].book.id
        session.plannedBook = selectedBook
        let planned = TutorCanvasShortcutScope(generation: 1, workspace: "synthetic", book: selectedBook, canvas: "second")
        session.attach(to: planned, voice: voice)
        XCTAssertTrue(session.active)
        XCTAssertEqual(session.candidateIndex, selected)
        XCTAssertEqual(session.choices[session.candidateIndex + 1].id, choices[5].id)
        XCTAssertEqual(session.bookChoiceGroup.index, 1)
        XCTAssertEqual(session.choices.map(\.id), choices.map(\.id))

        let foreign = TutorCanvasShortcutScope(generation: 2, workspace: "different", book: UUID(), canvas: "third")
        session.attach(to: foreign, voice: voice)
        XCTAssertFalse(session.active)
        XCTAssertTrue(session.choices.isEmpty)
        XCTAssertTrue(session.candidates.isEmpty)
        XCTAssertEqual(session.candidateIndex, 0)
        XCTAssertEqual(session.choiceGroupIndex, 0)
    }

    func testLiveBookGroupingKeepsTwoAttachmentsFromTheSameBookDistinct() throws {
        let book = try XCTUnwrap(bookGroupChoices(1).first?.book)
        let first = LiveBookChoice(book: book, attachment: "qp", title: "Question paper")
        let second = LiveBookChoice(book: book, attachment: "ms", title: "Mark scheme")
        let choices = bookGroupChoices(3) + [first, second]
        let group = LiveBookGroup(choices: choices, index: 1)
        XCTAssertEqual(group.visible.map(\.id), [first.id, second.id])
        let index = try XCTUnwrap(group.absoluteIndex(for: 1, expectedID: second.id))
        XCTAssertEqual(choices[index].attachment, "ms")
        XCTAssertNil(group.absoluteIndex(for: 1, expectedID: first.id))
        // Archive/rename checks remain at the navigation boundary; numbering
        // isn't silently compacted to another book while a group is visible.
        var changed = book
        changed.archived = true
        XCTAssertFalse(second.current(in: [changed]))
        XCTAssertEqual(group.absoluteIndex(for: 1), index)
        XCTAssertNil(group.absoluteIndex(for: 2))
    }

    func testLiveBookGroupRecognizesExistingAndBackwardVoiceCommands() {
        for words in ["下一组", "换一批", "更多", "不是这几份", "下一組", "換一批", "next group"] {
            XCTAssertEqual(LiveBookGroup.Movement(words: words), .next)
        }
        for words in ["上一组", "前一组", "上一批", "返回上一组", "上一組", "previous group"] {
            XCTAssertEqual(LiveBookGroup.Movement(words: words), .previous)
        }
        XCTAssertNil(LiveBookGroup.Movement(words: "打开第三份"))
        XCTAssertNil(LiveBookGroup.Movement(words: "下一页"))
    }
}
