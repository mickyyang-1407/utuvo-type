# UTUVO Type / Typeless 對標

更新：2026-09-23。這份對標分開記錄可由官方資料確認的 Typeless 行為、UTUVO Type 已有能力，以及仍未對齊的部分。Typeless 沒有公開其模型、prompt、資料管線細節；下面不推測它未公布的內部實作。

## 主要差異與目前狀態

| 能力 | Typeless 公開資訊 | UTUVO Type 現況 | 差距／後續 |
|---|---|---|---|
| 聽寫流程 | 一次開始／停止；完成後在原欄位給整理結果。iOS 文件說鍵盤有時會短暫打開 Typeless app 取得麥克風，回到原 app 後即可使用。 | Android 與 Mac 在原流程錄音；iOS 由主 app 使用麥克風、把 partial/final 送回鍵盤，final 先貼入，背景整理通過檢查才替換。 | iOS 返回宿主 app 的自動化仍受平台限制；不恢復曾導致退件的私有 API。Typeless 文件未證明它會程式化自動返回宿主 app。 |
| 語音辨識 | Typeless 說明其轉錄在雲端執行，主打即時與準確度。 | iOS 預設裝置端優先，可選 Apple Speech 雲端辨識；Android 預設已下載的裝置端語音包，可明確選 Android 標準 SpeechRecognizer（系統服務可能串流到遠端）；macOS 預設本機，手動選百鍊後即時把 PCM 串流到設定的 ASR endpoint。iOS／Android 缺少裝置端語言模型時沿用原有雲端備援，畫面會顯示。 | 三平台都保留本機優先；Apple Speech／Android 系統服務的實際執行路徑仍由平台／服務決定。三者都不是 UTUVO 自營的單一雲端語音端點。 |
| 自然整理 | 官方列出改口、贅詞、重複語、口語重排與常見格式整理。 | 三平台共用方向：保留原意與事實、整理自我修正／贅詞、允許有界自然改寫；輸出檢查拒絕無關回答、過度刪除、擴寫與錯誤數字。手機逐字稿先貼，背景回覆只有通過把關且原文仍在游標前時才替換。 | Typeless 實際模型和 prompt 未公開，不能確認兩者使用同一種理解策略；需以同一批真實錄音做盲測，才能比較品質。 |
| 音訊與脈絡 | Typeless 自述雲端會將音訊和有限 App／欄位脈絡一起處理，回傳後丟棄；這是廠商聲明。 | 選配雲端辨識把音訊交給 Apple Speech、Android 系統語音服務或使用者配置的百鍊；整理服務收到逐字稿，並可另行選擇提供有界的欄位脈絡。原始錄音不轉送給整理 LLM、不落地保存。 | UTUVO 尚未把原始音訊和欄位脈絡一併送到同一整理模型。雲端語音與 BYOK 整理是分段服務。 |
| App／欄位脈絡 | 官方說明會使用目前 App 與相關欄位內容。 | 預設關閉。Android 傳 App 名稱和游標前最多 500 字；macOS 使用者開啟「附帶有限的周邊 context」後，提供已知 App／語氣提示和最多 600 字；iOS 鍵盤只可取得至多 500 字欄位前文，無法公開讀取宿主 App 名稱。各平台都把 context 當成不可信輸入並限制分隔符。 | iOS 缺 App 名稱；不讀完整文件／頁面。 |
| 個人化 | 官方表示會學習抽象的語氣／風格模式；未公布記憶格式與訓練方法。 | 三平台有個人詞彙／詞庫；Mac 有 App preset。Android 在使用者開啟欄位脈絡後，會在本機記住最近 24 個 App，並可為各 App 編輯／清除語氣提示；之後每次仍要開啟欄位脈絡才會帶入。 | iOS 無公開宿主 App 識別能力，不能自動套用 App preset；Android／Mac 設定各存在該裝置，沒有跨裝置同步或 Typeless 所述的抽象風格學習。 |
| 語言和輸入整理 | App Store 說支援 100 多種語言、列表／Email 等格式。 | iOS Speech 可選多種語言；Android 語音主路徑目前以繁體中文為主；Mac 支援設定語言與多個 formatter。prompt 支援段落、清單和自然標點。 | Android 語言廣度、手機 per-app 格式、說話時的編輯命令仍需逐項實作和驗證。 |
| 價格與設定 | Typeless 提供自有服務；其零保留及第三方夥伴政策屬其公開承諾。 | 雲端整理使用者自備 key／端點，沒有 UTUVO 伺服器或集中帳號。每種雲端語音路徑會在各平台標出實際服務；雲端偏好預設關閉。 | BYOK 的設定成本高於 Typeless；未建立 UTUVO 自營語音服務，也不聲稱各雲端供應商有相同保留政策。 |

