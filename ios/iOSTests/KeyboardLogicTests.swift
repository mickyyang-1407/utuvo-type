import XCTest
import UIKit
@testable import UTUVOTypeiOS
import UTUVOTypeCore

/// 鍵盤純邏輯：模式判定、送出鍵文案、用量統計。
final class KeyboardLogicTests: XCTestCase {
    func testSplitKeyboardClearanceAfterPixelRounding() throws {
        for scale: CGFloat in [2, 3] {
            let half = TypingKeyboardLayout.displayHalfGap(scale: scale)
            for width: CGFloat in [700, 700 + 1 / scale, 789, 790, 795, 800, 951] {
                let row = width - 6
                let bottom = TypingKeyboardLayout.splitBottom(width: row, widths: [148, 210, 176],
                                                              spaceIndex: 1, halfGap: half)
                let rowFrames = try XCTUnwrap(TypingKeyboardLayout.hingeFrames(
                    width: row, hinge: (row / 2 - half)...(row / 2 + half),
                    widths: Array(repeating: row / 11, count: 11)))
                for frame in rowFrames + bottom {
                    let left = (frame.minX * scale).rounded() / scale
                    let right = (frame.maxX * scale).rounded() / scale
                    XCTAssertTrue(right <= row / 2 - 28 || left >= row / 2 + 28)
                }
                let flowerRight = ((width / 2 - half) * scale).rounded() / scale
                XCTAssertLessThanOrEqual(flowerRight, width / 2 - 28)
            }
        }
    }

    func testSplitKeyboardClearanceAndSpaceKeys() throws {
        let inner = CGSize(width: 951, height: 669)
        for width: CGFloat in [320, 402, 466, 669, 699, 700, 780, 789, 790, 795, 800, 951] {
            XCTAssertFalse(TypingKeyboardLayout.split(width: width, screen: CGSize(width: 1366, height: 1024),
                                                      isPad: true, closed: false))
            let split = TypingKeyboardLayout.split(width: width, screen: inner, isPad: false, closed: false)
            XCTAssertEqual(split, width >= 700, "\(width)")
            guard split else { continue }
            let row = width - 6
            for fractions: [CGFloat?] in [[0.2, nil, 0.24], [0.2, 0.09, nil, 0.24],
                                          [0.2, 0.11, nil, 0.24], [0.2, 0.09, 0.11, nil, 0.24]] {
                let space = try XCTUnwrap(fractions.firstIndex(of: nil))
                let original = TypingKeyboardLayout.bottomRowWidths(width: row, fractions: fractions, spaceIndex: space)
                let keys = TypingKeyboardLayout.splitBottom(width: row, widths: original, spaceIndex: space)
                XCTAssertEqual(keys.count, fractions.count + 1)
                XCTAssertEqual(keys[space].maxX, row / 2 - 28, accuracy: 0.001)
                XCTAssertEqual(keys[space + 1].minX, row / 2 + 28, accuracy: 0.001)
                for key in keys {
                    XCTAssertGreaterThanOrEqual(key.width, 44)
                    XCTAssertTrue(key.maxX <= row / 2 - 27.999 || key.minX >= row / 2 + 27.999)
                }
                for (a, b) in zip(keys, keys.dropFirst()) {
                    XCTAssertGreaterThanOrEqual(b.minX - a.maxX, 5.999)
                }
            }
        }
    }

    /// 同一個鍵盤寬度，一般iPhone橫放不能分成左右兩半，Duo攤開橫放要分。
    func testSameWidthSplitsOnlyOnTheUnfoldedDuo() {
        let phones = [CGSize(width: 956, height: 440), CGSize(width: 932, height: 430),
                      CGSize(width: 874, height: 402), CGSize(width: 667, height: 375)]
        let inner = CGSize(width: 951, height: 669), outer = CGSize(width: 678, height: 466)
        for width: CGFloat in [720, 789, 790, 832, 951] {
            for phone in phones {
                XCTAssertFalse(TypingKeyboardLayout.split(width: width, screen: phone, isPad: false, closed: false),
                               "一般iPhone \(phone) 寬\(width)")
            }
            XCTAssertTrue(TypingKeyboardLayout.split(width: width, screen: inner, isPad: false, closed: false),
                          "Duo攤開 寬\(width)")
            XCTAssertFalse(TypingKeyboardLayout.split(width: width, screen: inner, isPad: false, closed: true),
                           "剛收合、螢幕尺寸還沒換 寬\(width)")
            XCTAssertFalse(TypingKeyboardLayout.split(width: width, screen: outer, isPad: false, closed: false),
                           "Duo外螢幕 寬\(width)")
            XCTAssertFalse(TypingKeyboardLayout.split(width: width, screen: .zero, isPad: false, closed: false))
        }
        // 內螢幕直放時摺線是橫的，左右並排視窗則在摺線同一側，都不分。
        XCTAssertFalse(TypingKeyboardLayout.split(width: 669, screen: CGSize(width: 669, height: 951),
                                                  isPad: false, closed: false))
        XCTAssertFalse(TypingKeyboardLayout.split(width: 475, screen: inner, isPad: false, closed: false))
    }

