import UIKit
import UTUVOTypeCore

/// UTUVO Type 語音鍵盤。中央花瓣跟隨主程式提供的即時音量。
///   - 頂緣「即時字幕帶」：閒置時是品牌（BrandMark＋字標），錄音時逐字稿在這裡跑；右上是語言徽章。
///   - 中央錄音鍵：點一下聽寫；有選取＝說出要怎麼改；長按出現弧形語言點，滑到放開就翻譯。
///   - 左側切換打字，右側放標點、刪除、空白與換行。
///   - 打字模式：左上小錄音鍵回語音、右上一顆循環切 EN→繁→简。
/// 三種模式由 KeyboardMode.decide 決定；改寫／翻譯引擎見 OnDeviceAssistant。
final class KeyboardViewController: UIInputViewController {
    // MARK: - Speech state
    // iOS 不讓鍵盤開麥克風：錄音與辨識在主 app（VoiceBridge／KeyboardVoiceHost），鍵盤只下指令、收逐字稿。
    private var isRecording = false
    /// 這個鍵盤發出、還在等結果的指令 id。
    private var activeCommandID: UUID?
    private var bridgeObserver: DarwinObserver?
    private var appearanceObserver: DarwinObserver?
    private var lastKeyboardActivityPost = Date.distantPast
    private static let pendingIDKey = VoicePending.idKey
    private static let pendingTranslateKey = VoicePending.translateKey
    private var mode: KeyboardMode = .dictate
    /// 使用者在模式鍵上選的模式（nil＝沒動過，走原本「有選取就改寫、其餘聽寫」的行為）。
    private var preferredMode: VoiceModeKind?
    /// Speak to edit 沒有選取文字時：使用者選好範圍、還沒講指令的這段時間。
    private struct PendingScope {
        var range: VoiceModes.TextRange
        var original: String
        var start: Int
    }
    private var pendingScope: PendingScope?
    /// 錄音開始時選取的起點（UTF-16，＝那時游標前文的長度）；改寫／問問題取代選取時用來找回那段文字。
    /// 鍵盤跳到主 App 錄音再回來，很多 App 會把選取收成游標（2026-11-01 回報：改寫結果接在後面）。
    private var selectionAnchor: Int?
    /// 每個模式保留一次復原：插入／取代完成後記住，回來時確認游標與前文都沒動過才准撤。
    private struct UndoAction: Equatable, Sendable {
        var inserted: String
        var replacedOriginal: String?
        /// 插入（或取代）完成當下，游標在整份文件裡的 UTF-16 絕對位置。
        var insertEnd: Int
    }
    /// 復原堆疊（對標 Typeless 行動鍵盤的 undo stack）：連續說三句可以一路退回去。
    /// 原本只有單層（`undoAction`），退一次就沒得退。
    private var undoStack = UndoStack<UndoAction>(capacity: 5)
    private var pendingTranslateTarget: TranslationTarget?
    /// 目前由本鍵盤插進文件、還沒定稿的那段文字。
    private var insertedText = ""
    /// 上一段聽寫插入的文字：緊接著再講時比對游標前是不是它（SentenceMood.joinPrefix）。
    private var lastDictationOutput: String?
    /// 上一段最後被拿掉的標點（「。」「，」「、」或空字串）：接著講時「，」「、」補回，「。」不補。
    private var lastDictationDroppedMark = ""
    /// 剛貼上的各段定稿（等背景整理）：連講好幾段也都留著，更正回來依序換（CorrectionChain）。
    private var correctionChain: [CorrectionChain.Entry] = []
    private var chainReturnKeys: [UUID: UIReturnKeyType?] = [:]
    private var chainUpdatedAt = Date.distantPast
    /// 自動學字典：語音貼上後，刪掉重打的同音字記進個人字典。
    private var learner = CorrectionLearner()
    private var lastRawTranscript = ""

    private static let languageKey = "utuvo.type.keyboard.language"
    private var language: DictationLanguage {
        get {
            let stored = KeyboardPresence.defaults.string(forKey: Self.languageKey)
            return stored.flatMap(DictationLanguage.init(rawValue:)) ?? .traditionalChinese
        }
        set { KeyboardPresence.defaults.set(newValue.rawValue, forKey: Self.languageKey) }
    }

    // MARK: - UI
    /// 頂緣字幕帶（閒置＝品牌列；錄音＝逐字稿）。名稱沿用 transcriptPill 讓語音區程式碼不必改。
    private let transcriptPill = UIView()
    private let transcriptLabel = UILabel()
    private let liveDot = UIView()
    private let brandIcon = UIImageView(image: UIImage(named: "BrandMark"))
    private let brandLabel = UILabel()
    /// 品牌字後面的小齒輪：點品牌區＝跳回 UTUVO Type 的設定（09-30 使用者：「在輸入框裡加一個設定，可以跳回 App」）。
    private let settingsGlyph = UIImageView(image: UIImage(systemName: "gearshape.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
    private let hintLabel = UILabel()
    private lazy var hintTop = hintLabel.topAnchor.constraint(equalTo: micButton.topAnchor, constant: 62)
    private lazy var hintBottom = hintLabel.bottomAnchor.constraint(equalTo: micButton.bottomAnchor)
    private lazy var hintWidth = hintLabel.widthAnchor.constraint(equalTo: micButton.widthAnchor, constant: -4)
    private lazy var translationWidth = hintLabel.widthAnchor.constraint(equalTo: voiceGuide.widthAnchor, constant: -24)
    private lazy var splitTranslationWidth = hintLabel.widthAnchor.constraint(equalTo: micButton.widthAnchor)
    private var narrowToolbar = false
    private let micButton = VoiceRecordButton()
    /// 主 app 錄音時寫的即時音量（App Group 小檔案），錄音鍵每幀讀。
    private lazy var levelChannel = VoiceLevelChannel(writable: false)
    private let languageButton = UIButton(type: .system)
    /// 頂列右邊的模式鍵：點一下循環 聽寫 → 幫我寫 → 改寫 → 問問題（翻譯是長按錄音鍵，不在這裡）。
    private let modeChip = UIButton(type: .system)
    /// 復原鍵：上一次幫我寫／改寫完成後才出現，用掉或換模式就消失。
    private let undoChip = UIButton(type: .system)
    /// 取消鍵（Typeless 的 ✕）：錄音中、整理中才出現；點了這一段整個丟掉，不貼任何字。
    private let cancelChip = UIButton(type: .system)
    /// Speak to edit 的範圍選擇：這一段／全部文字（跟模式鍵同一個位置，兩者不同時出現）。
    private let paragraphChip = UIButton(type: .system)
    private let allChip = UIButton(type: .system)
    /// 「↩ LINE」：開麥克風（要跳去主 app）之後自動回到哪個 App。只在下一次點錄音鍵會跳去主 app 時出現（Hex 的 Return to）。
    private let returnChip = UIButton(type: .system)
    private let topBar = UIStackView()
    private var answerCardHeight: NSLayoutConstraint?
    /// Ask anything 的回答卡（鍵盤下方浮出，鍵盤整個變高）。
    private let answerCard = AnswerCardView()
    private let deleteButton = UIButton(type: .custom)
    private let spaceButton = UIButton(type: .custom)
    private let emojiButton = UIButton(type: .custom)
    private let punctuationButton = UIButton(type: .custom)
    private let returnButton = UIButton(type: .custom)
    private let globeButton = UIButton(type: .custom)
    /// iPad：收起鍵盤（跟 iPad 系統鍵盤右下角那顆一樣），語音面排在語言鍵右側。
    private let dismissButton = UIButton(type: .custom)
    // 打字模式（語音不準時就地修正；對齊同類產品的「語音／EN／繁」切換）
    private let voiceContainer = UIView()
    /// 語音區左側：切到三種打字版面。
    private let englishButton = UIButton(type: .custom)
    private let hantButton = UIButton(type: .custom)
    private let hansButton = UIButton(type: .custom)
    /// 打字鍵盤增刪排序（`TypingSurfaces`）：目前啟用的、照使用者排的順序。
    private var enabledTyping: [TypingSurfaces.Kind] = TypingSurfaces.defaultOrder
    private var geometry = KeyboardGeometry(screen: .zero, isPad: isPad, closed: false)
    private var hingeClosed = false
    private var splitKeyboard = false
    private var voicePositions: [NSLayoutConstraint] = []
    /// 打字區頂列：左＝回語音（小錄音鍵）、右＝循環切版面。
    private let voiceKey = UIButton(type: .custom)
    private let layoutKey = UIButton(type: .custom)
    private let typingView = TypingKeyboardView()
    private let candidateBar = CandidateBarView()
    private let candidatePanel = CandidatePanelView()
    private var heightConstraint: NSLayoutConstraint?
    /// 「換行被當成送出」提示顯示到這個時間（見 insertGuardedNewline）。
    private var hintNoticeUntil: Date?
    private var zhuyinSession: ImeSession?
    private var pinyinSession: ImeSession?
    private var pinyinHantSession: ImeSession?

    /// 目前模式對應的**已載入**中文引擎（不觸發建立，給清理／降載與無副作用檢查用）。
    private var activeLoadedIME: ImeSession? {
        switch surface {
        case .zhuyin: KeyboardPresence.hantUsesPinyin ? pinyinHantSession : zhuyinSession
        case .pinyin: pinyinSession
        default: nil
        }
    }

    /// 目前這個模式的中文引擎（需要組字才按需建立；EN／語音時為 nil）。
    private var ime: ImeSession? {
        switch surface {
        case .zhuyin:
            if KeyboardPresence.hantUsesPinyin {
                let s = pinyinHantSession ?? ImeSession(kind: .pinyinHant)
                pinyinHantSession = s
                return s
            }
            let s = zhuyinSession ?? ImeSession(kind: .zhuyin)
            zhuyinSession = s
            return s
        case .pinyin:
            let s = pinyinSession ?? ImeSession(kind: .pinyin)
            pinyinSession = s
            return s
        default:
            return nil
        }
    }
    /// 候選列沒在組字時放的建議：中文選字後的聯想詞、英文的補完／拼字建議。
    private enum Suggestions {
        case none
        /// `context`＝剛送出的文字（接著點聯想詞會一路累加，用結尾找下一段）。
        case association(context: String, items: [String])
        case english(items: [String])
    }
    private var suggestions: Suggestions = .none
    private let englishSuggester = EnglishSuggester()
    /// 英文：游標前正在打的字。自己插的字母直接累加（打字熱路徑不問宿主）；刪字、外部變動時從宿主的游標前文字重算。
    private var englishWord = ""
    private var englishRefreshScheduled = false
    private var pickerDots: [UIView] = []
    private var pickerLabels: [UILabel] = []
    private var highlightedPick: Int?
    private var deleteRepeat: Timer?
    /// 錄音倒數（最後 1 分鐘顯示「m:ss 後自動結束」，RecordingLimit）。
    private var limitTimer: Timer?
    private var limitWarned = false
    /// `UITextDocumentProxy` 會在我們自己插字後回呼 delegate；那些回呼若再讀一次宿主 context，
    /// 每個按鍵都會多一次跨行程 IPC。記住目前這一輪由鍵盤發出的變更，讓回呼只處理外部變更。
    private var ownMutationCallbacks = 0
    /// 這一段聽寫開始時的欄位識別（`textDocumentProxy.documentIdentifier`）：
    /// `handle(.final)` 回來時比對，不同才當換欄位、丟棄結果（2026-10-14 Q3-repair2 ⑤，同 Android `inputGeneration`）。
    private var commandFieldSnapshot: FieldGeneration?
    private var ownMutationResetScheduled = false

    private static let hintColor = UIColor.label.withAlphaComponent(0.82)
    private static let brandBlue = UIColor(named: "AccentColor") ?? .systemBlue
    /// 錄音鍵兩側使用相同的兩列按鍵。頂列品牌與語言徽章也對齊同一條邊線。
    private static let sideInset: CGFloat = 12
    static let globeIdentifier = "utuvoGlobeKey"
    static let dismissIdentifier = "utuvoDismissKey"
    private static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    /// 兩側按鍵靠近握持處，超寬視窗限制最遠距離。
    private let voiceGuide = UILayoutGuide()

    /// documentIdentifier 在 Swift 是非 optional 的 UUID，但系統有時回 nil（剛 attach 時）——直接讀會 trap 讓整個鍵盤 crash
    /// （2026-09-20 真機回報）。一律走 Objective-C 取值，nil 就回 nil（換欄位判斷遇 nil 一律照貼）。
    private var safeDocumentIdentifier: UUID? {
        guard let proxy = textDocumentProxy as? NSObject else { return nil }
        let selector = NSSelectorFromString("documentIdentifier")
        guard proxy.responds(to: selector), let value = proxy.perform(selector)?.takeUnretainedValue() else { return nil }
        return (value as? NSUUID) as UUID?
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        KeyboardPresence.seen = true
        // 不在這裡讀 textDocumentProxy.documentIdentifier：extension 剛 attach 時 proxy 的
        // documentIdentifier 是 nil，Swift UUID bridge（_unconditionallyBridgeFromObjectiveC）會 trap，
        // 整個鍵盤還沒顯示就 crash（2026-09-20 真機回報，manager 在 keyboard-startup-crash.ips
        // 找到的 stack）。改在 viewWillAppear 第一次有 proxy context 時再 seed。
        setupUI()
        if #available(iOS 27.1, *) {
            // 收合時維持原有的緊湊排版。左右分欄看螢幕短邊、是否收合和鍵盤寬度，不讀摺線位置。
            view.addInteraction(UIHingeInteraction { [weak self] _, update in
                self?.hingeClosed = update.hinge?.status == .closed
                self?.view.setNeedsLayout()
            })
        }
        // iPhone 文字替換的展開詞＋聯絡人姓名（系統給鍵盤的 UILexicon）→ 只當手機上的語音辨識提示和拼字建議，人名更容易聽對；不送到任何雲端服務。
        requestSupplementaryLexicon(completion: Self.lexiconHandler())
        bridgeObserver = DarwinObserver(.update) { [weak self] in self?.bridgeUpdated() }
        // 主 app 改了外觀 → 這把已經開著的鍵盤立刻套用（不必等下次 viewWillAppear）。
        appearanceObserver = DarwinObserver(.appearance) { [weak self] in self?.applyAppearancePreference() }
        // 打字手感：沒開「允許完整取用」就震不了（系統靜默忽略），先記下來；Taptic 引擎先預熱。
        KeyButton.hasFullAccess = hasFullAccess
        Haptics.prepare()
        KeyFeedback.prepare()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 換 app 會讓鍵盤重新出現：先讓舊宿主的證據退役，再讀這次的。
        applyAppearancePreference()
        rebuildArc()
        // A new appearance may belong to another host field; never commit the previous IME here.
        abandonComposition()
        // 每次叫出鍵盤都從語音開始（打字是修正用的）。錄音中不切。
        if !isRecording { setSurface(.voice, animated: false) }
        applyTypingSurfaces()
        KeyButton.hasFullAccess = hasFullAccess
        if hasFullAccess { KeyboardPresence.noteFullAccess() }
        updateGlobeVisibility()
        KeyFeedback.prepare()   // 閒置後第一下才不會慢半拍
        englishSuggester.reloadUserTerms()
        // 回去目標可能剛在主 app 設定改過；工作階段也可能已經閒置結束（↩ 鍵要重新出現）。
        if !isRecording { updateTopBar() }
        HostAppResolver.noteKeyboardAppeared()
        HostAppResolver.harvest()
        // 新的 extension process 第一次出現時 arbiter 約 200 ms 後才有資料，補讀一次。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { HostAppResolver.harvest() }
        noteKeyboardActivity()
    }

    // 外螢幕的系統切換列可能被收起。兩種鍵盤都提供同一個系統長按選單。
    private func updateGlobeVisibility() {
        let show = geometry.pad || geometry.expanded || geometry.compact || needsInputModeSwitchKey
        if globeButton.isHidden == show {
            globeButton.isHidden = !show
            if !voicePositions.isEmpty { positionVoiceKeys() }
        }
        typingView.inputModeController = self
        typingView.showsGlobe = show
        typingView.showsDismiss = geometry.pad
        dismissButton.isHidden = !geometry.pad
    }

    private func updateHeight() {
        let extra = answerCard.isHidden ? 0 : answerCardHeight?.constant ?? 0
        let typing = surface == .zhuyin && !KeyboardPresence.hantUsesPinyin ? geometry.zhuyin : geometry.letters
        heightConstraint?.constant = surface == .voice ? geometry.voice + extra : typing
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard let screen = view.window?.windowScene?.screen else { return }
        let next = KeyboardGeometry(screen: screen.bounds.size, isPad: Self.isPad, closed: hingeClosed,
                                    viewportWidth: view.bounds.width)
        let split = TypingKeyboardLayout.split(width: view.bounds.width, screen: screen.bounds.size,
                                               isPad: Self.isPad, closed: hingeClosed)
        if next != geometry || split != splitKeyboard {
            splitKeyboard = split
            typingView.split = split
            geometry = next
            typingView.compactRows = next.compact
            dismissModePicker()
            positionVoiceKeys()
            updateHeight()
        }
        let narrow = next.pad && view.bounds.width < 500
        if narrowToolbar != narrow {
            narrowToolbar = narrow
            updateTopBar()
            for button in [modeChip, returnChip] {
                button.invalidateIntrinsicContentSize()
            }
            topBar.setNeedsLayout()
        }
        updateGlobeVisibility()
    }

    private func positionVoiceKeys() {
        NSLayoutConstraint.deactivate(voicePositions)
        let gap = KeyboardGeometry.keyGap
        let row = KeyboardGeometry.keyHeight
        // 保留原有的花朵寬高。分欄時花朵和提示一起移到左半邊。
        let fraction: CGFloat = geometry.expanded ? 0.24 : 1.0 / 3
        let half = TypingKeyboardLayout.displayHalfGap(scale: traitCollection.displayScale)
        voicePositions = [
            splitKeyboard ? micButton.trailingAnchor.constraint(equalTo: view.centerXAnchor, constant: -half)
                          : micButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            splitKeyboard ? candidateBar.trailingAnchor.constraint(equalTo: view.centerXAnchor, constant: -half)
                          : candidateBar.trailingAnchor.constraint(equalTo: layoutKey.leadingAnchor, constant: -6),
            splitKeyboard ? candidatePanel.trailingAnchor.constraint(equalTo: view.centerXAnchor, constant: -half)
                          : candidatePanel.trailingAnchor.constraint(equalTo: typingView.trailingAnchor),
            micButton.centerYAnchor.constraint(equalTo: view.topAnchor, constant: geometry.center),
            micButton.widthAnchor.constraint(equalTo: voiceGuide.widthAnchor, multiplier: fraction,
                                             constant: geometry.expanded ? 8 : -(2 * Self.sideInset + 2 * gap) / 3),
            micButton.heightAnchor.constraint(equalToConstant: geometry.recordHeight),
            languageButton.trailingAnchor.constraint(equalTo: voiceGuide.trailingAnchor,
                                                     constant: -Self.sideInset - (geometry.pad ? 44 : 0))
        ]
        if splitKeyboard {
            voicePositions.append(transcriptPill.trailingAnchor.constraint(lessThanOrEqualTo: view.centerXAnchor, constant: -half))
        }
        func placeRow(_ keys: [UIButton], left: Bool, bottom: Bool) {
            guard let first = keys.first, let last = keys.last else { return }
            let edge = left ? first.leadingAnchor.constraint(equalTo: voiceGuide.leadingAnchor, constant: Self.sideInset)
                            : last.trailingAnchor.constraint(equalTo: voiceGuide.trailingAnchor, constant: -Self.sideInset)
            voicePositions.append(edge)
            // 花朵保留原尺寸，左側兩排在剩下的空間均分。
            if left && splitKeyboard {
                voicePositions.append(last.trailingAnchor.constraint(equalTo: micButton.leadingAnchor, constant: -gap))
            }
            for (index, key) in keys.enumerated() {
                voicePositions += [
                    key.heightAnchor.constraint(equalToConstant: row),
                    bottom ? key.bottomAnchor.constraint(equalTo: micButton.bottomAnchor)
                           : key.topAnchor.constraint(equalTo: micButton.topAnchor)
                ]
                if left && splitKeyboard {
                    if index > 0 { voicePositions.append(key.widthAnchor.constraint(equalTo: first.widthAnchor)) }
                } else {
                    voicePositions.append(key.widthAnchor.constraint(equalTo: micButton.widthAnchor,
                                              multiplier: keys.count == 1 ? 1 : 0.5,
                                              constant: keys.count == 1 ? 0 : -gap / 2))
                }
                if index > 0 {
                    voicePositions.append(key.leadingAnchor.constraint(equalTo: first.trailingAnchor, constant: gap))
                }
            }
        }
        let keys = enabledTyping.map { $0 == .english ? englishButton : $0 == .hant ? hantButton : hansButton }
        let rows = TypingSurfaces.voiceRows(keys, globe: globeButton.isHidden ? nil : globeButton, emoji: emojiButton)
        // 外螢幕及 iPad 需要地球鍵，左側已滿時把笑臉移到工具列，保留每顆原有按鍵。
        styleKey(emojiButton, toolbar: rows.emojiInToolbar)
        let neighbor: UIView = rows.emojiInToolbar ? emojiButton : topBar
        voicePositions.append(transcriptPill.trailingAnchor.constraint(lessThanOrEqualTo: neighbor.leadingAnchor, constant: -8))
        if rows.emojiInToolbar {
            voicePositions += [
                emojiButton.trailingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: -gap),
                emojiButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
                emojiButton.widthAnchor.constraint(equalToConstant: 44),
                emojiButton.heightAnchor.constraint(equalTo: topBar.heightAnchor)
            ]
        }
        placeRow(rows.top, left: true, bottom: false)
        placeRow(rows.bottom, left: true, bottom: true)
        placeRow([punctuationButton, deleteButton], left: false, bottom: false)
        placeRow([spaceButton, returnButton], left: false, bottom: true)
        NSLayoutConstraint.activate(voicePositions)
    }

