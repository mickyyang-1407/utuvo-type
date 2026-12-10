# UTUVO Type × Typeless 對齊矩陣（2026-11-20 覆核版）

> 來源：REA 分段證據（`REA-REPORT-Typeless-2.13.0.md`、`11-js-main-decode`、`12-keyboard-decode`、`36-type-gap-analysis`）＋ UTUVO Type 原始碼逐行覆核。
> **本檔是 `36-type-gap-analysis.md` 的覆核版。** 36 是自動盤點初稿，其中 **3 項結論與程式碼事實不符**，已在下面逐條更正並標明證據；其餘項目沿用。

---

## 0. 三處必須更正（自動盤點初稿的錯）

| # | 36 的說法 | 覆核後的事實 | 證據 |
|---|---|---|---|
| ✗1 | 「iOS 端無錄音長度上限」（只有 Mac 有） | **錯。** iOS 有：`ios/Shared/KeyboardLogic.swift:546` `enum RecordingLimit`（`maxSeconds = 540`、`warningSeconds = 480`）、主 app `ios/App/KeyboardVoiceHost.swift:420` `armRecordingLimit(id:)` 到點照常收尾交付、鍵盤 `ios/Keyboard/KeyboardViewController.swift:2686` `tickRecordingLimit()` 顯示「m:ss 後自動結束並貼上」＋第一次進倒數震一下。**原始碼註解明寫「對齊 Typeless 行動鍵盤」** | 直接讀碼 |
| ✗2 | 「↩ 指定 App 自動跳回在 iOS 線有、主 repo 無」 | **半錯。** iOS 線 `be25af8` **有** `ios/Shared/ReturnApps.swift`（由 `a53b4a7` 帶入）。「主 repo 無」指的是**主 worktree 的分支** `feat/macos-onboarding-experience` @ `2a2d80b`——那條分支與 iOS 線在 `7b28ff2` 分岔，**ios/ 49 檔不同、7 檔只存在 iOS 線**（`ReturnApps.swift`、`SystemDictation.swift`、`HexParityTests`、`TypelessW3Tests`、`TypelessW3UITests`、`HexParityUITests`…） | `git diff --name-status 2a2d80b be25af8 -- ios` |
| ✗3 | 「無聲（1110）被吞掉，沒讓使用者看到」 | **錯。** `ios/App/KeyboardVoiceHost.swift:626` `deliverFinal` 空字串時會 `fail("沒聽到說話內容：靠近一點、再說一次")`，註解即寫「對齊 Typeless 的『Audio was silent』」。**真的缺的是機器可讀的失敗代碼**（畫面有話、程式分辨不出是哪一種失敗） | 直接讀碼 |

> **教訓**：自動盤點的結論一定要回讀原始碼再採用；本次三處都是「看起來合理但與程式碼不符」。

---

## 1. 對齊矩陣（覆核後）

| # | Typeless 機制（IPA 證據） | UTUVO Type 現況（已覆核） | 差距 | 本輪動作 |
|---|---|---|---|---|
| 1 | 7 種錄音失敗 ＋ 麥克風占用／恢復 ＋ 無聲，各有專屬訊息（`12-keyboard-decode` B-001~B-012） | 有 6 種具名失敗與專屬文案；但只有自由字串 `State.error`，**程式分辨不出種類** | **部分** | ✅ **本輪補**：`Sources/UTUVOTypeCore/VoiceFailure.swift`（11 種分類＋穩定 code＋可否重試）、`VoiceBridge.State.errorCode` 機器可讀碼、9 個失敗現場全部標註分類、9 支新測試 |
| 2 | `DocumentContextService` / `CursorMoverService` / `TextModifierService`（輸入欄位守衛） | 主 repo：`KeyboardViewController.swift:1751` 已擋「欄位變了就不貼」；**另一 agent 的 worktree 未提交版再加「存進歷史可找回」** | 部分 → **已補（未提交）** | 不動（避免與另一 agent 衝突） |
| 3 | `AutoDictionaryService` / `autoAddDictionary` / `Auto-added.` 通知 ＋ 可開關 | 有：`KeyboardViewController.swift:1212` `addTerm(source:output:)` ＋ `:1214`「已記住：…」＋ `CorrectionLearner`；**缺全域開關**（只有逐詞刪＋忽略清單） | 部分 | 本輪不動（要動 UI 與翻譯檔，衝突風險） |
| 4 | `Undo` / `handleUndo` / `performUndo`，**堆疊式**（`[TranscriptTracker] Undo failed: Stack is empty`） | **單層**：`KeyboardViewController.swift:42` `private var undoAction: UndoAction?` | 未做 | 建議下一輪（動同一支檔案，排在 P2/P3 合併後） |
| 5 | 跨 App bubble ＋ PiP ＋ 動態島 ＋ `UIBackgroundModes=[audio, external-accessory, remote-notification]` | iOS **零** PiP／動態島／overlay 程式碼；替代方案已有：背景 `audio` 工作階段、`↩` 指定 App 跳回、`[3,10,30,60]` 分鐘保持開啟 | **平台限制**（已用替代方案覆蓋大部分） | 不做（需平台可行性實測） |
| 6 | `RECORDING_LIMIT_SECONDS` ＋ 最後 1 分鐘倒數 | **已對齊**（見 §0 ✗1） | **已對齊** | — |
| 7 | `/transcription_history/*` 7 支 ＋ 組織／方案層保留期 | 刻意取捨：無帳號、歷史只在本機（`HistoryStore` `maxRecords = 500`）；唯一雲端同步是**字典**（iCloud KVS） | **刻意取捨** | 不做 |
| 8 | 鍵盤端 Sentry `SessionReplay` / 連續 profiler / ANR / WatchdogTermination | iOS **0** 個 crash/ANR 回報 SDK；只有 DEBUG 才編譯的本機 `os.Logger` | 未做 | **產品決策**（引入第三方 SDK 與隱私揭露，需 Micky 拍板） |
| 9 | 完整 Rime：8 schema ＋ 81.01 MiB 詞庫 ＋ 173.11 MiB `WordGrammar` n-gram | **Type 已有真注音 IME**：`Sources/UTUVOTypeCore/Zhuyin/ZhuyinEngine.swift:30`、詞庫 `ios/Keyboard/Resources/zhuyin.dat` = **3.345 MiB / 1,417 音節 / 173,428 詞條**；Typeless 的詞庫是 Type 的 **24 倍**；Type 無 collocation n-gram | **已做（規模較小）** | 不做（體積 ×24 不合理）；要再加精度是走模型不是走詞庫 |