    func testKeyboardGeometryTracksFoldAndKeepsArcAndSideKeysVisible() {
        let outer = KeyboardGeometry(screen: CGSize(width: 466, height: 678), isPad: false, closed: false)
        let innerSize = CGSize(width: 951, height: 669)
        let closed = KeyboardGeometry(screen: CGSize(width: 669, height: 951), isPad: false, closed: true)
        let phone = KeyboardGeometry(screen: CGSize(width: 402, height: 874), isPad: false, closed: false)
        let pad = KeyboardGeometry(screen: innerSize, isPad: true, closed: false)
        XCTAssertEqual(outer, closed)
        XCTAssertEqual([outer.voice, phone.voice, pad.voice], [156, 160, 168])
        XCTAssertEqual([outer.letters, phone.letters, pad.letters], [222, 232, 288])
        XCTAssertEqual([outer.zhuyin, phone.zhuyin, pad.zhuyin], [252, 262, 330])
        for g in [outer, phone, pad] {
            XCTAssertGreaterThanOrEqual(g.center - g.radius, 22)
            XCTAssertGreaterThanOrEqual(g.center - g.recordHeight / 2, 48)
            XCTAssertLessThanOrEqual(g.center + g.recordHeight / 2, g.voice - 8)
        }
    }


    func testTypingKeyboardHalfOpenHingePushesKeysOffTheFold() {
        // 半開橫放：鍵盤寬 951，rowsStack 左右各 3 → 每列寬 945；摺線置中 40 點。
        let rowWidth: CGFloat = 945
        let hinge: ClosedRange<CGFloat> = 452.5...492.5
        func assertClear(_ name: String, _ frames: [CGRect], expected: Int) {
            XCTAssertEqual(frames.count, expected, "\(name) 按鍵數量不變")
            for (i, f) in frames.enumerated() {
                let entirelyLeft = f.maxX <= hinge.lowerBound + 0.01
                let entirelyRight = f.minX >= hinge.upperBound - 0.01
                XCTAssertTrue(entirelyLeft || entirelyRight, "\(name)[\(i)] 壓在摺線上：\(f)")
                XCTAssertGreaterThan(f.width, 20, "\(name)[\(i)] 按鍵不應被壓成看不見")
            }
        }
        // 注音四列：每列 11 顆（第四列最後一顆是刪除鍵，同為 1 單位）
        for row in 0..<4 {
            let old = TypingKeyboardLayout.standardRowWidths(width: rowWidth, units: Array(repeating: 1, count: 11), totalUnits: 11)
            let frames = try! XCTUnwrap(TypingKeyboardLayout.hingeFrames(width: rowWidth, hinge: hinge, widths: old))
            assertClear("注音列\(row)", frames, expected: 11)
            // 按鍵高度不受影響
            XCTAssertEqual(KeyboardGeometry.keyHeight, 44)
        }
        // 英文三列
        let english: [([CGFloat], CGFloat)] = [
            (Array(repeating: 1, count: 10), 10),
            (Array(repeating: 1, count: 9), 10),
            ([1.5, 1, 1, 1, 1, 1, 1, 1.5], 10),
        ]
        for (i, (units, total)) in english.enumerated() {
            let old = TypingKeyboardLayout.standardRowWidths(width: rowWidth, units: units, totalUnits: total)
            let frames = try! XCTUnwrap(TypingKeyboardLayout.hingeFrames(width: rowWidth, hinge: hinge, widths: old))
            assertClear("英數列\(i)", frames, expected: units.count)
        }
        // 底排：注音（123、地球、拼、空白、換行）與英文（123、空白、換行）
        let zhuyinFractions: [CGFloat?] = [0.2, 0.09, 0.11, nil, 0.24]
        let zhuyinBottom = TypingKeyboardLayout.bottomRowWidths(width: rowWidth, fractions: zhuyinFractions, spaceIndex: 3)
        let zhuyinFrames = try! XCTUnwrap(TypingKeyboardLayout.hingeFrames(width: rowWidth, hinge: hinge, widths: zhuyinBottom, split: 3))
        assertClear("注音底排", zhuyinFrames, expected: 5)
        XCTAssertGreaterThanOrEqual(zhuyinFrames[3].minX, hinge.upperBound - 0.01, "空白鍵整個在摺線右邊")

        let englishFractions: [CGFloat?] = [0.2, nil, 0.24]
        let englishBottom = TypingKeyboardLayout.bottomRowWidths(width: rowWidth, fractions: englishFractions, spaceIndex: 1)
        let englishFrames = try! XCTUnwrap(TypingKeyboardLayout.hingeFrames(width: rowWidth, hinge: hinge, widths: englishBottom, split: 1))
        assertClear("英文底排", englishFrames, expected: 3)

        // 一般 iPhone 沒有摺線：原本的寬度公式不變（左右 3 點以內等於 view 寬度）
        let phoneViewWidth: CGFloat = 402
        let phoneRowWidth = phoneViewWidth - 6
        let phone = TypingKeyboardLayout.standardRowWidths(width: phoneRowWidth, units: Array(repeating: 1, count: 11), totalUnits: 11)
        XCTAssertEqual(phone.reduce(0, +) + TypingKeyboardLayout.spacing * 10, phoneRowWidth, accuracy: 0.01)
        XCTAssertEqual(KeyboardGeometry.keyHeight, 44)
        XCTAssertEqual(KeyboardGeometry.keyGap, 6)
    }

