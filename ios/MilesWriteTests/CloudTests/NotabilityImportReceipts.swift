import Foundation
import XCTest
@testable import MilesWrite

extension CloudTests {
    func testNotabilityReceiptsKeepEveryFailureAndDistinguishSourceGroups() throws {
        func file(_ id: String, _ name: String) -> CloudDrive.Backup {
            .init(id: id, name: name, mimeType: "application/pdf",
                  modifiedTime: "v1", size: "16", sha256Checksum: nil)
        }
        let root = "root"
        let locations: [CloudDrive.LocatedBackup] = [
            .init(file: file("a1", "Lecture.pdf"), folderID: "bio", relativePath: ["Course", "Notes"]),
            .init(file: file("a2", "Second.pdf"), folderID: "bio", relativePath: ["Course", "Notes"]),
            .init(file: file("a3", "Third.pdf"), folderID: "bio", relativePath: ["Course", "Notes"]),
            .init(file: file("a4", "Fourth.pdf"), folderID: "bio", relativePath: ["Course", "Notes"]),
            .init(file: file("b1", "Lecture.pdf"), folderID: "chem", relativePath: ["Course", "Notes"]),
            .init(file: file("b2", "Successful.pdf"), folderID: "chem", relativePath: ["Course", "Notes"]),
            .init(file: file("b3", "Skipped.pdf"), folderID: "chem", relativePath: ["Course", "Notes"])
        ]
        let plan = NotabilityImportPlan(rootID: root, files: locations)
        XCTAssertTrue(plan.needsReview)
        var receipts = plan.groups.map { NotabilityImportPlan.Receipt(id: $0.id, title: $0.title, category: nil) }
        let bio = try XCTUnwrap(receipts.firstIndex { $0.id == "bio" })
        let chem = try XCTUnwrap(receipts.firstIndex { $0.id == "chem" })

        receipts[bio].recordFailure(locations[0].file, reason: .missingVersion)
        receipts[bio].recordFailure(locations[1].file, reason: .init(error: DocumentError.large))
        receipts[bio].recordFailure(locations[2].file, reason: .init(error: DocumentError.invalid))
        receipts[bio].recordFailure(locations[3].file, reason: .categoryChanged)
        receipts[chem].recordFailure(locations[4].file, reason: .init(error: CloudFailure.transient))
        receipts[chem].imported += 1
        receipts[chem].skipped += 1

        XCTAssertTrue(plan.shouldShowReceipts(receipts))
        XCTAssertEqual(receipts.reduce(0) { $0 + $1.failed }, 5)
        XCTAssertEqual(receipts.reduce(0) { $0 + $1.imported }, 1)
        XCTAssertEqual(receipts.reduce(0) { $0 + $1.skipped }, 1)
        XCTAssertEqual(receipts[bio].failures.map(\.name), ["Lecture.pdf", "Second.pdf", "Third.pdf", "Fourth.pdf"])
        XCTAssertEqual(receipts[bio].failures.map(\.reason), [.missingVersion, .fileSize, .unreadable, .categoryChanged])
        XCTAssertEqual(receipts[chem].failures.map(\.name), ["Lecture.pdf"])
        XCTAssertEqual(receipts[chem].failures.map(\.reason), [.temporarilyUnavailable])
        XCTAssertNotEqual(receipts[bio].title, receipts[chem].title,
                          "Same-named source folders must still be distinguishable in the result.")
        XCTAssertNotEqual(receipts[bio].failures.first?.id, receipts[chem].failures.first?.id)
        XCTAssertFalse(receipts.flatMap(\.failures).contains { $0.name == "Successful.pdf" || $0.name == "Skipped.pdf" })
    }

    func testNotabilitySingleSourceShowsDetailsOnlyForFailedImports() throws {
        let file = CloudDrive.Backup(id: "sample", name: "Lecture.note", mimeType: "application/octet-stream",
                                     modifiedTime: "v1", size: "16", sha256Checksum: nil)
        let plan = NotabilityImportPlan(rootID: "root", files: [
            .init(file: file, folderID: "root", relativePath: [])
        ])
        XCTAssertFalse(plan.needsReview)
        let group = try XCTUnwrap(plan.groups.first)
        var receipt = NotabilityImportPlan.Receipt(id: group.id, title: group.title, category: nil)
        receipt.imported = 1
        XCTAssertFalse(plan.shouldShowReceipts([receipt]))
        receipt = .init(id: group.id, title: group.title, category: nil)
        receipt.skipped = 1
        XCTAssertFalse(plan.shouldShowReceipts([receipt]))
        receipt = .init(id: group.id, title: group.title, category: nil)
        receipt.recordFailure(file, reason: .unconfirmed)
        XCTAssertTrue(plan.shouldShowReceipts([receipt]))
        XCTAssertEqual(receipt.failed, 1)
        XCTAssertEqual(receipt.failures.first?.name, file.name)
    }

    func testNotabilityFailureReasonsUseSafeLocalizedDescriptions() throws {
        typealias Reason = NotabilityImportPlan.FailureReason
        XCTAssertEqual(Reason(error: DocumentError.large), .fileSize)
        for error in [DocumentError.invalid, .pdf, .unsupported] {
            XCTAssertEqual(Reason(error: error), .unreadable)
        }
        XCTAssertEqual(Reason(error: CloudFailure.transient), .temporarilyUnavailable)
        // Never present arbitrary backend messages (potentially with IDs or
        // paths) or claim a network/storage cause without typed evidence.
        XCTAssertEqual(Reason(error: CloudFailure.service("private server detail")), .unconfirmed)
        XCTAssertEqual(Reason(error: CloudFailure.invalid), .unconfirmed)
        XCTAssertEqual(Reason(error: URLError(.timedOut)), .unconfirmed)
        for language in ["en", "zh-Hant"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let bundle = try XCTUnwrap(Bundle(url: url))
            for reason in Reason.allCases {
                let localized = bundle.localizedString(forKey: reason.rawValue, value: "MISSING", table: "Documents")
                XCTAssertNotEqual(localized, "MISSING")
                XCTAssertFalse(localized.isEmpty)
                XCTAssertEqual(reason.message(in: bundle), localized)
            }
        }
    }
}
