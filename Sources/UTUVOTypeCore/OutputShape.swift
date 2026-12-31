import Foundation

/// 輸出形狀的 deterministic 修整（2026-09-11）。
///
/// 本機小型 editor（Qwen3-4B）會把單一敘述也加上 "- " 前綴——「等一下開會」
/// 變成「- 等一下開會」，貼進文件就是多一顆髒點。prompt 已經寫明單一敘述要用段落，
/// 但不能只靠模型守規矩，這裡用純函式再兜一層。
///
/// 放在 Core 是為了可測（App target 沒有測試 target）。
public enum OutputShape: Sendable {
    private static let bulletMarkers = ["- ", "* ", "• ", "・"]

    // Explicit list markers only. Decimal/version numbers and ordinary ordinals stay prose.
    private static let inlineOrdinal = try! NSRegularExpression(pattern:
        #"(?:第([1-9][0-9]{0,2}|[一二三四五六七八九十]{1,3})(?:個(?!人|月|星期|禮拜|礼拜)|項|點|步)[ \t，,、：:]*|(?:^|(?<=[ \t\n，,、：:；;]))([1-9][0-9]{0,2}|[一二三四五六七八九十]{1,3})[.、)](?![0-9])[ \t]*)"#)
    private static let itemBridge = try! NSRegularExpression(pattern: #"(還有(?:最重要的)?|以及|最重要的)[ \t]*$"#)

    private static let listHeading = try! NSRegularExpression(pattern: #"^([^。！？!?；;]{0,45}?(?:(?<![第零〇一二三四五六七八九十兩0-9這这那每哪])([兩两二三四五六七八九十2-9]|10)(?:件事情?|個重點|个重点|個步驟|个步骤|項任務|项任务|樣東西|样东西|項工作|项工作)|待辦事項|待办事项|清單|清单|會議重點|会议重点|要帶的東西|要买的东西|要買的東西|要带的东西|以下幾點|以下几点)(?:分別是|分别是|包括|有)?)(?:[ \t]*[：:，,][ \t]*|(?=第一)|(?<=有)|(?<=是))(.+)$"#)
    private static let packing = try! NSRegularExpression(pattern: #"^([^，,。！？!?；;]{0,24}?(?:要帶|要带|記得帶|记得带|要買|要买|記得買|记得买|幫我買|帮我买|請準備|请准备))[：:，, ]*()(.+)$"#)
    private static let narrative = try! NSRegularExpression(pattern: #"一起|然後|然后|順便|顺便|但是|因為|因为|就好|就行|的人|的時候|的时候|[嗎呢吧啊了](?:。|$)"#)
    private static let orderedSequence = try! NSRegularExpression(pattern: #"^(首先[，, ]?(?!我以為|我以为|以為|以为)[^，,。！？!?；;]+)[，,；;](?:\s*)((?:接著|接着|再來|再来|其次|然後|然后)[，, ]?[^，,。！？!?；;]+)[，,；;]\s*((?:最後|最后)[，, ]?[^，,。！？!?；;]+[。.]?)$"#)
    private static let boundary = try! NSRegularExpression(pattern: #"[、，；;]|(?<![0-9]),|,(?![0-9])|(?<![、，,；;\s])(?=還有|还有|以及)"#)
    private static let ordinalWord = try! NSRegularExpression(pattern: #"第([一二三四五六七八九十]|10|[1-9])(?![一二三四五六七八九十0-9年月週天季次章集名人頁位屆款代個个])"#)
    private static let stopList = try! NSRegularExpression(pattern: #"(?:不要|不用|別|别|無需|无需)(?:再|幫我|帮我)?(?:條列|条列|列出|列成|編號|编号|分點|分点)|(?:^|[，,、 ])(?:不對|不对|說錯|说错|更正|改成|我是說|我是说)"#)
    private static let tailQuestion = try! NSRegularExpression(pattern: #"[。！!](?=(?:你|妳|您|可以|麻煩|麻烦|請|请).{1,60}[?？]$)"#)

    // 只在有清單標題、明講數量或三段完整順序時排版。停頓本身不是條列。
    private static func spokenList(_ text: String) -> String? {
        guard !text.contains("\n"), text.utf16.count <= 1200 else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let steps = orderedSequence.firstMatch(in: text, range: range) {
            return (1...3).map { "\($0). \(ns.substring(with: steps.range(at: $0)))" }.joined(separator: "\n")
        }
        let declared = listHeading.firstMatch(in: text, range: range)
        guard let match = declared ?? packing.firstMatch(in: text, range: range) else { return nil }
        let heading = ns.substring(with: match.range(at: 1))
        let count = match.range(at: 2).location == NSNotFound ? nil :
            listOrdinal(ns.substring(with: match.range(at: 2)).replacingOccurrences(of: "兩", with: "二").replacingOccurrences(of: "两", with: "二"))
        var body = ns.substring(with: match.range(at: 3))
        var suffix = ""
        if let question = tailQuestion.firstMatch(in: body, range: NSRange(location: 0, length: body.utf16.count)) {
            suffix = "\n" + (body as NSString).substring(from: NSMaxRange(question.range))
            body = (body as NSString).substring(to: NSMaxRange(question.range))
        }
        guard !body.contains("？"), !body.contains("?"), !body.dropLast().contains("。") else { return nil }
        let ordered = body.hasPrefix("第一")
        let spans = (ordered ? ordinalWord : boundary).matches(in: body, range: NSRange(location: 0, length: body.utf16.count))
        guard !spans.isEmpty, spans.count <= 10 else { return nil }
        if ordered {
            guard count == spans.count, spans[0].range.location == 0,
                  spans.enumerated().allSatisfy({ listOrdinal((body as NSString).substring(with: $0.element.range(at: 1))) == $0.offset + 1 }) else { return nil }
        } else if body.contains("第") { return nil }
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "，,、；;"))
        var items: [String] = []
        var start = 0
        for span in spans {
            if !ordered || start != 0 {
                items.append((body as NSString).substring(with: NSRange(location: start, length: span.range.location - start)).trimmingCharacters(in: trim))
            }
            start = NSMaxRange(span.range)
        }
        items.append((body as NSString).substring(from: start).trimmingCharacters(in: trim))
        if declared == nil {
            guard items.count >= 3, body.contains("、"), items.allSatisfy({ $0.count <= 14 }),
                  narrative.firstMatch(in: body, range: NSRange(location: 0, length: body.utf16.count)) == nil else { return nil }
        }
        guard (2...10).contains(items.count), count == nil || count == items.count,
              items.allSatisfy({ !$0.isEmpty && $0.count <= 64 && !["還有","还有","以及"].contains($0) }) else { return nil }
        return heading + "：" + items.enumerated().map { "\n\($0.offset + 1). \($0.element)" }.joined() + suffix
    }

    /// Layout only: preserve every item word/value and require all labels to be 1…N.
    public static func expandingInlineNumberedList(_ text: String) -> String {
        guard !text.contains("`"), !text.contains("\n\n") else { return text }
        let ns = text as NSString
        guard stopList.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) == nil else { return text }
        let markers = inlineOrdinal.matches(in: text, range: NSRange(location: 0, length: ns.length))
        if markers.isEmpty { return spokenList(text) ?? text }
        if let heading = listHeading.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
           heading.range(at: 2).location != NSNotFound, heading.range(at: 3).location <= markers[0].range.location,
           let count = Normalizer.enumerationCounts[ns.substring(with: heading.range(at: 2)).replacingOccurrences(of: "两", with: "兩")],
           count != markers.count { return text }
        guard markers.count >= 2, markers.enumerated().allSatisfy({ index, marker in
            let r = marker.range(at: marker.range(at: 1).location != NSNotFound ? 1 : 2)
            return listOrdinal(ns.substring(with: r)) == index + 1
        }) else { return text }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、；;"))
        var bodies: [String] = []
        for (index, marker) in markers.enumerated() {
            let start = NSMaxRange(marker.range)
            let end = index + 1 < markers.count ? markers[index + 1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: separators)
            guard !body.isEmpty else { return text }
            bodies.append(body)
        }
        for index in 0..<(bodies.count - 1) {
            let body = bodies[index] as NSString
            if let bridge = itemBridge.firstMatch(in: bodies[index], range: NSRange(location: 0, length: body.length)),
               bridge.range.location > 0 {
                let before = body.substring(to: bridge.range.location).trimmingCharacters(in: separators)
                guard !before.isEmpty else { continue }
                bodies[index] = before
                bodies[index + 1] = body.substring(with: bridge.range).trimmingCharacters(in: .whitespaces) + bodies[index + 1]
            }
        }
        var intro = ns.substring(to: markers[0].range.location).trimmingCharacters(in: separators)
        if !intro.isEmpty, !intro.hasSuffix(":"), !intro.hasSuffix("：") { intro += "：" }
        let lines = bodies.enumerated().map { "\($0.offset + 1). \($0.element)" }
        return (intro.isEmpty ? lines : [intro] + lines).joined(separator: "\n")
    }

    // 連續口述常沒有標點。只有工作數與完整的序號相符，才直接採用確定的排版。
    private static let taskIntro = try! NSRegularExpression(pattern:
        #"(?:今天|明天|接下來|接下来)?(?:我們|我们|我)?(?:需要|要|得)(?:處理|处理|完成|做)([兩两二三四五六七八九十2-9]|10)件事(?:情)?[ \t，,：:、]*(?=第一)"#)
    private static let followUp = try! NSRegularExpression(pattern:
        #"(?:你|妳|您)(?:能不能|可不可以)(?:幫|帮)(?:我們|我们|我)"#)

    // 「先、再、最後」也可能描述同一個操作。只有明說三件事、每段都有動作才編號。
    private static let sequencedTasks = try! NSRegularExpression(pattern:
        #"^((?:今天|明天|接下來)?(?:有[三3]件事(?:情)?(?:想|要)?(?:麻煩你|請你|交代|要做)|(?:我們|我)?(?:需要|要)(?:處理|完成|做)[三3]件事(?:情)?))[，,：: ]*先(.+?)再(.+?)最後(.+)$"#)

    public static func declaredTaskList(_ text: String) -> String? {
        guard !text.contains("\n"), !text.contains("`") else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let before: String
        let heading: String
        var items: [String]
        if let intro = taskIntro.firstMatch(in: text, range: range),
           let count = Normalizer.enumerationCounts[ns.substring(with: intro.range(at: 1)).replacingOccurrences(of: "两", with: "兩")],
           let list = Normalizer.ordinalList(ns.substring(from: NSMaxRange(intro.range)), previous: ns.substring(with: intro.range), declaredTasks: true),
           list.bodies.count == count {
            before = ns.substring(to: intro.range.location)
            heading = ns.substring(with: intro.range)
            items = list.bodies.map(Normalizer.trimListItem)
        } else if let match = sequencedTasks.firstMatch(in: text, range: range) {
            before = ""
            heading = ns.substring(with: match.range(at: 1))
            items = (2...4).map { Normalizer.trimListItem(ns.substring(with: match.range(at: $0)).trimmingCharacters(in: .whitespaces)) }
            guard items.allSatisfy({ ($0.hasPrefix("把") || Normalizer.isVerbLedItem($0)) && !$0.contains("最後") && !$0.contains("再") }) else { return nil }
        } else {
            return nil
        }

        var parts: [String] = []
        let separateHeading = before.range(of: #"(?:先別|先别|不要|請勿|请勿)[^，,。！？!?]{1,16}$"#, options: .regularExpression) != nil
            && ["今天", "明天", "接下來", "接下来"].contains(where: heading.hasPrefix)
        if separateHeading { parts.append(before + "。") }
        parts.append(Normalizer.listIntro((separateHeading ? heading : before + heading).trimmingCharacters(in: .whitespaces)))
        let last = items[items.count - 1] as NSString
        var question: String?
        if let m = followUp.firstMatch(in: last as String, range: NSRange(location: 0, length: last.length)), m.range.location > 0 {
            let item = Normalizer.trimListItem(last.substring(to: m.range.location))
            // 有「問／確認他能不能…」之類的受詞時，問話仍屬於最後一項。
            if !item.isEmpty, !["問", "问", "詢問", "确认", "確認", "知道", "看看"].contains(where: item.hasSuffix) {
                items[items.count - 1] = item
                let rest = last.substring(from: m.range.location)
                // 道謝可能是本人說的。只補問號，保留道謝與後文。
                let ending = rest.range(of: #"[，,。！？?！]\s*(?=(?:謝謝|谢谢|感謝|感谢))"#, options: .regularExpression)
                if let ending {
                    question = String(rest[..<ending.lowerBound]) + "？" + String(rest[ending.upperBound...])
                } else if rest.rangeOfCharacter(from: CharacterSet(charactersIn: "。！？?!")) == nil {
                    question = rest + "？"
                } else {
                    question = rest
                }
            }
        }
        parts.append(contentsOf: items.enumerated().map { "\($0.offset + 1). \($0.element)" })
        if let question { parts.append(question) }
        return parts.joined(separator: "\n")
    }

    /// Restrict the keyboard's newline exception to a complete rendered list.
    public static func hasCompleteNumberedList(_ text: String) -> Bool {
        let ordinals = text.split(separator: "\n").compactMap { line -> Int? in
            let value = line.trimmingCharacters(in: .whitespaces)
            guard let dot = value.firstIndex(of: "."), value[value.index(after: dot)...].hasPrefix(" ") else { return nil }
            return Int(value[..<dot])
        }
        return ordinals.count >= 2 && ordinals == Array(1...ordinals.count)
    }

    private static func listOrdinal(_ value: String) -> Int? {
        if let number = Int(value) { return number }
        let digits: [Character: Int] = ["一":1,"二":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9]
        if value.count == 1 { return value == "十" ? 10 : value.first.flatMap { digits[$0] } }
        let parts = value.split(separator: "十", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.count <= 1 }) else { return nil }
        let tens = parts[0].isEmpty ? 1 : parts[0].first.flatMap { digits[$0] }
        let units = parts[1].isEmpty ? 0 : parts[1].first.flatMap { digits[$0] }
        guard let tens, let units else { return nil }
        return tens * 10 + units
    }

    /// 整段輸出恰好一行、而且那行是條列項時，剝掉條列符號。
    /// 兩行以上（真的多項條列）一律原樣返回。
    public static func stripLoneBullet(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count == 1 else { return text }
        let line = lines[0].trimmingCharacters(in: .whitespaces)
        for marker in bulletMarkers where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    /// 單行輸入框（Return＝送出／搜尋、或沒標成多行）：把分段／條列的換行接回一行（2026-09-19）。
    /// 換行在單行框裡可能直接觸發送出；前面是英文字元（含 . , !）、後面是英數字時補一個空白，其餘（中文、標點）直接接上。
    public static func singleLine(_ text: String) -> String {
        guard text.contains("\n") else { return text }
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "\n" {
                var j = i
                while j < chars.count, chars[j] == "\n" { j += 1 }
                let before = out.last
                let after = j < chars.count ? chars[j] : nil
                if let b = before, let a = after, b.isASCII, !b.isWhitespace, a.isASCII, a.isLetter || a.isNumber {
                    out.append(" ")
                } else if let b = before, b.isLetter || b.isNumber, startsNumberedItem(chars, at: j) {
                    // 編號清單接成一行（本機整理也會出「1. 」了，2026-10-22 W2-6）：「買牛奶\n2. 回信」→「買牛奶 2. 回信」，不要黏成「買牛奶2. 回信」。
                    out.append(" ")
                }
                i = j
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    /// 從 `index` 開始是「數字＋. ＋空白」（編號清單的一項）。
    static func startsNumberedItem(_ chars: [Character], at index: Int) -> Bool {
        var k = index
        while k < chars.count, chars[k].isASCII, chars[k].isNumber { k += 1 }
        return k > index && k + 1 < chars.count && chars[k] == "." && chars[k + 1] == " "
    }
}
