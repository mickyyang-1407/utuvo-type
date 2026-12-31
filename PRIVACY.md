# PRIVACY — UTUVO Type

> 本機 deterministic 路徑不聯網；百鍊是明確可切換的選項。App 不寫秘密，
> 不收集截圖，且不保存完整螢幕內容。

## 聽寫提示詞（Mac、iOS、Android）

辨識器可使用個人字典和已開啟詞庫的詞彙。最近七天自動學到的正確寫法最多優先列三個，刪除後不再從該筆紀錄取詞。開啟欄位脈絡後，裝置會用游標附近文字與欄位提示比對既有詞彙，最多再優先列六個。Mac也會比對視窗標題，Mac與Android會比對App名稱。

使用雲端辨識時，服務可收到排好順序的詞彙。這項排序不會把欄位原文、視窗標題或截圖附到辨識請求。智慧整理及合併辨識與整理的模式仍依原有設定使用有限的欄位脈絡。

## Android 0.3.22原始碼版

**錄音送到哪裡？** 預設用手機的語音服務。裝置端語音包可用時，鍵盤可在手機辨識。若使用系統語音服務，是否聯網由該服務決定。缺少金鑰時，可以明選這次只用手機語音。這次不會傳給另設的雲端服務，也不會附上欄位脈絡或個人字典提示詞。另開啟雲端辨識後，繁中聽寫也會把錄音和提示詞傳給可用的雲端服務。錄音中可能分段上傳，也可能整段送出。取消可以停止後續傳送，已送出的資料無法收回。設定頁的語音測試會將錄音及辨識提示詞傳給開始測試時顯示的服務。提示詞可能包含個人字典詞條。再按一次或滿30秒就送出。關閉雲端辨識、改選服務或離開設定頁會取消這次測試。鍵盤聽寫時，Android系統語音服務也可能收到辨識提示詞。

**何時會換服務？** 備援預設關閉。啟用後，主服務缺少金鑰或不支援語音，錄音可以直接交給備援。遇到401、403、408、429、5xx或連線失敗時，語音辨識可把錄音和提示詞、智慧整理可把逐字稿、相關詞條與整理偏好，各交給最多一家備援服務。欄位脈絡不會傳給備援。

**哪些文字會離開手機？** 開啟欄位脈絡後，雲端智慧整理只會把App名稱、欄位及App語氣、游標前最多500字、游標後最多200字、欄位提示最多120字附給你選的主服務。手機也會用這些資料為既有提示詞排序。幫我寫、改寫及提問的文字只送給智慧整理所選的服務，與自動整理開關分開。翻譯預設使用相同服務。若該服務無法使用，你可以另行指定百鍊只做翻譯。改選主服務或更換相關金鑰後，需重新指定。錄音提示顯示語音辨識服務。改寫文字會交給「智慧整理」選定的服務，兩者可能不同。即使關閉欄位脈絡，使用「幫我寫」、改寫或提問時，仍可能傳送口述指示與選取的文字。改寫也可能傳送你指定的整段或全部文字。「幫我寫」另會附上游標前最多500字。另存百鍊金鑰不會切換服務。選定服務無法使用或翻譯失敗時，會嘗試在手機翻譯，首次使用可能需要下載模型。

**哪些內容會留在手機？** 鍵盤在辨識出的密碼或驗證碼欄位停用語音。切換輸入框或收起鍵盤後，晚到的翻譯和翻譯失敗時的原文都不會貼入新欄位。錄音壓縮時只在沒有檔名的暫存空間寫入音訊。歷史預設不限時間。歷史可保存原始辨識文字與當時插入的結果，最多500筆。即使未插入文字，切換欄位或收起鍵盤時也可能留下口述內容。稍後收到的寫作結果可補進同一筆。選擇24小時後，系統會安排自動清除。重新開機並解鎖後，App收到系統通知就會補清並重新排程。若系統延後執行或儲存空間不足，App或鍵盤下次啟動及讀寫歷史時會再試。選擇不保留會清掉舊紀錄並停止新增，使用次數等統計另計。

## Android 0.3.22 source build

