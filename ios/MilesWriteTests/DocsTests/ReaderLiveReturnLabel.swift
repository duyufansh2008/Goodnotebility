import XCTest
@testable import MilesWrite

extension DocsTests {
    func testReaderReturnUsesTheExplicitLongCueOnlyWhenTheWindowCanFitIt() {
        XCTAssertTrue(ReaderLiveReturnLabel.showsLongTitle(width:1032,regular:true,accessibilitySize:false))
        XCTAssertFalse(ReaderLiveReturnLabel.showsLongTitle(width:899,regular:true,accessibilitySize:false))
        XCTAssertFalse(ReaderLiveReturnLabel.showsLongTitle(width:600,regular:true,accessibilitySize:false))
        XCTAssertFalse(ReaderLiveReturnLabel.showsLongTitle(width:1032,regular:false,accessibilitySize:false))
        XCTAssertFalse(ReaderLiveReturnLabel.showsLongTitle(width:1376,regular:true,accessibilitySize:true))
    }
}