    func testDuoAndResizableWindowLayouts() {
        for size in [CGSize(width: 669, height: 951), CGSize(width: 951, height: 669)] {
            let inner = KeyboardGeometry(screen: size, isPad: false, closed: false)
            XCTAssertTrue(inner.expanded)
            XCTAssertFalse(inner.compact)
            XCTAssertFalse(inner.pad)
            XCTAssertEqual(inner.voice, 168)
            XCTAssertFalse(KeyboardGeometry(screen: size, isPad: false, closed: true).expanded)
        }
        let pad = CGSize(width: 834, height: 1210)
        for width: CGFloat in [320, 402, 466, 600, 619, 620, 669, 834, 951, 1366, 2048] {
            let layout = DictationLayout(width: width)
            let keyboard = KeyboardGeometry(screen: pad, isPad: true, closed: false, viewportWidth: width)
            XCTAssertEqual(layout.split, width >= 620)
            XCTAssertEqual(keyboard.expanded, layout.split)
            XCTAssertTrue(keyboard.pad)
            XCTAssertEqual(keyboard.voice, layout.split ? 168 : 160)
            XCTAssertEqual(keyboard.letters, layout.split ? 288 : 232)
            XCTAssertEqual(keyboard.zhuyin, layout.split ? 330 : 262)
            if layout.split {
                XCTAssertGreaterThanOrEqual(layout.controlsWidth, 240)
                XCTAssertGreaterThanOrEqual(layout.contentWidth - layout.controlsWidth - layout.gap - 8, 320)
                XCTAssertLessThanOrEqual(layout.contentWidth, 1120)
            }
        }
    }

    func testModeDecision() {
        XCTAssertEqual(KeyboardMode.decide(selectedText: nil, translateTarget: nil), .dictate)
        XCTAssertEqual(KeyboardMode.decide(selectedText: "   ", translateTarget: nil), .dictate)
        XCTAssertEqual(KeyboardMode.decide(selectedText: "hello", translateTarget: nil), .edit(selection: "hello"))
        let ja = TranslationTarget.all.first { $0.code == "ja" }!
        // 剛長按選了語言＝翻譯優先，即使有選取
        XCTAssertEqual(KeyboardMode.decide(selectedText: "hello", translateTarget: ja), .translate(target: ja))
    }

    func testNoModeInsertsPartials() {
        let ja = TranslationTarget.all.first { $0.code == "ja" }!
        XCTAssertFalse(KeyboardMode.dictate.insertsPartials)
        XCTAssertFalse(KeyboardMode.edit(selection: "x").insertsPartials)
        XCTAssertFalse(KeyboardMode.translate(target: ja).insertsPartials)
    }

