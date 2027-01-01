import XCTest
@testable import MilesWrite

final class HomeIntroCopyTests: XCTestCase {
    func testIntroductionSeparatesResumingTheCurrentBoardFromUnsavedPracticeInEveryLanguage() {
        let languages: [(HomeCopy, String, String, String)] = [
            (.simplified, "打开当前画板", "临时试写画板（不会保存）", "打开个人画板"),
            (.traditional, "開啟目前畫板", "臨時試寫畫板（不會儲存）", "開啟個人畫板"),
            (.english, "Open current board", "Temporary practice board (not saved)", "Open personal boards")
        ]
        for (copy, resume, practice, signedIn) in languages {
            XCTAssertEqual(copy.openCurrentBoard, resume)
            XCTAssertEqual(copy.demo, practice)
            XCTAssertEqual(copy.openWorkspace, signedIn)
            XCTAssertNotEqual(copy.openCurrentBoard, copy.demo)
        }
    }
}