    /// 收起鍵盤：先把組字區上屏、停掉錄音，再交給系統收。
    @objc private func dismissKeyboardTapped() {
        if isRecording { stopRecognition() }
        if let existingIME = activeLoadedIME, !existingIME.isEmpty { commitComposition() }
        dismissKeyboard()
    }

    /// 鍵盤跟著 App 的外觀設定走（工單 ios-C 第 2 點）。
    /// extension 沒有 SwiftUI Scene、不能用 `preferredColorScheme`，改用同一個 App Group 值
    /// 設 `overrideUserInterfaceStyle`（`system` = `.unspecified`，交回系統）。
    /// **介面語言不在這裡**：extension 是另一個 process、另一個 Bundle，iOS 的每 App 語言覆寫
    /// 不會套到鍵盤，鍵盤介面語言跟著**系統**走——這點在 App 的設定頁有誠實寫出來。
    private func applyAppearancePreference() {
        let style = AppearanceStore.current.interfaceStyle
        // 跟隨系統時讓 iOS 的鍵盤材質直接透出，和底部系統列連成一片。
        // 手動指定外觀時，避免相反色的宿主背景把文字吃掉。
        view.backgroundColor = style == .unspecified ? .clear : .secondarySystemBackground
        if overrideUserInterfaceStyle != style { overrideUserInterfaceStyle = style }
    }

