# UTUVO Type iOS 0.2.1 — App Store 送審資料（2026-09-23）

> App Store Connect 已有 0.2.1 草稿；以下內容對齊本機 build 20。正式 IPA 匯出與上傳仍需 iOS Distribution 簽署。

## App 紀錄（Micky 在 ASC → 我的 App → ＋ 新增 App）
| 欄位 | 值 |
|---|---|
| 平台 | iOS |
| 名稱 | UTUVO Type（被佔用就用「UTUVO Type 語音輸入」） |
| 主要語言 | 繁體中文 |
| 套件 ID | com.utuvo.type.ios（XC com utuvo type ios） |
| SKU | utuvo-type-ios |
| 使用者存取權限 | 完整存取權限 |

## 價格與分類
- 免費（macOS 版開源免費，iOS 同）；所有地區
- 主要類別：生產力工具；次要：工具程式
- 分級：全部「無」→ 4+
- 版權：2026 UTUVO
- 出口合規：不使用非豁免加密（Info.plist 已設 `ITSAppUsesNonExemptEncryption=false`）

## 網址
- 隱私權政策：https://mickyyang-1407.github.io/utuvo-type/privacy/
- 技術支援：https://github.com/mickyyang-1407/utuvo-type/issues
- 行銷：https://mickyyang-1407.github.io/utuvo-type/

## 繁體中文
- **副標題**（≤30）：說話就打字的光球鍵盤
- **宣傳文字**（≤170）：在任何 app 裡點一下光球，說話就變成整理好的文字。可以直接翻譯、用說的改寫選取文字；裝置端優先，不需註冊 UTUVO 帳號、不追蹤。
- **關鍵字**（≤100）：語音輸入,聽寫,鍵盤,語音轉文字,口述,翻譯,打字,中文,備忘,逐字稿
- **描述**：
```
UTUVO Type 讓你用說的打字——在任何 app 裡。

點一下鍵盤上的光球開始說話，光球會跟著你的聲音動；說完再點一下，整理好的文字就出現在游標的位置。語音工作階段尚未開啟時，會先切到 UTUVO Type 開啟麥克風；點 iOS 左上角的返回按鈕回到原本的 app，再從鍵盤開始說話。工作階段仍開啟時，再次聽寫不用重複切換。

・幾乎任何 app 都能用：訊息、LINE、Mail、備忘錄、瀏覽器……切到 UTUVO Type 鍵盤就行（密碼欄等 iOS 限制的欄位除外）。
・自動整理：去掉「嗯、呃、那個」這類贅詞，依停頓補上逗號與句號，照你的個人字典替換專有名詞。
・說出要怎麼改：選取一段文字，點光球說「改成正式一點」「加上時間」，就地改寫。
・長按光球翻譯：滑到語言放開，說中文、打出英文或日文（語言可自選，最多五種）。
・辨識不準就地改：點光球左邊的 EN、繁（注音或拼音）、简（拼音）直接打字修正，不用切回系統鍵盤。
・歷史：每一次聽寫都留在手機上，可搜尋、加星號、一鍵複製。

隱私是預設值
・裝置端辨識優先；可設定「只用裝置端辨識」，音訊就永遠不離開手機。
・不需註冊 UTUVO 帳號；沒有分析、廣告或追蹤。
・不設定雲端 key 時，改寫與翻譯使用可用的裝置端功能。若你啟用自備 key 的雲端服務，逐字稿、你選取的文字與相關個人字典詞條可能會送到你選的供應商；另外開啟欄位脈絡後，也會附上游標前受限長度的文字。不會把錄音送給該服務。
・程式碼開源，每一句隱私說明都能查證。

關於「允許完整存取」
iOS 不讓鍵盤使用麥克風，所以鍵盤會請 UTUVO Type app 代為錄音；點光球後會先切到主 app，請用 iOS 左上角的返回按鈕回到剛才使用的 app。允許完整取用可讓鍵盤使用共用資料夾與你選擇啟用的網路服務。鍵盤不會記錄你用其他按鍵打的字；自備 key 的雲端功能只送文字、不送錄音。
```