    func testShouldFlushPendingBeforeStartTruthTable() {
        // 翻譯／編輯模式不該 flush（沒有「整理中」階段）。
        let notDictating = KeyboardMode.edit(selection: "x")
        XCTAssertFalse(notDictating == .dictate)
        XCTAssertFalse(KeyboardMode.shouldFlushPendingBeforeStart(isDictating: false,
                                                                  hasPendingCommand: true,
                                                                  isRecording: false,
                                                                  lastTranscript: "明天下午三點"))
        // 沒等待中的指令：false
        XCTAssertFalse(KeyboardMode.shouldFlushPendingBeforeStart(isDictating: true,
                                                                  hasPendingCommand: false,
                                                                  isRecording: false,
                                                                  lastTranscript: "明天下午三點"))
        // 正在錄音：false（會走 stop 分支，不會走 flush）
        XCTAssertFalse(KeyboardMode.shouldFlushPendingBeforeStart(isDictating: true,
                                                                  hasPendingCommand: true,
                                                                  isRecording: true,
                                                                  lastTranscript: "明天下午三點"))
        // 全空白：false
        XCTAssertFalse(KeyboardMode.shouldFlushPendingBeforeStart(isDictating: true,
                                                                  hasPendingCommand: true,
                                                                  isRecording: false,
                                                                  lastTranscript: "   \n\t "))
        XCTAssertFalse(KeyboardMode.shouldFlushPendingBeforeStart(isDictating: true,
                                                                  hasPendingCommand: true,
                                                                  isRecording: false,
                                                                  lastTranscript: ""))
        // 全成立：true
        XCTAssertTrue(KeyboardMode.shouldFlushPendingBeforeStart(isDictating: true,
                                                                 hasPendingCommand: true,
                                                                 isRecording: false,
                                                                 lastTranscript: "明天下午三點"))
    }

    func testPendingTranscriptIgnoresWhenNoOrMismatchedID() {
        let id = UUID()
        // pendingID 為 nil → 用 local
        XCTAssertEqual(KeyboardMode.pendingTranscript(local: "明天下午三點",
                                                     pendingID: nil,
                                                     sharedCommandID: id,
                                                     sharedPartial: "partial 文字",
                                                     sharedFinal: nil),
                       "明天下午三點")
        // sharedCommandID 不符 → 用 local（不要拿錯段的文字）
        XCTAssertEqual(KeyboardMode.pendingTranscript(local: "明天下午三點",
                                                     pendingID: id,
                                                     sharedCommandID: UUID(),
                                                     sharedPartial: "partial 文字",
                                                     sharedFinal: nil),
                       "明天下午三點")
    }

    func testPendingTranscriptPrefersSharedWhenLocalEmpty() {
        let id = UUID()
        // local 空、shared partial 有字 → shared
        XCTAssertEqual(KeyboardMode.pendingTranscript(local: "",
                                                     pendingID: id,
                                                     sharedCommandID: id,
                                                     sharedPartial: "明天下午三點",
                                                     sharedFinal: nil),
                       "明天下午三點")
    }

    func testPendingTranscriptPrefersFinalOverPartial() {
        let id = UUID()
        // sharedFinal 優先於 sharedPartial
        XCTAssertEqual(KeyboardMode.pendingTranscript(local: "短",
                                                     pendingID: id,
                                                     sharedCommandID: id,
                                                     sharedPartial: "partial 文字",
                                                     sharedFinal: "final 文字"),
                       "final 文字")
    }

    func testPendingTranscriptPrefersFinalEvenWhenShorter() {
        // R3-3（luna-review 2026-09-25）：sharedFinal 是主 app 走過字典的最終版，比 partial 權威；
        // 不比長度（定稿可能比 partial 短）。
        let id = UUID()
        XCTAssertEqual(KeyboardMode.pendingTranscript(local: "很長很長的 local 文字",
                                                     pendingID: id,
                                                     sharedCommandID: id,
                                                     sharedPartial: "partial 文字",
                                                     sharedFinal: "短"),
                       "短")
    }

    func testPendingTranscriptFallsBackToLocalWhenSharedShorter() {
        let id = UUID()
        // shared 比 local 短 → 用 local（空白誤觸或被截斷時不要撐場）
        XCTAssertEqual(KeyboardMode.pendingTranscript(local: "明天下午三點在錄音室",
                                                     pendingID: id,
                                                     sharedCommandID: id,
                                                     sharedPartial: "你好",
                                                     sharedFinal: nil),
                       "明天下午三點在錄音室")
    }