    /// 系統深淺色切換（控制中心、太陽符號、自動排程）→ 現在就換，不用等鍵盤收起來再叫出來。
    /// extension 拿得到 `traitCollectionDidChange`，這是 Apple 對鍵盤這類 view controller 唯一的
    /// trait 變化通知（review-agy-ios-C finding 3）。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true else { return }
        // `.system` 時交回系統；使用者選了淺／深色則維持他的選擇。
        let style = AppearanceStore.current.interfaceStyle
        guard style != .unspecified, overrideUserInterfaceStyle != style else { return }
        overrideUserInterfaceStyle = style
    }

    /// 讀 textDocumentProxy（return 鍵、選取文字）一律等鍵盤真的出現之後：
    /// iOS 27.0.1 在 viewWillAppear 時 proxy 可能還掛著上一個輸入框已釋放的狀態，
    /// 一讀 returnKeyType 就 SIGSEGV／doesNotRecognizeSelector（10-04、10-05 使用者 17PMX 0.2.7 兩次閃退，
    /// 都在 refreshContext ← viewWillAppear）。
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshContext()
        adoptPendingCommand()
        // 跳去主 app 再回來：鍵盤 process 若一直活著，背景期間的 Darwin 通知會漏掉——
        // 回到畫面就主動讀一次狀態（錄音中→接回錄音外觀；已定稿→交付），不要等下一則通知。
        if activeCommandID != nil { bridgeUpdated() }
        // 新 process 比主 app 寫好狀態還早出現時，接回會落空：短時間內再試幾次。
        if activeCommandID == nil, KeyboardPresence.defaults.string(forKey: Self.pendingIDKey) != nil {
            Task { @MainActor [weak self] in
                for _ in 0..<8 {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard let self, self.view.window != nil, self.activeCommandID == nil else { return }
                    self.adoptPendingCommand()
                }
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        enforceMemoryGuard(reason: "viewDidDisappear")
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        enforceMemoryGuard(reason: "didReceiveMemoryWarning", forcePurge: true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutArc()
        layoutHint()
    }

    override func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
        if consumeOwnMutationCallback() { return }
        finishMarkedTextBeforeHostChange()
    }

    override func selectionWillChange(_ textInput: UITextInput?) {
        super.selectionWillChange(textInput)
        if consumeOwnMutationCallback() { return }
        finishMarkedTextBeforeHostChange()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        if consumeOwnMutationCallback() { return }
        noteKeyboardActivity()
        HostAppResolver.harvest()
        if modePicker?.accessibilityIdentifier == "utuvoPunctuationPicker" { dismissModePicker() }
        // Delegate notifications represent external host changes. Keep host text intact.
        abandonComposition()
        refreshContext()
        rereadEnglishWord()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        if consumeOwnMutationCallback() { return }
        HostAppResolver.harvest()
        if modePicker?.accessibilityIdentifier == "utuvoPunctuationPicker" { dismissModePicker() }
        abandonComposition()
        refreshContext()
        rereadEnglishWord()
    }

    /// 在呼叫文字代理前先記下預期的 delegate 回呼數。同步回呼會立即消耗，若宿主沒有回呼，
    /// 下一個主執行緒迴圈會清掉計數，不會誤吞掉之後真正來自宿主的選取變更。
    /// 這個預算只服務於「要不要重讀宿主 context」，不再參與換欄位判斷。
    private func noteOwnTextMutation(callbacks: Int = 4) {
        noteKeyboardActivity()
        ownMutationCallbacks += callbacks
        guard !ownMutationResetScheduled else { return }
        ownMutationResetScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.ownMutationCallbacks = 0
            self?.ownMutationResetScheduled = false
        }
    }

    private func noteKeyboardActivity() {
        let now = Date()
        guard now.timeIntervalSince(lastKeyboardActivityPost) >= VoiceBridge.keyboardActivityInterval else { return }
        guard VoiceBridge.shouldPostKeyboardActivity(state: VoiceBridge.readState(), lastPosted: lastKeyboardActivityPost, now: now) else { return }
        lastKeyboardActivityPost = now
        VoiceBridge.post(.keyboardActivity)
    }

    /// 回呼是不是我們自己造成的文字變更。是→呼叫端可以略過重讀宿主的昂貴路徑。
    /// 否→照常走外部變更處理。
    /// 注意：這裡**不再**判斷換欄位。換欄位改由 `documentIdentifier` 在定稿時比對（Q3-repair2 ⑤），
    /// 回呼次數猜不出來（整理中連按錄音鍵、同欄位移動游標都會誤判）。
    private func consumeOwnMutationCallback() -> Bool {
        guard ownMutationCallbacks > 0 else { return false }
        ownMutationCallbacks -= 1
        return true
    }

    /// 所有由鍵盤主動做的 proxy 寫入都經過這幾個小包裝，避免漏掉 delegate 抑制標記。
    private func insertText(_ text: String) {
        noteOwnTextMutation()
        textDocumentProxy.insertText(text)
    }

    private func deleteBackward() {
        noteOwnTextMutation()
        textDocumentProxy.deleteBackward()
    }

    private func setMarkedText(_ text: String, selectedRange: NSRange) {
        noteOwnTextMutation()
        textDocumentProxy.setMarkedText(text, selectedRange: selectedRange)
    }

    private func unmarkText() {
        noteOwnTextMutation()
        textDocumentProxy.unmarkText()
    }

    /// 宿主 app 的 return 鍵與選取狀態一變，送出鍵文案與提示跟著變。
    private func refreshContext() {
        setReturnTitle(ReturnKeyLabel.text(for: textDocumentProxy.returnKeyType))
        typingView.returnTitle = ReturnKeyLabel.text(for: textDocumentProxy.returnKeyType)
        typingView.updateAutoCapitalization(contextBefore: textDocumentProxy.documentContextBeforeInput)
        guard !isRecording else { return }
        let preview = KeyboardMode.decide(selectedText: textDocumentProxy.selectedText,
                                          translateTarget: nil, preferred: preferredMode)
        // 「換行被當成送出」的提示留幾秒：宿主清空輸入框會觸發 textDidChange，別馬上蓋掉。
        if hintNoticeUntil.map({ $0 < Date() }) ?? true {
            hintNoticeUntil = nil
            setHint(preview.idleHint, error: false)
        }
        if case .edit = preview {
            micButton.setTint(edit: true)
        } else {
            micButton.setTint(edit: false)
        }
        if micButton.phase != .processing { micButton.phase = .idle }
    }

    // MARK: - Layout

    /// 回答卡的高度約束（建立一次，之後只改 constant——反覆 activate 新的 equal-constant 會互相衝突）。
    private func answerCardHeightAnchor() -> NSLayoutConstraint {
        let constraint = answerCard.heightAnchor.constraint(equalToConstant: 0)
        answerCardHeight = constraint
        return constraint
    }

    private func setupUI() {
        let height = view.heightAnchor.constraint(equalToConstant: geometry.voice)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        heightConstraint = height

        // 頂緣字幕帶
        brandIcon.contentMode = .scaleAspectFit
        brandIcon.layer.cornerRadius = 7
        brandIcon.layer.cornerCurve = .continuous
        brandIcon.clipsToBounds = true
        brandLabel.text = "UTUVO Type"
        brandLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        brandLabel.textColor = .label
        liveDot.backgroundColor = Self.brandBlue
        liveDot.layer.cornerRadius = 2
        liveDot.isHidden = true
        transcriptLabel.font = .systemFont(ofSize: 15, weight: .medium)
        transcriptLabel.textColor = .label
        transcriptLabel.numberOfLines = 1
        transcriptLabel.lineBreakMode = .byTruncatingHead
        // 字幕再長也是它讓位（截頭），不能去擠右上的語言徽章。
        transcriptLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        transcriptLabel.isHidden = true
        settingsGlyph.tintColor = Self.hintColor
        settingsGlyph.contentMode = .scaleAspectFit
        let band = UIStackView(arrangedSubviews: [brandIcon, brandLabel, settingsGlyph, liveDot, transcriptLabel])
        band.axis = .horizontal
        band.spacing = 8
        band.alignment = .center
        band.translatesAutoresizingMaskIntoConstraints = false
        transcriptPill.addSubview(band)
        // 錄音中品牌區換成即時字幕，不接點擊（見 setRecordingAppearance）。
        let settingsTap = UITapGestureRecognizer(target: self, action: #selector(openAppSettings))
        band.addGestureRecognizer(settingsTap)
        band.isUserInteractionEnabled = true
        // 無障礙按鈕只放在齒輪上：整個品牌區當一個元素會把「UTUVO Type」字標從無障礙樹拿掉（VoiceOver 聽不到品牌）。
        settingsGlyph.isAccessibilityElement = true
        settingsGlyph.accessibilityTraits = .button
        settingsGlyph.accessibilityLabel = String(localized: "打開 UTUVO Type 設定")
        settingsGlyph.accessibilityIdentifier = "openAppSettings"
        NSLayoutConstraint.activate([
            brandIcon.widthAnchor.constraint(equalToConstant: 24),
            brandIcon.heightAnchor.constraint(equalToConstant: 24),
            // 頂列擠的時候齒輪不能被壓扁成一個點（11-14 加 ↩ 鍵後 iPhone 實測）。
            settingsGlyph.widthAnchor.constraint(equalToConstant: 18),
            settingsGlyph.heightAnchor.constraint(equalToConstant: 18),
            liveDot.widthAnchor.constraint(equalToConstant: 8),
            liveDot.heightAnchor.constraint(equalToConstant: 8),
            band.leadingAnchor.constraint(equalTo: transcriptPill.leadingAnchor),
            band.trailingAnchor.constraint(lessThanOrEqualTo: transcriptPill.trailingAnchor, constant: -8),
            band.centerYAnchor.constraint(equalTo: transcriptPill.centerYAnchor)
        ])
        transcriptPill.layer.cornerRadius = 9
        transcriptPill.backgroundColor = .clear

        // 提示放在錄音鍵內，獨立保留旁白可讀的狀態文字
        hintLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        hintLabel.textColor = Self.hintColor
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        hintLabel.adjustsFontSizeToFitWidth = true
        hintLabel.minimumScaleFactor = 0.75

        // 錄音鍵
        micButton.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(micLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.cancelsTouchesInView = true
        micButton.addGestureRecognizer(longPress)
        micButton.levelProvider = { [weak self] in self?.levelChannel?.read() }

        // 語言徽章（右上）
        var langConfig = UIButton.Configuration.plain()
        langConfig.titleTextAttributesTransformer = Self.keyFont
        langConfig.baseForegroundColor = .label
        langConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 9, bottom: 0, trailing: 9)
        // 09-29 真機：徽章偶爾被擠窄，「繁中」折成直排兩行、按鈕變高（模擬器重現不出觸發點）。
        // 一律單行、不准被壓縮，寬高下限寫死在約束裡（見 activate 區塊）。
        langConfig.titleLineBreakMode = .byClipping
        languageButton.configuration = langConfig
        languageButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        languageButton.setContentHuggingPriority(.required, for: .horizontal)
        languageButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        languageButton.accessibilityIdentifier = "utuvoLanguageChip"
        languageButton.addAction(UIAction { [weak self] _ in self?.toggleLanguagePicker() }, for: .touchUpInside)
        styleKey(languageButton, toolbar: true)
        updateLanguageButton()

        // 模式鍵／復原鍵／範圍鍵：頂列右邊同一個位置（見 NSLayoutConstraint.activate）。
        for (button, title, identifier) in [(returnChip, String(localized: "手動"), "utuvoKeyboardReturnChip"),
                                            (modeChip, VoiceModeKind.dictate.shortName, "utuvoKeyboardModeChip"),
                                            (undoChip, String(localized: "復原"), "utuvoKeyboardUndo"),
                                            (paragraphChip, String(localized: "這一段"), "utuvoKeyboardScopeParagraph"),
                                            (allChip, String(localized: "全部文字"), "utuvoKeyboardScopeAll"),
                                            (cancelChip, String(localized: "取消"), "utuvoKeyboardCancel")] {
            var config = UIButton.Configuration.plain()
            config.title = title
            config.baseForegroundColor = .label
            config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
            // 頂列按鈕都不能被字幕帶擠成兩行（語言徽章曾折成直排，09-29 真機）。
            config.titleLineBreakMode = .byClipping
            config.titleTextAttributesTransformer = Self.keyFont
            button.configuration = config
            button.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.accessibilityIdentifier = identifier
            styleKey(button, toolbar: true)
        }
        modeChip.accessibilityLabel = String(localized: "語音模式")
        returnChip.accessibilityLabel = String(localized: "開麥克風後回到哪個 App")
        returnChip.addAction(UIAction { [weak self] _ in self?.toggleReturnPicker() }, for: .touchUpInside)
        updateReturnChip()
        undoChip.accessibilityLabel = String(localized: "復原剛剛的改動")
        // 點了展開模式面板（不是點一下循環）：四個模式一次列出、目前的標出來（10-15 使用者：「根本不知道我現在在哪個模式」）。
        // 不用 UIMenu：鍵盤高度只放得下兩項，其餘要捲動才看得到。
        modeChip.addAction(UIAction { [weak self] _ in self?.toggleModePicker() }, for: .touchUpInside)
        updateModeChip()
        undoChip.addTarget(self, action: #selector(undoLastEdit), for: .touchUpInside)
        cancelChip.configuration?.image = UIImage(systemName: "xmark",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
        cancelChip.configuration?.imagePadding = 4
        cancelChip.configuration?.imagePlacement = .leading
        cancelChip.accessibilityLabel = String(localized: "取消這一段，不貼上")
        cancelChip.isHidden = true
        cancelChip.addTarget(self, action: #selector(cancelVoice), for: .touchUpInside)
        paragraphChip.addAction(UIAction { [weak self] _ in self?.chooseEditScope(.paragraph) }, for: .touchUpInside)
        allChip.addAction(UIAction { [weak self] _ in self?.chooseEditScope(.all) }, for: .touchUpInside)

        topBar.axis = .horizontal
        topBar.spacing = 6
        topBar.alignment = .fill
        topBar.translatesAutoresizingMaskIntoConstraints = false
        for v in [returnChip, modeChip, undoChip, paragraphChip, allChip, cancelChip] { topBar.addArrangedSubview(v) }

        answerCard.isHidden = true
        answerCard.translatesAutoresizingMaskIntoConstraints = false
        answerCard.onInsert = { [weak self] in self?.insertAnswer() }
        answerCard.onCopy = { [weak self] in self?.copyAnswer() }
        answerCard.onClose = { [weak self] in self?.hideAnswerCard() }

        // 左側按鍵：切打字版面（跟右側對稱）
        for (button, title, label, mode) in [(englishButton, "EN", String(localized: "英文鍵盤"), ModeSwitchView.Mode.english),
                                             (hantButton, "繁", String(localized: "注音鍵盤"), .zhuyin),
                                             (hansButton, "简", String(localized: "拼音鍵盤"), .pinyin)] {
            configureKey(button, title: title)
            button.accessibilityLabel = label
            button.accessibilityIdentifier = "utuvoSide-\(mode)"
            button.addAction(UIAction { [weak self] _ in
                Haptics.selection()
                self?.setSurface(mode, animated: true)
            }, for: .touchUpInside)
        }

        configureKey(emojiButton, symbol: "face.smiling")
        emojiButton.accessibilityIdentifier = "utuvoVoiceEmoji"
        emojiButton.accessibilityLabel = "Emoji"
        emojiButton.addAction(UIAction { [weak self] _ in self?.showEmojiPicker() }, for: .touchUpInside)

        // 右側兩排：標點、刪除／空白、換行
        configureKey(deleteButton, symbol: "delete.left")
        deleteButton.accessibilityIdentifier = "utuvoVoiceDelete"
        configureKey(punctuationButton, symbol: nil, title: String(localized: "標點"))
        punctuationButton.accessibilityIdentifier = "utuvoPunctuation"
        punctuationButton.accessibilityLabel = String(localized: "標點符號")
        configureKey(spaceButton, symbol: nil, title: String(localized: "空白"))
        spaceButton.accessibilityIdentifier = "utuvoVoiceSpace"
        deleteButton.addTarget(self, action: #selector(backspace), for: .touchUpInside)
        let deleteHold = UILongPressGestureRecognizer(target: self, action: #selector(deleteLongPress(_:)))
        deleteHold.minimumPressDuration = 0.4
        deleteButton.addGestureRecognizer(deleteHold)
        spaceButton.addAction(UIAction { [weak self] _ in self?.insertVoiceKey(" ") }, for: .touchUpInside)
        punctuationButton.addAction(UIAction { [weak self] _ in self?.showPunctuationPicker() }, for: .touchUpInside)

        configureKey(returnButton, title: String(localized: "換行"))
        returnButton.addTarget(self, action: #selector(insertNewline), for: .touchUpInside)
        let returnHold = UILongPressGestureRecognizer(target: self, action: #selector(returnLongPress(_:)))
        returnHold.minimumPressDuration = 0.45
        returnButton.addGestureRecognizer(returnHold)
        returnButton.accessibilityHint = String(localized: "按住：只換行，不送出")

        configureKey(globeButton, symbol: "globe")
        globeButton.accessibilityLabel = String(localized: "下一個鍵盤")
        globeButton.accessibilityIdentifier = Self.globeIdentifier
        globeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        updateGlobeVisibility()

        // 11-18 使用者：iPad 鍵盤佔太大畫面，要一顆按了就收起來的鍵。iPhone 系統鍵盤沒有這顆（往下滑收），不加。
        configureKey(dismissButton, symbol: "keyboard.chevron.compact.down")
        dismissButton.accessibilityLabel = String(localized: "收起鍵盤")
        dismissButton.accessibilityIdentifier = Self.dismissIdentifier
        dismissButton.addTarget(self, action: #selector(dismissKeyboardTapped), for: .touchUpInside)
        dismissButton.isHidden = !Self.isPad

        rebuildArc()

        // 鍵盤透過系統跨行程接收觸控。整片使用同一層極淡的底色，讓花瓣間的透明處也能長按。
        voiceContainer.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.02)
        voiceContainer.accessibilityIdentifier = "utuvoVoiceSurface"
        voiceContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(voiceContainer)
        for v in [transcriptPill, micButton, hintLabel, languageButton, topBar, answerCard, englishButton, hantButton, hansButton,
                  emojiButton, deleteButton, punctuationButton, spaceButton, returnButton, globeButton, dismissButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
            voiceContainer.addSubview(v)
        }
        setupTypingSurface()

        view.addLayoutGuide(voiceGuide)
        let guideFullWidth = voiceGuide.widthAnchor.constraint(equalTo: view.widthAnchor)
        guideFullWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            voiceGuide.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            voiceGuide.topAnchor.constraint(equalTo: view.topAnchor),
            voiceGuide.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            voiceGuide.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor),
            guideFullWidth,
        ])
        voiceGuide.widthAnchor.constraint(lessThanOrEqualToConstant: 1080).isActive = true

        NSLayoutConstraint.activate([
            transcriptPill.leadingAnchor.constraint(equalTo: voiceGuide.leadingAnchor, constant: Self.sideInset),
            voiceContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            voiceContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            voiceContainer.topAnchor.constraint(equalTo: view.topAnchor),
            voiceContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            transcriptPill.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            transcriptPill.heightAnchor.constraint(equalToConstant: 36),

            hintLabel.centerXAnchor.constraint(equalTo: micButton.centerXAnchor),
            hintTop, hintBottom, hintWidth,

            dismissButton.trailingAnchor.constraint(equalTo: voiceGuide.trailingAnchor, constant: -Self.sideInset),
            dismissButton.centerYAnchor.constraint(equalTo: transcriptPill.centerYAnchor),
            languageButton.centerYAnchor.constraint(equalTo: transcriptPill.centerYAnchor),
            languageButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
            languageButton.heightAnchor.constraint(equalToConstant: 34),

            topBar.trailingAnchor.constraint(equalTo: languageButton.leadingAnchor, constant: -6),
            topBar.centerYAnchor.constraint(equalTo: transcriptPill.centerYAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 34),

            answerCard.leadingAnchor.constraint(equalTo: voiceGuide.leadingAnchor, constant: Self.sideInset),
            answerCard.trailingAnchor.constraint(equalTo: voiceGuide.trailingAnchor, constant: -Self.sideInset),
            answerCard.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            answerCardHeightAnchor(),

            dismissButton.widthAnchor.constraint(equalToConstant: 38),
            dismissButton.heightAnchor.constraint(equalToConstant: 34)
        ])
        positionVoiceKeys()
        setHint(KeyboardMode.dictate.idleHint, error: false)
        updateTopBar()
        #if DEBUG
        // 截圖用（模擬器沒麥克風、按住時截不到）：App Group 旗標 utuvo.type.keyboard.debugPose
        //   = "recording" 擺出錄音中＋字幕帶；= "arc" 擺出長按弧形語言點。不會真的錄音。
        if let pose = KeyboardPresence.defaults.string(forKey: "utuvo.type.keyboard.debugPose") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                // 「flow:<秒>」「finishing」等姿態可帶參數：冒號後是定稿延遲（滿載的模擬器每個 UI 動作要好幾秒，3 秒會來不及看「講話中」）。
                let parts = pose.split(separator: ":", maxSplits: 1).map(String.init)
                let delay = parts.count > 1 ? Double(parts[1]) ?? 3.0 : 3.0
                switch parts[0] {
                case "recording":
                    self.micButton.debugSyntheticVoice = true
                    self.setRecordingAppearance(true)
                    let interface = Locale.preferredLanguages.first ?? ""
                    self.showTranscript(interface.hasPrefix("en") ? "Atmos master check tomorrow at three, bring the"
                                        : interface.hasPrefix("zh-Hans") ? "明天下午三点在录音室对 Atmos 母带，记得带"
                                        : "明天下午三點在錄音室對 Atmos 母帶，記得帶")
                    self.setHint(KeyboardMode.dictate.recordingHint, error: false)
                    // 擺拍沒有真的在錄（isRecording 是 false），輸入框一連上提示和品牌字就會被改回待機：再擺一次。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        self.setHint(KeyboardMode.dictate.recordingHint, error: false)
                        self.brandLabel.isHidden = true
                    }
                case "flow":
                    // 走真正的 handle()：兩段即時字幕（不該進輸入框）→ 3 秒後定稿（只進一次）。
                    self.activeCommandID = UUID()
                    self.handle(.partial("記得帶"), recording: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.handle(.partial("記得帶耳機和硬碟"), recording: true) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.handle(.final("記得帶耳機和硬碟", translated: nil), recording: false) }
                case "finishing":
                    // 講完進「整理中…」、主 app 的定稿還沒回來（R1-1：這時再按錄音鍵，上一句要先貼上）。
                    self.activeCommandID = UUID()
                    self.handle(.partial("上一句要留下"), recording: true)
                    self.stopRecognition()
                case "edit":
                    // 走真正的「說出要怎麼改」定稿路徑（OnDeviceAssistant）：模擬器沒麥克風，指示直接給。
                    self.mode = .edit(selection: "今天天氣很好，我們去散步")
                    self.finish(raw: parts.count > 1 ? parts[1] : "改成正式一點")
                case "arc":
                    self.setArcVisible(true)
                    self.highlightPick(2)
                    self.setHint(String(localized: "滑到語言，放開就翻譯；放開在別處取消"), error: false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        self.setHint(String(localized: "滑到語言，放開就翻譯；放開在別處取消"), error: false)
                    }
                default: break
                }
            }
        }
        #endif
    }

    /// 長按翻譯弧上的語言點：照使用者在主 app 選的語言（1–5 個）重建。frame 在 layoutArc() 算。
    private var arcCodes: [String] = []
    /// 弧上「＋語言」展開的鍵盤內語言清單。

    private func rebuildArc() {
        // 最後一格永遠是「＋語言」（工單 ios-C 第 5 點）：鍵盤無法直接開 App 頁面，
        // 所以放開這一格時在鍵盤內顯示語言清單，選完直接用它翻譯並加入快選（上限仍是 5）。
        //
        // 上限的實作位置在 `QuickPickStore.resolve`（`prefix(maxCount)`）與 `QuickPickStore.adding`，
        // 不是在這裡：**語言點恆為 ≤ 5 個**，這裡 append 的是第 6 格但它是功能鍵（＋語言）不是語言點。
        // （review-agy-ios-C finding 2 說弧上會有 6 個語言點——查證不成立：`quickPick` 本身
        // 就已經過 `resolve` 的 5 個上限。真正成立的是同一條 finding 的下一段：`zh-Hant` 寫死。）
        var codes = TranslationTarget.quickPick.map(\.code)
        codes.append(Self.addLanguageArcCode)
        guard codes != arcCodes else { return }
        arcCodes = codes
        pickerDots.forEach { $0.removeFromSuperview() }
        pickerDots.removeAll()
        pickerLabels.removeAll()
        for (index, code) in codes.enumerated() {
            let isAdd = code == Self.addLanguageArcCode
            let dot = UIView()
            dot.layer.cornerRadius = 9
            dot.backgroundColor = Self.keyBackground
            dot.isHidden = true
            dot.tag = index
            let label = UILabel()
            let name = isAdd ? String(localized: "＋語言")
                             : (TranslationTarget.all.first { $0.code == code }?.displayName ?? code)
            // 英文名比格子寬（Traditional Chinese）：折兩行、縮到最寬的一行放得下，不要截成「Tradition…」。
            // 小字的字距比較寬，不能照比例算，要用該字級實際量。
            let lines = ArcLabel.lines(name)
            func font(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .semibold) }
            func fits(_ size: CGFloat) -> Bool {
                lines.allSatisfy { ($0 as NSString).size(withAttributes: [.font: font(size)]).width <= 40 }
            }
            let base: CGFloat = isAdd ? 13 : 11
            let size = stride(from: base, through: 6.5, by: -0.25).first(where: fits) ?? 6.5
            label.text = lines.joined(separator: "\n")
            label.accessibilityLabel = name
            label.numberOfLines = lines.count
            label.font = font(size)
            label.textColor = .label
            label.textAlignment = .center
            dot.accessibilityIdentifier = isAdd ? "translateArcAddLanguage" : "translateArcTarget\(index)"
            dot.addSubview(label)
            label.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: dot.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: dot.centerYAnchor),
                label.widthAnchor.constraint(lessThanOrEqualTo: dot.widthAnchor, constant: -3)
            ])
            pickerDots.append(dot)
            pickerLabels.append(label)
            voiceContainer.addSubview(dot)
        }
        view.setNeedsLayout()
    }

    /// 弧上「＋語言」那一格的假代碼（不是真的語言代碼，不會跟 `TranslationTarget.code` 撞）。
    static let addLanguageArcCode = "__add__"

    /// 固定水平間距，縮短上弧時六個語言點仍可分開，選取放大也不相碰。
    private func layoutArc() {
        let center = splitKeyboard ? (view.bounds.midX - TypingKeyboardLayout.halfGap) / 2 : view.bounds.midX
        for (index, dot) in pickerDots.enumerated() {
            let x = (CGFloat(index) - CGFloat(pickerDots.count - 1) / 2) * 50
            let y = geometry.center - geometry.radius + 42 * pow(x / 125, 2)
            dot.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
            dot.center = CGPoint(x: center + x, y: y)
        }
    }

    private static let keyFont = UIConfigurationTextAttributesTransformer { attributes in
        var result = attributes
        result.font = .systemFont(ofSize: 15, weight: .semibold)
        return result
    }

    private func configureKey(_ button: UIButton, symbol: String? = nil, title: String? = nil) {
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = .label
        config.contentInsets = .zero
        config.titleLineBreakMode = .byClipping
        config.titleTextAttributesTransformer = Self.keyFont
        config.image = symbol.flatMap { UIImage(systemName: $0) }
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        config.title = title
        button.configuration = config
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        styleKey(button)
    }

    private static let keyBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.29, alpha: 1) : .white
    }

    private func styleKey(_ button: UIButton, toolbar: Bool = false) {
        button.configuration?.cornerStyle = .fixed
        button.configuration?.background.cornerRadius = 9
        button.layer.cornerCurve = .continuous
        button.layer.cornerRadius = 9
        button.layer.masksToBounds = true
        button.configurationUpdateHandler = { key in
            if key.isHighlighted {
                key.backgroundColor = .systemFill
            } else {
                key.backgroundColor = toolbar ? .quaternarySystemFill : Self.keyBackground
            }
        }
    }

    private func updateLanguageButton() {
        let current = language
        languageButton.configuration?.title = current.shortLabel
    }

    // 標點和 Emoji 都沿用鍵盤高度，保留回答卡及系統切換列。
    private func symbolGrid(_ id: String) -> (UIVisualEffectView, UIStackView, [UIStackView]) {
        let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        panel.accessibilityIdentifier = id
        panel.clipsToBounds = true
        panel.layer.cornerRadius = 18
        panel.translatesAutoresizingMaskIntoConstraints = false
        let grid = UIStackView()
        grid.axis = .vertical
        grid.distribution = .fillEqually
        grid.spacing = 3
        grid.translatesAutoresizingMaskIntoConstraints = false
        let rows = (0..<3).map { _ in
            let row = UIStackView()
            row.distribution = .fillEqually
            row.spacing = 3
            grid.addArrangedSubview(row)
            return row
        }
        return (panel, grid, rows)
    }

    // 選完保持開啟，可連續輸入。只在打開選單時建立按鍵，換分類沿用同一組。
    private func showEmojiPicker() {
        dismissModePicker()
        Haptics.selection()
        let (panel, grid, rows) = symbolGrid("utuvoEmojiPicker")
        let pages = [
            ("face.smiling", String(localized: "表情"), "😀😂🥹😍🥰😘🤣😊😎🥳😅😭😡🤔"),
            ("hand.thumbsup", String(localized: "手勢"), "👍👏🙏🫶👌🤝💪✌️👋🙌🤞👊🤟👎"),
            ("heart", String(localized: "愛心"), "❤️🧡💛💚💙💜🩷🩵🤍🖤💕💖💔❤️‍🔥"),
            ("pawprint", String(localized: "動物與自然"), "🐶🐱🐰🐻🐼🐣🦊🌸🌹🌻🍀🌈☀️🌙"),
            ("gift", String(localized: "慶祝與物品"), "🎉🎂🎁🥂🍻☕️🍰🔥✨⭐️💯✅🎵🎤")
        ]
        let glyphs = (0..<14).map { i in
            let key = UIButton(type: .custom)
            key.accessibilityIdentifier = "utuvoEmoji-\(i)"
            key.titleLabel?.font = .systemFont(ofSize: 26)
            key.layer.cornerRadius = 9
            key.backgroundColor = Self.keyBackground
            key.clipsToBounds = true
            key.setTitleColor(.label, for: .normal)
            key.setTitleColor(.secondaryLabel, for: .highlighted)
            key.addAction(UIAction { [weak self, weak key] _ in
                guard let emoji = key?.currentTitle else { return }
                self?.insertVoiceKey(emoji)
            }, for: .touchUpInside)
            rows[i / 7].addArrangedSubview(key)
            return key
        }
        let controls = rows[2]
        func control(_ id: String, _ symbol: String, _ label: String) -> UIButton {
            let key = UIButton(type: .system)
            key.setImage(UIImage(systemName: symbol), for: .normal)
            key.accessibilityIdentifier = id
            key.accessibilityLabel = label
            key.tintColor = .label
            key.layer.cornerRadius = 9
            key.backgroundColor = .secondarySystemFill
            controls.addArrangedSubview(key)
            return key
        }
        func select(_ page: Int, in bar: UIStackView) {
            for (key, glyph) in zip(glyphs, pages[page].2) {
                key.setTitle(String(glyph), for: .normal)
            }
            for (i, tab) in bar.arrangedSubviews.prefix(pages.count).enumerated() {
                tab.backgroundColor = i == page ? Self.brandBlue : .secondarySystemFill
                tab.tintColor = i == page ? .white : .label
                if i == page { tab.accessibilityTraits.insert(.selected) }
                else { tab.accessibilityTraits.remove(.selected) }
            }
        }
        for (i, page) in pages.enumerated() {
            let tab = control("utuvoEmojiPage-\(i)", page.0, page.1)
            tab.addAction(UIAction { [weak controls] _ in
                guard let controls else { return }
                select(i, in: controls)
            }, for: .touchUpInside)
        }
        let delete = control("utuvoEmojiDelete", "delete.left", String(localized: "刪除"))
        delete.addTarget(self, action: #selector(backspace), for: .touchUpInside)
        let close = control("utuvoCloseEmoji", "xmark", String(localized: "關閉"))
        close.addAction(UIAction { [weak self] _ in self?.dismissModePicker() }, for: .touchUpInside)
        select(0, in: controls)
        presentPicker(panel, stack: grid, fullHeight: true)
    }

    private func showPunctuationPicker() {
        dismissModePicker()
        Haptics.selection()
        let (panel, grid, rows) = symbolGrid("utuvoPunctuationPicker")
        func key(_ id: String, _ title: String, row: Int, control: Bool = true) -> UIButton {
            let button = UIButton(type: .custom)
            button.accessibilityIdentifier = id
            button.setTitle(title, for: .normal)
            button.setTitleColor(.label, for: .normal)
            button.setTitleColor(.tertiaryLabel, for: .disabled)
            button.setTitleColor(.secondaryLabel, for: .highlighted)
            button.titleLabel?.font = .systemFont(ofSize: control ? 14 : 22, weight: .medium)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.backgroundColor = control ? .secondarySystemFill : Self.keyBackground
            button.layer.cornerRadius = 10
            rows[row].addArrangedSubview(button)
            return button
        }

        let wide = ["，", "。", "、", "？", "！", "：", "；", "「", "」", "（", "）", "…", "—", "～", "@"]
        let narrow = [",", ".", "?", "!", ":", ";", "'", "\"", "(", ")", "-", "/", "_", "#", "@"]
        let previous = textDocumentProxy.documentContextBeforeInput?.last
        let replace = key("utuvoReplaceMark", String(localized: "替換"), row: 2)
        replace.isEnabled = previous?.isPunctuation == true && textDocumentProxy.selectedText?.isEmpty != false
        replace.addAction(UIAction { [weak replace] _ in
            guard let replace else { return }
            replace.isSelected.toggle()
            replace.backgroundColor = replace.isSelected ? Self.brandBlue : .secondarySystemFill
            replace.setTitleColor(.white, for: .selected)
            Haptics.selection()
        }, for: .touchUpInside)

        let page = key("utuvoMarkPage", "", row: 2)
        let close = key("utuvoCloseMarks", "", row: 2)
        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.tintColor = .label
        close.accessibilityLabel = String(localized: "關閉")
        close.addAction(UIAction { [weak self] _ in self?.dismissModePicker() }, for: .touchUpInside)
        let marks = wide.indices.map { index in
            let button = key("utuvoMark-\(index)", "", row: index / 6, control: false)
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let mark = button?.currentTitle else { return }
                self.dismissModePicker()
                if replace.isSelected {
                    // 游標或選取範圍變動後，不能依照開啟時的狀態刪字。
                    guard let previous, self.textDocumentProxy.selectedText?.isEmpty != false,
                          self.textDocumentProxy.documentContextBeforeInput?.last == previous else { return }
                    self.releaseOwnership()
                    self.deleteBackward()
                }
                self.insertVoiceKey(mark)
            }, for: .touchUpInside)
            return button
        }
        func display(_ halfWidth: Bool, on page: UIButton) {
            for (button, mark) in zip(marks, halfWidth ? narrow : wide) {
                button.setTitle(mark, for: .normal)
            }
            page.setTitle(halfWidth ? String(localized: "全形") : String(localized: "半形"), for: .normal)
        }
        var halfWidth = language == .englishUS || language == .korean
        display(halfWidth, on: page)
        page.addAction(UIAction { [weak page] _ in
            guard let page else { return }
            halfWidth.toggle()
            display(halfWidth, on: page)
        }, for: .touchUpInside)
        presentPicker(panel, stack: grid, fullHeight: true)
    }

    // UIMenu 的五個語言原本會超出 extension 邊界。用兩列，狹窄的鍵盤也不用捲。
    private func toggleLanguagePicker() {
        let wasOpen = modePicker?.accessibilityIdentifier == "utuvoLanguagePicker"
        dismissModePicker()
        guard !wasOpen else { return }
        let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        panel.accessibilityIdentifier = "utuvoLanguagePicker"
        panel.clipsToBounds = true
        panel.layer.cornerRadius = 18
        panel.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .vertical
        stack.distribution = .fillEqually
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        var row = UIStackView()
        for (i, lang) in DictationLanguage.allCases.enumerated() {
            if i % 3 == 0 {
                row = UIStackView()
                row.distribution = .fillEqually
                row.spacing = 4
                stack.addArrangedSubview(row)
            }
            let selected = lang == language
            var config = UIButton.Configuration.plain()
            config.title = lang.localizedName(zh: true)
            config.baseForegroundColor = .label
            config.background.backgroundColor = selected ? Self.brandBlue.withAlphaComponent(0.14) : UIColor.label.withAlphaComponent(0.05)
            config.background.cornerRadius = 12
            config.contentInsets = .init(top: 0, leading: 3, bottom: 0, trailing: 3)
            if selected { config.image = UIImage(systemName: "checkmark") }
            let button = UIButton(configuration: config)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.7
            button.titleLabel?.numberOfLines = 1
            button.accessibilityIdentifier = "utuvoLanguage-\(lang.rawValue)"
            if selected { button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if lang != self.language { UIFeedback.tap() }
                self.language = lang
                self.updateLanguageButton()
                self.dismissModePicker()
            }, for: .touchUpInside)
            row.addArrangedSubview(button)
        }
        presentPicker(panel, stack: stack)
    }

    // MARK: - 打字模式

    private func setupTypingSurface() {
        // 打字區保留相同的錄音鍵與版面鍵樣式。
        var voiceConfig = UIButton.Configuration.plain()
        voiceConfig.image = UIImage(systemName: "mic.fill")
        voiceConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        voiceConfig.imagePadding = 4
        voiceConfig.title = String(localized: "語音")
        voiceConfig.baseForegroundColor = .label
        voiceConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 12)
        voiceConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 14, weight: .semibold)
            return a
        }
        voiceKey.configuration = voiceConfig
        styleKey(voiceKey)
        voiceKey.accessibilityLabel = String(localized: "語音")
        voiceKey.addAction(UIAction { [weak self] _ in
            Haptics.selection()
            self?.setSurface(.voice, animated: true)
        }, for: .touchUpInside)
        configureKey(layoutKey, symbol: nil, title: "EN")
        layoutKey.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 15, weight: .semibold)
            return a
        }
        layoutKey.accessibilityLabel = String(localized: "切換鍵盤版面")
        layoutKey.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Haptics.selection()
            guard let current = Self.typingKind(self.surface) else { return }
            let next = TypingSurfaces.nextTyping(after: current, enabled: self.enabledTyping)
            guard next != current else { return }
            self.setSurface(Self.surfaceMode(next), animated: true)
        }, for: .touchUpInside)

        voiceKey.translatesAutoresizingMaskIntoConstraints = false
        layoutKey.translatesAutoresizingMaskIntoConstraints = false
        candidateBar.translatesAutoresizingMaskIntoConstraints = false
        typingView.translatesAutoresizingMaskIntoConstraints = false
        typingView.delegate = self
        typingView.isHidden = true
        candidateBar.isHidden = true
        view.addSubview(typingView)
        candidatePanel.translatesAutoresizingMaskIntoConstraints = false
        candidatePanel.isHidden = true
        view.addSubview(candidatePanel)
        view.addSubview(candidateBar)
        view.addSubview(voiceKey)
        view.addSubview(layoutKey)
        voiceKey.isHidden = true
        layoutKey.isHidden = true
        NSLayoutConstraint.activate([
            voiceKey.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            voiceKey.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            voiceKey.heightAnchor.constraint(equalToConstant: 34),
            layoutKey.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            layoutKey.centerYAnchor.constraint(equalTo: voiceKey.centerYAnchor),
            layoutKey.widthAnchor.constraint(equalToConstant: 44),
            layoutKey.heightAnchor.constraint(equalToConstant: 34),
            candidateBar.leadingAnchor.constraint(equalTo: voiceKey.trailingAnchor, constant: 6),
            candidateBar.centerYAnchor.constraint(equalTo: voiceKey.centerYAnchor),
            candidateBar.heightAnchor.constraint(equalToConstant: 40),
            typingView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            typingView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            typingView.topAnchor.constraint(equalTo: voiceKey.bottomAnchor, constant: 6),
            typingView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -2),
            candidatePanel.leadingAnchor.constraint(equalTo: typingView.leadingAnchor),
            candidatePanel.topAnchor.constraint(equalTo: typingView.topAnchor),
            candidatePanel.bottomAnchor.constraint(equalTo: typingView.bottomAnchor),
        ])
        candidateBar.onPick = { [weak self] index in self?.candidateTapped(index) }
        candidateBar.onExpand = { [weak self] in self?.toggleCandidatePanel() }
        candidatePanel.onPick = { [weak self] index in self?.pickCandidate(index) }
        // 左右滑切換（語音 → EN → 繁 → 語音）；錄音鍵上不接，免得跟長按翻譯的拖曳打架。
        // 用 pan 自己判斷：UISwipe 從按鍵上起手時不穩（按鍵自己也在追蹤觸控）。
        // 掛在語音區、打字區自己身上（掛在鍵盤根 view 上實測收不到）。
        for surfaceView in [voiceContainer, typingView] as [UIView] {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.cancelsTouchesInView = false
            pan.delegate = self
            surfaceView.addGestureRecognizer(pan)
        }
    }

    private var surface: ModeSwitchView.Mode = .voice

    private func setSurface(_ mode: ModeSwitchView.Mode, animated: Bool) {
        // 模式面板掛在 view 上：換到打字面時不收，會蓋住鍵、模式鈕又被藏起來關不掉（ccm3f 審查 10-15 ③）。
        dismissModePicker()
        // 換模式前把還在選字的中文送出（不丟使用者打的字）。
        if let existingIME = activeLoadedIME, !existingIME.isEmpty { commitComposition() }
        hideCandidatePanel()
        clearSuggestions()
        englishWord = ""
        // 切到 EN／語音時：ime 已經 nil，我們也沒有 mark 要保留——顯式收掉（setMarkedText("", 0) +
        // unmark 才會清掉 ghost，純 unmark 會留字）。如果沒 owned mark 這條是 no-op。
        if mode == .voice || mode == .english { clearOwnedMarkedText() }
        surface = mode
        let hantPinyin = KeyboardPresence.hantUsesPinyin
        let voice = mode == .voice
        voiceContainer.isHidden = !voice
        typingView.isHidden = voice
        voiceKey.isHidden = voice
        layoutKey.isHidden = voice
        layoutKey.configuration?.title = mode == .zhuyin ? "繁" : (mode == .pinyin ? "简" : "EN")
        // 英文也有建議列（補完／拼字建議），放在同一個位置。
        candidateBar.isHidden = (mode != .zhuyin && mode != .pinyin && mode != .english)
        var contextBefore: String?
        if !voice {
            typingView.layout = mode == .zhuyin ? (hantPinyin ? .pinyinHant : .zhuyin) : (mode == .pinyin ? .pinyin : .english)
            contextBefore = textDocumentProxy.documentContextBeforeInput
            typingView.updateAutoCapitalization(contextBefore: contextBefore)
        }
        typingView.setRowsActive(!voice)
        if mode != .english { englishSuggester.releaseResources() }
        updateHeight()
        refreshCandidates()
        if mode == .english {
            englishWord = EnglishSuggestions.currentWord(before: contextBefore)
            scheduleEnglishSuggestions()
        }
        enforceMemoryGuard(reason: "surfaceSwitch")
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .ended, !isRecording else { return }
        let t = gesture.translation(in: view)
        // 水平、夠長：才算切換（打字時手指小幅移動不算）。
        guard abs(t.x) > 70, abs(t.x) > abs(t.y) * 2 else { return }
        let next = Self.surfaceMode(TypingSurfaces.next(after: Self.typingKind(surface), enabled: enabledTyping,
                                                        step: t.x < 0 ? 1 : -1))
        guard next != surface else { return }   // 全部關掉＝只剩語音：滑了不做事
        Haptics.selection()
        setSurface(next, animated: true)
    }

    private static func typingKind(_ mode: ModeSwitchView.Mode) -> TypingSurfaces.Kind? {
        switch mode {
        case .voice: return nil
        case .english: return .english
        case .zhuyin: return .hant
        case .pinyin: return .hans
        }
    }

    private static func surfaceMode(_ kind: TypingSurfaces.Kind?) -> ModeSwitchView.Mode {
        switch kind {
        case nil: return .voice
        case .english?: return .english
        case .hant?: return .zhuyin
        case .hans?: return .pinyin
        }
    }

    /// 讀設定頁的「打字鍵盤」：語音面左側只畫啟用的、照順序重新置中；目前那個被關掉就回語音。
    private func applyTypingSurfaces() {
        enabledTyping = TypingSurfaces.enabled()
        englishButton.isHidden = !enabledTyping.contains(.english)
        hantButton.isHidden = !enabledTyping.contains(.hant)
        hansButton.isHidden = !enabledTyping.contains(.hans)
        positionVoiceKeys()
        if let kind = Self.typingKind(surface), !enabledTyping.contains(kind), !isRecording {
            setSurface(.voice, animated: false)
        }
    }

    private func refreshCandidates() {
        // 候選列＋宿主 mark 一起算：每次 preedit 變動只讀一次 `ime.preedit` 一次 `ime.candidates`，
        // 不要再分開呼叫（lock + 字串解碼會跟著重複）。保留舊名方便其他 view 端那邊測試。
        renderComposition()
    }

    /// 中文組字時宿主端的 marked text：我們上一次送進去的 preedit 字串，nil＝目前沒有 mark。
    /// 不靠它直接刪宿主 selection——只在「我們曾經擁有 mark 且要把 mark 清成空」時用 setMarkedText("", 0)
    /// + unmark，因為 `unmarkText` 只清狀態、不刪字（Apple UITextDocumentProxy）——只呼叫 unmark 會把
    /// 半段 ghost 文字留在文件（單字母拼音打完馬上 backspace、退到空 preedit 的場景就會觸發）。
    /// 任何宿主自己改了文字／游標（textDidChange／selectionDidChange）都把這個清成 nil：代表 mark 已經
    /// 不在我們手上了，下一次 sync 不會自作主張刪掉游標選取的文字。
    private var ownedMarkedText: String?

    private func finishMarkedTextBeforeHostChange() {
        guard ownedMarkedText != nil else { return }
        // Commit the visible mark while its field is still active, before focus/selection moves.
        textDocumentProxy.unmarkText()
        abandonComposition()
    }

    private func abandonComposition() {
        hideCandidatePanel()
        ownedMarkedText = nil
        activeLoadedIME?.reset()
        suggestions = .none
        candidateBar.show(preedit: "", candidates: [])
    }

    @discardableResult
    private func releaseInactiveIMEs(keeping active: ImeSession.Kind?) -> Bool {
        var released = false
        if active != .zhuyin, let session = zhuyinSession {
            session.reset()
            zhuyinSession = nil
            released = true
        }
        if active != .pinyin, let session = pinyinSession {
            session.reset()
            pinyinSession = nil
            released = true
        }
        if active != .pinyinHant, let session = pinyinHantSession {
            session.reset()
            pinyinHantSession = nil
            released = true
        }
        return released
    }

    private var memoryLog = KeyboardMemoryGuard.EventLimiter()

    private func enforceMemoryGuard(reason: String, forcePurge: Bool = false) {
        let evaluation = KeyboardMemoryGuard.evaluate()
        var activeKind: ImeSession.Kind? = switch surface {
        case .zhuyin: KeyboardPresence.hantUsesPinyin ? .pinyinHant : .zhuyin
        case .pinyin: .pinyin
        case .voice, .english: nil
        }
        // Never discard an active composition or live candidates.
        if forcePurge, activeLoadedIME?.isEmpty != false, candidatePanel.isHidden {
            activeKind = nil
        }

        let releasedIME = (surface == .voice || forcePurge || evaluation.shouldReleaseInactiveIME)
            ? releaseInactiveIMEs(keeping: activeKind)
            : false

        var purgedCaches = false
        if forcePurge || evaluation.shouldPurgeCaches {
            englishSuggester.releaseResources()
            candidatePanel.discardHiddenButtons()
            if forcePurge || reason == "viewDidDisappear" {
                TraditionalFixer.shared.releaseCachedTables()
            }
            VocabularyPacks.clearLoadedTermsCache()
            if !candidatePanel.isHidden, activeLoadedIME?.isEmpty != false {
                hideCandidatePanel()
                clearSuggestions()
            }
            purgedCaches = true
        }

        if (forcePurge || evaluation.snapshot.level != .normal),
           memoryLog.shouldRecord(reason: reason, now: ProcessInfo.processInfo.systemUptime) {
            KeyboardMemoryGuard.recordPressureEvent(
                reason: reason,
                snapshot: evaluation.snapshot,
                releasedInactiveIME: releasedIME,
                purgedCaches: purgedCaches
            )
        }
    }

    /// 同時更新候選列與宿主輸入框的 mark。**只在 typing(compose:)／undo compose／zhuyin space 收尾
    /// 等「組字狀態真的變了」的入口呼叫**——其他地方用 clearOwnedMarkedText() 把 mark 收掉就好。
    private func renderComposition() {
        // 組字一變（打字、選字、刪字）整頁候選就過期了：收起來，候選列回到一般的前 20 個。
        hideCandidatePanel()
        guard let ime else {
            suggestions = .none
            candidateBar.show(preedit: "", candidates: [])
            clearOwnedMarkedText()
            return
        }
        // 一次抓 preedit 與 candidates，避免重複鎖 + 字串解碼（IME 引擎每個 getter 都會上 NSLock）。
        let preedit = ime.preedit
        let candidates = ime.candidates
        // 先把文字送到宿主，候選列是輔助 UI；這樣按鍵後輸入框不會等候選列 layout 才更新。
        syncOwnedMarkedText(to: preedit)
        if !ime.isEmpty { suggestions = .none }
        // 第 0 格＝整串送出會得到的字（注音簡拼時輸入框顯示 ㄋㄏ、第 0 格顯示 你好）。
        candidateBar.show(preedit: ime.isEmpty ? "" : ime.conversion, candidates: candidates)
    }

    /// 把宿主端 mark 對齊到 `preedit`：空字串且我們有 mark 時，先 setMarkedText("", range 0) 把現有
    /// mark 換成空字、再 unmark（unmark 不刪字）；非空或內容相同就略過（節省 IPC）。
    private func syncOwnedMarkedText(to preedit: String) {
        if preedit.isEmpty {
            guard ownedMarkedText != nil else { return }
            setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            unmarkText()
            ownedMarkedText = nil
        } else if preedit != ownedMarkedText {
            setMarkedText(preedit, selectedRange: NSRange(location: preedit.utf16.count, length: 0))
            ownedMarkedText = preedit
        }
    }

    /// 把我們的 mark 從宿主清乾淨（在 commit／insertText 換掉 mark／切到 EN 語音 等場景用）。
    /// 沒擁有 mark 就是 no-op；絕對不要碰 selection 或宿主自己選取的文字。
    private func clearOwnedMarkedText() {
        guard ownedMarkedText != nil else { return }
        setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        unmarkText()
        ownedMarkedText = nil
    }

    private func pickCandidate(_ index: Int) {
        guard let ime else { return }
        releaseOwnership()
        let text = index < 0 ? ime.commitAll() : ime.select(at: index)
        if !text.isEmpty {
            insertText(text)
            learnTyped(text)
        }
        // 選字後 ime 可能還剩半段（例 pinyin 吃掉「ni」、剩「hao」），renderComposition 會把宿主端 mark 更新。
        renderComposition()
        // 整串選完：接著給聯想詞（你好 → 嗎）。
        if ime.isEmpty, !text.isEmpty { showAssociations(after: text) }
    }

    /// 候選列右端「⌄／⌃」：展開或收起整頁候選字。
    private func toggleCandidatePanel() {
        guard candidatePanel.isHidden else { hideCandidatePanel(); return }
        guard let ime, !ime.isEmpty else { return }
        let all = ime.allCandidates()
        guard !all.isEmpty else { return }
        // 候選列也換成同一份清單的前段，兩邊的索引才會對到同一個候選。
        candidateBar.show(preedit: ime.conversion, candidates: all)
        candidatePanel.show(all)
        candidatePanel.isHidden = false
        candidateBar.setExpanded(true)
    }

    private func hideCandidatePanel() {
        guard !candidatePanel.isHidden else { return }
        candidatePanel.isHidden = true
        candidateBar.setExpanded(false)
    }

    private func candidateTapped(_ index: Int) {
        switch suggestions {
        case .association(let context, let items) where items.indices.contains(index):
            pickAssociation(items[index], context: context)
        case .english(let items) where items.indices.contains(index):
            pickEnglishSuggestion(items[index])
        default:
            pickCandidate(index)
        }
    }

    // MARK: - 聯想詞與英文建議

    private func showAssociations(after text: String) {
        guard let ime, ime.isEmpty else { return }
        let items = ime.associations(after: text)
        suggestions = items.isEmpty ? .none : .association(context: text, items: items)
        candidateBar.show(suggestions: items)
    }

    private func pickAssociation(_ text: String, context: String) {
        releaseOwnership()
        insertText(text)
        learnTyped(text)
        showAssociations(after: context + text)
    }

    private func clearSuggestions() {
        if case .none = suggestions { return }
        suggestions = .none
        candidateBar.show(suggestions: [])
    }

    /// 宿主那邊的文字或游標變了（不是我們插的）：英文模式重讀游標前的字。
    private func rereadEnglishWord() {
        guard surface == .english else { return }
        englishWord = EnglishSuggestions.currentWord(before: textDocumentProxy.documentContextBeforeInput)
        scheduleEnglishSuggestions()
    }

    /// 英文插了字之後更新目前的字：字母（與字中撇號）累加，其他字元（空白、標點、數字）結束這個字。
    private func noteEnglishInserted(_ text: String) {
        guard surface == .english else { return }
        if text.count == 1, let c = text.first, EnglishSuggestions.isWordCharacter(c) {
            englishWord.append(c)
        } else {
            englishWord = ""
        }
        scheduleEnglishSuggestions()
    }

    /// 建議列在字插進宿主之後才算（下一輪主執行緒），查字典不拖慢按鍵本身；連打時只算最後一次。
    private func scheduleEnglishSuggestions() {
        guard !englishRefreshScheduled else { return }
        englishRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.englishRefreshScheduled = false
            guard self.surface == .english else { return }
            let word = EnglishSuggestions.currentWord(before: self.englishWord)
            let items = word.isEmpty ? [] : self.englishSuggester.suggestions(for: word)
            self.suggestions = items.isEmpty ? .none : .english(items: items)
            self.candidateBar.show(suggestions: items)
        }
    }

    /// 點英文建議：把游標前正在打的字換成建議、後面補一個空白（跟系統鍵盤一樣）。
    /// 以宿主當下的游標前文字為準重算要換掉的字，不靠累加的 englishWord（避免跟宿主不同步時刪錯字）。
    private func pickEnglishSuggestion(_ suggestion: String) {
        let word = EnglishSuggestions.currentWord(before: textDocumentProxy.documentContextBeforeInput)
        clearSuggestions()
        englishWord = ""
        guard !word.isEmpty else { return }
        releaseOwnership()
        for _ in word { deleteBackward() }
        let inserted = suggestion + " "
        insertText(inserted)
        typingView.updateAutoCapitalization(afterInserting: inserted)
    }

    @discardableResult
    private func commitComposition() -> String {
        guard let ime else { return "" }
        let text = ime.commitAll()
        if !text.isEmpty {
            releaseOwnership()
            insertText(text)
            learnTyped(text)
        }
        // insertText 已經把 mark 換成實字；顯式收掉 ownership 旗標，避免下次 sync 又把 preedit 寫回去。
        ownedMarkedText = nil
        renderComposition()
        return text
    }

    // MARK: - Simple keys

    /// 使用者自己動了文字，本鍵盤就不再擁有那段逐字稿——放棄增量替換，避免刪到使用者的字。
    private func releaseOwnership() { insertedText = "" }

    @objc private func insertNewline() {
        releaseOwnership()
        insertGuardedNewline()
    }

    /// 按住「換行」＝只換行（U+2028），不會被把換行當送出的宿主送出去。見 NewlineGuard。
    @objc private func returnLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        Haptics.selection()
        releaseOwnership()
        insertText(NewlineGuard.softLineBreak)
    }

    /// 點一下「換行」：跟 Apple 鍵盤一樣送 "\n"。送完看同一個輸入框是不是整個被清空了——
    /// 是的話宿主把換行當成送出（iPad 桌面模式的 Muse），提示按住「換行」才只換行。
    private func insertGuardedNewline() {
        let watch = NewlineGuard.watchesReturn(textDocumentProxy.returnKeyType)
        let before = textDocumentProxy.documentContextBeforeInput
        let document = safeDocumentIdentifier
        insertText("\n")
        guard watch else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            let proxy = self.textDocumentProxy
            guard NewlineGuard.hostSentOnNewline(before: before,
                                                 nowBefore: proxy.documentContextBeforeInput,
                                                 nowAfter: proxy.documentContextAfterInput,
                                                 sameDocument: self.safeDocumentIdentifier == document) else { return }
            self.hintNoticeUntil = Date().addingTimeInterval(6)
            self.setHint(String(localized: "這個 App 把「換行」當成送出。要換行請按住「換行」"), error: false)
            self.typingView.showNotice(String(localized: "要換行請按住「換行」"))
        }
    }

    private func insertVoiceKey(_ text: String) {
        KeyFeedback.down(.special, hasFullAccess: hasFullAccess)
        releaseOwnership()
        insertText(text)
    }

    @objc private func backspace() {
        releaseOwnership()
        learner.willDelete(textDocumentProxy.documentContextBeforeInput?.last)
        deleteBackward()
    }

    /// UILexicon 的回呼由系統在背景 XPC 佇列呼叫：closure 必須在 nonisolated 函式裡建立，
    /// 寫在 viewDidLoad 裡會繼承 MainActor，Swift 6 執行期一檢查就 SIGTRAP、整個鍵盤閃退（2026-09-19 真機）。
    nonisolated private static func lexiconHandler() -> (UILexicon) -> Void {
        { lexicon in
            // 詞條屬性是 MainActor 的：回到主執行緒再讀。
            nonisolated(unsafe) let box = lexicon
            DispatchQueue.main.async {
                MainActor.assumeIsolated { LearnedVocabulary.storeLexicon(box.entries.map { $0.documentText }) }
            }
        }
    }

    /// 打回的字剛好修掉一個語音同音錯字 → 記進個人字典，提示一下讓使用者知道（設定頁可以刪）。
    /// 剛剛刪掉的字（滑動取消時要補回去）。
    private var lastDeleted: String?

    /// 空白鍵專屬的「按下做了什麼→滑開要怎麼還原」暫存。
    /// 中文組字送出：可能插了 N 個字進文件、要還原 ime；
    /// 英文空白／注音一聲收尾：只插 1 個空白或根本沒動文件，但要還原 ime／算大小寫。
    /// 用 snapshot + insertedText 兩個欄位剛好覆蓋這幾條路徑；下一次按空白就會覆蓋舊值。
    private struct SpaceUndo {
        let snapshot: ImeSession.Snapshot?
        let insertedText: String
    }
    private var pendingSpaceUndo: SpaceUndo?

    private func learnTyped(_ text: String) {
        // 使用者可以把「從我的修正自動學習」整個關掉（設定 → 個人字典）：
        // 關掉之後不再自動把錯字學進字典，已經學進去的詞仍在（可以逐詞刪）。
        guard AutoLearnSettings.isEnabled else { return }
        guard let pair = learner.didType(text) else { return }
        // 使用者刪掉過的自動詞不要馬上又被學回來（已忽略清單）。
        guard LearnedVocabulary.shouldLearn(wrong: pair.wrong, right: pair.right) else { return }
        guard DictionaryStore.shared.learnTerm(source: pair.wrong, output: pair.right) else { return }
        LearnedVocabulary.markAutoLearned(pair.wrong)
        setHint(String(localized: "已記住：\(pair.wrong) → \(pair.right)"), error: false)
    }

    @objc private func deleteLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            deleteRepeat = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.backspace() }
            }
        case .ended, .cancelled, .failed:
            deleteRepeat?.invalidate()
            deleteRepeat = nil
        default: break
        }
    }

    // MARK: - Mic

    @objc private func micTapped() {
        if isRecording {
            Haptics.stop()
            stopRecognition()
        } else {
            Haptics.start()
            pendingTranslateTarget = nil
            // R1-1／R2-2：整理中再按錄音鍵，先把上一段已拿到的辨識結果定稿貼上，
            // 否則主 app 重辨識回來時 commandID 已被換成新的，上一句整句不見。
            // R3-4（luna-review 2026-09-25）：合併 shouldFlushPendingBeforeStart 與
            // pendingTranscript 為單一純函式 flushText，順帶把「最後的 local partial」優先用
            // 主 app shared state 撐場的邏輯也集中測。翻譯／編輯模式沒有「整理中」階段，不動。
            let shared = VoiceBridge.readState()
            if activeCommandID != nil, shared?.commandID == activeCommandID, shared?.phase == .finishing {
                setHint(String(localized: "正在整理，完成後可繼續說話"), error: false)
                return
            }
            if let text = KeyboardMode.flushText(isDictating: mode == .dictate,
                                                 isRecording: isRecording,
                                                 pendingID: activeCommandID,
                                                 local: lastRawTranscript,
                                                 sharedCommandID: shared?.commandID,
                                                 sharedPartial: shared?.partial ?? "",
                                                 sharedFinal: shared?.final) {
                let pending = activeCommandID
                let snapshot = commandFieldSnapshot
                commandFieldSnapshot = nil
                clearPending()
                finish(raw: text, commandID: pending, fieldSnapshot: snapshot)
            }
            // Speak to edit 且沒有選取文字：先讓他選「這一段／全部文字」，不要直接開錄音。
            if preferredMode == .speakToEdit, isPickingScope {
                setHint(String(localized: "先選範圍：這一段或全部文字"), error: false)
                updateTopBar()
                return
            }
            Task { await startRecognition() }
        }
    }

    private var translationOrigin = CGPoint.zero

    /// 長按＝翻譯：按住出現弧形語言點，滑到語言放開就開始錄；放開在弧以外取消。
    @objc private func micLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard !isRecording else { return }
        let point = gesture.location(in: view)
        switch gesture.state {
        case .began:
            translationOrigin = point
            updateTopBar()
            let sourceRaw = language.rawValue
            Task { @MainActor in
                for target in TranslationTarget.quickPick { await FastTranslator.shared.prewarm(sourceRaw: sourceRaw, targetCode: target.code) }
            }
            setArcVisible(true)
            // 按住就放開不再預設翻成中間那個語言（Typeless：要明確滑進翻譯區；誤觸長按＝什麼都不做）。
            highlightPick(nil)
            setHint(String(localized: "滑到語言，放開就翻譯；放開在別處取消"), error: false)
        case .changed:
            highlightPick(nearest(to: point))
        case .ended:
            setArcVisible(false)
            updateTopBar()
            if let index = highlightedPick {
                Haptics.start()
                let code = arcCodes.indices.contains(index) ? arcCodes[index] : nil
                if code == Self.addLanguageArcCode {
                    // 放開在「＋語言」：不清掉 pendingTranslateTarget，直接在鍵盤內開語言清單。
                    presentLanguageChooser()
                } else {
                    pendingTranslateTarget = code.flatMap { c in TranslationTarget.all.first { $0.code == c } }
                    Task { await startRecognition() }
                }
            } else if micButton.frame.contains(point) {
                // 按住沒滑就放開：多半是想聽寫卻按太久（Typeless 的「Don't hold. Tap 🎤」）。
                setHint(String(localized: "聽寫點一下就好；翻譯才要按住滑到語言"), error: false)
            } else {
                setHint(KeyboardMode.dictate.idleHint, error: false)
            }
            highlightPick(nil)
        case .cancelled, .failed:
            setArcVisible(false)
            updateTopBar()
            highlightPick(nil)
            setHint(KeyboardMode.dictate.idleHint, error: false)
        default: break
        }
    }

    private func setArcVisible(_ visible: Bool) {
        micButton.showTranslation = visible
        view.setNeedsLayout()
        // 弧最上面那顆會壓到頂緣字幕帶，弧出現時字幕帶先退場。
        for key in [transcriptPill, topBar, languageButton, englishButton, hantButton, hansButton,
                    emojiButton, deleteButton, punctuationButton, spaceButton, returnButton, globeButton, dismissButton] as [UIView] {
            key.alpha = visible ? 0 : 1
        }
        for dot in pickerDots {
            dot.isHidden = !visible
            dot.alpha = visible ? 0 : 1
        }
        guard visible else { return }
        UIView.animate(withDuration: 0.18) { self.pickerDots.forEach { $0.alpha = 1 } }
    }

    /// 長按起點可以在矩形鍵的任一角，必須離開起點並滑到語言上才選取。
    private func nearest(to point: CGPoint) -> Int? {
        guard hypot(point.x - translationOrigin.x, point.y - translationOrigin.y) >= 18 else { return nil }
        var best: (Int, CGFloat)?
        for dot in pickerDots {
            let d = hypot(dot.center.x - point.x, dot.center.y - point.y)
            if best == nil || d < best!.1 { best = (dot.tag, d) }
        }
        guard let best, best.1 <= 34 else { return nil }
        return best.0
    }

    /// 放開在「＋語言」時的鍵盤內語言清單。
    /// 鍵盤 extension 不能直接開主 app 頁面，所以清單長在鍵盤自己的 view 上（工單 ios-C 第 5 點）。
    /// 選完：加入快選（上限 5，滿了擠掉最舊的一個）→ 直接用它翻譯。
    private func presentLanguageChooser() {
        dismissModePicker()
        let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        panel.layer.cornerRadius = 18
        panel.clipsToBounds = true
        panel.accessibilityIdentifier = "languageChooser"
        panel.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        var row = UIStackView()
        // 已選的語言就不再列一次（這裡是「新增」用的清單）。
        //
        // 「繁體中文」這個候選只排除**當下的輸入語言**（譯成自己的語言沒意義），
        // 不是把 `zh-Hant` 從清單裡永久拿掉——舊版寫死 `target.code != "zh-Hant"`，
        // 使用者在主 app 把繁中移出快選後，就再也無法從鍵盤加回來。
        let identityCode = QuickPickStore.identityTargetCode(for: language)
        let picked = Set(QuickPickStore.codes())
        let remaining = TranslationTarget.all.filter { !picked.contains($0.code) && $0.code != identityCode }
        for (index, target) in remaining.enumerated() {
            if index % 3 == 0 {
                row = UIStackView()
                row.distribution = .fillEqually
                row.heightAnchor.constraint(equalToConstant: 44).isActive = true
                stack.addArrangedSubview(row)
            }
            let button = UIButton(type: .system)
            var config = UIButton.Configuration.plain()
            config.title = target.displayName
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 2)
            button.configuration = config
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.65
            button.titleLabel?.numberOfLines = 1
            button.accessibilityIdentifier = "languageChooser\(target.code)"
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                QuickPickStore.setCodes(QuickPickStore.adding(target.code, to: QuickPickStore.codes()))
                self.rebuildArc()
                self.dismissModePicker()
                self.pendingTranslateTarget = target
                Task { await self.startRecognition() }
            }, for: .touchUpInside)
            row.addArrangedSubview(button)
        }
        let scroll = UIScrollView()
        scroll.accessibilityIdentifier = "languageChooserList"
        scroll.addSubview(stack)
        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        close.accessibilityIdentifier = "languageChooserClose"
        close.accessibilityLabel = String(localized: "關閉")
        close.addAction(UIAction { [weak self] _ in self?.dismissModePicker() }, for: .touchUpInside)
        let content = UIStackView(arrangedSubviews: [scroll, close])
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            close.widthAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        presentPicker(panel, stack: content)
        scroll.flashScrollIndicators()
    }

    private func highlightPick(_ index: Int?) {
        if let index, index != highlightedPick { Haptics.selection() }
        highlightedPick = index
        for (i, dot) in pickerDots.enumerated() {
            let on = dot.tag == index
            setDot(dot, highlighted: on)
            pickerLabels[i].textColor = on ? .white : .label
            dot.transform = on ? CGAffineTransform(scaleX: 1.18, y: 1.18) : .identity
        }
    }

    private func setDot(_ dot: UIView, highlighted on: Bool) {
        dot.backgroundColor = on ? Self.brandBlue : Self.keyBackground
    }

    /// 錄音秒數計時。**在錄音結束那一刻凍結**（`setRecordingAppearance(false)` 或失敗分支），
    /// 交付時讀凍結值——鍵盤的定稿常常晚好幾秒才回來（雲端重辨識、翻譯），
    /// 那時才去算會把等待時間算成「使用者講了幾秒」。
    private var recordingClock = DictationClock()

    private func setRecordingAppearance(_ recording: Bool) {
        if recording { dismissModePicker() }
        // 錄音起點。這是「isRecording 變 true」的唯一入口，所以放這裡不會漏。
        // 只在第一次記，之後重複呼叫不會把計時歸零。
        // 收尾時在 `freezeRecordingSeconds()` 凍結，不在這裡清——
        // `handle(.final)` 會先 setRecordingAppearance(false) 再呼叫 finish()。
        if recording {
            if recordingClock.startedAt == nil { recordingClock.begin(at: Date()) }
            if limitTimer == nil {
                limitWarned = false
                limitTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.tickRecordingLimit() }
                }
            }
        } else {
            freezeRecordingSeconds()
            limitTimer?.invalidate()
            limitTimer = nil
        }
        micButton.setRecording(recording)
        // 字幕帶：錄音中品牌退場、藍點＋逐字稿進場
        brandLabel.isHidden = recording || narrowToolbar
        settingsGlyph.isHidden = recording
        liveDot.isHidden = !recording
        transcriptLabel.isHidden = !recording
        if recording {
            transcriptLabel.text = ""
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1; pulse.toValue = 0.25
            pulse.duration = 0.7; pulse.autoreverses = true; pulse.repeatCount = .infinity
            liveDot.layer.add(pulse, forKey: "pulse")
        } else {
            liveDot.layer.removeAnimation(forKey: "pulse")
        }
        UIView.animate(withDuration: 0.25) {
            self.transcriptPill.backgroundColor = recording ? Self.brandBlue.withAlphaComponent(0.10) : .clear
            self.view.layoutIfNeeded()
        }
    }

    // MARK: - Speech（經主 app）

    /// 目前輸入欄位的長相（只從 `textDocumentProxy` 拿得到；鍵盤拿不到宿主 App 名稱，所以不填 appName）。
    /// UIKit 列舉 → 內部名稱的轉換全部在 `UIKitFieldMapping`（可用真 UIKit 值單元測試）；
    /// 這裡只負責把 proxy 的屬性讀出來。**不要**用 `String(describing:)`——
    /// 它印出 `Optional(__C.UIKeyboardType)`／`UIKeyboardType(rawValue: 7)`，`FieldContext` 永遠對不上。
    private func currentField() -> FieldContext.Field {
        let proxy = textDocumentProxy
        return UIKitFieldMapping.field(keyboardType: proxy.keyboardType,
                                       returnKeyType: proxy.returnKeyType,
                                       contentType: proxy.textContentType,
                                       // isSecureTextEntry 在 textDocumentProxy 上是 null_unspecified（拿不到＝nil），
                                       // 拿不到不代表安全，所以映射函式只在**明確為真**時才當密碼欄位。
                                       isSecure: proxy.isSecureTextEntry)
    }

    private var hasAccess: Bool {
        #if DEBUG && targetEnvironment(simulator)
        // 模擬器「設定」裡的完整存取開關點不動；模擬器沒有 App Group 沙盒限制，Debug 直接放行好驗橋接。
        return true
        #else
        return hasFullAccess // RequestsOpenAccess；沒開＝讀寫不到 App Group，橋接不通
        #endif
    }

    private func startRecognition() async {
        hintNoticeUntil = nil
        guard !isRecording else { return }
        guard hasAccess else {
            setHint(String(localized: "請到 設定 → 一般 → 鍵盤 → UTUVO Type 開啟「允許完整取用」"), error: true)
            return
        }
        mode = KeyboardMode.decide(selectedText: textDocumentProxy.selectedText,
                                   translateTarget: pendingTranslateTarget, preferred: preferredMode)
        captureSelectionAnchor()
        let id = UUID()
        var command = VoiceBridge.Command(action: .start, id: id, language: language.rawValue, sentAt: Date())
        command.polishDictation = mode == .dictate
        // 欄位脈絡：游標前 500 字、游標後 200 字、欄位語意提示。**與游標前共用同一個開關**。
        // 密碼／一次性密碼欄位（textContentType 或 isSecureTextEntry）整份不送，只留 contextBlocked 給稽核。
        // 欄位提示拿不到 placeholder 就留 nil（`textDocumentProxy` 沒有這項 API），不要湊。
        let field = currentField()
        let allowContext = SmartCleanup.includeAppContext && FieldContext.allowsContext(field)
        let assembled = FieldContext.assemble(
            enabled: allowContext, field: field,
            before: allowContext ? textDocumentProxy.documentContextBeforeInput : nil,
            after: allowContext ? textDocumentProxy.documentContextAfterInput : nil,
            hintText: FieldContext.fieldHint(field))
        command.contextText = assembled.surroundingText.isEmpty ? nil : assembled.surroundingText
        command.contextAfter = assembled.textAfterCursor.isEmpty ? nil : assembled.textAfterCursor
        command.contextHint = assembled.hint.isEmpty ? nil : assembled.hint
        command.contextBlocked = (SmartCleanup.includeAppContext && !FieldContext.allowsContext(field))
        // 欄位長相也送過去（只有列舉名稱、不是使用者文字），讓主 app 端能**自己再判一次**
        // 而不是只靠這個旗標（review-agy-ios-C finding 6）。
        command.contextFieldKind = VoiceBridge.Command.fieldKind(field)
        if case .translate(let target) = mode { command.translateTo = target.code }
        VoiceBridge.writeCommand(command)
        activeCommandID = id
        insertedText = ""
        lastRawTranscript = ""
        commandFieldSnapshot = FieldGeneration(documentIdentifier: safeDocumentIdentifier)
        // 記住這個指令：跳去主 app 再回來時，鍵盤可能是新的 process，要靠這兩個值接回來。
        KeyboardPresence.defaults.set(id.uuidString, forKey: Self.pendingIDKey)
        if case .translate(let target) = mode {
            KeyboardPresence.defaults.set(target.code, forKey: Self.pendingTranslateKey)
        } else {
            KeyboardPresence.defaults.removeObject(forKey: Self.pendingTranslateKey)
        }
        VoicePending.setMode(preferredMode)
        VoicePending.setSelection(selectionAnchor == nil ? nil : textDocumentProxy.selectedText, anchor: selectionAnchor)

        switch VoiceBridge.startPlan(state: VoiceBridge.readState()) {
        case .sendCommand:
            VoiceBridge.post(.command)
            isRecording = true
            setRecordingAppearance(true)
            updateTopBar()
            setHint(mode.recordingHint, error: false)
        case .openApp:
            let host = HostAppResolver.currentHost(for: self)
            #if DEBUG
            VoiceBridge.write(HostAppResolver.diagnostics(host), name: "debug-host-probe.json")
            #endif
            let url = VoiceBridge.sessionURL(language: language.rawValue, commandID: id,
                                             returnTo: ReturnApps.returnTarget(detectedHost: host.hostId))
            // 開始震動要先播完再切 app，否則切換會把它吃掉（真機回報第一下沒震）。
            try? await Task.sleep(for: .milliseconds(90))
            if openContainingApp(url) {
                setHint(String(localized: "正在開啟 UTUVO Type 啟動麥克風…回來就在錄了"), error: false)
                // 系統可能默默不理這個開啟要求（10-05 使用者 17PMX、iOS 27.0.1：點錄音鍵沒跳 app、沒橘點、也沒任何提示）。
                // 2.5 秒後鍵盤還在畫面上、主 app 也沒心跳＝沒開成，明講要他自己開一次，不要停在「正在開啟」。
                let sentID = id
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(2500))
                    // iPad 桌面模式（11-13 使用者）：鍵盤不會因為切 app 離開畫面，App 冷啟動又常超過 2.5 秒——
                    // 主 app 回執說「收到了」就繼續等它開好；沒回執最多再等到 8 秒才判定沒開成。
                    // iPhone 也一樣（11-14 實測冷啟動 3.9 秒才開好）：2.5 秒就放棄會清掉這一段，
                    // 回來時鍵盤閒著、主 app 卻還在錄。
                    do {
                        let deadline = Date().addingTimeInterval(5.5)
                        while Date() < deadline {
                            guard let self, self.activeCommandID == sentID, self.view.window != nil else { return }
                            if VoiceBridge.isAlive(VoiceBridge.readState())
                                || VoiceBridge.wasOpened(VoiceBridge.readOpened(), for: sentID) { return }
                            try? await Task.sleep(for: .milliseconds(500))
                        }
                    }
                    guard let self, self.activeCommandID == sentID, self.view.window != nil,
                          !VoiceBridge.isAlive(VoiceBridge.readState()),
                          !VoiceBridge.wasOpened(VoiceBridge.readOpened(), for: sentID) else { return }
                    // 這條離開路徑也要清：pendingMode 留在 Defaults 裡，下一個 process 會撈到
                    // 上一次（根本沒錄成）的模式，普通聽寫被當成問問題。
                    self.clearPending()
                    self.setHint(String(localized: "沒能自動開啟 UTUVO Type：請從主畫面打開它一次，回來再點錄音鍵"), error: true)
                }
            } else {
                clearPending()
                setHint(String(localized: "請先打開 UTUVO Type app 一次，再回來點錄音鍵"), error: true)
            }
        }
    }

    /// ✕ 取消（Typeless：錄音中、處理中都能取消，音訊丟掉、不貼任何字）。
    /// 主 app 收到 `.cancel` 會停麥克風、丟掉這段的整理工作；鍵盤這邊先放手，
    /// 就算主 app 的定稿已在路上，`activeCommandID` 對不上也不會貼。
    @objc private func cancelVoice() {
        guard let id = activeCommandID else { return }
        Haptics.selection()
        VoiceBridge.writeCommand(VoiceBridge.Command(action: .cancel, id: id, language: language.rawValue, sentAt: Date()))
        VoiceBridge.post(.command)
        clearPending()
        KeyboardPresence.defaults.removeObject(forKey: Self.pendingIDKey)
        KeyboardPresence.defaults.removeObject(forKey: Self.pendingTranslateKey)
        _ = takeRecordingSeconds()
        if isRecording { isRecording = false; setRecordingAppearance(false) }
        micButton.phase = .idle
        lastRawTranscript = ""
        insertedText = ""
        mode = .dictate
        endSegmentWithoutDelivery(message: String(localized: "已取消，沒有貼上"), error: false)
    }

    private func stopRecognition() {
        guard let id = activeCommandID else { return }
        VoiceBridge.writeCommand(VoiceBridge.Command(action: .stop, id: id, language: language.rawValue, sentAt: Date()))
        VoiceBridge.post(.command)
        isRecording = false
        setRecordingAppearance(false)
        updateTopBar()
        micButton.phase = .processing
        setHint(String(localized: "整理中…"), error: false)
    }

    /// 從主 app 回來：若主 app 正在替我上次發出的指令錄音，就接回錄音狀態。
    private func adoptPendingCommand() {
        guard activeCommandID == nil,
              let raw = KeyboardPresence.defaults.string(forKey: Self.pendingIDKey),
              let id = UUID(uuidString: raw),
              let state = VoiceBridge.readState(), VoiceBridge.isAlive(state), state.commandID == id else { return }
        let target = KeyboardPresence.defaults.string(forKey: Self.pendingTranslateKey)
            .flatMap { code in TranslationTarget.all.first { $0.code == code } }
        pendingTranslateTarget = target
        // 這次的模式是跳出鍵盤前選的：新的 process 沒有 preferredMode，不撈回來就會被 decide()
        // 判成「有選取就改寫」，askAnything 的選取被搶走。
        if let restored = VoicePending.mode { preferredMode = restored }
        // 回來時選取可能已被宿主收成游標：那段文字還在原處就照跳出前的選取判斷（改寫不能變成聽寫）。
        let restoredSelection = VoiceModes.restoredSelection(current: textDocumentProxy.selectedText,
                                                             pending: VoicePending.selection,
                                                             before: textDocumentProxy.documentContextBeforeInput ?? "",
                                                             after: textDocumentProxy.documentContextAfterInput ?? "")
        let pendingSelection = VoicePending.selection
        mode = KeyboardMode.decide(selectedText: restoredSelection?.text
                                       ?? VoiceModes.resumedSelectionText(current: textDocumentProxy.selectedText,
                                                                          pending: pendingSelection),
                                   translateTarget: target, preferred: preferredMode)
        if let restoredSelection {
            selectionAnchor = restoredSelection.anchor
        } else if (textDocumentProxy.selectedText ?? "").isEmpty, pendingSelection != nil {
            // 找不回來也保留改寫意圖，但**不留錨點**：舊錨點可能剛好對上文件裡另一段相同的字（第二輪審查）。
            // 沒有錨點時只接受使用者重新選回同一段，否則交付回 .gone、不動文字（見 VoiceModes.resumedSelectionText）。
            selectionAnchor = nil
        } else {
            captureSelectionAnchor()
        }
        activeCommandID = id
        commandFieldSnapshot = FieldGeneration(documentIdentifier: safeDocumentIdentifier)
        updateTopBar()
        bridgeUpdated()
    }

    /// 主 app 更新了 state：依是否屬於我的指令，顯示逐字稿、定稿或錯誤。
    private func bridgeUpdated() {
        guard let state = VoiceBridge.readState() else { return }
        applyCorrectionIfReady(state)
        handle(VoiceBridge.delivery(for: state, expecting: activeCommandID), recording: state.phase == .recording)
    }

    private func handle(_ delivery: VoiceBridge.Delivery, recording: Bool) {
        switch delivery {
        case .ignore:
            break
        case .partial(let text):
            if !isRecording && recording {
                isRecording = true
                setRecordingAppearance(true)
                // 冷啟動跳回來接上的錄音也要換頂列（以前只換外觀：模式鍵還在、✕ 取消不出現）。
                updateTopBar()
                setHint(mode.recordingHint, error: false)
            }
            lastRawTranscript = text
            showTranscript(text)
            if mode.insertsPartials { applyEdit(to: text) }
        case .final(let text, let translated):
            let finishedID = activeCommandID
            let snapshot = commandFieldSnapshot
            commandFieldSnapshot = nil
            clearPending()
            if isRecording { isRecording = false; setRecordingAppearance(false) }
            micButton.phase = .idle
            updateTopBar()
            let state = VoiceBridge.readState()
            let original = state?.commandID == finishedID ? state?.rawTranscript : nil
            let outputLanguage = state?.commandID == finishedID ? state?.outputLanguage : nil
            let outputVariant = state?.commandID == finishedID ? state?.outputVariant.flatMap(LanguageVariant.init(rawValue:)) : nil
            let notice = state?.commandID == finishedID ? state?.notice : nil
            finish(raw: text, appTranslation: translated, commandID: finishedID, fieldSnapshot: snapshot,
                   originalTranscript: original, outputLanguage: outputLanguage, outputVariant: outputVariant)
            // 交付完才顯示（finish 會把提示換回閒置提示）。
            if let notice, !notice.isEmpty, micButton.phase == .idle {
                let expiry = Date().addingTimeInterval(4)
                hintNoticeUntil = expiry
                setHint(notice, error: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                    guard let self, self.hintNoticeUntil == expiry, self.hintLabel.text == notice,
                          !self.isRecording, self.micButton.phase == .idle else { return }
                    self.hintNoticeUntil = nil
                    self.setHint(KeyboardMode.dictate.idleHint, error: false)
                }
            }
        case .failed(let message, let code):
            clearPending()
            // 出錯救援也是一段結束：先凍結（沒東西要交付，但計時不能漏）再收掉外觀。
            freezeRecordingSeconds()
            if isRecording { isRecording = false; setRecordingAppearance(false) }
            micButton.phase = .error
            mode = .dictate
            resetVoiceModeState()
            updateTopBar()
            setHint(VoiceFailureLabels.keyboardHint(for: code) ?? message, error: true)
        }
    }

    private func clearPending() {
        activeCommandID = nil
        VoicePending.clear()
    }

    /// 這一段語音結束（**完成、取消、失敗都算**）後把語音模式收回聽寫。
    ///
    /// 少了這一步，上一次挑的模式會被**下一次**普通聽寫繼承：使用者在「問問題」裡講完一句，
    /// 下一句只是要打字，又被送去問問題，`preferredMode` 還會跨 process 從 `VoicePending`
    /// 撈回來，愈用愈難擺脫。同 Android `resetVoiceModeState()`（清 pendingScope、
    /// 模式切換列回來、voiceMode 回 DICTATE）——那邊也是**所有**結束路徑都呼叫它。
    ///
    /// 復原鈕不受影響：那一次插入／取代還在 `undoAction` 裡，要不要復原是使用者的事。
    private func resetVoiceModeState() {
        // 三種結局同一個收尾；收成什麼樣子是純邏輯，寫在 VoiceModes.stateAfterSegment()。
        preferredMode = VoiceModes.stateAfterSegment().preferredMode
        pendingScope = nil
        pendingTranslateTarget = nil
        updateTopBar()
    }

    private func setReturnTitle(_ title: String) {
        returnButton.configuration?.title = title
    }

    /// 點左上品牌區：打開主 app 的「設定」分頁。錄音中不動作（那時品牌區是即時字幕）。
    @objc private func openAppSettings() {
        guard !isRecording else { return }
        KeyFeedback.down(.special, hasFullAccess: hasFullAccess)
        if !openContainingApp(VoiceBridge.settingsURL) {
            setHint(String(localized: "請從主畫面打開 UTUVO Type"), error: true)
        }
    }

    /// 鍵盤 extension 不能用 UIApplication.shared.open；沿 responder chain 找到 UIApplication 再呼叫
    /// `open(_:options:completionHandler:)`（iOS 18 起舊的 openURL: 已失效）。找不到就回 false。
    private func openContainingApp(_ url: URL) -> Bool {
        #if DEBUG
        // UI 測試：當作系統收下了開啟要求、卻什麼都沒做。
        if KeyboardPresence.defaults.bool(forKey: "utuvo.type.debug.swallowOpenApp") { return true }
        #endif
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if NSStringFromClass(type(of: current)).contains("UIApplication"), current.responds(to: selector) {
                typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let imp = current.method(for: selector)
                unsafeBitCast(imp, to: OpenURL.self)(current, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    /// 錄音結束（手動停、自動停、出錯救援都經過這裡）：把這一段的秒數凍結。
    /// 重複呼叫安全。
    private func freezeRecordingSeconds() {
        recordingClock.freeze(at: Date())
    }

    /// 交付時讀凍結值並清空。沒凍結過或不到 0.5 秒＝nil（＝未知，不是 0 秒）。
    private func takeRecordingSeconds() -> Double? {
        recordingClock.take()
    }

    /// 這一段語音結束、但**沒有**交付任何文字時的收尾（推論報錯、guard 擋下、使用者動過手）。
    /// 所有失敗路徑都走這一個出口，別再各自記得收——漏一次就是字幕帶卡在逐字稿、錄音鍵卡在處理中。
    private func endSegmentWithoutDelivery(message: String, error: Bool) {
        resetVoiceModeState()
        resetBand()
        refreshContext()
        setHint(message, error: error)
    }

    /// 定稿：依模式決定文件怎麼變。
    private func finish(raw rawText: String, appTranslation: String? = nil, commandID: UUID? = nil,
                    fieldSnapshot: FieldGeneration? = nil, originalTranscript: String? = nil, outputLanguage: String? = nil, outputVariant: LanguageVariant? = nil) {
        let raw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        // 使用者在等雲端的期間換了欄位（同一個 App 內換欄位不會重開鍵盤，只會有 textDidChange）：
        // 不能把這句貼進新欄位。判斷只看系統的 documentIdentifier，跟中間幾次 delegate 回呼無關——
        // 回呼預算會在整理中連按錄音鍵、同欄位移動游標時誤判（Q3-repair2 ⑤，同 Android 的 inputGeneration 比對）。
        if let fieldSnapshot, !fieldSnapshot.isSameField(currentIdentifier: safeDocumentIdentifier) {
            clearPending()
            // 沒交付也要走同一個收尾：模式回聽寫、範圍與翻譯目標清掉、計時清掉，
            // 否則「問問題」會留到新欄位的下一句普通聽寫（B 票 resetVoiceModeState 的同一條規則）。
            let skippedMode = mode
            let seconds = takeRecordingSeconds()
            pendingTranslateTarget = nil
            mode = .dictate
            pendingScope = nil
            var rescuedText = ""
            if !raw.isEmpty {
                switch skippedMode {
                case .dictate:
                    let finalLanguage = outputLanguage ?? language.rawValue
                    let finalVariant = outputVariant ?? LanguageVariantStore.currentVariant(language: finalLanguage)
                    rescuedText = TextPipeline(language: finalLanguage, variant: finalVariant).clean(raw).output
                case .translate:
                    let spoken = TextPipeline(language: language.rawValue, variant: LanguageVariantStore.currentVariant(language: language.rawValue)).clean(raw).output
                    rescuedText = (appTranslation?.isEmpty == false ? appTranslation : nil) ?? spoken
                default:
                    break
                }
            }
            let savesHistory = !rescuedText.isEmpty && RetentionSettings.policy != .none
            if savesHistory {
                let rawToSave = originalTranscript ?? raw
                let cleanedToSave = rescuedText
                let policy = RetentionSettings.policy
                StorageIO.write {
                    _ = FieldChangeRecovery.recover(raw: rawToSave, cleaned: cleanedToSave, duration: seconds, retentionPolicy: policy)
                }
            }
            SmartLog.record(outcome: "delivery-skipped-field-changed", start: Date(), input: originalTranscript ?? raw, output: nil, traceID: commandID)
            endSegmentWithoutDelivery(
                message: savesHistory
                    ? String(localized: "輸入欄位已變更，未貼入，已存進歷史")
                    : String(localized: "輸入欄位已變更，未貼入"),
                error: false
            )
            return
        }
        let finishedMode = mode
        // 讀掉計時（dictate 用；edit／translate 這段秒數不計入聽寫統計，但要清掉免得汙下一段）。
        let recordingSeconds = takeRecordingSeconds()
        pendingTranslateTarget = nil
        mode = .dictate
        let scope = pendingScope
        pendingScope = nil
        // 這一段結束就收回聽寫：不定稿的話「問問題」「幫我寫」會留到下一次普通聽寫。
        resetVoiceModeState()
        switch finishedMode {
        case .dictate:
            let returnKey = textDocumentProxy.returnKeyType
            let tone = ToneHint.infer(returnKeyType: returnKey)
            let finalLanguage = outputLanguage ?? language.rawValue
            let finalVariant = outputVariant ?? LanguageVariantStore.currentVariant(language: finalLanguage)
            let pipeline = TextPipeline(language: finalLanguage, variant: finalVariant)
            let piped = pipeline.clean(raw).output
            var cleaned = ToneHint.apply(piped, tone: tone)
            let droppedMark = ToneHint.droppedMark(from: piped, to: cleaned)
            if !ToneHint.allowsLineBreaks(returnKeyType: returnKey, keyboardType: textDocumentProxy.keyboardType, text: SmartCleanup.autoListEnabled ? cleaned : nil) { cleaned = OutputShape.singleLine(cleaned) }
            // 緊接在上一段後面講（2026-11-02 使用者：停掉再講前面不要加句號）：同 Mac／Android 的 joinPrefix，
            // 永遠不補「。」，只補英數字之間的空白、上一段拿掉的「，」「、」。
            let undoStart = (textDocumentProxy.documentContextBeforeInput ?? "").utf16.count
            var joined = ""
            if insertedText.isEmpty, !cleaned.isEmpty {
                let prefix = SentenceMood.joinPrefix(before: textDocumentProxy.documentContextBeforeInput,
                                                     previous: lastDictationOutput, next: cleaned,
                                                     droppedMark: lastDictationDroppedMark)
                if !prefix.isEmpty { insertText(prefix); joined = prefix }
            }
            applyEdit(to: cleaned)
            // 每一段聽寫都能一鍵復原（Typeless 每次聽寫都留「之前」的快照）。
            if !cleaned.isEmpty {
                let inserted = joined + cleaned
                setUndo(inserted: inserted, replacedOriginal: nil, insertEnd: undoStart + inserted.utf16.count)
            }
            if !cleaned.isEmpty { lastDictationOutput = cleaned; lastDictationDroppedMark = droppedMark }
            if !raw.isEmpty {
                let seconds = recordingSeconds
                let spoken = cleaned   // let 快照：背景 closure 不能捕捉 var
                // 檔案寫入丟到背景序列佇列：鍵盤 extension 的主執行緒不能等磁碟。
                StorageIO.write {
                    HistoryStore.shared.append(DictationRecord(raw: originalTranscript ?? raw, cleaned: spoken, source: .keyboard, duration: seconds))
                    // 每日計數獨立於歷史（App Group，跨 process 用檔案鎖合併；刪歷史不影響它）。
                    DailyUsageStore.shared.recordExclusive(words: UsageText.wordCount(spoken), seconds: seconds ?? 0)
                }
            }
            if !cleaned.isEmpty {
                SmartLog.record(outcome: "delivered", start: Date(), input: originalTranscript ?? raw, output: cleaned, traceID: commandID)
            }
            if originalTranscript == nil, let commandID, !cleaned.isEmpty {
                if Date().timeIntervalSince(chainUpdatedAt) > 30 { correctionChain = []; chainReturnKeys = [:] }   // 太久以前的不接
                correctionChain.append(CorrectionChain.Entry(id: commandID, inserted: cleaned))
                chainReturnKeys[commandID] = returnKey
                chainUpdatedAt = Date()
            }
            learner.dictationInserted(cleaned)
            insertedText = ""
            resetBand()
            refreshContext()

        case .edit(let selection):
            guard !raw.isEmpty else { refreshContext(); return }
            setHint(String(localized: "改寫中…（\(OnDeviceAssistant.currentEngine().badge)）"), error: false)
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let result = try await OnDeviceAssistant.editSelection(selection, instruction: raw)
                    guard let start = replaceSelection(selection, with: result) else {
                        endSegmentWithoutDelivery(message: String(localized: "選取已取消，沒有改動文字"), error: true)
                        return
                    }
                    setUndo(inserted: result, replacedOriginal: selection, insertEnd: start + result.utf16.count)
                    StorageIO.write {
                        HistoryStore.shared.append(DictationRecord.edit(instruction: raw, result: result, source: .keyboard))
                    }
                    resetBand()
                    refreshContext()
                    setHint(String(localized: "改好了，要復原就點「復原」"), error: false)
                } catch {
                    endSegmentWithoutDelivery(message: error.localizedDescription, error: true)
                }
            }

        case .helpWrite:
            guard !raw.isEmpty else { refreshContext(); return }
            setHint(String(localized: "幫你寫…（\(OnDeviceAssistant.currentEngine().badge)）"), error: false)
            let context = SmartCleanup.includeAppContext ? (textDocumentProxy.documentContextBeforeInput ?? "") : ""
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let result = try await OnDeviceAssistant.helpWrite(instruction: raw, before: context)
                    let start = (textDocumentProxy.documentContextBeforeInput ?? "").utf16.count
                    insertText(result)
                    setUndo(inserted: result, replacedOriginal: nil, insertEnd: start + result.utf16.count)
                    StorageIO.write {
                        HistoryStore.shared.append(DictationRecord.edit(instruction: raw, result: result, source: .keyboard))
                    }
                    resetBand()
                    refreshContext()
                    // refreshContext 會把提示換成閒置提示，成果訊息要壓在它後面。
                    setHint(String(localized: "寫好了，要復原就點「復原」"), error: false)
                } catch {
                    endSegmentWithoutDelivery(message: error.localizedDescription, error: true)
                }
            }

        case .speakToEdit:
            guard !raw.isEmpty, let scope else {
                resetVoiceModeState()
                setHint(String(localized: "先選要改寫的範圍"), error: true)
                return
            }
            setHint(String(localized: "改寫中…（\(OnDeviceAssistant.currentEngine().badge)）"), error: false)
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let result = try await OnDeviceAssistant.speakToEdit(original: scope.original, instruction: raw)
                    let before = textDocumentProxy.documentContextBeforeInput ?? ""
                    let after = textDocumentProxy.documentContextAfterInput ?? ""
                    // 送去改寫到回來之間使用者動過手（那一段不在原處／不一樣）→ 不刪，改成提示。
                    guard VoiceModes.targetStillThere(before: before, after: after,
                                                      range: scope.range, original: scope.original) else {
                        endSegmentWithoutDelivery(message: String(localized: "那段文字在你說話時被改過，沒有動它"), error: true)
                        return
                    }
                    guard replaceText(in: scope.range, with: result) else {
                        // 兩種單位都移不到（或連移回起點都失敗）：一個字都不能刪，
                        // 改請他直接選取那一段再說一次——有選取走的是另一條不會動游標的路徑。
                        endSegmentWithoutDelivery(message: String(localized: "游標沒辦法移到那一段，文字沒動；請先選取那段再說一次"), error: true)
                        return
                    }
                    setUndo(inserted: result, replacedOriginal: scope.original, insertEnd: scope.start + result.utf16.count)
                    StorageIO.write {
                        HistoryStore.shared.append(DictationRecord.edit(instruction: raw, result: result, source: .keyboard))
                    }
                    resetBand()
                    refreshContext()
                    setHint(String(localized: "改好了，要復原就點「復原」"), error: false)
                } catch {
                    endSegmentWithoutDelivery(message: error.localizedDescription, error: true)
                }
            }

        case .askAnything(let selection):
            guard !raw.isEmpty else { refreshContext(); return }
            setHint(String(localized: "想一下…（\(OnDeviceAssistant.currentEngine().badge)）"), error: false)
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    if let selection, !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        guard VoiceModes.selectionWithinLimit(selection) else {
                            endSegmentWithoutDelivery(message: String(localized: "選取的文字太長，請縮小範圍再問"), error: true)
                            return
                        }
                        // 有選取：模型自己判斷「改寫選取」還是「回答關於它的問題」。
                        let replyRaw = try await OnDeviceAssistant.askAboutSelection(selection: selection, question: raw)
                        let reply = VoiceModes.parseAskReply(replyRaw, hasSelection: true)
                        if reply.isReplace {
                            // 等待期間選取變了（改選別段、那段被改過）就不取代，改成回答卡讓使用者自己決定。
                            // 選取只是收成游標、原文還在原處時照樣取代（見 replaceSelection）。
                            guard let start = replaceSelection(selection, with: reply.text) else {
                                showAnswerCard(reply.text)
                                resetBand()
                                return
                            }
                            setUndo(inserted: reply.text, replacedOriginal: selection,
                                    insertEnd: start + reply.text.utf16.count)
                            StorageIO.write {
                                HistoryStore.shared.append(DictationRecord.edit(instruction: raw, result: reply.text, source: .keyboard))
                            }
                            resetBand()
                            refreshContext()
                            setHint(String(localized: "改好了，要復原就點「復原」"), error: false)
                            return
                        }
                        showAnswerCard(reply.text)
                    } else {
                        let replyRaw = try await OnDeviceAssistant.askAnything(question: raw)
                        showAnswerCard(VoiceModes.parseAskReply(replyRaw, hasSelection: false).text)
                    }
                    resetBand()
                } catch {
                    endSegmentWithoutDelivery(message: error.localizedDescription, error: true)
                }
            }

        case .translate(let target):
            guard !raw.isEmpty else { refreshContext(); return }
            let (cleaned, _) = TextPipeline.beforeSending(language: language.rawValue).clean(raw)
            // 翻譯是**使用者講的話**（講中文、翻成英文），要計入每日字數與秒數；
            // 字數用**翻譯前**的原文（`cleaned`），不是譯文的長度。
            let seconds = recordingSeconds
            let spoken = cleaned
            if let appTranslation, !appTranslation.isEmpty {
                releaseOwnership()
                let start = (textDocumentProxy.documentContextBeforeInput ?? "").utf16.count
                insertText(appTranslation)
                setUndo(inserted: appTranslation, replacedOriginal: nil, insertEnd: start + appTranslation.utf16.count)
                StorageIO.write {
                    HistoryStore.shared.append(DictationRecord(raw: raw, cleaned: appTranslation, source: .keyboard))
                    DailyUsageStore.shared.recordExclusive(words: UsageText.wordCount(spoken), seconds: seconds ?? 0)
                }
                resetBand()
                refreshContext()
                return
            }
            setHint(String(localized: "翻成\(target.displayName)中…"), error: false)
            let sourceRaw = language.rawValue
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let result = try await OnDeviceAssistant.translate(cleaned, to: target, sourceRaw: sourceRaw)
                    releaseOwnership()
                    let start = (textDocumentProxy.documentContextBeforeInput ?? "").utf16.count
                    insertText(result)
                    setUndo(inserted: result, replacedOriginal: nil, insertEnd: start + result.utf16.count)
                    StorageIO.write {
                        HistoryStore.shared.append(DictationRecord(raw: raw, cleaned: result, source: .keyboard))
                        DailyUsageStore.shared.recordExclusive(words: UsageText.wordCount(spoken), seconds: seconds ?? 0)
                    }
                    resetBand()
                    refreshContext()
                } catch {
                    endSegmentWithoutDelivery(message: error.localizedDescription, error: true)
                }
            }
        }
    }

    /// 背景整理回來了：游標前面還是「那一段起到最後一段」的原文才換（使用者已經接著打字、移走游標＝不動）。
    private func applyCorrectionIfReady(_ state: VoiceBridge.State) {
        guard !correctionChain.isEmpty else { return }
        for correction in state.corrections ?? [] {
            guard correctionChain.contains(where: { $0.id == correction.id && !$0.done }) else { continue }
            let returnKey = chainReturnKeys[correction.id] ?? nil
            let piped = TextPipeline(language: language.rawValue, variant: LanguageVariantStore.currentVariant(language: language.rawValue)).clean(correction.text).output
            var cleaned = ToneHint.apply(piped, tone: ToneHint.infer(returnKeyType: returnKey))
            let droppedMark = ToneHint.droppedMark(from: piped, to: cleaned)
            if !ToneHint.allowsLineBreaks(returnKeyType: returnKey, keyboardType: textDocumentProxy.keyboardType, text: SmartCleanup.autoListEnabled ? cleaned : nil) { cleaned = OutputShape.singleLine(cleaned) }
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            guard let plan = CorrectionChain.plan(entries: correctionChain, id: correction.id, corrected: cleaned, contextBefore: before) else {
                if let i = correctionChain.firstIndex(where: { $0.id == correction.id }) { correctionChain[i].done = true }
                continue
            }
            let edit = IncrementalInsert.plan(previous: plan.previous, current: plan.current)
            if !edit.isNoop {
                for _ in 0..<edit.deleteCount { deleteBackward() }
                if !edit.insert.isEmpty { insertText(edit.insert) }
            }
            // 整理換掉的正好是最後一段：之後接著講要比對的是換過的文字。
            if lastDictationOutput == plan.previous { lastDictationOutput = cleaned; lastDictationDroppedMark = droppedMark }
            // 復原鍵記的是整理前那段：被背景整理換掉後要跟著換，否則復原會說「文字已經變了」。
            if let undo = undoStack.top, undo.replacedOriginal == nil, undo.inserted.hasSuffix(plan.previous) {
                let head = String(undo.inserted.dropLast(plan.previous.count))
                undoStack.adjustTop { entry in
                    entry = UndoAction(inserted: head + cleaned, replacedOriginal: nil,
                                       insertEnd: entry.insertEnd - plan.previous.utf16.count + cleaned.utf16.count)
                }
            }
            correctionChain[plan.index].inserted = cleaned
            correctionChain[plan.index].done = true
            learner.dictationInserted(cleaned)
            if !isRecording { setHint(String(localized: "已整理"), error: false) }
        }
        // 還在整理的段落：提示使用者等一下（不在錄音時才顯示）。
        let waiting = correctionChain.contains { entry in !entry.done && (state.refining ?? []).contains(entry.id) }
        if !isRecording {
            setHint(waiting ? String(localized: "整理中…") : KeyboardMode.dictate.idleHint, error: false)
        }
    }

    /// 用最小編輯把文件裡那段文字換成 `target`（IncrementalInsert 是純函式，有測試）。
    private func applyEdit(to target: String) {
        let plan = IncrementalInsert.plan(previous: insertedText, current: target)
        guard !plan.isNoop else { return }
        for _ in 0..<plan.deleteCount { deleteBackward() }
        if !plan.insert.isEmpty { insertText(plan.insert) }
        insertedText = target
    }

    // MARK: - 鍵盤三模式（Help me write／Speak to edit／Ask anything）

    /// 頂列右邊那組鍵：模式鍵 + 復原鍵，或（選範圍時）這一段／全部文字。兩者不並存。
    private func updateTopBar() {
        let recording = isRecording || !pickerDots.isEmpty && pickerDots.contains { !$0.isHidden }
        let pickingScope = pendingScope == nil && isPickingScope
        // 選範圍時模式鍵仍然留著：使用者想放棄就再點一下換模式，不必卡在選單裡。
        modeChip.isHidden = recording
        // 工作階段開著時點錄音鍵不會跳 app，回去目標用不到，就不佔位置。
        returnChip.isHidden = recording || pickingScope || !hasFullAccess || VoiceBridge.isAlive(VoiceBridge.readState())
        brandLabel.isHidden = recording || narrowToolbar || pickingScope || (!Self.isPad && !returnChip.isHidden)
        undoChip.isHidden = recording || pickingScope || undoStack.isEmpty || activeCommandID != nil
        // 錄音中、整理中（已按停、等主 app 定稿）才有東西可以取消。
        cancelChip.isHidden = activeCommandID == nil || pickingScope
        paragraphChip.isHidden = !pickingScope || recording
        allChip.isHidden = !pickingScope || recording
        updateModeChip()
        updateReturnChip()
    }

    private func updateReturnChip() {
        let app = ReturnApps.selected
        returnChip.configuration?.title = narrowToolbar ? nil : app?.name ?? String(localized: "手動")
        returnChip.configuration?.image = UIImage(systemName: "arrow.uturn.backward",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        returnChip.configuration?.imagePadding = 4
        returnChip.configuration?.imagePlacement = .leading
        returnChip.configuration?.baseForegroundColor = .label
        returnChip.accessibilityValue = app?.name ?? String(localized: "不自動回去")
    }

    /// 正在等使用者選「這一段／全部文字」嗎？（Speak to edit、沒有選取文字時）
    private var isPickingScope: Bool {
        preferredMode == .speakToEdit && !isRecording
            && (textDocumentProxy.selectedText ?? "").isEmpty
            && pendingScope == nil
    }

    /// 模式鍵：顯示目前模式（圖示＋名稱＋⌄），聽寫以外的模式用寶藍色，一眼看得出不是普通聽寫。
    private func updateModeChip() {
        let current = preferredMode ?? .dictate
        modeChip.configuration?.title = narrowToolbar ? nil : current.shortName
        modeChip.configuration?.image = UIImage(systemName: current.symbol,
                                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        modeChip.configuration?.imagePadding = 4
        modeChip.configuration?.background.backgroundColor = current == .dictate ? .clear : Self.brandBlue.withAlphaComponent(0.22)
        modeChip.accessibilityValue = current.shortName
        if var config = modeChip.configuration {
            config.indicator = .none
            config.imagePlacement = .leading
            modeChip.configuration = config
        }
    }

    private var modePicker: UIView?

    private func toggleModePicker() {
        if modePicker != nil {
            let wasMode = modePicker?.accessibilityIdentifier == "utuvoKeyboardModePicker"
            dismissModePicker()
            if wasMode { return }
        }
        Haptics.selection()
        let current = preferredMode ?? .dictate
        let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        panel.layer.cornerRadius = 18
        panel.layer.cornerCurve = .continuous
        panel.clipsToBounds = true
        panel.accessibilityIdentifier = "utuvoKeyboardModePicker"
        panel.translatesAutoresizingMaskIntoConstraints = false
        // 2×2 格：四個都一次看得到，不靠捲動（直排四列在鍵盤高度裡最後一列會被切掉）。
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        var row: UIStackView?
        for (index, mode) in VoiceModeKind.allCases.enumerated() {
            let selected = mode == current
            var config = UIButton.Configuration.plain()
            config.title = mode.shortName
            config.image = UIImage(systemName: selected ? "checkmark.circle.fill" : mode.symbol)
            config.imagePlacement = .leading
            config.imagePadding = 8
            config.titleAlignment = .leading
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs; a.font = .systemFont(ofSize: 15, weight: .semibold); return a
            }
            config.baseForegroundColor = .label
            config.background.backgroundColor = selected ? Self.brandBlue.withAlphaComponent(0.14) : UIColor.label.withAlphaComponent(0.05)
            config.background.cornerRadius = 12
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 8)
            let button = UIButton(configuration: config)
            button.contentHorizontalAlignment = .leading
            button.contentVerticalAlignment = .center
            button.accessibilityHint = mode.detail
            button.accessibilityIdentifier = "utuvoKeyboardMode-\(mode.rawValue)"
            if selected { button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in
                self?.selectMode(mode)
                self?.dismissModePicker()
            }, for: .touchUpInside)
            if index % 2 == 0 {
                let r = UIStackView()
                r.axis = .horizontal
                r.spacing = 6
                r.distribution = .fillEqually
                stack.addArrangedSubview(r)
                row = r
            }
            row?.addArrangedSubview(button)
        }
        presentPicker(panel, stack: stack)
    }

    private func presentPicker(_ panel: UIVisualEffectView, stack: UIStackView, fullHeight: Bool = false) {
        panel.contentView.addSubview(stack)
        view.addSubview(panel)
        let fill = panel.widthAnchor.constraint(equalTo: voiceGuide.widthAnchor, constant: -2 * Self.sideInset)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -5),
            stack.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -6),
            fullHeight ? panel.topAnchor.constraint(equalTo: view.topAnchor, constant: 4)
                       : panel.topAnchor.constraint(equalTo: transcriptPill.bottomAnchor, constant: 2),
            panel.centerXAnchor.constraint(equalTo: voiceGuide.centerXAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualTo: voiceGuide.widthAnchor, constant: -2 * Self.sideInset),
            panel.widthAnchor.constraint(lessThanOrEqualToConstant: 600),
            fill,
            fullHeight ? panel.heightAnchor.constraint(equalToConstant: geometry.voice - 8)
                       : panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4)
        ])
        modePicker = panel
    }

    private func dismissModePicker() {
        if modePicker?.accessibilityIdentifier == "languageChooser" {
            setHint(KeyboardMode.dictate.idleHint, error: false)
        }
        modePicker?.removeFromSuperview()
        modePicker = nil
        returnPickerShown = false
    }

    /// 回去目標面板跟模式面板共用同一個位置（`modePicker`），所有收面板的路徑都會一起收掉它。
    private var returnPickerShown = false

    private func toggleReturnPicker() {
        if modePicker != nil {
            let wasReturnPicker = returnPickerShown
            dismissModePicker()
            if wasReturnPicker { return }
        }
        Haptics.selection()
        let current = ReturnApps.selectedID
        let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        panel.layer.cornerRadius = 18
        panel.layer.cornerCurve = .continuous
        panel.clipsToBounds = true
        panel.accessibilityIdentifier = "utuvoKeyboardReturnPicker"
        panel.translatesAutoresizingMaskIntoConstraints = false

        panel.accessibilityLabel = String(localized: "開麥克風後自動回到")

        // 寬螢幕分兩排，窄螢幕維持三欄，保留完整清單入口。
        let columns = voiceGuide.layoutFrame.width >= 500 ? 5 : 3
        var items: [(title: String, id: String?, isMore: Bool)] = [(String(localized: "不自動"), nil, false)]
        items += ReturnApps.quick.prefix(7).map { ($0.name, $0.id, false) }
        items.append((String(localized: "更多…"), nil, true))

        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = 6
        grid.distribution = .fillEqually
        var row: UIStackView?
        for (index, item) in items.enumerated() {
            let selected = !item.isMore && item.id == current
            var config = UIButton.Configuration.plain()
            config.title = item.title
            config.titleLineBreakMode = .byTruncatingTail
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs; a.font = .systemFont(ofSize: 14, weight: .semibold); return a
            }
            config.baseForegroundColor = .label
            config.background.backgroundColor = selected ? Self.brandBlue.withAlphaComponent(0.14) : UIColor.label.withAlphaComponent(0.05)
            config.background.cornerRadius = 12
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
            let button = UIButton(configuration: config)
            button.accessibilityIdentifier = item.isMore ? "utuvoKeyboardReturn-more" : "utuvoKeyboardReturn-\(item.id ?? "none")"
            if selected { button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.dismissModePicker()
                if item.isMore { self.openAppSettings(); return }
                Haptics.selection()
                ReturnApps.selectedID = item.id
                self.updateReturnChip()
            }, for: .touchUpInside)
            if index % columns == 0 {
                let r = UIStackView()
                r.axis = .horizontal
                r.spacing = 6
                r.distribution = .fillEqually
                grid.addArrangedSubview(r)
                row = r
            }
            row?.addArrangedSubview(button)
        }

        grid.translatesAutoresizingMaskIntoConstraints = false
        presentPicker(panel, stack: grid)
        returnPickerShown = true
    }

    private func selectMode(_ mode: VoiceModeKind) {
        Haptics.selection()
        preferredMode = mode == .dictate ? nil : mode
        pendingScope = nil
        undoStack.invalidate()
        setHint(KeyboardMode.decide(selectedText: textDocumentProxy.selectedText,
                                    translateTarget: nil, preferred: preferredMode).idleHint, error: false)
        updateTopBar()
        refreshContext()
    }

    /// 送出改寫前把範圍與原文記下來（回來時要確認它們沒變）。
    private func makePendingScope(_ scope: EditScope) -> Bool {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        noteObservedWindow(before: before, after: after)
        let range: VoiceModes.TextRange
        switch scope {
        case .paragraph: range = VoiceModes.paragraphAt(before: before, after: after)
        case .all: range = VoiceModes.allRange(before: before, after: after)
        }
        let allowed = scope == .paragraph
            ? VoiceModes.canUseParagraph(range: range, before: before, after: after, observedLimit: observedWindowLimit)
            : VoiceModes.canUseAll(range: range, before: before, after: after, observedLimit: observedWindowLimit)
        guard allowed else {
            setHint(String(localized: "這裡讀不到完整的範圍，請先選取要改寫的文字"), error: true)
            return false
        }
        let original = range.slice(before: before, after: after)
        guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setHint(String(localized: "這一段沒有文字"), error: true)
            return false
        }
        pendingScope = PendingScope(range: range, original: original, start: range.start)
        setHint(String(localized: "說出要怎麼改\(scope == .paragraph ? "這一段" : "全部文字")"), error: false)
        updateTopBar()
        return true
    }

    private enum EditScope { case paragraph, all }

    private func chooseEditScope(_ scope: EditScope) {
        guard !isRecording else { return }
        dismissModePicker()
        Haptics.start()
        pendingTranslateTarget = nil
        guard makePendingScope(scope) else { updateTopBar(); return }
        Task { await startRecognition() }
    }

    private func captureSelectionAnchor() {
        let selected = textDocumentProxy.selectedText ?? ""
        selectionAnchor = selected.isEmpty ? nil : (textDocumentProxy.documentContextBeforeInput ?? "").utf16.count
    }

    /// 用改寫結果取代錄音開始時的選取。回傳取代處的起點（UTF-16）；nil＝選取不見或那段被改過，一個字都沒動。
    ///
    /// 以前只要 `selectedText` 還有字就 `deleteBackward()`＋插入：選取其實已經收成游標時，
    /// 只刪掉游標前一個字，改寫結果接在原文後面（2026-11-01 使用者 回報）。判斷見 `VoiceModes.selectionReplacement`。
    private func replaceSelection(_ selection: String, with newText: String) -> Int? {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        switch VoiceModes.selectionReplacement(selection: selection, anchor: selectionAnchor,
                                               currentSelection: textDocumentProxy.selectedText,
                                               before: before, after: after) {
        case .liveSelection:
            deleteBackward() // 有選取時刪掉的是整段選取
            insertText(newText)
            return before.utf16.count
        case .range(let range):
            return replaceText(in: range, with: newText) ? range.start : nil
        case .gone:
            return nil
        }
    }

    /// 範圍改寫的共用流程：重新讀前後文 → 確認那一段還在原處 → 游標移到**範圍結尾** → 往回刪 → 插。
    ///
    /// 游標要停在**結尾**不是起點：`deleteBackward()` 刪的是游標**前面**的字。
    /// 停在起點往回刪，刪掉的是目標的前文、目標本身還在（B 票審查抓到的真 bug）。
    private func replaceText(in range: VoiceModes.TextRange, with newText: String) -> Bool {
        // 模型回來到動文件之間使用者可能又打了一截：一定要**現在**才重讀並確認。
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        noteObservedWindow(before: before, after: after)
        let cursor = before.utf16.count
        guard range.start <= cursor, range.end <= cursor + after.utf16.count else { return false }
        guard range.length > 0 else { insertText(newText); return true }
        guard moveCursor(toRangeEnd: range, before: before, after: after) else { return false }
        // deleteBackward 一次刪一個 Character，用 grapheme 數不是 UTF-16 長度（emoji 會重複刪）。
        for _ in 0..<VoiceModes.deleteSteps(before: before, after: after, range: range) { deleteBackward() }
        insertText(newText)
        return true
    }

    /// 把游標移到範圍結尾。`adjustTextPosition(byCharacterOffset:)` 的單位 Apple 沒寫明
    /// （grapheme？UTF-16？），所以先試 UTF-16、移完**回頭驗證**游標真的落在 range.end，
    /// 沒落在就**先移回起點**再換 Character 單位試一次。
    ///
    /// 不移回去就直接疊加第二輪位移，會在錯位處「湊巧通過」驗證然後刪錯字。
    /// 兩輪都不對（連移回起點都失敗也算）就回 false，一個字都不刪。
    private func moveCursor(toRangeEnd range: VoiceModes.TextRange, before: String, after: String) -> Bool {
        VoiceModes.moveCursorToRangeEnd(before: before, after: after, range: range) { offset in
            textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
            return textDocumentProxy.documentContextBeforeInput ?? ""
        } == .landed
    }

    /// 記住曾經讀到過的最大視窗（`isWindowTruncated` 的量測依據）。跨 process 存 App Group。
    private static let observedWindowKey = "utuvo.type.voice.observedWindow"
    private func noteObservedWindow(before: String?, after: String?) {
        let previous = KeyboardPresence.defaults.integer(forKey: Self.observedWindowKey)
        let next = VoiceModes.observedWindowLimit(previous: previous, before: before, after: after)
        guard next != previous else { return }
        KeyboardPresence.defaults.set(next, forKey: Self.observedWindowKey)
    }

    private var observedWindowLimit: Int {
        VoiceModes.effectiveWindowLimit(
            observedLimit: KeyboardPresence.defaults.integer(forKey: Self.observedWindowKey))
    }

    private func setUndo(inserted: String, replacedOriginal: String?, insertEnd: Int) {
        undoStack.push(UndoAction(inserted: inserted, replacedOriginal: replacedOriginal, insertEnd: insertEnd))
        updateTopBar()
    }

    @objc private func undoLastEdit() {
        guard let undo = undoStack.pop() else { return }
        Haptics.selection()
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        // 游標還停在插入的結尾、前文的結尾還是那段字——兩個條件缺一就不動他的文件。
        guard VoiceModes.undoStillApplies(beforeText: before, cursor: before.utf16.count,
                                          insertEnd: undo.insertEnd, inserted: undo.inserted) else {
            // 復原不了＝文件已經不是我以為的那份，底下那些筆的位置同樣不可信 → 整個作廢。
            undoStack.invalidate()
            setHint(String(localized: "位置或文字已經變了，不能復原"), error: true)
            updateTopBar()
            return
        }
        // 取代的復原要刪掉的是「插進去的那段」（結果），不是被取代掉的原文——
        // 用原文長度會在兩者長度不同時多刪少刪。insert-only 的情況兩者一樣。
        let steps = undo.replacedOriginal == nil
            ? VoiceModes.undoInsertSteps(before: before, insertedLength: undo.inserted.count)
            : VoiceModes.undoReplaceSteps(before: before, inserted: undo.inserted)
        for _ in 0..<steps { deleteBackward() }
        if let original = undo.replacedOriginal { insertText(original) }
        // 更早的筆留著：它們的位置在被刪掉的那段**之前**，刪後面不會影響它們的絕對位置。
        setHint(String(localized: "已復原"), error: false)
        updateTopBar()
        refreshContext()
    }

    // MARK: Ask anything 回答卡

    private func showAnswerCard(_ text: String) {
        let shown = text.isEmpty ? String(localized: "模型沒有回傳內容") : text
        answerCard.answer = shown
        answerCard.isHidden = false
        let width = voiceGuide.layoutFrame.width - Self.sideInset * 2
        let extra = min(answerCard.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height, 168)
        answerCardHeight?.constant = extra
        UIView.animate(withDuration: 0.2) {
            self.updateHeight()
            self.view.layoutIfNeeded()
        }
        setHint(String(localized: "答案在上面：插入、複製，或關掉"), error: false)
    }

    private func hideAnswerCard() {
        answerCard.isHidden = true
        UIView.animate(withDuration: 0.2) {
            self.updateHeight()
            self.view.layoutIfNeeded()
        }
        refreshContext()
    }

    private func insertAnswer() {
        let text = answerCard.answer
        guard !text.isEmpty else { return }
        Haptics.selection()
        let start = (textDocumentProxy.documentContextBeforeInput ?? "").utf16.count
        insertText(text)
        setUndo(inserted: text, replacedOriginal: nil, insertEnd: start + text.utf16.count)
        hideAnswerCard()
        setHint(String(localized: "已插入"), error: false)
    }

    private func copyAnswer() {
        let text = answerCard.answer
        guard !text.isEmpty else { return }
        Haptics.selection()
        UIPasteboard.general.string = text
        setHint(String(localized: "已複製"), error: false)
    }

    // MARK: - Hints

    /// 字幕帶同時是品牌列：只換裡面的字，不要藏整條（藏掉＝左上 Logo 跟著不見，真機回報）。
    /// 最後 1 分鐘：提示倒數，第一次進入倒數震一下（Typeless 同樣做法）。時間到由主 app 收尾交付。
    private func tickRecordingLimit() {
        guard isRecording, let started = recordingClock.startedAt else { return }
        let limit = RecordingLimit.current
        guard let left = RecordingLimit.remaining(elapsed: Date().timeIntervalSince(started),
                                                  max: limit.max, warning: limit.warning) else { return }
        if !limitWarned { limitWarned = true; Haptics.stop() }
        setHint(String(localized: "\(RecordingLimit.clock(left)) 後自動結束並貼上"), error: false)
    }

    private func showTranscript(_ text: String) {
        transcriptLabel.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 定稿後字幕帶回到品牌列。
    private func resetBand() {
        transcriptLabel.text = ""
        if !isRecording { setRecordingAppearance(false) }
    }

    private func setHint(_ text: String, error: Bool) {
        hintLabel.text = text
        if error { micButton.phase = .error } else if micButton.phase == .error { micButton.phase = .idle }
        view.setNeedsLayout()
    }

    private func layoutHint() {
        let frame = micButton.frame
        hintLabel.textColor = micButton.phase == .error && !micButton.showTranslation ? .systemRed : .label
        // 開合時 Auto Layout 可能在下一輪才更新按鈕 frame，提示要持續跟著同一條中線。
        let activeWidth = micButton.showTranslation ? (splitKeyboard ? splitTranslationWidth : translationWidth) : hintWidth
        if !activeWidth.isActive {
            NSLayoutConstraint.deactivate([hintWidth, translationWidth, splitTranslationWidth])
            activeWidth.isActive = true
        }
        if micButton.showTranslation {
            hintTop.constant = geometry.recordHeight / 2 - 4
            hintBottom.constant = 50 - geometry.recordHeight / 2
            return
        }
        let width = max(1, frame.width - 4)
        let textHeight = hintLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        // 提示在花瓣下方，兩行時縮小花朵，較長的訊息沿用整個觸控區。
        let inset: CGFloat = textHeight > 38 ? 0 : textHeight > 22 ? 51 : 62
        micButton.flowerHeight = inset
        hintTop.constant = inset
        hintBottom.constant = 0
    }
}