## 简体中文（zh-Hans）
- **副标题**（≤30）：说话就能打字的光球键盘
- **宣传文本**（≤170）：在任何 App 里点一下光球，说的话就变成整理好的文字。支持边说边翻译、用说的改写选中的文字；设备端优先，无需注册 UTUVO 账号、不追踪。
- **关键词**（≤100）：语音输入,听写,键盘,语音转文字,口述,翻译,打字,拼音,笔记,转写
- **描述**：
```
UTUVO Type 让你用说的来打字——在任何 App 里都可以。

点一下键盘上的光球开始说话，光球会随着你的声音律动；说完再点一下，整理好的文字就出现在光标处。语音会话尚未开启时，会先切换到 UTUVO Type 打开麦克风；点击 iOS 左上角的返回按钮回到刚才使用的 App，再从键盘开始说话。会话仍在运行时，再次听写不必重复切换。

・几乎所有 App 都能用：微信、QQ、邮件、备忘录、浏览器……切换到 UTUVO Type 键盘即可（密码框等 iOS 限制的输入框除外）。
・自动整理：去掉“嗯、呃、那个”之类的口头禅，根据停顿补上逗号和句号，并按你的个人词典替换专有名词。
・说出要怎么改：选中一段文字，点光球说“改得正式一点”“加上时间”，直接原地改写。
・长按光球翻译：滑到目标语言松开，说中文、出英文或日文（语言可自选，最多五种）。
・识别不准时直接改：点光球左边的 EN 或 简（拼音）直接打字修正，不用切回系统键盘。
・历史记录：每次听写都保存在手机上，可搜索、加星标、一键复制。

隐私是默认设置
・优先使用设备端识别；打开“只用设备端识别”后，音频永远不会离开手机。
・无需注册 UTUVO 账号；没有统计分析、广告或追踪。
・不设置云端 key 时，改写和翻译使用可用的设备端功能。若启用自备 key 的云服务，语音识别出的文字、你选中的文字及相关个人词典词条可能会发送到所选服务；另外开启输入框上下文后，也会附上光标前长度受限的文字。录音不会发送给该服务。
・代码开源，每一条隐私说明都可以查证。

关于“允许完全访问”
iOS 不允许键盘使用麦克风，所以键盘会请 UTUVO Type App 代为录音；点击光球后会先切换到主 App，请用 iOS 左上角的返回按钮回到刚才使用的 App。允许完全访问可让键盘使用共享文件夹和你选择启用的网络服务。键盘不会记录你用其他按键输入的内容；自备 key 的云端功能只发送文字，不发送录音。
```

## English (U.S.)
- **Subtitle**: Speak, and it types for you
- **Promotional text**: Tap the orb in any app and your words appear as clean text. Translate as you speak, or say how to change a selection. On-device first — no UTUVO account, no tracking.
- **Keywords**: dictation,voice typing,keyboard,speech to text,transcribe,translate,voice notes,chinese,type
- **Description**:
```
UTUVO Type lets you type by speaking — in any app.

Tap the orb on the keyboard and start talking; the orb moves with your voice. Tap again and clean, finished text lands at your cursor. When a voice session is not open, iOS opens UTUVO Type to start the microphone; tap the iOS back button in the upper-left corner to return to the app you were using. Further dictation does not switch apps while the session stays open.

• Works almost everywhere: Messages, LINE, Mail, Notes, Safari… just switch to the UTUVO Type keyboard (except fields iOS reserves, like passwords).
• Cleans up as you go: removes filler words, adds commas and full stops from your pauses, and applies your personal dictionary.
• Say how to change it: select some text, tap the orb and say "make it more formal" — it's rewritten in place.
• Hold the orb to translate: slide to a language and let go. Pick up to five languages.
• Fix it on the spot: tap EN, 繁 (Zhuyin or Pinyin) or 简 (Pinyin) beside the orb to type a correction — no need to change keyboards.
• History: every dictation stays on your iPhone — searchable, starrable, one tap to copy.

Private by default
• On-device recognition first; turn on "Only use on-device recognition" and your audio never leaves the phone.
• No UTUVO account, analytics, ads, or tracking.
• Without a cloud key, editing and translation use available on-device features. If you enable an optional cloud service with your own key, recognized or selected text and relevant personal dictionary entries may be sent to that provider. If you also turn on field context, a bounded excerpt before the cursor is included. Audio is not sent to that service.
• Open source — every privacy claim can be checked.

About "Allow Full Access"
iOS doesn't let keyboards use the microphone, so the keyboard asks the UTUVO Type app to record for it. After tapping the orb, use the iOS back button in the upper-left corner to return to the app you were using. Allow Full Access so the keyboard can use its shared app-group data and any network features you choose to enable. The keyboard never records what you type with other keys; optional cloud features send text, not audio, to the provider you select.
```

