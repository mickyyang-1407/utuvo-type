import SwiftUI
import AVFAudio

/// 聽寫主畫面（2026-09-18 重設計）：上＝品牌＋語言選單；中＝光球獨佔畫面中心（輸出卡接在下面）；
/// 下＝使用數據卡（熱圖＋彙總數字）。整頁撐滿螢幕高度，不再全擠在上半部。
struct DictateView: View {
    @StateObject private var model = DictationModel()
    @ObservedObject private var voiceHost = KeyboardVoiceHost.shared
    @ObservedObject private var systemRequests = SystemDictationRequests.shared
    /// 動作按鈕／Siri／捷徑開始的那一句，講完自動複製。
    @State private var autoCopy = AutoCopyArming()
    @State private var translating = false
    @State private var translatedText: String?
    @State private var copied = false
    @State private var daily: [DailyUsage] = []
    @AppStorage("utuvo.type.ios.keyboardGuideDismissed") private var keyboardGuideDismissed = false
    @State private var showingGuide = false
    @State private var showingKeyboardPractice = false
    @State private var practiceText = ""
    /// 設定引導卡的即時狀態（鍵盤加了沒、完整取用、麥克風）；卡片顯示時每秒重讀（對齊 Hex 的 setup card）。
    @State private var setup = KeyboardSetupStatus.current()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// 寬版（iPad 橫向、夠寬的台前調度視窗）：左邊光球舞台、右邊引導＋使用數據。
    /// 直向 iPad 維持單欄（光球在畫面中心、數據在下），只是整欄收窄置中。
    private static let wideMinWidth: CGFloat = 900
    /// 單欄在 iPad 上的最大寬度：再寬，輸出卡與按鈕就會拉成一長條。
    private static let columnMaxWidth: CGFloat = 640
    /// 寬版右欄寬度（引導卡與使用數據卡疊在這一欄）。
    private static let sideColumnWidth: CGFloat = 420

