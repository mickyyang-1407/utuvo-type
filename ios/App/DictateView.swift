import SwiftUI
import AVFAudio

/// 聽寫狀態留在分欄外，開合、旋轉或改變視窗大小時沿用同一段聽寫。
struct DictateView: View {
    @StateObject private var model = DictationModel()
    @ObservedObject private var voiceHost = KeyboardVoiceHost.shared
    @ObservedObject private var systemRequests = SystemDictationRequests.shared
    /// 動作按鈕／Siri／捷徑開始的那一句，講完自動複製。
    @State private var autoCopy = AutoCopyArming()
    @State private var translating = false
    @State private var translatedText: String?
    @State private var copied = false
    @State private var showingStats = false
    @State private var documentHeight: CGFloat = 0
    @State private var spread = SpreadMetrics()
    @ScaledMetric(relativeTo: .body) private var minPage = SpreadMetrics.minPage
    @State private var daily: [DailyUsage] = []
    @AppStorage("utuvo.type.ios.keyboardGuideDismissed") private var keyboardGuideDismissed = false
    @State private var showingGuide = false
    @State private var showingKeyboardPractice = false
    @State private var practiceText = ""
    /// 引導卡在前景顯示時，每秒更新鍵盤、完整取用和麥克風狀態。
    @State private var setup = KeyboardSetupStatus.current()
    private let previewShowGuide: Bool?

