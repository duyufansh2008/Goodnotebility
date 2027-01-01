import Foundation
import XCTest
@testable import MilesWrite

extension CloudTests {
    @MainActor
    func testNotabilityStopUsesCurrentTaskPurposeAndResetsForOrdinaryTransfer() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let account = CloudAccount(configuration: .ephemeral, stateDirectory: root)
        defer {
            account.session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: root)
        }
        let importMessage = String(localized: "已请求停止导入。已完成的笔记保留在书架；再次选择同一备份文件夹可继续，已导入的版本会跳过。", table: "Sync")
        let ordinaryMessage = String(localized: "操作已取消。本机画板已保留，已上传的部分请在 Drive 中核对。", table: "Sync")
        XCTAssertNotEqual(importMessage, ordinaryMessage)
        XCTAssertEqual(account.operationPurpose, .ordinary)

        // Use the real controller's task, progress and cancellation mechanism.
        // No external account, Drive requests, timing sleeps or real notes.
        await account.perform(purpose: .notabilityImport) {
            XCTAssertTrue(account.working)
            XCTAssertEqual(account.operationPurpose, .notabilityImport)
            XCTAssertFalse(account.canStopNotabilityImport)
            account.cancelOperation()
            XCTAssertFalse(Task.isCancelled, "Do not grant a new cancellation path before the existing cancellable stage.")
            await account.perform {
                XCTFail("Another operation must not replace the current task's purpose.")
            }
            XCTAssertEqual(account.operationPurpose, .notabilityImport)

            account.driveProgress("Synthetic backup import")
            XCTAssertTrue(account.canStopNotabilityImport)
            account.cancelOperation()
            XCTAssertTrue(Task.isCancelled)
            XCTAssertFalse(account.canCancel)
            XCTAssertFalse(account.canStopNotabilityImport)
            XCTAssertEqual(account.message, importMessage)
            try Task.checkCancellation()
            XCTFail("The real task should stop after cancellation.")
        }
        XCTAssertFalse(account.working)
        XCTAssertFalse(account.canStopNotabilityImport)
        XCTAssertEqual(account.operationPurpose, .ordinary)
        XCTAssertEqual(account.message, importMessage)

        // A subsequent ordinary operation keeps the original upload-specific
        // cancellation wording and never presents stop-import controls.
        await account.perform {
            XCTAssertEqual(account.operationPurpose, .ordinary)
            XCTAssertTrue(account.message.isEmpty)
            account.driveProgress("Synthetic ordinary upload")
            XCTAssertTrue(account.canCancel)
            XCTAssertFalse(account.canStopNotabilityImport)
            account.cancelOperation()
            XCTAssertEqual(account.message, ordinaryMessage)
            try Task.checkCancellation()
            XCTFail("The ordinary task should still be cancelled.")
        }
        XCTAssertFalse(account.working)
        XCTAssertEqual(account.operationPurpose, .ordinary)
        XCTAssertEqual(account.message, ordinaryMessage)

        await account.perform(purpose: .notabilityImport) {
            account.driveProgress("Synthetic successful import")
            XCTAssertTrue(account.canStopNotabilityImport)
        }
        XCTAssertFalse(account.working)
        XCTAssertFalse(account.canCancel)
        XCTAssertEqual(account.operationPurpose, .ordinary)
        XCTAssertTrue(account.message.isEmpty)

        await account.perform(purpose: .notabilityImport) {
            throw CocoaError(.fileReadUnknown)
        }
        XCTAssertFalse(account.working)
        XCTAssertEqual(account.operationPurpose, .ordinary)
        XCTAssertFalse(account.canStopNotabilityImport)
        XCTAssertFalse(account.message.isEmpty)
    }

    func testNotabilityStopDescriptionsAreLocalized() throws {
        let keys = [
            "停止导入", "停止导入并返回",
            "已完成的笔记会保留在书架。下次选择同一备份文件夹可继续导入。",
            "已请求停止导入。已完成的笔记保留在书架；再次选择同一备份文件夹可继续，已导入的版本会跳过。"
        ]
        for language in ["en", "zh-Hant"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let bundle = try XCTUnwrap(Bundle(url: url))
            for key in keys {
                let text = bundle.localizedString(forKey: key, value: "MISSING", table: "Sync")
                XCTAssertNotEqual(text, "MISSING")
                XCTAssertFalse(text.isEmpty)
            }
        }
    }
}
