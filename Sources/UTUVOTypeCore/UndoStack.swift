import Foundation

/// 復原用的**堆疊**（對標 Typeless 行動鍵盤）。
///
/// Typeless 的鍵盤端有 stack（原生日誌裡看得到 `[TranscriptTracker] Undo failed: Stack is empty`）：
/// 連續說三句，可以一路退回去。UTUVO Type 原本只有**單層**
/// （`KeyboardViewController.undoAction: UndoAction?`），退一次就沒得退了。
///
/// 放核心層的理由：這是純資料結構，規則（「新的編輯推入、背景整理改寫的是**最上面那一筆**而不是再推一筆」、
/// 「文件被使用者改到不能復原時，整個堆疊都不可信」)不該埋在 View Controller 裡，
/// 這裡可以單獨測。
public struct UndoStack<Element>: Equatable, Sendable where Element: Equatable & Sendable {
    /// 最多留幾筆。超過就把最舊的丟掉（記憶體有限，也不能讓復原鈕變成無限撤回）。
    public let capacity: Int
    private var storage: [Element] = []

    public init(capacity: Int = 5) {
        self.capacity = max(1, capacity)
    }

    public var isEmpty: Bool { storage.isEmpty }
    public var count: Int { storage.count }
    /// 最上面那一筆（最近一次編輯）。
    public var top: Element? { storage.last }
    /// 由舊到新。
    public var items: [Element] { storage }

    /// 記一筆新的編輯。滿了就丟最舊的。
    public mutating func push(_ item: Element) {
        storage.append(item)
        if storage.count > capacity {
            storage.removeFirst(storage.count - capacity)
        }
    }

    /// 取回最近一次編輯（並移出堆疊）。
    public mutating func pop() -> Element? {
        storage.popLast()
    }

    /// 改寫**最上面那一筆**，不新增一筆。
    ///
    /// 情境：使用者講完一句，背景整理把那段換成整理後的版本——復原鈕記的應該是「整理後那段」，
    /// 但堆疊深度不變（這還是同一次編輯，不是兩次）。
    public mutating func adjustTop(_ transform: (inout Element) -> Void) {
        guard var last = storage.popLast() else { return }
        transform(&last)
        storage.append(last)
    }

    /// 整個堆疊作廢。
    ///
    /// 情境：使用者自己改了文件（或貼上別的東西），復原鈕的位置判斷不再可信——
    /// 底下那些筆同樣是相對位置，一併作廢比留著會插錯位置安全。
    public mutating func invalidate() {
        storage.removeAll()
    }
}
