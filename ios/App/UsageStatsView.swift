import SwiftUI

/// 首頁的「使用數據」卡：總字數／平均說話速度／省下時間／總聽寫時間＋26 週活動熱圖＋連續天數。
/// 數字來源是每日計數（`DailyUsageStore`），不是歷史紀錄——刪歷史數字不會掉。
struct UsageStatsView: View {
    let daily: [DailyUsage]
    let summary: UsageSummary
    /// iPad：跟旁邊的引導卡同一種實心卡（並排時一張玻璃一張實心很亂）。iPhone 維持原本的薄玻璃。
    var solidCard = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 熱圖格子區的實際寬度（iPad 依寬度決定畫幾週、格子多大）。
    @State private var gridWidth: CGFloat = 0

    @ViewBuilder
    var body: some View {
        if solidCard {
            content
                .auroraCard()
        } else {
            content
                .padding(14)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, -2)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("使用數據")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(nil)

            if dynamicTypeSize.isAccessibilitySize {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 12) {
                    stat(value: "\(summary.totalWords)", label: String(localized: "講了幾個字"))
                    stat(value: wpmText, label: String(localized: "平均說話速度"))
                    stat(value: durationText(summary.totalDictationMinutes), label: String(localized: "總聽寫時間"))
                    stat(value: durationText(summary.minutesSaved), label: String(localized: "省下的時間"))
                    stat(value: "\(summary.activeDays)", label: String(localized: "活躍天數"))
                    stat(value: streakText, label: String(localized: "目前連續"))
                }
            } else {
                HStack(spacing: 0) {
                    stat(value: "\(summary.totalWords)", label: String(localized: "講了幾個字"))
                    Divider().frame(height: 34)
                    stat(value: wpmText, label: String(localized: "平均說話速度"))
                    Divider().frame(height: 34)
                    stat(value: durationText(summary.totalDictationMinutes), label: String(localized: "總聽寫時間"))
                }

                HStack(spacing: 0) {
                    stat(value: durationText(summary.minutesSaved), label: String(localized: "省下的時間"))
                    Divider().frame(height: 34)
                    stat(value: "\(summary.activeDays)", label: String(localized: "活躍天數"))
                    Divider().frame(height: 34)
                    stat(value: streakText, label: String(localized: "目前連續"))
                }
            }

            if !summary.failureCounts.isEmpty {
                failuresSection
            }

