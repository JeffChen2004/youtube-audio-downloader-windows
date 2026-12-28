# YouTube Audio Downloader Current State

## Current Work

- **Phase 7I** 使用者已驗收 GUI、範圍、進度、取消、快照及長清單下載。7I-4A 以十進位解析補零的原始序號，保留身分及連續性檢查。修正版在真實環境的自然失效接續為 NOT_TRIGGERED，接續證據來自離線整合及故障注入。

- **Phase 7I-3** 一般 GUI 固定播放清單搭配 Cookie Bridge 時，使用一次 flat-playlist 查詢取得本次位置與影片 ID。每次快照限 60 秒、262144 字元，最多保留 1500 項。快照不完整時停用接續。下載期間確認 Cookie 失效後，確認舊程序退出，至多重新匯出及驗證一次。重查原範圍，逐項於 pre_process 比對清單 ID、總數、原始位置與影片 ID。第二次失效、身分不符或檔案衝突時停止。兩次結果按原始位置及影片 ID 合併。線上清單異動未驗證。

- **Phase 7I-2** 一般 GUI 播放清單預設全部下載，可指定含首尾的範圍，終點留空表示到最後。網址位置須按「從此項開始」才套用。使用 yt-dlp `--playlist-items`，依 `playlist_index` 保留原始檔名與標籤序號，分開統計來源總數、執行範圍與已辨識項目。Tracker、Headless、Monitor 不接收 GUI 範圍。
- **隔離驗收** yt-dlp 2026.11.23 與 2026.12.22.232701 的 175 項合成清單均保留 106～108 原始序號。已驗證本機靜音輸出、標籤、衝突拒絕和隔離 WinForms。這些合成案例未驗證真實清單變動或私人影片。

- **Phase 7H** 日常入口為私人 Portable。多網址每行一支，依影片 ID 保留首次出現順序，同批共用準備。Tracker 補齊限已保存的目標，替換時保留 Archive。統計區分成功、跳過、失敗、取消、未執行及無法確認。Archive 有紀錄仍可能有必要後處理失敗。
- **使用者驗收** 7H-6 在真實 Chrome／Premium 環境完成保留來源、批次衝突後繼續及 MP3 重新編碼。三份實測檔均可完整解碼，封面、影片 ID 及來源 774 相符。歷史 MP3 警告原因未知。使用者確認 7H-6A 複驗通過。
- **隔離驗證** 7H-6A 深淺主題及兩種尺寸的狀態框在取樣期間均未改變尺寸。LogPrivacy 32、Accounting 32、VideoBatch 21 及 Host 協定 10 項通過。高 DPI 與 Clean Windows 尚未驗收。私人 Binary 未核准公開分發。

- **Phase 7H-5** 預設檔名在影片 ID 前加入來源格式 ID，未知以 [unknown] 表示。保留來源音訊（優先高音質）只選可處理的純音訊，沿用既有 Tracker 與備份模式值。一般下載可能與舊名稱並存，Tracker 仍依 yt-dlp Archive 去重。詳見 README。
- **7H-5 複審** 先排除不相容的容器與編碼組合，再套用原優先序。格式拒絕和既有檔案衝突依影片 ID 與清單位置結算。兩個離線版本的 WebM → Opus 壓縮封包雜湊一致，100 ms 靜音樣本的末端裁切相差 48 個取樣幀，不能保證逐樣本長度完全相同。
- **Phase 7H-4** 下載工作由背景 worker 發送階段，GUI 計算等待秒數。日誌與 Headless 失敗說明使用 `LogPrivacy.ps1`，原始事件仍交給 Accounting。離線驗收涵蓋雙主題、最小視窗、批次與取消收尾。

- **Phase 7H-3** 已接受方案 A。僅 Cookie Bridge 在欠缺可靠登入證據時暫停工作，包含重新編碼。保留來源仍要求登入與 Premium。重新編碼原需求為可靠登入，未來研究獨立的非 Premium 登入證據。其他認證方式不變。真實驗收範圍見上方使用者紀錄。

