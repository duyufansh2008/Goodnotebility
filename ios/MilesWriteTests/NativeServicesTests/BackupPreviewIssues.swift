import SwiftUI
import UIKit
import XCTest
@testable import MilesWrite

extension NativeServicesTests {
    @MainActor
    func testPortableBackupPreviewMakesOnlyEvidenceBasedReadDiagnoses() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let cap = 8 * 1024 * 1024
        let fullSizeInvalid = Data(repeating: 7, count: cap)
        let overSize = Data(repeating: 7, count: cap + 1)
        let empty = Data()
        let malformed = Data("Synthetic invalid archive".utf8)
        let emptyNote = try NotebookBackup.archive(Board.notebook())
        var note = Board.notebook()
        note.blocks = [BoardBlock(kind: .text, frame: CGRect(x: 20, y: 60, width: 200, height: 80),
                                  text: "Synthetic lesson")]
        let valid = try NotebookBackup.archive(note)

        var releases = 0
        func preview(_ url: URL) throws -> Data {
            try NotebookBackup.withGrant(url, start: { _ in true }, stop: { _ in releases += 1 }) {
                try ShelfCheckpoint.portableCover(url)
            }
        }
        func diagnose(_ name: String, bytes: Data, expected: BackupPreviewIssue, line: UInt = #line) throws {
            let url = folder.appending(path: name + ".mwpk")
            try bytes.write(to: url)
            let before = releases
            XCTAssertThrowsError(try preview(url), line: line) {
                XCTAssertEqual(BackupPreviewIssue(readError: $0), expected, line: line)
            }
            XCTAssertEqual(releases, before + 1, line: line)
            XCTAssertEqual(try Data(contentsOf: url), bytes, line: line)
        }

        try diagnose("zero", bytes: empty, expected: .emptyFile)
        try diagnose("too-large", bytes: overSize, expected: .exceedsPreviewLimit)
        // Exactly at the cap, malformed content is not evidence of exceeding it.
        try diagnose("cap", bytes: fullSizeInvalid, expected: .unavailable)
        try diagnose("malformed", bytes: malformed, expected: .unavailable)
        try diagnose("valid-but-blank", bytes: emptyNote, expected: .unavailable)

        let file = folder.appending(path: "valid.mwpk")
        try valid.write(to: file)
        let png = try preview(file)
        XCTAssertNotNil(UIImage(data: png))
        XCTAssertTrue(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
        XCTAssertEqual(try Data(contentsOf: file), valid)

        let beforeDenied = releases
        XCTAssertThrowsError(try NotebookBackup.withGrant(file, start: { _ in false }, stop: { _ in releases += 1 }) {
            XCTFail("The preview must not read a file without its grant.")
            return Data()
        }) {
            XCTAssertEqual(BackupPreviewIssue(readError: $0), .accessDenied)
        }
        XCTAssertEqual(releases, beforeDenied)
        XCTAssertEqual(try Data(contentsOf: file), valid)

        // Missing paths and links are not necessarily permission failures, and
        // a selected symlink must not be followed to materialize another file.
        let absent = folder.appending(path: "absent.mwpk")
        XCTAssertThrowsError(try preview(absent)) {
            XCTAssertEqual(BackupPreviewIssue(readError: $0), .unavailable)
        }
        let link = folder.appending(path: "link.mwpk")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try preview(link)) {
            XCTAssertEqual(BackupPreviewIssue(readError: $0), .unavailable)
        }
        XCTAssertEqual(try Data(contentsOf: file), valid)
    }

    @MainActor
    func testBackupPreviewSelectionCancellationAndAmbiguousErrorsKeepTheirMeaning() {
        XCTAssertNil(BackupPreviewIssue.pickerIssue(CocoaError(.userCancelled)))
        XCTAssertNil(BackupPreviewIssue.pickerIssue(CancellationError()))
        XCTAssertEqual(BackupPreviewIssue.pickerIssue(CocoaError(.fileReadNoPermission)), .accessDenied)
        XCTAssertEqual(BackupPreviewIssue(readError: POSIXError(.EACCES)), .accessDenied)
        XCTAssertEqual(BackupPreviewIssue(readError: CocoaError(.fileReadTooLarge)), .unavailable)
        XCTAssertEqual(BackupPreviewIssue(readError: CocoaError(.fileReadCorruptFile)), .unavailable)
        XCTAssertEqual(BackupPreviewIssue(readError: DocumentError.unsupported), .unavailable)
        XCTAssertNotEqual(BackupPreviewIssue.emptyFile.explanation, BackupPreviewIssue.exceedsPreviewLimit.explanation)
        XCTAssertNotEqual(BackupPreviewIssue.accessDenied.explanation, BackupPreviewIssue.unavailable.explanation)
    }
}
