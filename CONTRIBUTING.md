# Contributing to UTUVO Type

感謝你想幫忙。UTUVO Type 是 MIT 授權的開源語音輸入 App（macOS / iOS / Android），
名稱與 logo 不在 MIT 範圍內，見 README。

## 回報問題

開 issue 前請先搜尋既有 issue。回報 bug 時請附：

- 平台與版本（macOS / iOS / Android，App 版本號）
- 晶片與記憶體（Mac 本機引擎相關問題）
- 重現步驟、預期結果、實際結果
- 若是聽寫整理錯誤，附上「原始辨識文字 → 整理後文字」範例（請先移除私人內容）

安全漏洞請勿開公開 issue，見 SECURITY.md（規劃中；在此之前請用 GitHub
Private vulnerability reporting 或聯絡維護者）。

## 開發環境

- macOS：Apple Silicon、macOS 14+、Xcode 16+（Swift 6.0+）、Python 3.10+
- Android：JDK 21、Android SDK 36
- 第一次建置：`./scripts/bootstrap-runtime.sh`（建 venv、下載 ASR 模型約 1.2 GB）
- 雲端 provider 的 key 一律在 App 設定內填寫，不要寫進程式碼或 `.env` 後 commit；
  本機開發需要的環境變數見 `.env.example`（複製為 `.env`，已被 .gitignore 擋下）

## 送出修改（PR 流程）

1. Fork 後從 `main` 開分支，分支名用 `fix/<簡述>`、`feat/<簡述>` 或 `docs/<簡述>`。
2. 一個 PR 只做一件事；大改動請先開 issue 討論方向，避免白做。
3. 改完跑對應測試，全部通過再送：
   - Mac / core：`swift test`（SwiftPM package `UTUVOType`，含
     `UTUVOTypeCoreTests` 與 `UTUVOTypeAppTests` 兩個 test target；
     只能在 macOS 跑，Linux/Windows 無法建置）
     - 只跑 core：`swift test --filter UTUVOTypeCoreTests`
     - 用 Xcode 開 `Package.swift` 時選 `UTUVOType` scheme 按 ⌘U
   - Android core：`(cd android && ./gradlew :core:test)`
   - Python runtime：`python3 runtime/tests/test_asr_server.py`
   - 送出前建議再跑 `./scripts/verify-scaffold.sh`（fixture、秘密衛生、Swift build/test）
4. PR 說明寫清楚：改了什麼、為什麼、怎麼驗證（附測試輸出或截圖）。
5. 不要把 API key、錄音檔（*.wav / *.mp3）、個人字典或模型權重 commit 進 repo；
   `.gitignore` 已擋下常見項目，送出前仍請 `git status` 自查一次。
6. 維護者 review 後可能請你調整；請在同一分支追加 commit，不要 force-push
   已被 review 的分支（除非維護者同意）。

## Commit 規範

- 格式：`<type>: <簡述>`，type 用 `feat` / `fix` / `docs` / `test` / `refactor` / `chore`
- 簡述用祈使句、中英文皆可，一行講完；需要補充背景時空一行寫 body
- 例：`fix: 修正日期改口時月份重複`、`docs: 補 CONTRIBUTING PR 流程`
- 不要把格式化全 repo、改名等大範圍變動混進功能 commit

## 文件與翻譯

README 有中文（`README.md`）與英文（`README.en.md`）兩版，改一邊請同步另一邊，
或在 PR 說明哪一邊待同步。

## 授權

送出貢獻即表示你同意以 MIT 授權釋出你的修改。