---

## 2. 對齊的第一障礙不是功能，是分支

**主 worktree 的分支不是 iOS 的最新線。**

```
主 worktree  feat/macos-onboarding-experience @ 2a2d80b ─┐
                                                       ├─ 分岔點 7b28ff2
iOS 線         claude/ipad-dismiss-key      @ be25af8 ─┘
差異：ios/ 49 檔不同（4,869 insertions）、7 檔只存在 iOS 線
```

只存在 iOS 線的 7 個檔案：
`ios/Shared/ReturnApps.swift`（↩ 指定 App 跳回）、`ios/App/SystemDictation.swift`（Action Button／Siri 聽寫）、`ios/iOSTests/HexParityTests.swift`、`ios/iOSTests/LiveCleanupStyleBench.swift`、`ios/iOSTests/TypelessW3Tests.swift`、`ios/iOSUITests/HexParityUITests.swift`、`ios/iOSUITests/TypelessW3UITests.swift`。

→ **從主 worktree 開工的人，會以為「↩ 跳回」「Siri 聽寫」「Hex parity 測試」不存在。** 這比任何功能差距都更容易造成重複開發與錯誤決策。
→ **建議**：iOS 的工作一律在 iOS 線的 worktree 做（本輪用的就是 `products/utuvo-type-worktrees/type-typeless-align-20261120`，分支 `agy/typeless-align-20261120`，基於 `be25af8`）；主 worktree 留給 macOS／整合線。合併順序由 Micky 決定（本輪**未**動任何既有分支或 worktree）。

---

## 3. 本輪實作（可驗證）

### 3.1 收編另一條線的成果

`agy/type-voice-comparison-20261120`（P1 禁止／否定守衛、P2 切欄位不丟字、P3 首次引導、鍵盤記憶體防線、系統設定層引導）
已驗證（core 363/0、iOS BUILD SUCCEEDED）後 **commit `83a96cd`**，再 merge 進本分支（`25b0ac1`）。
之後所有改動都在這一條整合線上做。

### 3.2 失敗分類：讓「畫面有話」變成「程式也分得出」

| 檔案 | 改動 | 驗證 |
|---|---|---|
| `Sources/UTUVOTypeCore/VoiceFailure.swift`（新增） | 11 種失敗分類、`code`（穩定）、`isRetryable` / `needsUserAction`、`classify(asrErrorCode:hasRecognizedText:)`（1110 有沒有文字分開處理；216/301 不算錯） | `swift test --filter VoiceFailureTests` → **9/9 PASS** |
| `ios/Shared/VoiceBridge.swift` | `State` 新增 `errorCode: String?`（舊 state 檔相容，沒有就是 nil） | iOS 建置 |
| `ios/App/KeyboardVoiceHost.swift` | `fail(...)` 多一個 `failure:` 參數並寫入 `state.errorCode`；9 個失敗現場全部標註分類（麥克風權限／語音權限／開不起來／被占用／被拿走／全零／辨識器不可用／辨識中斷／雲端失敗／沒聽見） | iOS 建置 |
| `ios/Shared/UsageStats.swift` | `DailyUsage.failures`（**選填**，舊檔相容）、`UsageSummary.failureCounts` / `totalFailures`、`DailyUsageStore.recordFailure(code:)` | iOS 測試 |
| `ios/App/UsageStatsView.swift` | 「失敗紀錄」區塊：次數多的先看，標籤用 `VoiceFailureLabels` | iOS 建置 |
| `ios/Shared/VoiceFailureLabels.swift`（新增） | 分類代碼 → 短標籤（未知代碼原樣顯示，診斷頁看得出「有我們沒預期到的分類」） | iOS 測試 |
| `ios/iOSTests/VoiceFailureStatsTests.swift`（新增） | 記失敗、跨天彙總、**舊 usage-daily.json 沒有 failures 欄位仍然讀得出來** | iOS 測試 |