    var body: some View {
        NavigationStack {
            ZStack {
                Aurora.Backdrop()
                GeometryReader { proxy in
                    let wide = proxy.size.width >= Self.wideMinWidth && proxy.size.width > proxy.size.height
                    ScrollView {
                        Group {
                            if wide {
                                wideLayout
                            } else {
                                compactLayout
                            }
                        }
                        .padding(.horizontal, sizeClass == .regular ? 32 : 20)
                        .padding(.top, 8)
                        // iPhone：iOS 26 的 TabView 是浮動的，內容會滑到下面板底下；
                        // 頁尾的用量條要留出面板高度，不然最後一列永遠被蓋掉。
                        // iPad 的分頁列在上方，底下只要一般留白。
                        .padding(.bottom, sizeClass == .regular ? 28 : 64)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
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
            .task(id: showsKeyboardGuide) {
                // 使用者照著卡片去系統設定開鍵盤、回來時就看得到打勾；設定好了就不再輪詢。
                while showsKeyboardGuide && !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    setup = KeyboardSetupStatus.current()
                }
            }
            .onChange(of: model.finalText) { _, text in
                reloadUsage()
                if autoCopy.shouldCopy(output: text) {
                    UIPasteboard.general.string = text
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { copied = false }
                }
            }
            .onChange(of: model.isRecording) { _, recording in
                if recording { autoCopy.recordingStarted() }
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
    private var showsKeyboardGuide: Bool { !setup.isComplete && !keyboardGuideDismissed }
    private static let isPad = UIDevice.current.userInterfaceIdiom == .pad

    /// iPhone 與直向 iPad：上＝品牌、中＝光球、下＝使用數據；iPad 上整欄收窄置中。
    private var compactLayout: some View {
        VStack(spacing: 18) {
            if !Self.isPad {
                header
            }
            if showsKeyboardGuide {
                keyboardGuideCard
            }
            Spacer(minLength: 8)
            micButton(size: Self.isPad ? 400 : 320)
            routeBadge
            transcriptSection
            outputSection
            Spacer(minLength: 8)
            UsageStatsView(daily: daily, summary: usageSummary, solidCard: Self.isPad)
        }
        .frame(maxWidth: Self.columnMaxWidth)
    }

    /// iPad 橫向：品牌與語言在上方工具列；左＝光球舞台（輸出卡接在下面），右＝鍵盤引導＋使用數據。
    private var wideLayout: some View {
        HStack(alignment: .center, spacing: 40) {
            VStack(spacing: 18) {
                Spacer(minLength: 0)
                micButton(size: 420)
                routeBadge
                transcriptSection
                outputSection
                Spacer(minLength: 0)
            }
            .frame(maxWidth: 580)
            .frame(maxWidth: .infinity)

            VStack(spacing: 18) {
                if showsKeyboardGuide {
                    keyboardGuideCard
                }
                UsageStatsView(daily: daily, summary: usageSummary, solidCard: Self.isPad)
            }
            .frame(width: Self.sideColumnWidth)
        }
        .frame(maxWidth: 1180, maxHeight: .infinity)
    }

    /// 讀每日計數：檔案 IO 在背景序列佇列，完成後回主執行緒更新畫面。
    private func reloadUsage() {
        StorageIO.queue.async {
            let all = DailyUsageStore.shared.load()
            DispatchQueue.main.async { daily = all }
        }
    }

    // MARK: - Header / insights
    private var header: some View {
        HStack(spacing: 14) {
            Image("BrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .shadow(color: Aurora.orange.opacity(0.25), radius: 12, y: 6)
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
            HStack(spacing: 8) {
                Image(systemName: "keyboard.badge.ellipsis")
                    .foregroundStyle(Aurora.orange)
                Text("在任何 app 裡用說的打字")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("略過") { TapPulse.shared.fire(); keyboardGuideDismissed = true }
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                        .tint(Aurora.orange)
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
                .tint(Aurora.orange)
        }
        .auroraCard()
    }

    private var keyboardPractice: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("點下面的輸入框，按住 🌐 選 UTUVO Type。點光球開始說，說完再點一次。")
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
        ZStack {
            Circle().fill(done ? Color.green : Aurora.orange)
            if done {
                Image(systemName: "checkmark").font(.caption2.weight(.bold))
            } else {
                Text("\(n)").font(.caption.weight(.bold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: 20, height: 20)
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
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, inToolbar ? 4 : 12)
            .padding(.vertical, inToolbar ? 0 : 8)
            .background(inToolbar ? AnyShapeStyle(.clear) : AnyShapeStyle(.thinMaterial), in: Capsule())
        }
        .disabled(model.isRecording)
        .feedbackOnChange(of: model.language)
        .accessibilityLabel("聽寫語言：\(model.language.localizedName(zh: true))")
    }

    /// 這次辨識走本機還是雲端，講在畫面上，不讓使用者用猜的。
    @ViewBuilder
    private var routeBadge: some View {
        if let route = model.route {
            Label(route.badgeText, systemImage: route.isPrivate ? "lock.fill" : "cloud.fill")
                .font(.caption)
                .foregroundStyle(route.isPrivate ? Aurora.mint : Aurora.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill((route.isPrivate ? Aurora.mint : Aurora.orange).opacity(0.14)))
        }
    }

    /// 光球取代麥克風：點一下開始／停止；講話時跟著音量動，改寫時轉薰衣草。
    private func micButton(size: CGFloat) -> some View {
        VStack(spacing: 4) {
            Button {
                model.toggle()
                if model.isRecording { translatedText = nil }
            } label: {
                LiveOrb(phase: orbPhase, editPalette: model.intent.isEdit, sphereFraction: 0.58, level: { [model] in model.liveLevel() })
                    .frame(width: size, height: size)
                    .contentShape(Circle().inset(by: size * 0.2))
            }
            .buttonStyle(OrbPressStyle())
            .disabled(model.isRewriting)
            // 光球開始／停止也跟著「介面震動」開關（0.2.8 前沒看開關，關了照樣震——review 10-10 抓到）。
            .sensoryFeedback(trigger: model.isRecording) { _, recording in
                guard UIFeedback.enabled else { return nil }
                return recording ? .impact(weight: .medium) : .impact(flexibility: .rigid)
            }
            .accessibilityLabel(model.isRecording ? String(localized: "停止") : String(localized: "開始聽寫"))
            .padding(.vertical, -size * 0.1375) // 光暈留白不佔版面（320 pt 時是 44）
            Text(micHint)
                .font(.footnote)
                .foregroundStyle(model.intent.isEdit ? Aurora.violet : Color.secondary)
                .animation(.default, value: micHint)
        }
    }

    private var orbPhase: OrbView.Phase {
        #if DEBUG
        // 截圖／錄影：`-utuvo.type.ios.orbDemo YES` 擺出聆聽姿態（搭配合成音量）。
        if UserDefaults.standard.bool(forKey: "utuvo.type.ios.orbDemo") { return .listening }
        #endif
        if model.isRecording { return .listening }
        if model.isRewriting || model.isCorrecting { return .processing }
        if model.errorMessage != nil { return .error }
        return .idle
    }

    /// 跟鍵盤同一套文案（KeyboardMode 的 idle／recording hint），主 app 與鍵盤講同一種話。
    private var micHint: String {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "utuvo.type.ios.orbDemo") { return KeyboardMode.dictate.recordingHint }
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
        if !model.liveTranscript.isEmpty {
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
                .foregroundStyle(Aurora.orange)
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
                    .tint(Aurora.orange)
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
                .foregroundStyle(Aurora.orange)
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
