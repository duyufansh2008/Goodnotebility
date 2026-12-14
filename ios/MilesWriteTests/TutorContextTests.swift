import XCTest
@testable import MilesWrite

final class TutorContextTests: XCTestCase {
    func testPersonalMemoryAndLongThreadsAreSeparated() throws {
        let key = UUID().uuidString
        let memory = TutorMemory(background: "Physics", preferences: "Hints first")
        defer { try? FileManager.default.removeItem(at: TutorMemory.location(key)) }
        try memory.save(key)
        XCTAssertEqual(try TutorMemory.load(key), memory)
        XCTAssertEqual(try TutorMemory.load(key + "-guest").prompt, "")
        var thread = TutorThread()
        for q in ["mass = 5 kg", "actually mass = 6 kg", "next", "step", "continue"] {
            thread.turns.append(TutorTurn(question: q, answer: "yes", sources: [], output: nil, providerID: "x"))
        }
        XCTAssertTrue(thread.recall("mass", provider: "x").contains("6 kg"))
        XCTAssertEqual(thread.recall("mass", provider: "y"), "")
        try thread.remember("biology", provider: "x")
        XCTAssertEqual(thread.study(provider: "x", question: "algebra", ink: "", recognized: ""), "")
    }

    func testMigrateArchiveAndRemoveDeletedTurns() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "sample.plist")
        let turn = TutorTurn(question: "abc", answer: "def", sources: [], output: nil)
        let thread = TutorThread(turns: [turn])
        try PropertyListEncoder().encode([thread]).write(to: url)
        let old = try TutorArchive.load(url)
        try TutorArchive.store(old, url: url)
        XCTAssertEqual(try TutorArchive.load(url).first?.turns.first?.answer, "def")
        try TutorArchive.store([], url: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TutorArchive.file(url, turn.id).path))
    }

    func testOverwriteRequiresSeparateConsent() throws {
        var sheet = BoardBlock(kind: .sheet, rows: [["1", "2"]])
        sheet.formulaCells = [1:"=A1*2"]
        let edit = try Tutor.edit(sheet, change: ["action": "cells", "cells": [["row":1,"column":2,"value":9]]])
        XCTAssertTrue(edit.overwritesFormula)
        XCTAssertEqual(edit.original.formulaCells?[1], "=A1*2")
        XCTAssertTrue(edit.summary.contains("=A1*2"))
    }
}