// MARK: - 錄音鍵

/// 只有聆聽時取樣音量。閒置時花朵靜止，整理中以文字顯示進度。
final class VoiceRecordButton: UIControl {
    enum Phase { case idle, listening, processing, error }
    var phase: Phase = .idle {
        didSet {
            guard oldValue != phase else { return }
            updateMeter()
            setNeedsLayout()
        }
    }
    var levelProvider: (() -> Float?)?
    #if DEBUG
    var debugSyntheticVoice = false
    private var demoStart: CFTimeInterval = 0
    #endif
    private let flower = VoiceBloomView()
    private var timer: Timer?
    private var normalizer = VoiceLevel.Normalizer()
    private var energy: Float = 0
    var flowerHeight: CGFloat = 62 { didSet { if oldValue != flowerHeight { setNeedsLayout() } } }
    var showTranslation = false { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(flower)
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "聽寫")
        accessibilityIdentifier = "utuvoKeyboardOrb"
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateMeter()
    }

    private func updateMeter() {
        timer?.invalidate()
        timer = nil
        energy = 0
        normalizer = VoiceLevel.Normalizer()
        flower.display(energy: 0, reduceMotion: UIAccessibility.isReduceMotionEnabled)
        guard window != nil, phase == .listening else { return }
        #if DEBUG
        demoStart = CACurrentMediaTime()
        #endif
        let interval = 1.0 / 30
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                let dt = Float(interval)
                var target = self.levelProvider?().map { self.normalizer.energy(dbfs: $0, dt: dt) } ?? 0
                #if DEBUG
                if self.debugSyntheticVoice {
                    target = OrbView.syntheticEnergy(CACurrentMediaTime() - self.demoStart)
                }
                #endif
                self.energy = VoiceLevel.bloomEnergy(self.energy, toward: target, dt: dt)
                if self.energy < 0.002 { self.energy = 0 }
                self.flower.display(energy: self.energy, reduceMotion: UIAccessibility.isReduceMotionEnabled)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 不畫鍵帽，仍保留兩列高的錄音鍵和長按手勢。
        flower.isHidden = flowerHeight == 0 || showTranslation
        let side = flowerHeight * 1.16
        flower.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        flower.center = CGPoint(x: bounds.midX, y: flowerHeight / 2)
    }

    override var isHighlighted: Bool {
        didSet { flower.alpha = isHighlighted ? 0.7 : 1 }
    }

    func setTint(edit: Bool) {
        flower.isEditingSelection = edit
    }

    func setRecording(_ on: Bool) {
        accessibilityLabel = on ? String(localized: "停止") : String(localized: "聽寫")
        if on { phase = .listening } else if phase == .listening { phase = .idle }
    }
}