    func testPendingTranscriptFallsBackToLocalWhenSharedAllWhitespace() {
        let id = UUID()
        // shared 全空白（partial 與 final 都沒字） → 用 local
        XCTAssertEqual(KeyboardMode.pendingTranscript(local: "明天下午三點",
                                                     pendingID: id,
                                                     sharedCommandID: id,
                                                     sharedPartial: "   \n\t ",
                                                     sharedFinal: nil),
                       "明天下午三點")
    }

    func testQuickPickDefaultsHaveEnglishInTheMiddle() {
        XCTAssertEqual(QuickPickStore.resolve(nil), ["ja", "ko", "en", "zh-Hant", "fr"])
        XCTAssertEqual(QuickPickStore.resolve(nil)[2], "en")
    }

    func testQuickPickResolveCleansUnknownDuplicatesAndCaps() {
        XCTAssertEqual(QuickPickStore.resolve(["de", "xx", "de", "es"]), ["de", "es"], "不認得的、重複的丟掉")
        XCTAssertEqual(QuickPickStore.resolve(["en", "ja", "ko", "fr", "de", "es", "it"]).count, 5, "最多 5 個")
        XCTAssertEqual(QuickPickStore.resolve([]), QuickPickStore.defaultCodes, "空的回預設，鍵盤長按不能沒語言")
    }

    func testQuickPickToggle() {
        XCTAssertEqual(QuickPickStore.toggled("de", in: ["en"]), ["en", "de"], "加到最後")
        XCTAssertEqual(QuickPickStore.toggled("en", in: ["en", "de"]), ["de"], "已選就移除")
        XCTAssertEqual(QuickPickStore.toggled("en", in: ["en"]), ["en"], "最後一個不能移除")
        XCTAssertEqual(QuickPickStore.toggled("it", in: ["en", "ja", "ko", "fr", "de"]), ["en", "ja", "ko", "fr", "de"], "滿 5 個不加")
    }

    func testQuickPickPersistsThroughDefaults() {
        let suite = UserDefaults(suiteName: "test.quickpick.\(UUID().uuidString)")!
        QuickPickStore.setCodes(["vi", "th", "id"], in: suite)
        let targets = QuickPickStore.targets(in: suite)
        XCTAssertEqual(targets.map(\.code), ["vi", "th", "id"], "代碼要原樣回來")
        XCTAssertEqual(targets.map(\.zh), ["越南文", "泰文", "印尼文"],
                       "提示詞用的繁中原名不受介面語言影響")
        XCTAssertEqual(targets.map(\.displayName), ["越南文", "泰文", "印尼文"].map(LocalizationTestSupport.localized),
                       "介面顯示名跟著介面語言走（跟產品同一條解析路徑，測試主機語言不影響紅綠）")
    }

    /// 11-13 使用者：iPad 桌面模式的 Muse 把第三方鍵盤的換行當送出。只換行用 U+2028，偵測「換行後整框清空」。
    func testNewlineGuardDetectsHostThatSendsOnNewline() {
        XCTAssertEqual(NewlineGuard.softLineBreak.unicodeScalars.map(\.value), [0x2028])
        XCTAssertNotEqual(NewlineGuard.softLineBreak, "\n")
        XCTAssertFalse(NewlineGuard.softLineBreak.contains("\n"))
        // 只在按鍵寫「換行」時盯：送出／搜尋鍵本來就該送出。
        XCTAssertTrue(NewlineGuard.watchesReturn(nil))
        XCTAssertTrue(NewlineGuard.watchesReturn(.default))
        XCTAssertFalse(NewlineGuard.watchesReturn(.send))
        XCTAssertFalse(NewlineGuard.watchesReturn(.search))
        // 被送出：原本有字、同一個框、換行後整框空了。
        XCTAssertTrue(NewlineGuard.hostSentOnNewline(before: "第一行", nowBefore: "", nowAfter: nil, sameDocument: true))
        XCTAssertTrue(NewlineGuard.hostSentOnNewline(before: "hi", nowBefore: nil, nowAfter: "", sameDocument: true))
        // 正常換行：游標前多了一行。
        XCTAssertFalse(NewlineGuard.hostSentOnNewline(before: "第一行", nowBefore: "第一行\n", nowAfter: nil, sameDocument: true))
        // 本來就是空框（換行後還是空的）不算。
        XCTAssertFalse(NewlineGuard.hostSentOnNewline(before: "", nowBefore: "", nowAfter: nil, sameDocument: true))
        XCTAssertFalse(NewlineGuard.hostSentOnNewline(before: " \n", nowBefore: "", nowAfter: nil, sameDocument: true))
        XCTAssertFalse(NewlineGuard.hostSentOnNewline(before: nil, nowBefore: "", nowAfter: nil, sameDocument: true))
        // 換到另一個框（例如提醒事項換行＝新的一條）不算。
        XCTAssertFalse(NewlineGuard.hostSentOnNewline(before: "買牛奶", nowBefore: "", nowAfter: nil, sameDocument: false))
        // 游標後面還有字＝沒被清空。
        XCTAssertFalse(NewlineGuard.hostSentOnNewline(before: "第一行", nowBefore: "", nowAfter: "第二行", sameDocument: true))
    }

