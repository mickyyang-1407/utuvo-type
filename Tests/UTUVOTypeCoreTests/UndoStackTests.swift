import XCTest
@testable import UTUVOTypeCore

/// 復原堆疊（2026-11-20，REA 對標 Typeless 行動鍵盤的 undo stack）。
///
/// 三條規則最關鍵：
///   1. 連續編輯要能一路退回去（單層退一次就沒得退，是舊版的落差）。
///   2. 背景整理改寫的是**最上面那一筆**，不是再推一筆（否則復原深度會憑空多一格）。
///   3. 文件被使用者改到不能復原時，**整個堆疊**都要作廢（底下那些筆的位置同樣不可信）。
final class UndoStackTests: XCTestCase {

    func testPushAndPopInReverseOrder() {
        var stack = UndoStack<String>(capacity: 5)
        XCTAssertTrue(stack.isEmpty)
        stack.push("第一句")
        stack.push("第二句")
        stack.push("第三句")
        XCTAssertEqual(stack.count, 3)
        XCTAssertEqual(stack.top, "第三句")
        XCTAssertEqual(stack.pop(), "第三句")
        XCTAssertEqual(stack.pop(), "第二句")
        XCTAssertEqual(stack.pop(), "第一句")
        XCTAssertNil(stack.pop(), "退完了就沒有了")
        XCTAssertTrue(stack.isEmpty)
    }

    /// 連續三次編輯都能退（這是 Typeless 有、我們原本沒有的部分）。
    func testCanUndoSeveralTimesInARow() {
        var stack = UndoStack<Int>(capacity: 5)
        stack.push(1); stack.push(2); stack.push(3)
        XCTAssertEqual(stack.pop(), 3)
        XCTAssertEqual(stack.pop(), 2)
        XCTAssertEqual(stack.pop(), 1)
    }

    /// 容量到了就丟最舊的（不能讓復原鈕變成無限撤回，也不能撐爆記憶體）。
    func testCapacityDropsOldest() {
        var stack = UndoStack<Int>(capacity: 3)
        for i in 1...5 { stack.push(i) }
        XCTAssertEqual(stack.count, 3)
        XCTAssertEqual(stack.items, [3, 4, 5])
        XCTAssertEqual(stack.pop(), 5)
    }

    /// 容量至少是 1（傳 0 或負數不該讓堆疊壞掉）。
    func testCapacityIsAtLeastOne() {
        var stack = UndoStack<Int>(capacity: 0)
        stack.push(1)
        XCTAssertEqual(stack.count, 1)
        XCTAssertEqual(stack.pop(), 1)
    }

    /// 背景整理改寫最近一次編輯：改的是最上面那一筆，深度不變。
    func testAdjustTopRewritesTopWithoutChangingDepth() {
        var stack = UndoStack<String>(capacity: 5)
        stack.push("原始")
        stack.push("待整理")
        stack.adjustTop { $0 = "整理後" }
        XCTAssertEqual(stack.count, 2, "改寫不是新增，深度不能變")
        XCTAssertEqual(stack.top, "整理後")
        XCTAssertEqual(stack.pop(), "整理後")
        XCTAssertEqual(stack.pop(), "原始")
    }

    /// 空的堆疊 adjustTop 不會出事。
    func testAdjustTopOnEmptyStackIsSafe() {
        var stack = UndoStack<String>(capacity: 5)
        stack.adjustTop { $0 = "x" }
        XCTAssertTrue(stack.isEmpty)
    }

    /// 文件被改到不能復原 → 整個堆疊作廢（底下那些筆的位置同樣不可信）。
    func testInvalidateClearsEverything() {
        var stack = UndoStack<Int>(capacity: 5)
        stack.push(1); stack.push(2)
        stack.invalidate()
        XCTAssertTrue(stack.isEmpty)
        XCTAssertNil(stack.pop())
    }
}
