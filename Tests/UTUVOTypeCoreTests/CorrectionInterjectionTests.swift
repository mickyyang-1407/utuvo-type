import XCTest
@testable import UTUVOTypeCore

final class CorrectionInterjectionTests: XCTestCase {
    private func cleaned(_ raw: String) -> String { Normalizer().normalize(raw).cleaned }

    func testInterjectionAfterCorrectionMarkerStillCorrects() {
        XCTAssertEqual(cleaned("取樣率用48K，不是喔，是96K"), "取樣率用96K")
        XCTAssertEqual(cleaned("取樣率用48K，不對喔，是96K"), "取樣率用96K")
        XCTAssertEqual(cleaned("取樣率用48K，不是啦，是96K"), "取樣率用96K")
        XCTAssertEqual(cleaned("取樣率用48K，不對呀，是96K"), "取樣率用96K")
    }

    func testInterjectionWithoutFollowingCommaIsLeftAlone() {
        XCTAssertEqual(cleaned("這樣不是喔。"), "這樣不是喔。")
        XCTAssertEqual(cleaned("你確定不是喔？"), "你確定不是喔？")
        XCTAssertEqual(cleaned("這樣不是啦。"), "這樣不是啦。")
    }

    func testMonthDaySelfCorrectionDoesNotDuplicateMonth() {
        XCTAssertEqual(cleaned("約在10月5號，不對，10月15號"), "約在10月15號")
        XCTAssertEqual(cleaned("約在5月3號，不對，6月3號"), "約在6月3號")
        XCTAssertEqual(cleaned("約在10月5號，不對，15號"), "約在10月15號")
        XCTAssertEqual(cleaned("2026年10月5日，不對，10月15日"), "2026 年 10 月 15 日")
        XCTAssertEqual(cleaned("約在十月五號，不對，十月十五號"), "約在10 月 15 號")
    }
}
