import SwiftUI
/// 歷史列表（對齊 Typeless 歷史）：分日區段、搜尋、只看星標；每筆可複製／星標／刪除。
struct HistoryListView: View {
    @State private var records: [DictationRecord] = []
    @State private var visible: [DictationRecord] = []
    @State private var sections: [HistorySection] = []
    @State private var copiedID: UUID?
    @State private var selectedID: UUID?
    @State private var query = ""
    @State private var starredOnly = false
    @State private var retention = RetentionSettings.policy
    @State private var confirmDeleteAll = false
    /// 「全部刪除」確認框顯示整份檔案的筆數，不受期限、搜尋或星標影響。
    @State private var storedCount = 0
    @ScaledMetric(relativeTo: .body) private var minPage = SpreadMetrics.minPage
    // 只記段號，捲動時不用讓整份清單重畫。
    private final class Bookmarks { var reading: [UUID: Int] = [:] }
    @State private var bookmarks = Bookmarks()
    @ScaledMetric(relativeTo: .body) private var firstLine: CGFloat = 20
    @State private var viewport = CGRect.zero
    @State private var rowHeight: CGFloat?
    @State private var target: DetailAnchor?
    @Environment(\.historyStore) private var historyStore
    @Environment(\.historyClock) private var historyClock
    @Environment(\.historyCalendar) private var historyCalendar
    @Environment(\.historyLocale) private var historyLocale
    @Environment(\.historyRetentionPolicy) private var envRetentionPolicy
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    init(initialSelectedID: UUID? = nil) { _selectedID = State(initialValue: initialSelectedID) }
    private func rebuildDerivedData() {
        let filtered = HistoryGrouping.filter(records, query: query, starredOnly: starredOnly)
        visible = filtered
        sections = HistoryGrouping.sections(filtered, now: historyClock(), calendar: historyCalendar,
                                           locale: historyLocale ?? HistoryGrouping.displayLocale)
        if let selectedID, filtered.contains(where: { $0.id == selectedID }) { return }
        selectedID = filtered.first?.id
    }
    var body: some View {
        NavigationStack {
            Group {
                if records.isEmpty {
                    ContentUnavailableView {
                        Label("還沒有紀錄", image: "OrbGlyph")
                    } description: {
                        Text("到「聽寫」點藍色花朵講一句話，這裡就會出現。")
                    }
                    .readableColumn()
                } else if visible.isEmpty {
                    // 不用 ContentUnavailableView.search：它跟系統語言走（模擬器英文），app 文案全中文。
                    ContentUnavailableView(
                        starredOnly && query.isEmpty ? String(localized: "還沒有星標") : String(localized: "找不到「\(query)」"),
                        systemImage: starredOnly && query.isEmpty ? "star" : "magnifyingglass",
                        description: Text(starredOnly ? String(localized: "點右上角的星星可以回到全部。") : String(localized: "換個字試試；raw 逐字稿也會被搜到。"))
                    )
                    .readableColumn()
                } else {
                    let activeRecord = visible.first(where: { $0.id == selectedID }) ?? visible.first
                    GeometryReader { proxy in
                        // 展開時直接用這一幀的欄寬，避免清單先填滿整個視窗再縮成半頁。
                        let metrics = SpreadMetrics(width: proxy.size.width, fold: proxy.verticalFold)
                        let pages = metrics.pages(minPage: minPage)
                        HStack(alignment: .top, spacing: 0) {
                            list(selection: pages == nil ? nil : activeRecord?.id)
                                .readableColumn()
                                .frame(width: pages?.leading.upperBound)
                            if let pages, let record = activeRecord {
                                detailPane(record)
                                    .frame(width: pages.trailing.upperBound - pages.trailing.lowerBound)
                                    .padding(.leading, pages.trailing.lowerBound - pages.leading.upperBound)
                                    .padding(.trailing, SpreadMetrics.margin)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .background(Aurora.Backdrop())
            .scrollContentBackground(.hidden)
            .navigationTitle("歷史")
            // iPad：分頁列已經寫著頁名，大標題又貼在最左邊、跟置中的內容對不齊——改成工具列上的小標。
            .navigationBarTitleDisplayMode(UIDevice.current.userInterfaceIdiom == .pad ? .inline : .automatic)
            .searchable(text: $query, prompt: "搜尋歷史")
            .onChange(of: query) { _, _ in rebuildDerivedData() }
            .onChange(of: starredOnly) { _, _ in rebuildDerivedData() }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in rebuildDerivedData() }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu("歷史操作", systemImage: "ellipsis.circle") {
                        Button("刪除超過期限的", systemImage: "clock.arrow.circlepath") {
                            TapPulse.shared.fire()
                            purgeExpired()
                        }
                        .disabled(retention == .forever || retention == .none || records.isEmpty)
                        Button("全部刪除", systemImage: "trash", role: .destructive) {
                            TapPulse.shared.fire()
                            confirmDeleteAll = true
                        }
                        .disabled(records.isEmpty)
                    }
                    .accessibilityLabel(String(localized: "歷史操作"))
                    .accessibilityIdentifier("historyActions")
                    Button(starredOnly ? String(localized: "顯示全部") : String(localized: "只看星標"),
                           systemImage: starredOnly ? "star.fill" : "star") {
                        TapPulse.shared.fire()
                        starredOnly.toggle()
                    }
                    .tint(Aurora.royalBlue)
                    .accessibilityLabel(starredOnly ? String(localized: "顯示全部") : String(localized: "只看星標"))
                    .accessibilityIdentifier("starredOnly")
                }
            }
            .confirmationDialog(
                // 報**檔案裡的總筆數**：`records` 是過濾後的，用它會少報。
                String(localized: "確定要刪掉全部 \(storedCount) 筆歷史嗎？"),
                isPresented: $confirmDeleteAll, titleVisibility: .visible
            ) {
                Button(String(localized: "全部刪除"), role: .destructive) { deleteAll() }
                Button(String(localized: "取消"), role: .cancel) {}
            } message: {
                // 星號不會被保留——要講清楚，不要讓人以為星號有特權。
                Text(String(localized: "有星號的也會一起刪掉。使用數據（每日字數與時長）不受影響。"))
            }
            .onAppear {
                retention = envRetentionPolicy ?? RetentionSettings.policy
                reload()
            }
        }
    }
    private func detailPane(_ record: DictationRecord) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                SpreadStack(margin: 0) {
                    row(record, anchored: true, detail: true).auroraCard().page(.leading)
                }
                .padding(.vertical, 16)
            }
            .keepsPlace()
            .coordinateSpace(name: "readingArea")
            .onScrollPhaseChange { old, phase, context in
                if phase == .idle, old == .interacting || old == .decelerating,
                   ScrollWindow(context.geometry).top <= 1 { bookmarks.reading[record.id] = nil }
            }
            .onAppear {
                guard let index = bookmarks.reading[record.id], index > 0 else { return }
                reader.scrollTo(DetailAnchor(record: record.id, index: index), anchor: .top)
            }
        }
        .id(record.id)
        .background {
            DetailRecordMarker(recordID: record.id, selectedID: selectedID, onDelete: { delete(record) })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
    private func list(selection: UUID?) -> some View {
        ScrollViewReader { proxy in
            let index = selectedID.flatMap { bookmarks.reading[$0] } ?? 0
            List {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.records) { record in
                            Group {
                                if let selection {
                                    Button { selectedID = record.id } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            HStack {
                                                Text(record.date.formatted(date: .omitted, time: .shortened))
                                                    .lineLimit(1)
                                                if record.starred { Image(systemName: "star.fill") }
                                            }
                                            .font(.caption)
                                            .foregroundStyle(Aurora.royalBlue)
                                            Text(record.cleaned)
                                                .lineLimit(2)
                                                .accessibilityIdentifier("historyRecordText")
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(selection == record.id ? .isSelected : [])
                                } else {
                                    let height = target?.record == record.id ? rowHeight : nil
                                    row(record, anchored: record.id == selectedID)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .coordinateSpace(name: record.id)
                                        .frame(height: height, alignment: .top)
                                        .onGeometryChange(for: CGFloat?.self) { g in
                                            guard let height, abs(g.size.height - height) < 1 else { return nil }
                                            return g.frame(in: .scrollView).midY
                                        } action: { center in
                                            if let center, abs(center - viewport.midY) < 8 { target = nil }
                                        }
                                }
                            }
                            .id(record.id)
                            .keptRow(record.id)
                            // 要放在keptRow外面，放裡面會被它包掉，打開的那筆就沒有底色。
                            .listRowBackground(selection.map { $0 == record.id ? Aurora.royalBlue.opacity(0.14) : Color.clear })
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    TapPulse.shared.fire()
                                    delete(record)
                                } label: {
                                    Label("刪除", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        Text(section.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .textCase(nil)
                    }
                }
            }
            .keepsRow()
            // 讀長文時收回，讓段落優先，避免清單同時捲回左側原來的列。
            .id(selection == nil && index > 0 ? selectedID : nil)
            .onScrollGeometryChange(for: CGRect.self) { geo in
                let w = ScrollWindow(geo)
                return CGRect(x: 0, y: w.above, width: w.width, height: w.height)
            } action: { _, size in viewport = size }
            // 文字先排好，清單才會採用新列高。提早置中會捲到整篇的中間。
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                if let target, rowHeight != nil { proxy.scrollTo(target.record, anchor: .center) }
            }
            .onChange(of: selection) { old, new in
                target = nil
                guard let id = selectedID, index > 0, old == nil || new == nil else { return }
                rowHeight = nil
                if new == nil { target = DetailAnchor(record: id, index: index) }
                proxy.scrollTo(id, anchor: new == nil ? .top : .center)
            }
            .onScrollPhaseChange { _, phase in if phase == .interacting { target = nil } }
        }
    }
    private func row(_ record: DictationRecord, anchored: Bool = false, detail: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        rowTimestamp(record)
                        Spacer()
                        rowButtons(record)
                    }
                    if record.source == .keyboard || record.isEdit {
                        HStack(spacing: 12) { rowBadges(record) }
                    }
                }
            } else {
                HStack {
                    rowTimestamp(record)
                    rowBadges(record)
                    Spacer()
                    rowButtons(record)
                }
            }
            // 使用者的內容（不是介面文案）：在地化 UI 測試靠這個 identifier 把它排除在檢查外。
            if anchored && record.cleaned.contains("\n") {
                let parts = record.cleaned.components(separatedBy: "\n")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                        let anchor = DetailAnchor(record: record.id, index: index)
                        let restoring = target == anchor
                        Text(part)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("historyRecordText")
                            .id(anchor)
                            .onGeometryChange(for: CGFloat?.self) { [height = viewport.height, firstLine] geo in
                                if detail {
                                    let f = geo.frame(in: .named("readingArea"))
                                    // 上緣僅剩上一段半行時，記住第一行能完整閱讀的段落。
                                    return f.minY <= firstLine && f.maxY > firstLine ? CGFloat(index) : nil
                                }
                                // List只能停在列首、中、尾。暫時讓列中心位在目標段落下方半頁，
                                // 列置中就能把段首帶到可讀區上緣，到位即恢復自然高度。
                                guard restoring, height > 0 else { return nil }
                                return height + 2 * geo.frame(in: .named(record.id)).minY
                            } action: { value in
                                guard let value else { return }
                                if detail { bookmarks.reading[record.id] = index }
                                // 每次收回只量一次，避免像素取整造成兩種列高反覆切換。
                                else if target == anchor && rowHeight == nil {
                                    rowHeight = value.rounded()
                                }
                            }
                    }
                }
            } else {
                Text(record.cleaned)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("historyRecordText")
            }
            if record.isEdit {
                Text(record.raw)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("historyRecordText")
            }
        }
    }
    private func rowTimestamp(_ record: DictationRecord) -> some View {
        Text(record.date.formatted(date: .omitted, time: .shortened))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
    @ViewBuilder
    private func rowBadges(_ record: DictationRecord) -> some View {
        // 鍵盤打的字現在也會寫回歷史（D8-4），標一下來源。
        if record.source == .keyboard {
            Label("鍵盤", systemImage: "keyboard")
                .font(.caption2)
                .foregroundStyle(Aurora.royalBlue)
        }
        // 「說出要怎麼改」的結果：raw 是指示，cleaned 是改寫後。
        if record.isEdit {
            Label("改寫", systemImage: "wand.and.stars")
                .font(.caption2)
                .foregroundStyle(Aurora.violet)
        }
    }
    @ViewBuilder
    private func rowButtons(_ record: DictationRecord) -> some View {
        Button {
            TapPulse.shared.fire()
            var r = record
            r.starred.toggle()
            update(r)
        } label: {
            Image(systemName: record.starred ? "star.fill" : "star")
                .foregroundStyle(Aurora.royalBlue)
        }
        .buttonStyle(.borderless)
        Button {
            TapPulse.shared.fire()
            UIPasteboard.general.string = record.cleaned
            copiedID = record.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedID = nil }
        } label: {
            Image(systemName: copiedID == record.id ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
    }
    /// 讀檔在背景佇列（history.json 可以有 500 筆，不該在主執行緒上解碼），回來再更新畫面。
    private func reload() {
        let policy = retention
        let store = historyStore
        HistoryIO.shared.readAsync(from: store) { all in
            storedCount = all.count
            records = RetentionPolicy.filter(all, policy: policy)
            rebuildDerivedData()
        }
    }
    /// 對**整份檔案**做讀-改-寫。畫面上的 `records` 是過濾後的，直接存回去會把
    /// 被搜尋／期限／星標濾掉的紀錄一起刪掉（除錯：同一個 bug 的另外兩條路徑）。
    private func mutateFile(_ body: @escaping @Sendable (inout [DictationRecord]) -> Void) {
        let policy = retention
        let store = historyStore
        HistoryIO.shared.mutateAsync(in: store, body) { all in
            storedCount = all.count
            records = RetentionPolicy.filter(all, policy: policy)
            rebuildDerivedData()
        }
    }
    private func update(_ record: DictationRecord) {
        let id = record.id
        mutateFile { all in
            guard let idx = all.firstIndex(where: { $0.id == id }) else { return }
            all[idx] = record
        }
    }
    private func delete(_ record: DictationRecord) {
        let id = record.id
        mutateFile { all in all.removeAll { $0.id == id } }
    }
    /// 刪掉超過保留期限的（星號不例外，跟期限走）。每日計數不受影響。
    private func purgeExpired() {
        let policy = retention
        mutateFile { all in
            all = RetentionPolicy.filter(all, policy: policy)
        }
    }
    /// 全部刪除：只動歷史，每日計數留著。
    private func deleteAll() {
        mutateFile { all in all = [] }
    }
}
/// 歷史檔的讀寫排到**序列背景佇列**，離開主執行緒。
/// 鍵盤 extension 那邊交付時的寫入也走同一條思路（RULE-common 第 7 點）。
final class HistoryIO: @unchecked Sendable {
    nonisolated(unsafe) static let shared = HistoryIO()
    private let queue = DispatchQueue(label: "utuvo.type.ios.history.io", qos: .userInitiated)
    /// 讀整份歷史，回主執行緒交付結果。
    func readAsync(from store: HistoryStore = .shared, _ completion: @escaping @MainActor ([DictationRecord]) -> Void) {
        queue.async {
            let all = store.load()
            DispatchQueue.main.async { completion(all) }
        }
    }
    /// 讀-改-寫（跨 process 協調在 `HistoryStore.withExclusiveAccess` 裡），完成後回主執行緒。
    func mutateAsync(in store: HistoryStore = .shared,
                     _ body: @escaping @Sendable (inout [DictationRecord]) -> Void,
                     didFinish: @escaping @MainActor ([DictationRecord]) -> Void) {
        queue.async {
            store.withExclusiveAccess { all in
                body(&all)
            }
            let all = store.load()
            DispatchQueue.main.async { didFinish(all) }
        }
    }
}
extension EnvironmentValues {
    @Entry var historyStore: HistoryStore = .shared
    @Entry var historyClock: @Sendable () -> Date = { Date() }
    @Entry var historyCalendar: Calendar = .current
    @Entry var historyLocale: Locale? = nil
    @Entry var historyRetentionPolicy: RetentionPolicy? = nil
}
private struct DetailAnchor: Hashable { let record: UUID, index: Int }
private struct DetailRecordMarker: UIViewRepresentable {
    let recordID: UUID
    let selectedID: UUID?
    let onDelete: () -> Void
    func makeUIView(context: Context) -> DetailMarkerUIView {
        DetailMarkerUIView(recordID: recordID, selectedID: selectedID, onDelete: onDelete)
    }
    func updateUIView(_ uiView: DetailMarkerUIView, context: Context) {
        uiView.recordID = recordID
        uiView.selectedID = selectedID
        uiView.onDelete = onDelete
    }
}
final class DetailMarkerUIView: UIView {
    var recordID: UUID
    var selectedID: UUID?
    var onDelete: () -> Void
    init(recordID: UUID, selectedID: UUID?, onDelete: @escaping () -> Void) {
        self.recordID = recordID
        self.selectedID = selectedID
        self.onDelete = onDelete
        super.init(frame: .zero)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
