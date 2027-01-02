import XCTest
import UIKit
@testable import MilesWrite

extension AssistantTests {
    @MainActor func testLiveDraftReadReportCountsOnlyConfirmedEntriesAndNeverRewritesFailedFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let book = UUID(), sheet = UUID()
        let page = LiveDraftPage(workspace:"fixture",book:book,sheet:sheet,document:nil,page:nil,root:root)
        func entry(_ text:String) -> LiveDraftPage.Entry {
            .init(id:UUID(),date:.now,text:text,equation:"",table:nil)
        }
        let empty = try await page.readReport()
        XCTAssertTrue(empty.entries.isEmpty)
        XCTAssertEqual(empty.unconfirmedFiles,0)
        let a = entry("First"), b = entry("Second")
        try page.save(a)
        try page.save(b)
        let complete = try await page.readReport()
        XCTAssertEqual(Set(complete.entries.map(\.id)),Set([a.id,b.id]))
        XCTAssertEqual(complete.unconfirmedFiles,0)

        let aURL = page.folder.appending(path:a.id.uuidString+".json")
        let bURL = page.folder.appending(path:b.id.uuidString+".json")
        let wrongID = try JSONEncoder().encode(entry("Different file identity"))
        try wrongID.write(to:bURL,options:.atomic)
        let partial = try await page.readReport()
        XCTAssertEqual(partial.entries.map(\.id),[a.id])
        XCTAssertEqual(partial.unconfirmedFiles,1)
        XCTAssertEqual(try Data(contentsOf:bURL),wrongID)

        let broken = Data([0x00,0xFF])
        try broken.write(to:aURL,options:.atomic)
        let unreadable = try await page.readReport()
        XCTAssertTrue(unreadable.entries.isEmpty)
        XCTAssertEqual(unreadable.unconfirmedFiles,2)
        XCTAssertEqual(try Data(contentsOf:aURL),broken)
        XCTAssertEqual(try Data(contentsOf:bURL),wrongID)
        // Simulate the same files becoming readable later. No automatic
        // deletion/overwrite by the reader; here the fixture alone replaces them.
        try page.save(a)
        try page.save(b)
        let retried = try await page.readReport()
        XCTAssertEqual(Set(retried.entries.map(\.id)),Set([a.id,b.id]))
        XCTAssertEqual(retried.unconfirmedFiles,0)
        for wrong in [
            LiveDraftPage(workspace:"other",book:book,sheet:sheet,document:nil,page:nil,root:root),
            LiveDraftPage(workspace:"fixture",book:UUID(),sheet:sheet,document:nil,page:nil,root:root),
            LiveDraftPage(workspace:"fixture",book:book,sheet:UUID(),document:nil,page:nil,root:root)
        ] {
            let report = try await wrong.readReport()
            XCTAssertTrue(report.entries.isEmpty)
            XCTAssertEqual(report.unconfirmedFiles,0)
        }
    }

    @MainActor func testLiveDraftReadReportDistinguishesUnavailableDirectoryFromEmptyAndCanRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let page = LiveDraftPage(workspace:"fixture",book:UUID(),sheet:UUID(),document:nil,page:nil,root:root)
        let note = LiveDraftPage.Entry(id:UUID(),date:.now,text:"Local draft",equation:"",table:nil)
        try page.save(note)
        let fm = FileManager.default
        let parked = page.folder.deletingLastPathComponent().appending(path:"parked",directoryHint:.isDirectory)
        try fm.moveItem(at:page.folder,to:parked)
        try Data([1,2]).write(to:page.folder)
        do {
            _ = try await page.readReport()
            XCTFail("An unavailable directory must not be an empty successful read")
        } catch {
            XCTAssertEqual(try Data(contentsOf:page.folder),Data([1,2]))
        }
        try fm.removeItem(at:page.folder)
        try fm.moveItem(at:parked,to:page.folder)
        let result = try await page.readReport()
        XCTAssertEqual(result.entries.map(\.id),[note.id])
        XCTAssertEqual(result.unconfirmedFiles,0)
    }

    @MainActor func testLiveDraftReadReportRejectsOversizedDirectoryAndSymlinkFilesIndependently() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let page = LiveDraftPage(workspace:"fixture",book:UUID(),sheet:UUID(),document:nil,page:nil,root:root)
        let fm = FileManager.default
        let good = LiveDraftPage.Entry(id:UUID(),date:.now,text:"Confirmed",equation:"",table:nil)
        try page.save(good)
        let oversize = page.folder.appending(path:UUID().uuidString+".json")
        let extra = Data(repeating:0xFE,count:512*1024+1)
        try extra.write(to:oversize)
        let directory = page.folder.appending(path:UUID().uuidString+".json",directoryHint:.isDirectory)
        try fm.createDirectory(at:directory,withIntermediateDirectories:false)
        let linked = LiveDraftPage.Entry(id:UUID(),date:.now,text:"Not a local draft",equation:"",table:nil)
        let outside = root.appending(path:"not-a-draft.txt")
        let linkedBytes = try JSONEncoder().encode(linked)
        try linkedBytes.write(to:outside)
        let link = page.folder.appending(path:linked.id.uuidString+".json")
        try fm.createSymbolicLink(at:link,withDestinationURL:outside)
        let result = try await page.readReport()
        XCTAssertEqual(result.entries.map(\.id),[good.id])
        XCTAssertEqual(result.unconfirmedFiles,3)
        XCTAssertEqual(try Data(contentsOf:oversize),extra)
        XCTAssertEqual(try Data(contentsOf:outside),linkedBytes)
        XCTAssertEqual(try link.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink,true)
        XCTAssertEqual(try directory.resourceValues(forKeys:[.isDirectoryKey]).isDirectory,true)
    }
}