## 審查備註（App Review Information → Notes）
```
No UTUVO account or login is needed. Optional cloud cleanup and translation require the user's own provider API key.

How to test the keyboard:
1. Settings > General > Keyboard > Keyboards > Add New Keyboard > UTUVO Type, then turn on "Allow Full Access".
2. Open any app with a text field (e.g. Notes or Messages), switch to the UTUVO Type keyboard with the globe key.
3. Tap the orb in the middle of the keyboard. When no voice session is open, UTUVO Type opens to start the microphone (iOS does not allow keyboard extensions to use the microphone). Tap the iOS back button in the upper-left corner to return to the app you were typing in. Speak, then tap the orb again; the text is inserted at the cursor. While the session stays open, further dictation does not switch apps.
4. Long-press the orb and slide to a language to dictate-and-translate.

Why "Allow Full Access": the keyboard and the app share an App Group on the device to pass the start/stop command and transcript. If the user enables optional cloud cleanup or translation with their own API key, recognized or selected text and relevant personal dictionary entries may be sent to that provider. An explicitly enabled field-context setting also sends a bounded excerpt before the cursor. Audio is not sent to the cleanup provider. The keyboard does not record or log text entered with other keys. iOS may send audio to Apple for speech recognition when the selected recognition route uses Apple's servers.

Why the "audio" background mode: while a keyboard voice session is open, the app keeps the microphone running in the background so the keyboard can dictate in another app. The session shows the system microphone indicator and normally closes after 3 minutes without keyboard activity or dictation. The user can explicitly extend this session to 10 minutes from the session screen or end it there at any time.

The main app can also be used on its own: tap the orb on the "聽寫" (Dictate) tab.
```

## What's New in 0.2.1

### 繁體中文
鍵盤輸入與智慧整理更順暢，能更好地修正口吃、重複與改口。持續使用鍵盤時，語音工作階段不會因為暫時沒說話就太早結束；也可為本次延長到 10 分鐘。未開啟語音工作階段時，仍請用 iOS 左上角返回鍵回到原本的 App。

### 简体中文
键盘输入与智能整理更顺畅，能更好地修正结巴、重复和口误。持续使用键盘时，语音会话不会因为暂时没说话就过早结束；也可将本次会话延长到 10 分钟。语音会话尚未开启时，仍请使用 iOS 左上角的返回按钮回到原来的 App。

### English (U.S.)
Typing and dictation cleanup feel smoother, with better correction of stutters, repetitions, and self-corrections. The voice session now stays open while you keep using the keyboard, and you can extend this session to 10 minutes. When no voice session is open, use iOS's back button to return to your app after starting the microphone.

## App Privacy（營養標籤，網頁）
- 資料類型：**音訊資料 → 錄音**（裝置端不支援時由 Apple 伺服器辨識；我們不收集、不保存）
  - 用途：App 功能；不與身分連結；不用於追蹤
- **新增建議：使用者內容 → 其他使用者內容**。選配智慧整理會把逐字稿，以及另外開啟後的欄位脈絡，直接傳給使用者選的 Gemini、Groq、百鍊或自訂 API。自訂 endpoint 的保留政策不可由本 App 保證；依 Apple 的定義，若供應商可在處理即時請求後繼續讀取，必須申報。保守以「收集／App 功能／可能與使用者身分連結（供應商帳號 API key）／不用於追蹤」準備，登入 ASC 後按現有頁面選項核對並發佈。
- 其他：無 UTUVO 帳號、分析、廣告識別碼或追蹤。Apple Speech 自行收集的資料應依 Apple 官方說明與既有音訊標籤再核對；不要自行聲稱 Apple 絕不保留。
- Apple 指南：https://developer.apple.com/app-store/app-privacy-details/ （特別是 Data collection、Types of data、Examples）；操作：https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy 。App Privacy 問卷只能在 ASC 網頁處理；公開標籤應在正式送審前更新。
- 追蹤：否

## 截圖（6.9 吋 1320×2868，iPhone 17 Pro Max 模擬器）
`release/ios-0.2.1/screenshots/`：01 主畫面、02 聆聽中光球、03 訊息 app 內鍵盤錄音、04 長按翻譯、05 歷史
