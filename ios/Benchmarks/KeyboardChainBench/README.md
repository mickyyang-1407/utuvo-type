# KeyboardChainBench — 鍵盤整條流程量測（Mac）

在 Mac 上用**產品本身的原始碼**把測試音檔跑過鍵盤那條路，量每一步的字錯率、專有名詞、關鍵詞與延遲：

1. `s0` 辨識定稿：`SpeechEngine.start`（新引擎 SpeechTranscriber，含 TraditionalFixer／站名救援）
2. `s1` 停頓補標點：`SilenceDetector`＋`PausePunctuator`＋`PunctuationGuard`
3. `pasted` 鍵盤貼出：`TextPipeline`（台灣用語、字典、英文專名、數字）
4. `final` 背景整理：`SmartCleanup.refine`（沒 key＝Apple Intelligence；失敗退同音校正），有換才再過 `TextPipeline`

`Sources/KeyboardChainBench/Product/*.swift` 與 `Sources/UTUVOTypeCore` 都是指向 repo 原始碼的符號連結；產品碼零修改，只在 `Shims.swift` 補一個 UIKit 專用型別的空殼（量測路徑用不到）。不讀寫 Keychain、不寫 App Group 偏好（key 當作沒有、字典與紀錄都用注入的）。

## 用法

```bash
cd ios/Benchmarks/KeyboardChainBench && swift build
```

```bash
.build/debug/KeyboardChainBench --clips ~/Library/Caches/UTUVOTypeASRBench/clips-zhTW-v1 --out results/run.json --conditions C0,C1
```

- `C0`＝沒有個人字典；`C1`＝個人字典放 `manifest.json` 的 17 個詞（設定頁「詞彙」模式）。
- 音訊照實際說話速度餵（延遲才真實）；`--fast` 不等速。`--only s1_,m` 只跑檔名開頭符合的段落。結果檔已存在時會接著跑沒做過的段落。
- `CHAIN_BUDGET=30` 覆寫產品整理的 4 秒上限（量「跑得完時的品質」；結果檔裡有每段實際耗時，可換算 4 秒上限會丟掉多少）。
- `probe-cleanup [次數] 文字...`：不設上限直接量 Apple Intelligence 整理一段要多久。
- `--cloud groq|gemini|dashscope`：雲端辨識模式（產品 `KeyboardVoiceHost` 的 `.cloud` 分支）：Apple 辨識＋停頓標點後，整段錄音轉 16 kHz 用 `CloudASR.transcribe`（同一份熱詞、同一個逾時上限）重辨識，成功就取代 Apple 的定稿再走貼出／整理；失敗用 Apple 的。結果檔多 `cloud`／`cloudOutcome`／`tCloud` 三欄，報表多一列「雲端辨識」、放開→貼出的時間含雲端。
- `probe-cloud <groq|gemini|dashscope> <音檔.wav> [zh-TW]`：真 key 第一次打時用——不設上限打一次，印 HTTP 狀態、回應本體前 2000 字與 `parse` 結果（不印 request，header 有 key）。
- key 只從 `~/.config/utuvo-type-bench/keys.env`（700 目錄）讀：`GROQ_API_KEY=`、`GEMINI_API_KEY=`、`DASHSCOPE_API_KEY=`。**不要**放 `~/.config/ai-pipeline/.env`（寫手 lane 會載入）。
- `replay-pasted <舊結果.json> <新結果.json>`：辨識不重跑，拿舊結果的 `s1` 用目前原始碼重算貼出——只改了貼出那一步時用它比前後。

## 注意

- **一定要在乾淨的 worktree 跑**：符號連結指向的是「這個 worktree」的 `ios/Shared`，主工作樹有別人未 commit 的修改時量到的就不是手機上那一版。
- 測試聲音五個裡四個是機械感合成聲（Flo／Eddy／Reed／Sandy），Apple 在這種聲音上特別差；結論要按聲音拆開看，真實準確度要用真人錄音。
- 音檔不進 repo：`~/Library/Caches/UTUVOTypeASRBench/clips-zhTW-v1`（`say` 產生的 zh-TW 聲音；`sentences.txt` 為原文）。
- 參考答案、可接受的寫法與關鍵詞在 `manifest.json`。
