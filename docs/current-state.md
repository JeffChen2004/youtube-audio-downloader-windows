# YouTube Audio Downloader Current State

## Current Work

- **已確認事實**：Phase 6D 收尾私人 Portable。正式組裝用 `packaging/Build-PrivatePortable.ps1 -RequireCleanCommit`，輕量 Launcher 使用 Windows PowerShell 5.1。首用設定、檔案清單與升級契約見 [私人 Portable](private-portable.md)。
- **使用者驗收**：Phase 6C 最後一輪真實單支 Premium 下載確認成功 1、失敗 0、實際輸出 1 檔。依賴取得、認證、Provider 啟動及下載期間均可操作 GUI，切頁、查看日誌、移動及縮放均正常。
- **已確認事實**：Phase 5 WinForms 左側導覽包含「下載音訊」、「播放清單」、「自動追蹤」及「工具與維護」。切換頁面保留控制項與執行狀態。下載頁分開顯示設定與工作狀態，可收合完整紀錄，並提供暫停、繼續及確認結束操作。證據為 `DownloaderGuiLayout.ps1` 與 `YoutubeAudioDownloader.ps1`。
- **已確認事實**：Phase 6A 在既有 folder handoff 上新增受信任 `MusicRenamer.exe` 推薦模式，保留 Source checkout。模式與明確指定路徑保存於 APPDATA；「工具與維護」負責設定，下載頁保留一鍵交接。證據為 `MusicRenamerLauncher.ps1`、`DownloaderGuiLayout.ps1` 與 [交接說明](../integrations/music-renamer/README.md)。
- **已確認事實**：播放清單頁管理個別 Tracker。自動追蹤頁分開顯示生效中的排程、未套用的設定與「追蹤執行紀錄」，可立即在背景執行追蹤。工具與維護集中「版本與依賴」、Tracker ZIP 匯出與匯入。操作見 [README](../README.md)。

## Recent Decisions