extension KeyboardViewController: TypingKeyboardDelegate, UIGestureRecognizerDelegate {
    /// 打字的熱路徑：按下去就會走到這裡，愈短愈好。
    /// `documentContextBeforeInput` 是跨行程問宿主 app 要文字，每按一鍵問一次會頓；
    /// 插字之後的大小寫狀態可以直接從「剛剛插進去的字」算出來（2026-09-20 使用者：打字頓頓的）。
    func typing(insert text: String, learn: Bool = true) {
        if let ime, !ime.isEmpty { commitComposition() }
        clearSuggestions()
        releaseOwnership()
        insertText(text)
        if learn { learnTyped(text) }
        typingView.updateAutoCapitalization(afterInserting: text)
        noteEnglishInserted(text)
    }

    func typingUndoInsert(_ text: String) {
        guard !text.isEmpty else { return }
        for _ in text { deleteBackward() }
        let before = textDocumentProxy.documentContextBeforeInput
        typingView.updateAutoCapitalization(contextBefore: before)
        if surface == .english {
            englishWord = EnglishSuggestions.currentWord(before: before)
            scheduleEnglishSuggestions()
        }
    }

    func typingLearn(_ text: String) {
        guard !text.isEmpty else { return }
        learnTyped(text)
    }

    func typingUndoSpace() {
        // 沒記錄就不動：理論上 onDown 都會設 pendingSpaceUndo；fallback 隨便 deleteBackward
        // 會誤刪 doc 上既有的字（不在這次按鍵的管轄範圍）。
        guard let undo = pendingSpaceUndo else { return }
        pendingSpaceUndo = nil
        // 1) doc 還原：中文組字送出可能插了 N 個字（用 insertedText.count 算 deleteBackward 次數，
        //    確保 emoji 等 grapheme cluster 一次算一個）。
        if !undo.insertedText.isEmpty {
            for _ in undo.insertedText { deleteBackward() }
        }
        // 2) ime 還原：拼音／注音送出整段組字後 ime 已經空了，必須用 snapshot 把 keys 重打回去。
        if let snap = undo.snapshot, let ime {
            ime.restore(snap)
            // 還原 ime 後要把宿主端的 mark 也回到還原前的 preedit；undo 整體語意＝按空白前的狀態。
            // 我們仍擁有 mark（還沒人動過它），所以用 renderComposition 而不是 clear。
            renderComposition()
        } else if !undo.insertedText.isEmpty {
            // 英文空白：剛剛只插了一個空白、沒 owned mark，清乾淨就好。
            clearOwnedMarkedText()
        }
        let before = textDocumentProxy.documentContextBeforeInput
        typingView.updateAutoCapitalization(contextBefore: before)
        if surface == .english {
            englishWord = EnglishSuggestions.currentWord(before: before)
            scheduleEnglishSuggestions()
        }
    }