            heatmap
        }
    }

    // MARK: - 失敗分類（診斷用）

    /// 真機上到底是哪一種失敗最多：「麥克風被搶走」跟「沒聽見」要修的地方完全不同，
    /// 混成「失敗 N 次」沒辦法決定先修哪一個。
    private var failuresSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("失敗紀錄")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(nil)
            ForEach(failureRows, id: \.code) { row in
                HStack {
                    Text(row.label)
                    Spacer()
                    Text("\(row.count)")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
            }
        }
    }

    private struct FailureRow: Identifiable {
        let code: String
        let label: String
        let count: Int
        var id: String { code }
    }

    /// 次數多的先看。
    private var failureRows: [FailureRow] {
        summary.failureCounts
            .map { FailureRow(code: $0.key, label: VoiceFailureLabels.label(for: $0.key), count: $0.value) }
            .sorted { $0.count > $1.count }
    }

    // MARK: - 數字

    private var wpmText: String {
        guard let wpm = summary.wordsPerMinute else { return String(localized: "—") }
        return String(localized: "\(Int(wpm.rounded())) 字／分")
    }

    private var streakText: String {
        if summary.currentStreak == 0 { return String(localized: "—") }
        return String(localized: "\(summary.currentStreak) 天")
    }

    /// 分鐘 → 人看的字串（<1 分鐘講「不到 1 分鐘」，之後整數分、再來是小時）。
    private func durationText(_ minutes: Double) -> String {
        if minutes < 1 { return String(localized: "<1 分") }
        if minutes < 60 { return String(localized: "\(Int(minutes.rounded())) 分") }
        return String(localized: "\(String(format: "%.1f", minutes / 60)) 時")
    }

    private func stat(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 熱圖

    /// 熱圖的 7 列固定是**星期日～星期六**（`ActivityHeatmap.cells` 這樣排），
    /// 所以標籤要照同樣的順序取 `veryShortWeekdaySymbols`（index 0 就是星期日）。
    /// 隔一列標一次，跟著系統語言——寫死中文的話英文介面會混進「日 二 四 六」。
    /// 英文的單字母縮寫會撞（Tue／Thu 都是 T、Sun／Sat 都是 S），撞了就改用三字母縮寫。
    private static let weekdayLabels: [String] = {
        let calendar = Calendar.current
        let shown = [0, 2, 4, 6]
        let veryShort = calendar.veryShortWeekdaySymbols          // index 0 是週日
        let symbols = Set(shown.map { veryShort[$0] }).count == shown.count ? veryShort : calendar.shortWeekdaySymbols
        return (0..<7).map { shown.contains($0) ? symbols[$0] : "" }
    }()

    /// iPhone（compact）：固定 26 週、9 pt 格子，跟以前一模一樣。
    /// iPad（regular）：格子約 12 pt，週數多到把卡片寬度填滿（26～53 週），不留半張空白。
    private var grid: (weeks: Int, cell: CGFloat) {
        guard sizeClass == .regular, gridWidth > 0 else { return (ActivityHeatmap.weeks, 9) }
        let gap: CGFloat = 3, target: CGFloat = 12
        let weeks = min(53, max(ActivityHeatmap.weeks, Int((gridWidth + gap) / (target + gap))))
        let cell = ((gridWidth - gap * CGFloat(weeks - 1)) / CGFloat(weeks)).rounded(.down)
        return (weeks, min(cell, 16))
    }

    private var heatmap: some View {
        let grid = grid
        let columns = ActivityHeatmap.leveled(daily, weeks: grid.weeks)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                // 週為欄、日為列；左邊標星期，讓 7 列看得出是星期。
                // 星期縮寫跟著系統語言（Calendar 的 veryShortWeekdaySymbols），不寫死中文。
                VStack(alignment: .trailing, spacing: 3) {
                    ForEach(Array(Self.weekdayLabels.enumerated()), id: \.offset) { _, d in
                        Text(d)
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                            .frame(height: grid.cell)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                            VStack(spacing: 3) {
                                ForEach(column) { cell in
                                    // 今天之後的日子還沒到：不畫格子（否則看起來像「那天沒活動」）。
                                    if cell.isFuture {
                                        Color.clear.frame(width: grid.cell, height: grid.cell)
                                    } else {
                                        RoundedRectangle(cornerRadius: grid.cell > 10 ? 3 : 2, style: .continuous)
                                            .fill(color(for: cell.level))
                                            .frame(width: grid.cell, height: grid.cell)
                                            .accessibilityLabel(Text(String(localized: "\(cell.day)：\(cell.count)")))
                                    }
                                }
                            }
                        }
                    }
                }
                // 放不下26週時停在最新那端，今天這一欄才不會被切掉。視窗變寬變窄（收折、iPad拉視窗）就重新停一次。
                .defaultScrollAnchor(.trailing, for: .initialOffset)
                .id(Int(gridWidth))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            }
            HStack(spacing: 4) {
                Text("少")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(color(for: level))
                        .frame(width: 9, height: 9)
                }
                Text("多")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(localized: "最長連續 \(summary.longestStreak) 天"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 5 階顏色：0＝空，1…4 從淡到濃（跟 GitHub 熱圖同樣的讀感）。
    private func color(for level: Int) -> Color {
        switch level {
        case 0: return Aurora.royalBlue.opacity(0.08)
        case 1: return Aurora.royalBlue.opacity(0.28)
        case 2: return Aurora.royalBlue.opacity(0.50)
        case 3: return Aurora.royalBlue.opacity(0.75)
        default: return Aurora.royalBlue
        }
    }
}