## 本輪落地

- 三平台 prompt 允許忠於原意的自然重排和口語整理，輸出把關可接受適度中文擴展，同時拒絕長逐字稿的不相關回覆、額外事實及提示詞分隔符外漏。
- iOS 加入 Apple 雲端 Speech 選項（預設關閉；「只用裝置端」優先），iOS 和 Android 加入明確關閉的欄位脈絡選項；Mac 原有本機／百鍊選擇與脈絡開關保留。
- iOS 欄位脈絡僅取最近 500 字；主 app 收到後即從共用指令檔刪除，辨識定稿後清掉暫存字串。所有 context 只在該設定開啟時附上整理請求。
- Android 新增本機 App 語氣檔設定；只有欄位脈絡已開啟且欄位可收集脈絡時才記錄 App，最多 24 個；自訂語氣只在脈絡開關開啟時附上整理請求，不含宿主 package ID，也不跨裝置同步。
- 各平台整理先顯示可用辨識結果，再於背景有限時修正；Android 預熱與整理分離、暫時失敗不重送，同一 App 連續聽寫不重寫語氣檔。Mac 本機 Smart 已貼出文字後的修正有真正的四秒上限，慢模型逾時後不再卡住背景任務或晚到覆寫；使用內建本機 editor 時在錄音期間啟動模型，並等到 loopback 健康檢查通過才發送整理請求，避免冷啟動全落在停錄後。雲端整理在錄音時用不含逐字稿和 key 的 HEAD 建立連線。
- iOS 智慧整理診斷只在背景寫入結果、耗時、服務與輸入／輸出字數；不再把逐字稿全文複製到診斷偏好設定。Android 先把可用的背景修正送回輸入欄，再寫相同的精簡診斷。兩者都在下一次寫入時清除舊診斷項目的全文欄位；正常聽寫歷史功能不受影響。
- 09-23 使用者追加三機實測安裝後，現有工作樹已在 Mac、Micky 17PMX iPhone 和 Pixel 7 覆蓋安裝並啟動；Mac／Pixel 的顯示版號仍沿用 0.1.4／0.1.0，安裝內容以建置雜湊識別，iPhone 為本機開發簽署的 0.2.1 (19)。沒有送審、建立 DMG、改版號、Git commit 或 push；這些實測安裝不等於公開 release。
- 09-23 追加口吃／改口修正：三平台背景模型現在讀完整逐字稿，立即輸出的本機整理版用於安全替換把關；停頓符號隔開的高訊號重複先在本機清掉。修正版再次安裝三台。Mac 原本設 Fast、沒有執行 Smart，現已切 Smart 並啟用已配置的百鍊整理；Pixel 7 沒有 Gemini key，目前只有本機規則會生效，雲端整理需在 App 內設定 key。真實語音品質與延遲仍待實測。

## 來源與可信度

- Typeless [Data Controls](https://www.typeless.com/data-controls)：雲端轉錄、context 和資料留存是 Typeless 自述，並非獨立稽核結論。
- Typeless [Personalization](https://www.typeless.com/help/quickstart/personalization)：其「抽象語氣模式」與不保留實際內容是廠商自述；未公開內部模型與記憶格式。
- Typeless [iOS App Store 描述](https://apps.apple.com/us/app/typeless-ai-voice-keyboard/id6749257650) 與 [iOS App Switching 說明](https://www.typeless.com/help/release-notes/ios/when-does-app-switching-happen)：使用者可見功能與返回流程。
- Apple [Speech recognition request](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition)：只有要求裝置端時，才會阻止音訊經網路傳送；Apple Speech 實際能力另受語言／模型支援限制。
- Android [SpeechRecognizer API](https://developer.android.com/reference/android/speech/SpeechRecognizer)：官方指出標準辨識器通常會把音訊串流至遠端伺服器；具體服務由裝置實作提供。
- Apple [App Review Guideline 4.4.1](https://developer.apple.com/app-store/review/guidelines/#extensions)：鍵盤 extension 不得啟動 Settings 以外的其他 app。UTUVO 不以私有 API 繞過這個限制。