- **已確認事實**：未儲存主題偏好時使用深色，左側底部可切換主題，保留於目前 checkout 的 `data/gui-theme.txt`。一般下載初始選擇 Chrome Cookie Bridge，啟動時不匯出 Cookie。既有 Tracker 認證設定維持原值，匯入仍須明確選擇認證。證據為 `DownloaderGuiStyle.ps1`、`DownloaderGuiLayout.ps1`、`PlaylistTrackerBackupGui.ps1`。
- **已確認事實**：ZIP v1 支援 Tracker 可移轉設定、歷史時間戳和原始 yt-dlp Archive，並以 SHA-256 驗證各項內容。孤立 Archive、空 Archive 和缺少 Archive 的 Tracker 各自保留原狀。備份排除媒體、登入資料、認證設定、舊下載路徑和排程，ZIP 本身未加密。證據為 `PlaylistTrackerBackup.ps1` 與 [格式契約](tracker-backup.md)。
- **已確認事實**：匯入前驗證 ZIP 並顯示唯讀預覽，確認時重驗預覽指紋。使用者逐項指定既存絕對下載路徑及認證方式。新 Tracker 預設停用，Windows 排程不會自動重建。Archive 記錄不代表媒體仍存在。證據為 `PlaylistTrackerBackupGui.ps1` 與 `Import-TrackerBackup`。
- **已確認事實**：備份還原與正式 Tracker 寫入共用狀態目錄鎖，涵蓋 GUI、Monitor worker、直接 Headless 及 yt-dlp Archive 寫入生命週期。匯入拒絕整批衝突，先發布 Archive，再發布停用的 Tracker。回復不完整會回報殘留路徑。多檔還原沒有跨檔原子性或 crash safety 保證。證據為 `PlaylistTracker.ps1`、`YoutubeAudioDownloader.ps1` 與 [寫入及回復契約](tracker-backup.md#互斥與失敗契約)。
- **已確認事實**：下載後自動改名仍維持移除。EXE 模式只直接執行使用者指定的 `MusicRenamer.exe`；Source 模式只使用指定 checkout 的專屬 `.venv`，兩者都不搜尋未知來源或 fallback 至系統 Python。
- **已確認事實**：GUI 單一背景 runspace 掌管下載與手動 Tracker 批次的程序及鎖。UI 成批接收日誌與階段狀態，停止與關窗等 worker 收尾。單支模式限定指定影片 ID，純播放清單必須選整份下載。證據為 `DownloaderGuiWork.ps1`、`YoutubeAudioDownloader.ps1`。
- **已確認事實**：首次依賴取得從同一包補齊 FFmpeg／FFprobe。保留來源模式以明確搜尋路徑載入修補版 bgutil 與 Metadata plugin。此模式採用登入確認及 managed provider，保留逐項的來源格式優先序。
- **已確認事實**：已安裝頻道與儲存的偏好獨立。來源無法確認的舊版顯示未知，缺少執行檔且未設定偏好時預設 Nightly。GUI 啟動檢查最多每 24 小時嘗試一次。背景工作只查詢，手動確認綁定 Release tag 與本機版本或備份身分。證據為版本管理模組與 `tests/Updater.Tests.ps1`。
- **已確認事實**：版本發行取同一 tag 的官方 SHA-256 清單與執行檔，替換後重驗並保留上一版。執行使用共享檔案鎖，版本替換使用獨占鎖，與 Tracker 鎖同時需要時先取 Tracker 鎖。未處理的中斷標記要求人工檢查。證據為 [版本管理契約](yt-dlp-version-management.md#執行互斥)。
- **已確認事實**：Downloader 維持公開原始碼、私人使用 Binary。公開 EXE／ZIP 屬長期可選項目，適用的專案與第三方授權義務維持。證據為 [README](../README.md) 與 [LICENSE](../LICENSE)。

## Repository Health

- **歷史紀錄**：Phase 6B 候選版通過 Manifest、Cookie Bridge self-test、原生 Launcher、持久化、依賴狀態與 Headless／Monitor 抽驗。
- **歷史紀錄**：Phase 6C 通過 Lean 41、Renamer B2 88、Portable Dependencies 12、Accounting，以及合成 WinForms 的四階段導覽、移動／縮放、暫停／繼續／取消、失敗復原及程序與鎖收尾。較早一輪真實 Premium 工作輸出兩個 774 Opus，唯讀確認兩檔能完整解碼、具來源標記與 JPEG 附圖。單支範圍修正後的真實複驗另由使用者完成。
- **歷史紀錄**：Phase 6A B2 定向回歸通過 88 項。隔離原生驗收使用雜湊核對後的私人 Portable EXE，涵蓋首次設定／取消、重啟持久化、中文空白資料夾、未自動掃描或改名、互斥、結束恢復、Downloader 關閉後 Renamer 存活、失效路徑重新指定及 Source checkout 相容性。
- **歷史紀錄**：Phase 5C 原生隔離驗收涵蓋四頁、下載暫停與結束、Tracker 編輯、以替身驗證排程命令、備份還原及版本操作。定向回歸通過 Tracker Backup 49 項、Lean Stage 1 41 項、Renamer B2 80 項與 Accounting contract。
- **歷史紀錄**：Phase 5D 原生隔離驗收核對雙主題、已儲存淺色偏好重啟、Cookie Bridge 預設、按鈕焦點、預設及最小尺寸、備份匯出及唯讀預覽。Updater 61 項通過。本次收尾以 SHA-256 核對 Phase 5D 原生副本與 GUI 模組、下載入口及相關資料層相符，未重跑既有驗收。
- **未知／待確認**：原生標題列、捲動條、下拉箭頭及系統對話框沿用 Windows 外觀。視窗布局僅在驗收環境既有縮放下驗證，高 DPI 未驗證。
- **歷史紀錄**：Phase 4B 隔離定向回歸通過 Updater 59 項、Tracker Backup 49 項、Lean Stage 1 41 項、Accounting contract 與 Cookie Bridge self-test。既有原生 GUI 驗收用合成執行檔與 Release 回應涵蓋確認、取消、回退、忙碌、故障與偏好重啟。收尾沿用既有紀錄，並比對隔離副本與目前產品檔案。Accounting contract 仍記錄既有 Failed 移除行為。
- **已確認事實**：Phase 4C 透過產品的版本管理入口取得官方 Stable `2026.10.26`、`2026.11.23` 和 Nightly `2026.12.04.232701`。首次安裝、Stable 同頻道更新、雙向切換及手動回退已核對執行檔版號、SHA-256 和持久化狀態。原生 WinForms 抽驗確認啟動通知、Nightly 偏好與已安裝 Stable 分開顯示，以及回退目標。精確資產來源與結果見 [官方 Release 驗收](yt-dlp-version-management.md#官方-release-驗收)。
- **未知／待確認**：EJS 實際求解尚未獨立驗證，也未做來源音訊封包逐位元比對。Clean Windows 與高 DPI 尚待驗證。私人 Binary 未經公開分發審查。

## Git / Release State

- **已確認事實**：Phase 6 基準為 `782398d89283926cbb0a82113869345344d64eea`。收尾前已核對 GitHub origin 的 `main` 在同一基準。包括本文的收尾 commit 以本地 `git log` 查閱，工作樹與 staging 狀態以 `git status` 查閱。
- **交付契約**：對應來源 commit 與 clean 狀態見私人 ZIP 的 `build-info.json`。Manifest 列出程式檔、授權及文件。既有本地 tag `music-renamer-integration-2026-10-08` 與本次 ZIP 無關。

## Next Likely Step

- **下一階段**：Phase 7 換機與升級驗收，依部署契約確認新安裝目錄、Tracker／Archive 復原、Renamer 路徑、Cookie Bridge 及排程指向。