**Audio.** The keyboard uses the phone’s speech service by default. It can recognize speech locally when the on-device language pack is available. The system speech service may use the network. If a key is missing, choosing phone speech for one turn skips all separately configured cloud providers and omits field context and personal dictionary hints for that turn. If you also enable cloud recognition, Traditional Chinese dictation can send audio and vocabulary hints to a cloud provider in segments while you record or as a whole recording. Cancelling stops future uploads. It cannot recall data already sent. The Settings speech test sends audio and recognition hints to the provider shown when the test starts. Hints may include personal dictionary entries. Tap again to send it, or it sends after 30 seconds. Turning cloud recognition off, changing providers or leaving Settings cancels the test. During keyboard dictation, Android’s speech service may also receive recognition hints.

**Failover.** Failover is off by default. When enabled, a backup may receive audio directly if the selected provider lacks a key or cannot recognize speech. After a connection failure or a 401, 403, 408, 429 or 5xx response, speech recognition can send audio and hints to one backup, and Smart Refine can send the transcript, relevant terms and editing preferences to one backup. Field context is excluded from backup requests.

**Text.** With field context enabled, only the selected Smart Refine provider receives the app name, field and app tone, up to 500 characters before the cursor, 200 after it and 120 from the field hint. The phone can also use these details to rank existing vocabulary hints. Writing, rewriting and questions use only the provider selected under Smart Refine, even when automatic refining is off. Translation uses that provider by default. If it is unavailable, you can explicitly select DashScope for translation only. Changing the primary provider or either key clears that choice. The recording indicator shows the speech recognition service. Rewriting uses the provider selected under Smart Refine. These services may differ. Even with field context turned off, writing, rewriting and questions may send your spoken instructions and selected text. Rewriting may also send the paragraph or all text you specify. Help Me Write includes up to 500 characters before the cursor. Saving a DashScope key does not change the selection. If the selected service is unavailable or translation fails, the keyboard tries on-device translation. First use may require downloading a model.

**Storage and input fields.** Voice features are disabled in detected password and verification-code fields. Switching fields or dismissing the keyboard prevents a late translation or its original text from being inserted in another field. During compression, audio is written to temporary storage with no directory entry. Local history has no time limit by default. History can store up to 500 entries with the original transcript and the result initially inserted. If you switch fields or close the keyboard, words you spoke may be saved even if they were not inserted. A writing result that arrives later can update the same entry. Selecting 24 hours schedules deletion automatically. After a restart and unlock, the app checks for expired entries and reschedules deletion when Android notifies it. System delays or insufficient storage can postpone removal. The app retries when it or the keyboard starts, or when you access history. Choosing no history clears existing entries and prevents new ones. Usage counts are separate.

## iOS 原始碼分支的資料流（尚待發布）

本節說明本分支新的 iOS 本機／雲端模式；下方里程碑與 macOS 的歷史說明不應當成 iOS 的現行路由規則。

- **本機模式**：音訊與待整理文字不送到辨識／整理服務；鍵盤透過主 App 的背景語音工作階段使用裝置端辨識與可用本機模型。
- **雲端模式**：錄音只在已授權雲端辨識時送到選定 ASR 服務；待整理文字與選取的詞彙提示送到選定文字服務。兩個服務可分開選，不會自動改用其他已存 key。
- **舊設定遷移**：只儲存文字整理 key 不會自動取得錄音上傳授權；原本只用裝置端的選擇保留。
- **欄位脈絡**：預設關閉。開啟後最多提供游標前 500 字、後 200 字與有上限的欄位提示；密碼等敏感欄位由既有欄位保護規則排除。不讀取螢幕截圖，也不宣稱取得 iOS 宿主 App 名稱。
- **儲存**：key 使用共用 Keychain；歷史依使用者保留設定保存原始辨識與最終輸出。診斷保存階段、服務、時間、字數與結果，不保存逐字稿內容或 key。既有 iCloud 字典同步是獨立功能。

操作方式見 [iOS 使用者手冊](docs/USER-GUIDE-iOS.md)，實作與驗證限制見 [路由說明](docs/IOS-DICTATION-ROUTING.md)。

## 本里程碑（M0）的現實

- **離線可用**：核心、測試、benchmark 與 Fast 整理全部可離線跑；
  只有百鍊 backend 會送出明確選定的音訊／prompt。
- **不寫秘密**：`config/*.example.json` 只能放結構示範；
  真實 `config/routing.json` 由 M2 之後在使用者的機器上手動建立，
  永遠**不**進 git。