    init(previewShowGuide: Bool? = nil) {
        self.previewShowGuide = previewShowGuide
    }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dailyUsageStore) private var dailyUsageStore
    @ScaledMetric(relativeTo: .caption) private var stepBadgeMetric: CGFloat = 20
    @Namespace private var flowerMotion
    #if DEBUG
    @State private var previewListening = UserDefaults.standard.bool(forKey: "utuvo.type.ios.orbDemo")
    @State private var previewStarted = Date()
    #endif

    private var listening: Bool {
        #if DEBUG
        if previewListening { return true }
        #endif
        return model.isRecording
    }

    private var hasDocument: Bool {
        !model.finalText.isEmpty || !model.liveTranscript.isEmpty || translatedText != nil
            || model.errorMessage != nil || model.isRewriting || model.isCorrecting
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Aurora.Backdrop()
                GeometryReader { proxy in
                    let layout = DictationLayout(width: proxy.size.width)
                    if listening || (hasDocument && (layout.split || Self.isPad)) {
                        focusedLayout(layout)
                    } else {
                        home(layout, height: proxy.size.height)
                    }
                }
                .readingSpread($spread, tall: true)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.34), value: listening)
            .sensoryFeedback(trigger: model.isRecording) { _, recording in
                guard UIFeedback.enabled else { return nil }
                return recording ? .impact(weight: .medium) : .impact(flexibility: .rigid)
            }
            // iPhone：品牌列在內容裡、導覽列藏起來。
            // iPad：iPadOS 26 起視窗左上角有紅黃綠視窗鈕，會蓋在內容的左上角——品牌與語言選單改放系統工具列，
            // 工具列會自動讓開視窗鈕，分頁列也在同一條上。
            .toolbar(Self.isPad ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                if Self.isPad {
                    if #available(iOS 26.0, *) {
                        ToolbarItem(placement: .topBarLeading) { toolbarBrand }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .topBarLeading) { toolbarBrand }
                    }
                    ToolbarItem(placement: .topBarTrailing) { languageMenu(inToolbar: true) }
                }
            }
            // 教學頁掛在這層（不掛在引導卡的按鈕上）：iPad 轉向會換掉整個版面，
            // 掛在按鈕上的話教學頁跟著被重建、看到一半的步驟會跳回第一步（11-12 審查抓到）。
            .sheet(isPresented: $showingGuide) {
                NavigationStack { UsageGuideScreen() }
            }
            .sheet(isPresented: $showingKeyboardPractice, onDismiss: {
                setup = KeyboardSetupStatus.current()
            }) {
                keyboardPractice
            }
            .onAppear {
                reloadUsage()
                setup = KeyboardSetupStatus.current()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { setup = KeyboardSetupStatus.current() }
            }
            .task(id: shouldCheckKeyboardSetup) {
                // 離開前景就停止。從設定回來時，上面的onChange會先更新一次。
                while shouldCheckKeyboardSetup && !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard !Task.isCancelled else { return }
                    setup = KeyboardSetupStatus.current()
                }
            }
            .onChange(of: model.finalText) { _, text in
                showingStats = false
                reloadUsage()
                if autoCopy.shouldCopy(output: text) {
                    UIPasteboard.general.string = text
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { copied = false }
                }
            }
            .onChange(of: model.isRecording) { _, recording in
                if recording {
                    showingStats = false
                    translatedText = nil
                    autoCopy.recordingStarted()
                }
            }
            // 動作按鈕／Siri／捷徑：沒在錄就開始（講完自動複製），在錄就停。冷啟動時畫面出現才消化。
            .onChange(of: systemRequests.requestCount, initial: true) { _, _ in
                guard systemRequests.takePending() else { return }
                if model.isRecording {
                    model.toggle()
                } else {
                    autoCopy.armForSystemStart()
                    model.toggle()
                }
            }
            .onDisappear { model.finalizeNow() }
            #if DEBUG
            // 真機重現用：`-utuvo.type.debug.micAfterSession YES` 搭配 utuvotype://voice 啟動，
            // 等工作階段開好後，照使用者路徑「結束工作階段 → 點主 app 麥克風」。
            .task {
                guard UserDefaults.standard.bool(forKey: "utuvo.type.debug.micAfterSession") else { return }
                try? await Task.sleep(for: .seconds(4))
                print("[debug] host active=\(KeyboardVoiceHost.shared.isActive) → tap mic")
                model.toggle()
                try? await Task.sleep(for: .seconds(4))
                print("[debug] after toggle recording=\(model.isRecording) error=\(model.errorMessage ?? "-")")
            }
            #endif
        }
    }

    /// 三項都好了才收起來（以前只看「鍵盤出現過」：沒開完整取用、沒給麥克風的人卡片也會消失）。
    private var showsKeyboardGuide: Bool {
        if let previewShowGuide { return previewShowGuide }
        return !setup.isComplete && !keyboardGuideDismissed
    }
    private var shouldCheckKeyboardSetup: Bool { scenePhase == .active && showsKeyboardGuide }
    private static let isPad = UIDevice.current.userInterfaceIdiom == .pad

    @ViewBuilder
    private func home(_ layout: DictationLayout, height: CGFloat) -> some View {
        if let level = spread.level {
            // 半開直放時兩區分別捲動，教學連結和說話鍵都能離開摺線。
            VStack(spacing: 0) {
                centeredPane {
                    if !Self.isPad { header }
                    micButton(size: min(198, layout.width * 0.5))
                    routeBadge
                    transcriptSection
                    outputSection
                }
                .frame(height: max(0, level.lowerBound - 8))
                Color.clear.frame(height: level.upperBound - level.lowerBound + 16)
                overview
            }
            .padding(.horizontal, 20)
            .frame(height: height)
        } else {
            // 收展時沿用同一個捲動區。字太大而無法分成兩欄時，SpreadStack選摺線較寬的一側。
            ScrollView {
                if layout.split && spread.fold == nil {
                    wideLayout(layout).frame(height: height)
                } else if layout.split, let pages = spread.pages(minPage: minPage) {
                    hingeWideLayout(layout, pages: pages, height: height)
                } else {
                    SpreadStack(margin: 0, widest: .infinity) {
                        let side = spread.besideFold
                        compactLayout(width: max(0, layout.width - side.leading - side.trailing - 40))
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                            .padding(.bottom, Self.isPad ? 28 : 64)
                            .frame(maxWidth: .infinity, minHeight: height)
                    }
                }
            }
            .keepsPlace()
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func compactLayout(width: CGFloat) -> some View {
        let accessible = dynamicTypeSize.isAccessibilitySize
        return VStack(spacing: accessible ? 14 : 18) {
            if !Self.isPad {
                header
            }
            if !accessible && showsKeyboardGuide {
                keyboardGuideCard
            }
            Spacer(minLength: accessible ? 4 : 8)
            micButton(size: min(width * (accessible ? 0.56 : 0.68),
                                Self.isPad ? 236 : (accessible ? 168 : 198)))
            routeBadge
            transcriptSection
            outputSection
            if accessible && showsKeyboardGuide {
                keyboardGuideCard
            }
            Spacer(minLength: accessible ? 4 : 8)
            UsageStatsView(daily: daily, summary: usageSummary, solidCard: Self.isPad)
        }
    }

    @ViewBuilder
    private var wideHeader: some View {
        if !Self.isPad {
            // 大字放不下時留圖示和語言選單，名稱不可以被推出畫面、選單不可以跑到狀態列底下。
            ViewThatFits(in: .horizontal) {
                HStack {
                    toolbarBrand
                    Spacer()
                    languageMenu(inToolbar: false)
                }
                HStack {
                    Image("BrandMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .accessibilityLabel("UTUVO Type")
                    Spacer(minLength: 8)
                    languageMenu(inToolbar: false)
                }
            }
        }
    }

    private var overview: some View {
        centeredPane {
            if showsKeyboardGuide { keyboardGuideCard }
            UsageStatsView(daily: daily, summary: usageSummary, solidCard: true)
        }
    }

    /// 半開橫放：兩欄各自留在摺線的左右兩側，標題與語言選單也分開靠邊。
    private func hingeWideLayout(_ layout: DictationLayout,
                                 pages: (leading: ClosedRange<CGFloat>, trailing: ClosedRange<CGFloat>),
                                 height: CGFloat) -> some View {
        let leading = pages.leading, trailing = pages.trailing
        let leadW = leading.upperBound - leading.lowerBound
        let trailW = trailing.upperBound - trailing.lowerBound
        let gapW = trailing.lowerBound - leading.upperBound
        let rightPad = max(0, spread.width - trailing.upperBound)
        return VStack(spacing: 12) {
            HStack(spacing: 0) {
                toolbarBrand
                    .frame(width: leadW, alignment: .leading)
                Color.clear.frame(width: gapW, height: 1)
                languageMenu(inToolbar: false)
                    .frame(width: trailW, alignment: .trailing)
            }
            .padding(.leading, leading.lowerBound)
            .padding(.trailing, rightPad)
            HStack(alignment: .top, spacing: 0) {
                centeredPane {
                    micButton(size: min(260, leadW * 0.8))
                }
                .frame(width: leadW)
                .accessibilityIdentifier("dictationControls")
                Color.clear.frame(width: gapW)
                overview
                    .frame(width: trailW)
            }
            .padding(.leading, leading.lowerBound)
            .padding(.trailing, rightPad)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .top)
        .frame(height: height, alignment: .top)
    }

    private func wideLayout(_ layout: DictationLayout) -> some View {
        VStack(spacing: 12) {
            wideHeader
            HStack(spacing: layout.gap) {
                centeredPane {
                    micButton(size: min(260, layout.controlsWidth * 0.8))
                }
                .frame(width: layout.controlsWidth)
                .accessibilityIdentifier("dictationControls")
                overview
            }
        }
        .frame(width: layout.contentWidth)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 開始聽寫後，錄音控制固定在捲動區外。留在同一個頁面，開合與縮放不會觸發定稿。
    private func focusedLayout(_ layout: DictationLayout) -> some View {
        VStack(spacing: 12) {
            wideHeader
            if listening {
                recordingDocument
            } else {
                documentPane
            }
            micButton(size: listening ? 76 : 60, docked: true)
        }
        .frame(width: min(layout.contentWidth, 820))
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var liveText: String {
        #if DEBUG
        if previewListening { return model.finalText }
        #endif
        return model.liveTranscript
    }

    private var recordingTitle: some View {
        Label(model.intent.isEdit ? String(localized: "你的指示") : String(localized: "逐字稿"),
              systemImage: "waveform")
            .font(.headline)
            .foregroundStyle(Aurora.royalBlue)
    }

    private var recordingDocument: some View {
        let accessible = dynamicTypeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: 16) {
            if !accessible {
                HStack {
                    recordingTitle
                    Spacer()
                    routeBadge
                }
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // 大字時標題和「音訊送到哪裡」跟著內容捲動，才不會擠成刪節號。
                        if accessible {
                            recordingTitle
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                            routeBadge
                                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        }
                        if case let .edit(original) = model.intent {
                            Text(original)
                                .font(.body)
                                .foregroundStyle(.secondary)
                            Divider()
                        }
                        Text(liveText.isEmpty ? String(localized: "正在聆聽…") : liveText)
                            .font(.title2)
                            .lineSpacing(7)
                            .foregroundStyle(liveText.isEmpty ? Color.secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("liveDictationText")
                        Color.clear.frame(height: 1).id("latestSpeech")
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                // 螢幕開合、旋轉或拉動視窗後，最後一句可能已重新換行。
                .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                    reader.scrollTo("latestSpeech", anchor: .bottom)
                }
                .onChange(of: liveText) { _, _ in
                    reader.scrollTo("latestSpeech", anchor: .bottom)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(22)
        .background(Aurora.cardFill(scheme), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var documentPane: some View {
        GeometryReader { pane in
            let pinActions = pane.size.height >= 400 && !dynamicTypeSize.isAccessibilitySize
            VStack(spacing: 14) {
                Picker("聽寫", selection: $showingStats) {
                    Text("聽寫").tag(false)
                    Text("使用數據").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                if showingStats {
                    overview
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            routeBadge
                            transcriptSection
                            if !pinActions { outputSection }
                        }
                        .padding(.vertical, 2)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { documentHeight = $0 }
                    }
                    .frame(maxHeight: documentHeight > 0 ? ceil(documentHeight) : .infinity)
                    .scrollBounceBehavior(.basedOnSize)
                    .accessibilityIdentifier("dictationDocument")
                    if pinActions { outputSection }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func centeredPane<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let items = content()
        return GeometryReader { pane in
            ScrollView {
                VStack(spacing: 18) { items }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: pane.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// 讀每日計數：檔案 IO 在背景序列佇列，完成後回主執行緒更新畫面。
    private func reloadUsage() {
        let store = dailyUsageStore
        StorageIO.queue.async {
            let all = store.load()
            DispatchQueue.main.async { daily = all }
        }
    }

    // MARK: - Header / insights
    @ViewBuilder
    private var header: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image("BrandMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .shadow(color: Aurora.royalBlue.opacity(0.25), radius: 8, y: 4)
                        .accessibilityHidden(true)
                    Spacer(minLength: 8)
                    languageMenu(inToolbar: false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("UTUVO Type")
                        .font(.title2.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("你只需要說話")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 4)
        } else {
            HStack(spacing: 14) {
                Image("BrandMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .shadow(color: Aurora.royalBlue.opacity(0.25), radius: 12, y: 6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("UTUVO Type")
                        .font(.title2.weight(.bold))
                    Text("你只需要說話")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                languageMenu(inToolbar: false)
            }
            .padding(.top, 6)
        }
    }

    /// iPad 工具列左側：小品牌圖示＋名稱（取代 iPhone 內容裡的大品牌列）。
    private var toolbarBrand: some View {
        HStack(spacing: 10) {
            Image("BrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("UTUVO Type")
                    .font(.headline)
                Text("你只需要說話")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    /// 用量：頁尾的使用數據卡（`UsageStatsView` 讀同一份每日計數）。
    /// 2026-10-13：舊的三格條（本週字數／次聽寫／省下打字）跟這張卡重複，拿掉——
    /// 數字只留在使用數據卡裡。
    private var usageSummary: UsageSummary { UsageCalculator.summary(for: daily) }

    /// 鍵盤還沒在任何 app 裡出現過＝很可能還沒啟用；教三步驟並直接開系統設定。
    private var keyboardGuideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "keyboard.badge.ellipsis")
                            .foregroundStyle(Aurora.royalBlue)
                        Spacer(minLength: 8)
                        Button("略過") { TapPulse.shared.fire(); keyboardGuideDismissed = true }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text("在任何 app 裡用說的打字")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "keyboard.badge.ellipsis")
                        .foregroundStyle(Aurora.royalBlue)
                    Text("在任何 app 裡用說的打字")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("略過") { TapPulse.shared.fire(); keyboardGuideDismissed = true }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            guideStep(1, String(localized: "點下面「打開設定」→ 鍵盤 → 打開「UTUVO Type」（或由設定 → 一般 → 鍵盤加入）"), done: setup.keyboardAdded)
            guideStep(2, String(localized: "打開「允許完整取用」（讓鍵盤與主 App 配合錄音）"), done: setup.fullAccess)
            HStack(alignment: .top, spacing: 8) {
                stepBadge(3, done: setup.microphone == .granted)
                VStack(alignment: .leading, spacing: 4) {
                    Text(micStepText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if setup.microphone == .undetermined {
                        Button("允許麥克風") {
                            TapPulse.shared.fire()
                            AVAudioApplication.requestRecordPermission { _ in
                                Task { @MainActor in setup = KeyboardSetupStatus.current() }
                            }
                        }
                        .font(.footnote.weight(.semibold))
                        .tint(Aurora.royalBlue)
                    }
                }
            }
            if setup.keyboardAdded && setup.microphone == .granted {
                Button {
                    TapPulse.shared.fire()
                    showingKeyboardPractice = true
                } label: {
                    Label("練習說一句", systemImage: "mic")
                        .frame(maxWidth: .infinity)
                }
                .auroraProminentButton()
                .accessibilityIdentifier("openKeyboardPractice")
            }
            if !setup.keyboardAdded || !setup.fullAccess || setup.microphone == .denied {
                Button {
                    TapPulse.shared.fire()
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("打開設定", systemImage: "arrow.up.forward.app")
                        .frame(maxWidth: .infinity)
                }
                .auroraProminentButton()
            }
            Button("第一次會跳到 UTUVO Type 開麥克風？看完整教學") { TapPulse.shared.fire(); showingGuide = true }
                .font(.footnote.weight(.medium))
                .tint(Aurora.royalBlue)
        }
        .auroraCard()
    }

    private var keyboardPractice: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("點下面的輸入框，按住 🌐 選 UTUVO Type。點錄音鍵開始說，說完再點一次。")
                    Text("用鍵盤右上角顯示的語言說一句。可以點語言標籤切換，整理好的文字會直接出現在這裡。")
                        .foregroundStyle(.secondary)
                    TextField("在這裡練習聽寫", text: $practiceText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(3...6)
                        .accessibilityIdentifier("keyboardPracticeField")
                }
                .padding(20)
            }
            .navigationTitle("練習說一句")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingKeyboardPractice = false }
                }
            }
        }
    }

    private var micStepText: String {
        switch setup.microphone {
        case .denied: return String(localized: "麥克風被關掉了：設定 → UTUVO Type → 麥克風")
        case .granted: return String(localized: "已允許麥克風")
        default: return String(localized: "允許 UTUVO Type 使用麥克風")
        }
    }

    private func guideStep(_ n: Int, _ text: String, done: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            stepBadge(n, done: done)
            Text(text)
                .font(.footnote)
                .foregroundStyle(done ? .tertiary : .secondary)
                .strikethrough(done, color: .secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? String(localized: "已完成") : "")
    }

    /// 完成的步驟換成綠色打勾（使用者從系統設定回來就看得到哪一步好了）。
    private func stepBadge(_ n: Int, done: Bool) -> some View {
        let size = min(max(stepBadgeMetric, 20), 28)
        return ZStack {
            Circle().fill(done ? Color.green : Aurora.royalBlue)
            if done {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
                    .minimumScaleFactor(0.5)
            } else {
                Text("\(n)")
                    .font(.caption.weight(.bold))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .fixedSize()
        .accessibilityHidden(true)
    }

    // MARK: - Dictation

    /// 語言：右上一顆膠囊選單（取代整排分段控制）。iPad 放在工具列，膠囊底由系統的玻璃提供。
    private func languageMenu(inToolbar: Bool) -> some View {
        Menu {
            Picker("語言", selection: $model.language) {
                ForEach(DictationLanguage.allCases) { lang in
                    Text(lang.localizedName(zh: true)).tag(lang)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe")
                Text(model.language.shortLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, inToolbar ? 4 : 12)
            .padding(.vertical, inToolbar ? 0 : 8)
            .background(inToolbar ? AnyShapeStyle(.clear) : AnyShapeStyle(.thinMaterial), in: Capsule())
        }
        .disabled(listening)
        .feedbackOnChange(of: model.language)
        .accessibilityLabel("聽寫語言：\(model.language.localizedName(zh: true))")
    }

    /// 這次辨識走本機還是雲端，講在畫面上，不讓使用者用猜的。
    @ViewBuilder
    private var routeBadge: some View {
        if let route = model.route {
            Label(route.badgeText, systemImage: route.isPrivate ? "lock.fill" : "cloud.fill")
                .font(.caption)
                .foregroundStyle(route.isPrivate ? Aurora.mint : Aurora.royalBlue)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill((route.isPrivate ? Aurora.mint : Aurora.royalBlue).opacity(0.14)))
        }
    }

    private func toggleMic() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "utuvo.type.ios.orbDemo") {
            previewListening.toggle()
            if previewListening { previewStarted = Date() }
            return
        }
        #endif
        model.toggle()
    }

    private var startTime: Date? {
        #if DEBUG
        if previewListening { return previewStarted }
        #endif
        return model.recordingStartedAt
    }

    private func micButton(size: CGFloat, docked: Bool = false) -> some View {
        Button(action: toggleMic) {
            VStack(spacing: 2) {
                LiveBloom(listening: listening, editing: model.intent.isEdit, level: { [model] in model.liveLevel() })
                    .matchedGeometryEffect(id: "mic", in: flowerMotion)
                    .frame(width: size, height: size)
                if listening {
                    let row = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
                    row {
                        HStack(spacing: 8) {
                            Image(systemName: "stop.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                            if let startTime {
                                Text(startTime, style: .timer).monospacedDigit().fixedSize()
                            }
                        }
                        Text(micHint)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                } else {
                    Text(micHint)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(model.intent.isEdit ? Aurora.violet : Color.secondary)
                }
            }
            .frame(minWidth: docked ? 160 : 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(BloomPressStyle())
        .disabled(model.isRewriting || model.isCorrecting)
        .accessibilityLabel(listening ? String(localized: "停止") : String(localized: "開始聽寫"))
        .accessibilityValue(listening ? String(localized: "錄音中") : micHint)
        .accessibilityIdentifier("dictationBloom")
    }

    /// 跟鍵盤同一套文案（KeyboardMode 的 idle／recording hint），主 app 與鍵盤講同一種話。
    private var micHint: String {
        #if DEBUG
        if previewListening { return KeyboardMode.dictate.recordingHint }
        #endif
        if model.isRewriting { return String(localized: "改寫中…（\(OnDeviceAssistant.currentEngine().badge)）") }
        if model.isCorrecting { return String(localized: "整理中…") }
        switch (model.intent, model.isRecording) {
        case (.edit, true): return String(localized: "說出要怎麼改，說完再點一下")
        case (.edit, false): return KeyboardMode.edit(selection: "").idleHint
        case (.dictate, true): return KeyboardMode.dictate.recordingHint
        case (.dictate, false): return KeyboardMode.dictate.idleHint
        }
    }

    @ViewBuilder
    private var transcriptSection: some View {
        if !model.liveTranscript.isEmpty && model.liveTranscript != model.finalText {
            card(title: model.intent.isEdit ? String(localized: "你的指示") : String(localized: "逐字稿"), text: model.liveTranscript, secondary: true)
        }
        if !model.finalText.isEmpty {
            card(title: String(localized: "輸出"), text: model.finalText, secondary: false)
        }
        if let translated = translatedText {
            card(title: String(localized: "翻譯"), text: translated, secondary: false)
        }
        if let error = model.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(Aurora.royalBlue)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private var outputSection: some View {
        if !model.finalText.isEmpty {
            VStack(spacing: 10) {
                // Typeless「Speak to edit」主 app 版：對整段輸出下口頭指示（改語氣、加一句、換字）。
                HStack(spacing: 10) {
                    Button {
                        // 不另外震：開始錄音那一下光球已經會震（避免一次點擊震兩下）。
                        translatedText = nil
                        model.startEdit()
                    } label: {
                        Label(model.intent.isEdit ? String(localized: "說吧，我在聽") : String(localized: "說出要怎麼改"), systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .auroraProminentButton()
                    .tint(Aurora.royalBlue)
                    .disabled(model.isRecording || model.isRewriting || engineUnavailable)
                    .accessibilityIdentifier("speakToEdit")

                    if model.previousText != nil {
                        Button {
                            TapPulse.shared.fire()
                            model.undoEdit()
                        } label: {
                            Label("還原", systemImage: "arrow.uturn.backward")
                        }
                        .auroraGlassButton()
                        .disabled(model.isRecording || model.isRewriting)
                    }
                }
                HStack(spacing: 10) {
                    Button {
                        TapPulse.shared.fire()
                        UIPasteboard.general.string = model.finalText
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: {
                        Label(copied ? String(localized: "已複製") : String(localized: "複製"), systemImage: copied ? "checkmark" : "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .auroraGlassButton()

                    Menu {
                        ForEach(TranslationTarget.all) { target in
                            Button(target.displayName) { TapPulse.shared.fire(); runTranslation(to: target) }
                        }
                    } label: {
                        Label(translating ? String(localized: "翻譯中…") : String(localized: "翻譯"), systemImage: "character.book.closed")
                            .frame(maxWidth: .infinity)
                    }
                    .auroraProminentButton()
                    .tint(Aurora.violet)
                    .disabled(translating || engineUnavailable)
                }
                Text(engineLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var engineUnavailable: Bool {
        if case .unavailable = OnDeviceAssistant.currentEngine() { return true }
        return false
    }

    private var engineLine: String {
        switch OnDeviceAssistant.currentEngine() {
        case .appleIntelligence: return String(localized: "翻譯與改寫走 Apple Intelligence，文字不離機")
        case .cloud: return String(localized: "翻譯與改寫走你自己的雲端 key")
        case .unavailable(let why): return why
        }
    }

    private func runTranslation(to target: TranslationTarget) {
        translating = true
        translatedText = nil
        Task {
            defer { translating = false }
            do {
                translatedText = try await OnDeviceAssistant.translate(model.finalText, to: target, sourceRaw: model.language.rawValue)
            } catch {
                translatedText = "⚠️ \(error.localizedDescription)"
            }
        }
    }

    private func card(title: String, text: String, secondary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Aurora.royalBlue)
            Text(text)
                .font(.body)
                .foregroundStyle(secondary ? Color.secondary : Color.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .auroraCard()
    }
}

/// 主畫面設定引導卡的即時狀態（對齊 Hex iOS 的 KeyboardSetupMonitor）。
struct KeyboardSetupStatus: Equatable {
    static let keyboardBundleID = "com.utuvo.type.ios.keyboard"

    var keyboardAdded: Bool
    var fullAccess: Bool
    var microphone: AVAudioApplication.recordPermission

    var isComplete: Bool { keyboardAdded && fullAccess && microphone == .granted }

    static func current() -> KeyboardSetupStatus {
        // 有開過完整取用、或鍵盤叫起過主 app 開麥克風（沒開完整取用做不到）＝完整取用是開的。
        let fullAccess = KeyboardPresence.fullAccessSeen || VoiceBridge.readState() != nil
        return KeyboardSetupStatus(
            keyboardAdded: keyboardAdded(enabledKeyboards: UserDefaults.standard.stringArray(forKey: "AppleKeyboards"),
                                         seen: KeyboardPresence.seen, fullAccess: fullAccess),
            fullAccess: fullAccess,
            microphone: AVAudioApplication.shared.recordPermission)
    }

    /// 系統的已啟用鍵盤清單讀得到就以它為準（使用者移除鍵盤後會變回未完成）；讀不到才看鍵盤有沒有出現過。
    static func keyboardAdded(enabledKeyboards: [String]?, seen: Bool, fullAccess: Bool) -> Bool {
        if let enabledKeyboards { return enabledKeyboards.contains(keyboardBundleID) }
        return seen || fullAccess
    }
}

private struct DailyUsageStoreEnvironmentKey: EnvironmentKey {
    static let defaultValue: DailyUsageStore = .shared
}

extension EnvironmentValues {
    var dailyUsageStore: DailyUsageStore {
        get { self[DailyUsageStoreEnvironmentKey.self] }
        set { self[DailyUsageStoreEnvironmentKey.self] = newValue }
    }
}
