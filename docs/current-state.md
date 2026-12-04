# YouTube Audio Downloader Current State

## Current Work

- **已確認事實**：Phase 3B 已實作播放清單追蹤分頁的 ZIP 備份與還原。入口在 `YoutubeAudioDownloader.ps1`，預覽及確認介面在 `PlaylistTrackerBackupGui.ps1`，格式與寫入規則由 `PlaylistTrackerBackup.ps1` 管理。
- **已確認事實**：Phase 3B 收尾只補 README 操作說明及本快照。Phase 4 為下一階段，尚未開始。證據為功能 diff、`README.md` 及本輪範圍。

## Recent Decisions

- **已確認事實**：ZIP v1 支援 Tracker 可移轉設定、歷史時間戳和原始 yt-dlp Archive，並以 SHA-256 驗證各項內容。孤立 Archive、空 Archive 和缺少 Archive 的 Tracker 各自保留原狀。備份排除媒體、登入資料、認證設定、舊下載路徑和排程，ZIP 本身未加密。證據為 `PlaylistTrackerBackup.ps1` 與 [格式契約](tracker-backup.md)。
- **已確認事實**：匯入前驗證 ZIP 並顯示唯讀預覽，確認時重驗預覽指紋。使用者逐項指定既存絕對下載路徑及認證方式。新 Tracker 預設停用，Windows 排程不會自動重建。Archive 記錄不代表媒體仍存在。證據為 `PlaylistTrackerBackupGui.ps1` 與 `Import-TrackerBackup`。
- **已確認事實**：備份還原與正式 Tracker 寫入共用狀態目錄鎖，涵蓋 GUI、Monitor worker、直接 Headless 及 yt-dlp Archive 寫入生命週期。匯入拒絕整批衝突，先發布 Archive，再發布停用的 Tracker。回復不完整會回報殘留路徑。多檔還原沒有跨檔原子性或 crash safety 保證。證據為 `PlaylistTracker.ps1`、`YoutubeAudioDownloader.ps1` 與 [寫入及回復契約](tracker-backup.md#互斥與失敗契約)。
- **已確認事實**：下載後自動改名已移除。Music Renamer 資料夾交接使用受信任 Source checkout 的專屬 `.venv`，Renamer EXE 啟動仍未實作。證據為 `bc3cfbf`、`178c7fc` 與 [交接說明](../integrations/music-renamer/README.md)。
- **已確認事實**：既有 Stable Updater 比對版本與 SHA-256，驗證安裝後版本，並有失敗復原路徑。範圍限定 yt-dlp stable。證據為 `d6b8c55`、`Install-YtDlpUpdate` 與 `tests/Updater.Tests.ps1`。
- **已確認事實**：Downloader 維持公開原始碼、私人使用 Binary。公開 EXE／ZIP 屬長期可選項目，適用的專案與第三方授權義務維持。證據為 [README](../README.md) 與 [LICENSE](../LICENSE)。

## Repository Health

- **歷史紀錄**：Phase 3B 隔離定向回歸通過 Tracker Backup 46 項、Lean Stage 1 39 項及 Accounting contract。重用證據包含 ZIP 邊界、回復故障注入、Monitor 啟動的 worker 及直接 Headless 的 Archive 寫入互斥。Accounting contract 仍記錄既有 Failed 移除行為。證據為 `tests/TrackerBackup.Tests.ps1`、`tests/music-renamer/LeanStage1.Tests.ps1`、`tests/lifecycle/Accounting.Tests.ps1` 及 repository 外的驗收紀錄。
- **歷史紀錄**：原生 WinForms 用合成資料完成匯出、取消預覽、損毀 ZIP 拒絕、持鎖拒絕與釋鎖重試、清單刷新及停用狀態核對。還原後兩份 Archive 與來源 SHA-256 一致。截圖、ZIP 和磁碟核對紀錄保存在 repository 外。
- **本輪已確認**：核對驗收紀錄、功能 diff、PowerShell 語法與提交範圍。既有驗收後的 PowerShell JSON 整數相容修正已包含在 46 項回歸中。本輪保持功能與測試內容並沿用既有執行結果。
- **驗收範圍**：使用合成 Tracker 和 Archive。正式 Cookie、媒體、排程與移轉後實際登入不在 Phase 3B 驗收內。舊版及外部程序須遵守狀態目錄的操作限制。詳見 [備份契約](tracker-backup.md)。

## Git / Release State

- **歷史紀錄**：Phase 3B 收尾前，本地與實際 GitHub `main` 同在 `69e25aa06b00b82bca0ad8ac1c679333afeb`。八份既有功能、測試及契約變更尚未提交，staging 為空。證據為收尾前的 `git status`、`git rev-parse` 與 `git ls-remote`。
- **已確認事實**：Phase 3B 以單一 `feat(tracker): add playlist backup and restore` Commit 交付，包含 README 與本快照。以 `git log -1`、`git status --short --branch` 與實際遠端 ref 查詢目前同步狀態。
- **已確認事實**：目標為公開的 `JeffChen2004/youtube-audio-downloader-windows`，預設分支為 `main`。既有本地 tag 為 `music-renamer-integration-2026-10-08`。本次交付的範圍為 `main` 的原始碼、測試及文件。證據為 GitHub repository metadata 與 `git tag`。

## Next Likely Step

- **建議下一步**：Phase 4，yt-dlp 更新與依賴管理。以既有 Stable Updater 的版本驗證及復原契約為基準，先釐清 yt-dlp、FFmpeg、Deno 與 PO Token provider 的更新及管理範圍。