    /// 按下就刪了，但手指滑開＝那是切換鍵盤的手勢：把剛剛刪掉的字補回去。
    /// typingDelete 在 ime 有組字時只 backspace 引擎、不動 doc；此時 lastDeleted 已是 nil（見入口），
    /// typingUndoDelete 自然不會誤插舊字。
    func typingUndoDelete() {
        guard let text = lastDeleted, !text.isEmpty else { return }
        lastDeleted = nil
        insertText(text)
        typingView.updateAutoCapitalization(afterInserting: text)
        noteEnglishInserted(text)
    }

    func typingUndoCompose() {
        guard let ime, !ime.isEmpty else { return }
        _ = ime.backspace()
        // undo 後 preedit 可能是空（單字母拼音 backspace 退到空），走 renderComposition 觸發
        // setMarkedText("", 0) + unmark 而不是只 unmark（後者會留 ghost 字）。
        renderComposition()
    }

    func typing(compose key: Character) {
        clearSuggestions()
        ime?.type(key)
        // 中文組字開始 → 不再是語音逐字稿的擁有者（之後學字典會走 ime 路徑）。
        releaseOwnership()
        renderComposition()
    }

    func typingDelete() {
        // 入口就清——這次 delete 早退（ime 有組字）時不該拿舊的 lastDeleted 誤插。
        lastDeleted = nil
        if ime?.backspace() == true { renderComposition(); return }
        clearSuggestions()
        // 沒有 ime 組字才會走到這：刪掉之前先把宿主端殘留的 marked text 收掉，否則 deleteBackward
        // 只會刪 mark 內最後一個字而不是使用者想刪的字。看 owned 旗標：有 mark 才清，不要碰 selection。
        clearOwnedMarkedText()
        releaseOwnership()
        // 刪除一定要看游標前面是什麼（自動學字典要知道刪掉哪個字），這一次跨行程呼叫省不掉；
        // 但只問一次，大小寫直接用同一份結果算。
        let before = textDocumentProxy.documentContextBeforeInput
        learner.willDelete(before?.last)
        lastDeleted = before?.last.map(String.init)
        deleteBackward()
        let after = before.map { String($0.dropLast()) }
        typingView.updateAutoCapitalization(contextBefore: after)
        if surface == .english {
            englishWord = EnglishSuggestions.currentWord(before: after)
            scheduleEnglishSuggestions()
        }
    }