**設計原則**：使用者看得到的**既有**句子一字未改（那些措辭是調過的）；新增的只有機器可讀的分類層、診斷頁，以及 13 個新字串（失敗分類的短標籤）。

### 3.3 Undo 改成堆疊（Typeless 有 stack，我們只有單層）

| 檔案 | 改動 | 驗證 |
|---|---|---|
| `Sources/UTUVOTypeCore/UndoStack.swift`（新增） | 有上限的堆疊（預設 5 筆）：`push` / `pop` / `adjustTop`（背景整理改寫的是**最上面那一筆**，深度不變）/ `invalidate`（文件被改到不能復原時整個作廢） | `swift test --filter UndoStackTests` → **7/7 PASS** |
| `ios/Keyboard/KeyboardViewController.swift` | `undoAction: UndoAction?` → `undoStack`；復原鈕依堆疊是否有東西顯示；復原失敗時整個作廢；復原成功後**保留更早的筆**（它們的位置在被刪文字之前，不受影響） | iOS 建置 |

### 3.4 自動入詞的全域開關（Typeless 有 `auto_add_dictionary`）

| 檔案 | 改動 | 驗證 |
|---|---|---|
| `ios/Shared/AutoLearnSettings.swift`（新增） | 開關存 App Group（主 app 與鍵盤共用）、**預設開**（沒設定過≠false） | iOS 測試 |
| `ios/Keyboard/KeyboardViewController.swift` | `learnTyped` 先看開關；關掉就不再自動學（已學進去的詞仍在，可逐詞刪） | iOS 建置 |
| `ios/App/SettingsScreen.swift` | 「個人字典」區加 Toggle ＋說明 | iOS 建置 |
| `ios/iOSTests/AutoLearnSettingsTests.swift`（新增） | 預設開、可關、值落在 App Group | iOS 測試 |

---

### 3.5 驗證總表（本分支 `agy/typeless-align-20261120`）

| 檢查 | 結果 |
|---|---|
| `swift test`（核心全套，含新增 UndoStack 7 支、VoiceFailure 9 支） | **363 tests / 0 failures**（6 skipped） |
| iOS unit tests（`Type-iPhone-QA-20261113`，UTUVOTypeiOSTests） | **624 tests / 0 failures**（13 skipped）；含新增 `VoiceFailureStatsTests`、`AutoLearnSettingsTests` |
| `xcodebuild` UTUVOTypeiOS（iOS Simulator Debug） | **BUILD SUCCEEDED** |

> ⚠️ iOS 測試**不要**加 `CODE_SIGNING_ALLOWED=NO`：那會讓 Keychain 缺 entitlement
> （`errSecMissingEntitlement` −34018），`SharedKeychainTests` 整組紅掉，與程式無關。

---

## 4. 還沒做、但值得排的（依序）

1. **可觀測性**（差距 8）——引入 crash/ANR 回報 SDK 是產品與隱私決策，需 Micky 拍板。
   在此之前已完成的部分：失敗有穩定分類與代碼（§3.2）、真機上可看到各類失敗的次數（使用數據頁）。
2. **主 worktree 與 iOS 線的整合**（§2）——決定合併方向與時機（本輪只把成果收編到 iOS 線，沒有動主 worktree）。
3. **失敗的第��步反應**——麥克風被搶走時可以直接給「關掉其他 App 再試」的快捷鈕（分類已備好，只差 UI）。
4. **注音 collocation**（差距 9）——Typeless 用 55.28 MiB 的 `WordGrammar` n-gram 做連字預測；
   要不要為了繁中連詞放一個 55 MiB 的模型是產品與體積的取捨（目前 3.345 MiB 已涵蓋 173,428 詞條）。

---

## 5. 這份矩陣沒回答的（誠實邊界）

- 真機延遲、PiP 體感、記憶體實測、注音命中率：靜態證據不可得，需 `Micky 17PMX` 實測（`IPHONE-AB-TEST-SHEET.md`）。
- Typeless 雲端模型與 prompt：不可知，也不打算用破解取得。
- 兩邊「使用者感受」的差距：需要同一支手機、同一個備忘錄欄位的並排實測，不是逆向能給的。