- **已確認事實**：Phase 7C 為工程收尾，沿用 Phase 7A 使用者複驗與 Phase 7B 隔離移轉證據。當時 Source checkout 為日常使用位置，私人 ZIP 用於版本保存、換機與備用。
- **已確認事實**：Phase 7B 完成 Source 至新 Portable 的隔離移轉驗收。當時日常維持 Source checkout，私人 ZIP 用於版本保存、換機與備用。Tracker／Archive 和 Renamer 命名資料各自匯出還原，其他偏好、媒體與機器設定各自保存或重設。
- **已確認事實**：Phase 7A 新增 Cookie Bridge 管理。維護頁提供註冊查找、Host 路徑確認、Extension 資料夾及無 Cookie 診斷。GUI 背景工作與登錄解析分別在 `CookieBridgeGui.ps1` 與 `CookieBridgeManagement.ps1`。
- **已確認事實**：Phase 7A Source checkout 的 ignored Host 初次檢查可執行，但未支援管理探測。已用 `tools/cookie-bridge/build.ps1` 在日常目錄重建，舊 EXE 另存備份。管理視窗分辨缺檔、舊版與探測失敗，並依 Source 或 Portable 提示處置方式。
- **已確認事實**：Phase 6D 收尾私人 Portable。正式組裝用 `packaging/Build-PrivatePortable.ps1 -RequireCleanCommit`，輕量 Launcher 使用 Windows PowerShell 5.1。首用設定、檔案清單與升級契約見 [私人 Portable](private-portable.md)。
- **使用者驗收**：Phase 6C 最後一輪真實單支 Premium 下載確認成功 1、失敗 0、實際輸出 1 檔。依賴取得、認證、Provider 啟動及下載期間均可操作 GUI，切頁、查看日誌、移動及縮放均正常。
- **已確認事實**：Phase 5 WinForms 左側導覽包含「下載音訊」、「播放清單」、「自動追蹤」及「工具與維護」。切換頁面保留控制項與執行狀態。下載頁分開顯示設定與工作狀態，可收合完整紀錄，並提供暫停、繼續及確認結束操作。證據為 `DownloaderGuiLayout.ps1` 與 `YoutubeAudioDownloader.ps1`。
- **已確認事實**：Phase 6A 在既有 folder handoff 上新增受信任 `MusicRenamer.exe` 推薦模式，保留 Source checkout。模式與明確指定路徑保存於 APPDATA；「工具與維護」負責設定，下載頁保留一鍵交接。證據為 `MusicRenamerLauncher.ps1`、`DownloaderGuiLayout.ps1` 與 [交接說明](../integrations/music-renamer/README.md)。
- **已確認事實**：播放清單頁管理個別 Tracker。自動追蹤頁分開顯示生效中的排程、未套用的設定與「追蹤執行紀錄」，可立即在背景執行追蹤。工具與維護集中「版本與依賴」、Tracker ZIP 匯出與匯入。操作見 [README](../README.md)。

## Recent Decisions

- **已確認事實**：連線須有正確來源及短效 nonce 的 Native Messaging 往返。登錄與執行檔探測只確認設定及可執行性。診斷與匯出各有自己的狀態，Chrome 權限維持固定。切換須明確確認及重讀，先停止未採用新版協調鎖的其他安裝。見 [Bridge 契約](../tools/cookie-bridge/README.md)。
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

- **歷史紀錄**：Phase 7B 的合成 Tracker ZIP 由正式 Phase 6D ZIP 解壓出的資料層還原。Archive SHA-256 一致，Tracker 保留可攜設定並停用。同帳號 Source／Portable 共用 Renamer 路徑，重設後由 Portable 的交接入口啟動實際 EXE，傳入新路徑。Renamer 原生視窗把 Source 匯出的命名資料寫入空 Catalog，獨立 GUI 設定未被匯入。
- **歷史紀錄**：Phase 7A Source Host 重建後通過 self-test、`management-probe` 及 Windows PowerShell 5.1 管理定向測試 28 項。Portable 候選版 Manifest 所列 34 檔通過核對。
- **使用者驗收**：Phase 7A Portable 六項與 Source 四項複驗全部通過，包含正式 Chrome 握手與 GUI Host 註冊。當時日常使用已切回 Source checkout。Phase 7B 未操作正式登錄或 Chrome。
- **歷史紀錄**：Phase 7A Extension 合成瀏覽器環境 3 項、實際 Host 的 framing／nonce／legacy／timeout／匯出與驗證合成測試通過。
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

- **7H 交付** 基準為 8d36762。整合提交以「feat(downloader): add batch downloads and strengthen audio, tracking and authentication integrity」識別。精確版本及檔案摘要見正式包的 build-info.json 和 Manifest.json。保留 6D、7C 回退版本。

- **交付識別**：Phase 7 基準為 `c9b47857b29e45976f41d0c57e45f92881b69762`。收尾提交以 `feat(cookie-bridge): add management UI and deployment diagnostics` 識別。私人套件的實際乾淨提交見包內 `build-info.json`，同步、雜湊及原生 smoke 結果見包外交付紀錄。Phase 6D 正式 ZIP 保留。
- **已確認事實**：Phase 6 基準為 `782398d89283926cbb0a82113869345344d64eea`。收尾前已核對 GitHub origin 的 `main` 在同一基準。包括本文的收尾 commit 以本地 `git log` 查閱，工作樹與 staging 狀態以 `git status` 查閱。
- **交付契約**：對應來源 commit 與 clean 狀態見私人 ZIP 的 `build-info.json`。Manifest 列出程式檔、授權及文件。既有本地 tag `music-renamer-integration-2026-10-08` 與本次 ZIP 無關。

## Next Likely Step

- 後續觀察自然失效接續、未分類警告、Bridge 匯出與 Provider 準備等待時間。Headless／Monitor 維持非互動停止，失敗時仍保留可信的部分成功數。
- Phase 8 — Portfolio Documentation & Presentation 維持暫停。

- 實際換機或升級時依 [Portable 升級契約](private-portable.md#升級及換機) 備份與驗證新路徑，再由使用者確認 Bridge／Extension／排程切換。