    func typingSpace() {
        if let ime, !ime.isEmpty {
            // 送出前先存一張底：滑開時要靠它把 ime 還原到按下空白前的組字狀態（拼音尤其重要，
            // 否則 commitAll 之後 ime 是空的，undo 只能刪 doc 不能還原組字）。
            let snapshot = ime.snapshot()
            let inserted: String
            if ime.kind == .zhuyin, ime.hasComposing, ime.space() {
                // 注音一聲收尾：沒插 doc，但 ime 內部 readings 多了一筆；undo 要靠 snapshot 還原。
                // preedit 變了（多一個音節或 composing 清空），由 renderComposition 把宿主 mark 對齊。
                inserted = ""
                pendingSpaceUndo = SpaceUndo(snapshot: snapshot, insertedText: inserted)
                renderComposition()
                return
            }
            // 拼音空白、注音無 composing、注音簡拼／沒打聲調／只有聲母（space 不收尾）時：
            // 整段送出（＝候選列第 0 格），doc 多出 N 個字、ime 清空。
            inserted = commitComposition()
            pendingSpaceUndo = SpaceUndo(snapshot: snapshot, insertedText: inserted)
            renderComposition()
            if !inserted.isEmpty { showAssociations(after: inserted) }
            return
        }
        clearSuggestions()
        // 英文／無 IME：照舊插一個空白；undo 對應刪一個空白。
        pendingSpaceUndo = SpaceUndo(snapshot: nil, insertedText: " ")
        typing(insert: " ")
    }

