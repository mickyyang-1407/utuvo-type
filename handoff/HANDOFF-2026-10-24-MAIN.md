# Type 主線與分支收尾 — 2026-10-24

Micky 要求將發佈後的分岔收乾淨。日後從這裡接手：

- 私人來源：`products/utuvo-type`，本機／origin／GitHub 預設均為 `main`。
- 公開匯出：`products/utuvo-type-public`，`main`，與私人 repo 沒有共同 Git 歷史；持續採受控檔案匯出，不直接 merge 兩個 repo。
- 先前發佈基線為 `8446895`。本輪依 Micky 明確選擇原樣接受 Kordan PR #1，保留已知問題；iOS 已以 0.3.2(36) 重新送審，WAITING_FOR_REVIEW、MANUAL。
- Mac 0.1.9、Android 0.3.2 已公開；iOS 0.3.2(35) 先前已送審，本輪已撤換成 36。Android runtime smoke 未完成，仍待 Pixel 實機驗收。Azure pilot 明確延後，未啟動。

## 已處理

- 私人 repo 移除 74 條本機舊分支、31 條遠端舊分支；只留 `main`。遠端刪除採原 SHA lease 與 atomic push，未強推主線。
- 64 個乾淨 worktree 整份移到本機封存區，保留 ignored 檔、模型、編譯快取及發佈資產；轉為不再註冊的來源快照。6 筆早已不存在的暫存 worktree 註冊也已清理。
- 6 個原本 dirty 的 worktree 保留原位，只在原 HEAD 轉成 detached；暫存區、未暫存 patch、未追蹤檔與 symlink 皆核對未變，並另存備份。它們不是現役開發分支，也未混進已發佈版本。
- 10 條不是發佈 commit 祖先的舊分支已封存；其中包含舊實驗、教學及 patch-equivalent 工作。封存不表示合併或驗收通過。
- Kordan 公開 PR #1 已原樣 merge，GitHub merge commit `b6bcb9889d900fd94c6b8ed1fe9603d52fecf094`；未刪除協作者 fork 分支。

## 本機復原資料

位置：`tasks/type-branch-cleanup-2026-10-24/`（workspace 根目錄下，不上傳至公開 repo）。

- `backups/private-all.bundle`、`backups/public-all.bundle`：包含原分支、標籤及所有 worktree HEAD；已用獨立 bare clone 驗證私人 79／公開 3 個 commit 可讀。
- `inventory-before.json`、`branch-classification.json`、`local-branches-deleted.json`、`remote-branches-deletion-plan.json`：完整名稱與 SHA 對照。
- `archived-worktrees/` 與 `worktree-archive-journal.jsonl`：完整來源快照位置。舊 `wave2-int` 路徑只保留指向快照的相容 symlink，讓既有發佈證據路徑繼續可讀；它不是 Git worktree。
- `dirty-preserved/`、`dirty-preservation-manifest.json`：6 份未提交工作的 index／worktree binary patches、未追蹤檔及雜湊。

復原舊分支時，先從 bundle fetch 到新的 `recovered/...` 分支，並在新的 worktree 查看；不要覆寫目前 `main`，也不要把整個舊快照直接蓋回主線。

完整發佈證據：`tasks/type-release-2026-10-24/RELEASE-RESULT.md`。

## Kordan PR 接受與重送審（本輪更新）

- 先 rollback 兩個 iOS 衝突檔，再正式接受原 PR；保留其他已發佈的 Core FX11–13、Mac／Android 修改。僅增加 iOS build 36 的送審編號與 Xcode identifier 的精確掃描誤判放行。
- 已跑隔離 fixture：Core 9、受影響 iOS 115、模式切換 UI 1 個測試通過。不是全套測試／真機雲端驗收。
- 已知對比句數字改義與中文詞典長詞邊界 probe 共 2 個函式、5 個 assertions 失敗。Micky 已明確選擇保留原 PR，不以新規則取代。
- PR 兩張圖片是 Debug 設定頁的 UI 證據，未上傳為商店截圖。ASC 三語系 15 張均 COMPLETE/errors[]；繁中 5 張已目視，Apple Intelligence 字樣對應本機引擎畫面。
- build 36 已 VALID；撤回 35 並換成 0.3.2(36) 重新送審，submission `068a2c72-8ac5-4956-92f4-056afc0aec42`／版本均 WAITING_FOR_REVIEW、MANUAL；尚未核准或公開。最新 ASC 結果以 `tasks/type-kordan-pr1-2026-10-24/RESULT.md` 及 `~/STATUS.md` 為準，不把封存／上傳當成送審完成。