- **不收集截圖**：M1 之後即使做「應用上下文」，也只取 foreground bundle id、
  focused field token、selected text、bounded surrounding context
  （明確需要時才開）。

## 未來會接觸的個資邊界

| 資料 | 用途 | 預設 |
|---|---|---|
| 語音 PCM | ASR 輸入 | 記憶體串流；為本機 process 需要時短暫寫入 session CAF，完成後刪除 |
| ASR transcript | 排版輸入 | 保留為 raw fallback；M3 才考慮落地 |
| 應用 bundle id | 路由 / 字典切換 | 記憶體內 limited context |
| 選取文字 | Edit Selection 模式 | bounded、記憶體，不讀整個 field/螢幕 |
| 字典 | 個人詞彙 | 使用者檔案，雲端 formatter 預設不夾帶個資 |
| 視窗標題、網頁網域＋路徑（不含查詢參數與帳密）、欄位提示文字 | 整理時判斷語氣與格式（2026-10-13） | 跟「附帶有限的周邊 context」同一個開關，預設關；有長度上限；設定裡列出的網站（預設含密碼管理器、登入、付款頁）完全不送，只留 App 名稱 |
| 貼上後那段文字的修改 | 「從你的修改學字典」：只在本機比對，留下「原字→改後」短詞當建議（2026-10-13） | 預設開、可關；欄位文字不保存、不送出；大幅改寫不學；密碼欄不讀 |
| 使用數據 | 設定 →「使用數據」頁：字數、說話秒數、次數（每天一筆）（2026-10-13） | 只存數字、不存文字，只在這台 Mac |
| Ask anything 的問題與選取文字 | 送到使用者自己設定的整理服務（Groq／Gemini／百鍊／Claude／自訂）取得回答或改寫（2026-10-13） | 只在按下 Ask anything 快捷鍵時送；選取文字有 12,000 字上限 |

## macOS App 會建立的網路連線

以下是程式碼裡實際存在的連線；除了軟體更新與iCloud字典同步，其他都要使用者明確選擇服務並提供自己的key。

| 連線 | 送出什麼 | 預設 | 怎麼關 |
|---|---|---|---|
| 軟體更新（Sparkle，Mac 0.1.13起） | 向`https://mickyyang-1407.github.io/utuvo-type/appcast.xml`取更新資訊；`SUEnableSystemProfiling`關閉，不送系統資訊 | 開 | 設定→一般→軟體更新 |
| iCloud鍵值儲存 | 個人字典，跟iPhone版同步 | 有iCloud權限的簽署版本、且已登入iCloud時開 | 登出iCloud或在系統設定關閉該App的iCloud |
| 百鍊／DashScope | 語音辨識：麥克風音訊；文字整理：辨識結果與（開啟時）有限的周邊context | 關 | 不選百鍊即可 |
| 智慧整理／Ask anything（Gemini、Groq、百鍊、Claude、自訂端點） | 辨識結果、相關字典詞、（開啟時）有限的周邊context；Ask anything送問題與選取文字 | 關 | 不設定key或不開智慧整理 |
| Groq雲端辨識 | 每次聽寫的錄音（最長300秒） | 關 | 設定裡關閉雲端辨識 |
| 本機引擎安裝 | 下載Python套件與模型 | 只在按下「安裝本機引擎」時 | 不按即可 |

## 雲端 formatter 的邊界

- 預設 `qwen3.7-flash`，`enable_thinking=false`、`stream=true`、
  temperature ≈ 0、bounded output、content-only parsing。
- 提示詞明確禁止 reasoning content、hallucinated facts、JSON、
  code fences、`<think>`。
- fallback：`qwen3.7-flash → qwen3.6-flash → qwen3.5-flash`。
- `qwen3.7-plus` 為 opt-in（高品質／長／deep）；從不自動升級。
- `qwen3.7-max` 不在普通口述範圍。

## 不可做的事

- 把任何 API key、token、webhook URL commit 到任何 repo
- 把客戶資料／個資／未公開母帶送進雲端 formatter
- 在使用者不知情時自動下載模型權重
- 用「聽起來合理」的方式填 latency／準確率數字

## 事故處理

一旦發現任何 commit 內含秘密或個資：

1. 立刻停 push
2. 用 `git filter-repo` 或 BFG 清掉歷史
3. 撤銷／rotate 對應 key
4. 在 repo issue 補一筆 audit log