    func typingToggleHantInput() {
        if let ime, !ime.isEmpty { commitComposition() }
        KeyboardPresence.hantUsesPinyin.toggle()
        setSurface(.zhuyin, animated: false)
    }

    func typingDidSwitchToLetters() {
        // Refresh once after punctuation entry; ordinary letter presses avoid this IPC.
        typingView.updateAutoCapitalization(contextBefore: textDocumentProxy.documentContextBeforeInput)
    }

    func typingReturn() {
        if let ime, !ime.isEmpty { commitComposition(); return }
        clearSuggestions()
        englishWord = ""
        releaseOwnership()
        // 切到 Return 前清掉任何殘留的 marked text：Enter 送出訊息的宿主不該看到 inline 組字。
        clearOwnedMarkedText()
        insertGuardedNewline()
    }

    func typingDismissKeyboard() { dismissKeyboardTapped() }

    /// 按住 return：只換行（U+2028）。正在組字就先上屏再換行。
    func typingSoftReturn() {
        if let ime, !ime.isEmpty { commitComposition() }
        clearSuggestions()
        englishWord = ""
        releaseOwnership()
        clearOwnedMarkedText()
        insertText(NewlineGuard.softLineBreak)
    }

    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        MainActor.assumeIsolated {
            guard let v = touch.view else { return true }
            // 地球鍵按住會跳出輸入法清單、要滑過去選，左右滑切換的手勢不能搶走。
            var node: UIView? = v
            while let n = node { if n.accessibilityIdentifier == Self.globeIdentifier { return false }; node = n.superview }
            if let panel = modePicker, v.isDescendant(of: panel) { return false }
            return !(v is VoiceRecordButton || v.isDescendant(of: micButton) || v.isDescendant(of: candidateBar))
        }
    }
}

/// 鍵盤觸覺回饋：開始錄音偏重、停止偏脆，一聽就分得出來；滑過翻譯語言給輕點。
/// 鍵盤 extension 要開「允許完整取用」才會震（沒開時系統靜默忽略，不會出錯）。
@MainActor
enum Haptics {
    private static let startGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let stopGenerator = UIImpactFeedbackGenerator(style: .rigid)
    private static let selectionGenerator = UISelectionFeedbackGenerator()

    static func prepare() {
        startGenerator.prepare()
        stopGenerator.prepare()
    }
    // 「介面震動」關掉時全部不震（設定 → 打字手感）；打字按鍵另由 KeyFeedback 強度控制。
    static func start() { guard UIFeedback.enabled else { return }; startGenerator.impactOccurred(intensity: 1.0); startGenerator.prepare() }
    static func stop() { guard UIFeedback.enabled else { return }; stopGenerator.impactOccurred(intensity: 0.9); stopGenerator.prepare() }
    static func selection() { guard UIFeedback.enabled else { return }; selectionGenerator.selectionChanged() }
}
