# YouTube Audio Downloader Current State

## Current Work

- **已確認事實**：Phase 4 支援官方 Stable 與 Nightly，含首次安裝、更新、頻道切換及上一版回退。WinForms「版本與依賴」管理頻道偏好、手動檢查、啟動通知及依賴狀態。證據為 `YtDlpVersionManager.ps1`、`YtDlpVersionTasks.ps1`、`YtDlpVersionGui.ps1` 與 [版本管理契約](yt-dlp-version-management.md)。
- **已確認事實**：Phase 3B 的 Tracker ZIP 備份、唯讀預覽與還原仍在播放清單追蹤分頁。格式與回復規則見 [備份契約](tracker-backup.md)。

## Recent Decisions

- **已確認事實**：ZIP v1 支援 Tracker 可移轉設定、歷史時間戳和原始 yt-dlp Archive，並以 SHA-256 驗證各項內容。孤立 Archive、空 Archive 和缺少 Archive 的 Tracker 各自保留原狀。備份排除媒體、登入資料、認證設定、舊下載路徑和排程，ZIP 本身未加密。證據為 `PlaylistTrackerBackup.ps1` 與 [格式契約](tracker-backup.md)。
- **已確認事實**：匯入前驗證 ZIP 並顯示唯讀預覽，確認時重驗預覽指紋。使用者逐項指定既存絕對下載路徑及認證方式。新 Tracker 預設停用，Windows 排程不會自動重建。Archive 記錄不代表媒體仍存在。證據為 `PlaylistTrackerBackupGui.ps1` 與 `Import-TrackerBackup`。
- **已確認事實**：備份還原與正式 Tracker 寫入共用狀態目錄鎖，涵蓋 GUI、Monitor worker、直接 Headless 及 yt-dlp Archive 寫入生命週期。匯入拒絕整批衝突，先發布 Archive，再發布停用的 Tracker。回復不完整會回報殘留路徑。多檔還原沒有跨檔原子性或 crash safety 保證。證據為 `PlaylistTracker.ps1`、`YoutubeAudioDownloader.ps1` 與 [寫入及回復契約](tracker-backup.md#互斥與失敗契約)。
- **已確認事實**：下載後自動改名已移除。Music Renamer 資料夾交接使用受信任 Source checkout 的專屬 `.venv`，Renamer EXE 啟動仍未實作。證據為 `bc3cfbf`、`178c7fc` 與 [交接說明](../integrations/music-renamer/README.md)。
- **已確認事實**：已安裝頻道與儲存的偏好獨立。來源無法確認的舊版顯示未知，缺少執行檔且未設定偏好時預設 Nightly。GUI 啟動檢查最多每 24 小時嘗試一次。背景工作只查詢，手動確認綁定 Release tag 與本機版本或備份身分。證據為版本管理模組與 `tests/Updater.Tests.ps1`。
- **已確認事實**：版本發行取同一 tag 的官方 SHA-256 清單與執行檔，替換後重驗並保留上一版。執行使用共享檔案鎖，版本替換使用獨占鎖，與 Tracker 鎖同時需要時先取 Tracker 鎖。未處理的中斷標記要求人工檢查。證據為 [版本管理契約](yt-dlp-version-management.md#執行互斥)。
- **已確認事實**：Downloader 維持公開原始碼、私人使用 Binary。公開 EXE／ZIP 屬長期可選項目，適用的專案與第三方授權義務維持。證據為 [README](../README.md) 與 [LICENSE](../LICENSE)。

## Repository Health

- **歷史紀錄**：Phase 4B 隔離定向回歸通過 Updater 59 項、Tracker Backup 49 項、Lean Stage 1 41 項、Accounting contract 與 Cookie Bridge self-test。既有原生 GUI 驗收用合成執行檔與 Release 回應涵蓋確認、取消、回退、忙碌、故障與偏好重啟。收尾沿用既有紀錄，並比對隔離副本與目前產品檔案。Accounting contract 仍記錄既有 Failed 移除行為。
- **已確認事實**：Phase 4C 透過產品的版本管理入口取得官方 Stable `2026.10.26`、`2026.11.23` 和 Nightly `2026.12.04.232701`。首次安裝、Stable 同頻道更新、雙向切換及手動回退已核對執行檔版號、SHA-256 和持久化狀態。原生 WinForms 抽驗確認啟動通知、Nightly 偏好與已安裝 Stable 分開顯示，以及回退目標。精確資產來源與結果見 [官方 Release 驗收](yt-dlp-version-management.md#官方-release-驗收)。
- **未知／待確認**：實際媒體下載、EJS 求解、plugin 載入及 provider 身分。依賴視窗的檔案、版本及 HTTP 回應是各自獨立的探測結果。實際 Renamer EXE 交接仍待後續開發。

## Git / Release State

- **已確認事實**：Phase 4 收尾開始時，本地與實際 GitHub `main` 同在 `c337a1ef3f1d977b747b3d0b637c52d9be19ae21`，staging 為空。收尾範圍為 Phase 4 功能、測試與文件，包含本快照。以 `git log -1`、`git status --short --branch` 與 `git ls-remote` 讀取目前狀態。
- **已確認事實**：Repository `JeffChen2004/youtube-audio-downloader-windows` 為公開，預設分支是 `main`。收尾前的本地與遠端 tag 為 `music-renamer-integration-2026-10-08`。證據為 GitHub repository metadata、`git tag` 與遠端 ref 查詢。

## Next Likely Step

- **建議下一步**：Phase 5，Downloader GUI 使用體驗與外觀優化。沿用現有下載、Tracker、版本管理的操作契約。