    func testReturnKeyLabels() {
        // 驗的是「returnKeyType 映射到哪一句」，不是句子長什麼樣——測試主機語言不該決定這條測試的紅綠。
        assertLocalizedEquals("送出", ReturnKeyLabel.text(for: .send))
        assertLocalizedEquals("搜尋", ReturnKeyLabel.text(for: .search))
        assertLocalizedEquals("完成", ReturnKeyLabel.text(for: .done))
        assertLocalizedEquals("換行", ReturnKeyLabel.text(for: .default))
        assertLocalizedEquals("換行", ReturnKeyLabel.text(for: nil))
        // .join 走自己的 key（工單 ios-D-repair1 第 4 點）：以前跟設定頁「新增詞彙」按鈕共用「加入」，
        // 英文鍵盤的動作鍵就跟著顯示 "Add"；iOS 系統在 .join 顯示的是 "Join"。
        assertLocalizedEquals("加入鍵", ReturnKeyLabel.text(for: .join))
        // 「兩個 key 的英文不同」由 testJoinReturnKeyEnglishIsJoinWhileAddButtonStaysAdd 讀目錄釘住；
        // 這裡不能比解析後的值——中文主機上兩者都是「加入」。
    }

    /// .join 的英文必須是系統慣用的 "Join"，而設定頁的按鈕維持 "Add"——
    /// 直接讀字串目錄釘住英文字面值（不靠測試主機語言，所以這條不受語言影響）。
    func testJoinReturnKeyEnglishIsJoinWhileAddButtonStaysAdd() throws {
        let catalogURL = URL(fileURLWithPath: #filePath)      // ios/iOSTests/KeyboardLogicTests.swift
            .deletingLastPathComponent()                       // ios/iOSTests
            .deletingLastPathComponent()                       // ios/
            .appendingPathComponent("Shared/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
        func english(_ key: String) throws -> String {
            let node = try XCTUnwrap(strings[key], "字串目錄沒有「\(key)」")
            let locs = try XCTUnwrap(node["localizations"] as? [String: [String: Any]])
            let en = try XCTUnwrap(locs["en"]?["stringUnit"] as? [String: Any], "「\(key)」沒有英文")
            return try XCTUnwrap(en["value"] as? String)
        }
        XCTAssertEqual(try english("加入鍵"), "Join", "鍵盤回車鍵 .join 要跟 iOS 系統一樣顯示 Join")
        XCTAssertEqual(try english("加入"), "Add", "設定頁新增詞彙按鈕維持 Add")
        // 繁中兩處都顯示「加入」（回車鍵那條的 key 帶「鍵」字，但 zh-Hant 單元把它翻回「加入」）。
        let joinNode = try XCTUnwrap(strings["加入鍵"]?["localizations"] as? [String: [String: Any]])
        XCTAssertEqual((joinNode["zh-Hant"]?["stringUnit"] as? [String: Any])?["value"] as? String, "加入")
        XCTAssertEqual((joinNode["zh-Hans"]?["stringUnit"] as? [String: Any])?["value"] as? String, "加入")
    }

    func testToneChatDropsSingleTrailingPeriod() {
        XCTAssertEqual(ToneHint.infer(returnKeyType: .send), .chat)
        XCTAssertEqual(ToneHint.infer(returnKeyType: .default), .document)
        XCTAssertTrue(ToneHint.allowsLineBreaks(returnKeyType: .default))
        XCTAssertTrue(ToneHint.allowsLineBreaks(returnKeyType: nil))
        for single in [UIReturnKeyType.send, .search, .go, .done, .next, .join, .route, .google, .yahoo, .emergencyCall, .continue] {
            XCTAssertFalse(ToneHint.allowsLineBreaks(returnKeyType: single), "\(single.rawValue)")
        }
        // 2026-10-02 使用者：最後一句不加句號——聊天框、文件都一樣；中間的句號留著；問號驚嘆號不動；分段長文照原樣。
        XCTAssertEqual(ToneHint.apply("我十分鐘到。", tone: .chat), "我十分鐘到")
        XCTAssertEqual(ToneHint.apply("我十分鐘到。", tone: .document), "我十分鐘到")
        XCTAssertEqual(ToneHint.apply("先開會。再吃飯。", tone: .chat), "先開會。再吃飯")
        XCTAssertEqual(ToneHint.apply("你到了嗎？", tone: .chat), "你到了嗎？")
        XCTAssertEqual(ToneHint.apply("第一段。\n\n第二段。", tone: .document), "第一段。\n\n第二段。")
        XCTAssertEqual(ToneHint.apply("好", tone: .chat), "好")
    }

    func testPipelineAppliesTaiwanPhrasesBeforeDictionary() {
        // 字典後套：使用者若把「軟體」再改成「Software」，字典要贏
        // 字典規則：右側緊接文字時視為更長詞的一部分而不換，所以用句尾／標點前的位置測
        let pipeline = TextPipeline(dictionary: ["軟體": "Software"])
        XCTAssertEqual(pipeline.clean("我在用軟件，很好用").output, "我在用 Software，很好用")
        XCTAssertEqual(TextPipeline().clean("我在用軟件，很好用").output, "我在用軟體，很好用")
        XCTAssertTrue(pipeline.clean("軟件").steps.first == "taiwan-phrases")
    }

    func testWordCountMixesCJKAndLatin() {
        XCTAssertEqual(UsageInsights.wordCount("今天下午三點開會"), 8)
        XCTAssertEqual(UsageInsights.wordCount("meet at 3 pm today"), 5)
        XCTAssertEqual(UsageInsights.wordCount("我用 UTUVO Type 打字，很快。"), 8)
        XCTAssertEqual(UsageInsights.wordCount(""), 0)
    }

    func testInsightsWeekWindowAndSavings() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = DictationRecord(date: now.addingTimeInterval(-10 * 86_400), raw: "", cleaned: "十個字十個字十個字十")
        let recent = DictationRecord(date: now.addingTimeInterval(-86_400), raw: "", cleaned: "五個字五個")
        let insights = UsageInsights.compute(records: [old, recent], now: now)
        XCTAssertEqual(insights.totalWords, 15)
        XCTAssertEqual(insights.weekWords, 5)
        XCTAssertEqual(insights.sessions, 2)
        // 15 字 × (1/36 − 1/150) 分鐘 ≈ 0.317
        XCTAssertEqual(insights.minutesSaved, 15.0 * (1.0 / 36.0 - 1.0 / 150.0), accuracy: 0.0001)
    }

    // MARK: - R3-4（luna-review 2026-09-25）flushText 真值表
    // 合併 shouldFlushPendingBeforeStart 與 pendingTranscript，回要貼的文字或 nil。

    func testFlushTextReturnsNilWhenNotDictating() {
        // 翻譯／編輯模式沒有「整理中」階段
        XCTAssertNil(KeyboardMode.flushText(isDictating: false, isRecording: false, pendingID: UUID(),
                                            local: "明天下午三點", sharedCommandID: nil,
                                            sharedPartial: "", sharedFinal: nil))
    }

    func testFlushTextReturnsNilWhenRecording() {
        // 錄音中會走 stop 分支，不該 flush
        XCTAssertNil(KeyboardMode.flushText(isDictating: true, isRecording: true, pendingID: UUID(),
                                            local: "明天下午三點", sharedCommandID: nil,
                                            sharedPartial: "", sharedFinal: nil))
    }

    func testFlushTextReturnsNilWhenNoPending() {
        XCTAssertNil(KeyboardMode.flushText(isDictating: true, isRecording: false, pendingID: nil,
                                            local: "明天下午三點", sharedCommandID: nil,
                                            sharedPartial: "shared 文字", sharedFinal: nil))
    }

    func testFlushTextUsesSharedWhenLocalEmpty() {
        let id = UUID()
        // local 空、shared partial 有字（同 ID）→ 用 shared
        XCTAssertEqual(KeyboardMode.flushText(isDictating: true, isRecording: false, pendingID: id,
                                              local: "", sharedCommandID: id,
                                              sharedPartial: "明天下午三點", sharedFinal: nil),
                       "明天下午三點")
    }

    func testFlushTextPrefersFinalEvenWhenShorter() {
        // R3-3：sharedFinal 即使比 local 短（同 ID）也是主 app 定稿，權威最高
        let id = UUID()
        XCTAssertEqual(KeyboardMode.flushText(isDictating: true, isRecording: false, pendingID: id,
                                              local: "很長很長的 local 文字", sharedCommandID: id,
                                              sharedPartial: "partial 文字", sharedFinal: "短"),
                       "短")
    }

    func testFlushTextFallsBackToLocalWhenIDMismatch() {
        let id = UUID()
        // pendingID != sharedCommandID → 用 local（local 空就 nil）
        XCTAssertEqual(KeyboardMode.flushText(isDictating: true, isRecording: false, pendingID: id,
                                              local: "local 文字", sharedCommandID: UUID(),
                                              sharedPartial: "shared 文字", sharedFinal: "shared final"),
                       "local 文字")
        XCTAssertNil(KeyboardMode.flushText(isDictating: true, isRecording: false, pendingID: id,
                                            local: "", sharedCommandID: UUID(),
                                            sharedPartial: "shared 文字", sharedFinal: "shared final"))
    }

    func testFlushTextReturnsNilWhenAllWhitespace() {
        let id = UUID()
        // 鍵盤 local 與 shared 都是空白（拿不到東西）→ nil，不該貼空字串
        XCTAssertNil(KeyboardMode.flushText(isDictating: true, isRecording: false, pendingID: id,
                                            local: "   \n\t ", sharedCommandID: id,
                                            sharedPartial: "   ", sharedFinal: nil))
    }
}


extension KeyboardLogicTests {
    func testListOnlyNewlinesKeepProseAndSingleLineRules() {
        let list = "明天要帶：\n1. 耳機\n2. 腳架"
        for key in [UIReturnKeyType.send, .done, .next, .continue] {
            XCTAssertTrue(ToneHint.allowsLineBreaks(returnKeyType: key, keyboardType: .default, text: list))
            XCTAssertFalse(ToneHint.allowsLineBreaks(returnKeyType: key, keyboardType: .default, text: "第一段\n第二段"))
        }
        for kind in [UIKeyboardType.URL, .emailAddress, .numberPad, .phonePad, .webSearch] {
            XCTAssertFalse(ToneHint.allowsLineBreaks(returnKeyType: .send, keyboardType: kind, text: list))
        }
        XCTAssertFalse(ToneHint.allowsLineBreaks(returnKeyType: .search, keyboardType: .default, text: list))
        XCTAssertFalse(ToneHint.allowsLineBreaks(returnKeyType: .send, keyboardType: .default, text: "1.5dB\n2.5dB"))
        let final = ToneHint.apply(TextPipeline(dictionary: [:], latinTerms: []).clean(list).output, tone: .chat)
        XCTAssertEqual(final, list)
    }
}


extension KeyboardLogicTests {
    func testListOnlyExactRecordingLayoutSurvivesTheKeyboardPipeline() {
        let list = "明天要錄音的話：\n1. 我們要帶耳機\n2. 普價\n3. 總普\n4. 節拍器\n5. 還有踏板。有沒有聽到？"
        let final = ToneHint.apply(TextPipeline(dictionary: [:], latinTerms: []).clean(list).output, tone: .chat)
        XCTAssertEqual(final, list)
        XCTAssertTrue(ToneHint.allowsLineBreaks(returnKeyType: .send, keyboardType: .default, text: final))
    }

    /// 2026-11-02 使用者：停掉再接著講，前面不要冒出「。」。走鍵盤同一條路：ToneHint.apply → droppedMark → joinPrefix。
    func testContinuingDictationNeverPrependsPeriod() {
        func join(_ firstPiped: String, _ next: String) -> String {
            let first = ToneHint.apply(firstPiped, tone: .chat)
            let mark = ToneHint.droppedMark(from: firstPiped, to: first)
            return SentenceMood.joinPrefix(before: "前文" + first, previous: first, next: next, droppedMark: mark)
        }
        XCTAssertEqual(join("目前看起來好像還OK。", "有一個問題"), "")      // 拿掉的是「。」→ 不補
        XCTAssertEqual(join("我到了", "你在哪"), "")                       // 本來就沒標點 → 不補
        XCTAssertEqual(join("如果明天下雨的話，", "我們就改到室內"), "，")   // 停頓逗號原樣補回
        XCTAssertEqual(join("I am here", "see you"), " ")                  // 英文接英文補空白
        XCTAssertEqual(ToneHint.droppedMark(from: "你在哪？", to: ToneHint.apply("你在哪？", tone: .chat)), "")
    }
}
