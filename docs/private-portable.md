# Downloader 私人 Portable

## 7I-6 私人更新

請先停止下載、追蹤、Monitor 與 Provider。確認沒有待處理的程序保護後，先備份舊 Manifest 及其產品檔，再以新 Manifest 核對部署。既有工具、設定、認證、Provider、Tracker、Archive 及輸出留在原處。工作階段待處理清單會在關閉時清空。要補下載請先完成操作。

切回正式目錄前，先等所有工作安全結束並記下原載入來源。若 Chrome 載入的是候選目錄，單按重新載入仍會指向該目錄。移除候選未封裝項目並保留其檔案，再用「載入未封裝項目」選正式版的 tools/cookie-bridge/extension。若已在正式目錄，重新載入即可。確認版本 0.3.0、來源與固定 ID fijankghajiibgecbhcplneaebaijgma。舊 Host 即使握手成功也不能處理新版受管匯出。

若測試後仍指向候選版，保留候選目錄。從日用版開啟「工具與維護 → Cookie Bridge 管理」，核對預期 Host，確認「安裝／重新註冊」，重新整理後執行「Bridge 連線檢查」。0.2.0 可沿用輪詢；要啟用受控通知，請將 Extension 重新載入為 0.3.0 並使用對應新版 Host。連線檢查只驗證通訊。

## 既有版本移轉

Phase 7I 從 7H 升級時，請一併核對 Downloader、GUI、Monitor 及來源 Metadata plugin 的 Manifest 雜湊。一般 GUI 固定清單可指定含首尾的範圍，使用 Cookie Bridge 時可在安全條件下自動接續一次。若 Host 仍指向候選版，先保留該目錄，由使用者在正式版重新註冊並檢查連線。相容且已啟用的擴充功能可沿用。

日常使用固定的私人 Portable 目錄，Source checkout 可獨立保留。原地升級先停止工作並備份舊 Manifest 所列產品及 Manifest 本身。核對新包後只替換產品白名單，保留 data、downloads、工具與第三方依賴。回退時恢復原產品，另行移出僅新版新增的產品檔。多檔更新無跨檔原子性。切換後由使用者核對 Extension 位置及 Host 登錄。
將完整 ZIP 解壓至目前帳號可寫入的新目錄，雙擊 `YouTubeAudioDownloader.exe`。Launcher 使用 Windows 內建 PowerShell 5.1，平常只顯示 Downloader GUI，啟動錯誤可改用同目錄的 `啟動下載器.cmd` 查看主控台。Execution Policy 參數只套用到當次 PowerShell 行程，仍受群組原則約束。

## 首次使用

- 在「工具與維護 → 版本與依賴」查看實際狀態。yt-dlp、FFmpeg／FFprobe、Deno 與 bgutil provider/plugin 會按需取得，首次取得 bgutil provider 需要 PATH 上有 Git。FFmpeg 與 FFprobe 從同一壓縮檔取得，已有的執行檔會保留。保留來源模式明確載入包內 Metadata plugin 與產品修補後的 bgutil plugin。啟動 GUI 本身可以在沒有 Git checkout 和這些下載依賴的情況下使用。
- 確認下載位置及登入方式。Phase 7 私人 ZIP 包含 Cookie Bridge 管理與 Extension `0.3.0`。從「工具與維護 → Cookie Bridge 管理」開啟 Extension 資料夾，在目標 Chrome profile 手動載入，回到管理視窗確認註冊與握手。舊 Phase 6D ZIP 的 Bridge 設定依其包內手冊。步驟見 [Cookie Bridge](../tools/cookie-bridge/README.md)。其他登入方式依 [使用說明](../README.md)。
- Music Renamer 為選用功能。到「工具與維護」指定已核對來源的獨立 `MusicRenamer.exe`，或指定具有專屬環境的 Source checkout。

## 單支影片實測

1. 在使用中的 Chrome profile 手動載入或重新載入本安裝目錄的 extension，從「Cookie Bridge 管理」核對 Host。若指向其他版本，先結束舊版與相關作業，再確認重新註冊。切換會影響同帳號的其他安裝。保持 Chrome 開啟，完成「Bridge 連線檢查」。後續保留來源下載仍需本人登入符合需求的 YouTube Premium 帳號。
2. 雙擊 `YouTubeAudioDownloader.exe`，使用有權下載及保存的單支影片，取消「下載整份播放清單」，選「保留來源音訊（優先高音質）」與「Chrome Cookie Bridge」。貼上含明確影片 ID 的網址，例如影片的分享網址或 `watch?v=…`。單支模式會排除清單參數，純播放清單網址須勾選整份下載。將輸出指定到全新的空測試資料夾。
3. 開始後，依賴取得、確認登入、啟動 Provider 與下載會分別顯示狀態。可切換四頁，下載行程啟動後可暫停與繼續。「結束下載」和關窗都會要求取消，並等待進行中的步驟釋放程序與鎖。Cookie Bridge 會依既有逾時及收尾契約結束。工作完成後記錄計數，再從下載頁開啟 Music Renamer，確認資料夾與初始「尚無預覽」。
4. 只記錄以下核對欄位。GUI 完整執行紀錄留在本機檢查，分享時請使用手動摘要。Cookie、Token、下載簽章 URL、完整命令列及認證診斷原文均排除。

| 要核對 | 證據 |
| --- | --- |
| 成功與輸出數 | GUI 結果與實際最終檔案，列出單檔副檔名、檔案大小和 SHA-256。 |
| 選擇策略與 provenance | 記下 `Available preferred formats`、`Selected format`，對照檔案中的 `SOURCE_FORMAT_ID`、`SOURCE_CODEC`、`SOURCE_ABR`、`SOURCE_CLIENT`。優先序為 774 → 141 → 251 → 原始音訊 fallback。若上游沒有提供某個欄位或格式，照實記錄。 |
| 標籤與封面 | 以候選版的 FFprobe 讀取 container 和 stream，核對標準標籤、`YOUTUBE_ID`、可公開的 `SOURCE_URL` 與附圖 stream。 |
| 音訊保留 | 檢查處理紀錄有無音訊編碼及輸出 codec。若可取得可信的音訊 stream-copy 或來源與輸出的封包雜湊證據，再確認未重編碼。單看輸出 codec 一致只能確認相容。 |
| EJS、provider、plugin | 分開記錄 EJS 實際求解訊息、provider 實際處理請求、Metadata plugin 的處理結果。單看版本、provider ready 或 `/ping` 只算前置證據。若 GUI 紀錄未顯示實際使用，該項標為 `NOT_VERIFIED`。 |

如需協助核對，可提供測試音訊的本機絕對路徑與以上摘要。FFprobe 和 SHA-256 都只需唯讀存取該檔案。Renamer 的 Rename／Undo 已有合成音訊驗收，這次實測只需確認交接。

## 升級及換機

| 類別 | 位置與處理方式 |
| --- | --- |
| 程式檔 | `Manifest.json` 列出候選版檔案。Launcher、腳本、plugin 與 Bridge 採同一版完整部署。 |
| 使用者資料 | 根目錄下的 `data/` 含 Tracker、Archive、主題、版本偏好與認證狀態。預設媒體在 `downloads/`、診斷在 `logs/`。Renamer 啟動設定在 `%APPDATA%\YouTube Audio Downloader\music-renamer-launcher.json`，同一使用者的不同安裝位置共用這項設定。 |
| 可重取依賴 | `tools/` 下由程式取得的 yt-dlp、FFmpeg、FFprobe、Deno、provider 及其 plugin 應依既有流程取得。「版本與依賴」可確認本機狀態。 |
| 機器設定 | Chrome extension 的載入位置、HKCU Native Messaging host 與 Windows Task Scheduler 動作含路徑。排程使用固定任務名稱，切換前應核對其現有目標。 |

1. 先停止下載、Monitor、排程觸發及 Cookie Bridge 匯出。備份舊目錄和需要的資料。建議用 [Tracker 備份與還原](tracker-backup.md) 移轉 Tracker 和 Archive，它會要求重新指定位置、認證方式。
2. 將新版放入另一個新目錄，先比對 Manifest。核對輸出絕對路徑、主題及 Renamer 路徑。按需移轉資料或重新設定偏好。Cookie 和短效匯出請求由目標機器的登入環境重新產生。
3. 在目標使用者及 Chrome profile 重設 extension 位置和 Native Messaging host。測試完成後，在新位置明確重建或更新排程，檢查動作的 Windows PowerShell、腳本路徑和執行帳號。保留可回退的舊資料及對應設定，直到新環境驗證完成。

直接覆蓋式解壓可能混用新舊程式或留下失效的機器路徑。先完成上述檢查再切換。

切換安裝位置時，可保留舊目錄與既有輸出原位。將正式 ZIP 解壓到新目錄，重新指定下載位置。只有需要使用的 Tracker 才從備份匯入。Renamer EXE 若仍位於有效路徑，可沿用同一使用者的 APPDATA 設定。回退前先停止新位置的工作，保留兩邊資料，再核對舊位置及共用偏好與機器設定。

## 從來源建置

在 checkout 根目錄以 64-bit Windows PowerShell 5.1 執行。指定 repository 外已存在的父目錄，其下的目的目錄必須全新。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\packaging\Build-PrivatePortable.ps1 -Destination 'D:\Portable\Downloader' -RequireCleanCommit
```

建置端使用 Git 讀取來源 HEAD 與工作樹狀態，使用 Windows .NET Framework C# compiler 編譯 GUI Launcher，並在輸出目錄依既有 build script 編譯及 self-test Cookie Bridge。正式私人交付應使用 `-RequireCleanCommit`，建置前後會核對乾淨狀態與來源 HEAD。未提交版本可移除此選項做工作樹候選版，`build-info.json` 會反映 dirty 狀態。檔案來源、SHA-256 與編譯器資訊也在該檔案，輸出位元組可能隨建置環境及時間變化。

`Manifest.json` 含發行目錄內每個其他檔案的相對路徑、位元組數與 SHA-256。Manifest 本身可由外部證據另記雜湊。它涵蓋初始候選檔案，使用中產生的資料應另行管理。建置失敗時保留部分輸出以便診斷，請以全新路徑重試。

## 驗收邊界

Phase 6 使用者已通過真實 Premium 下載及單支複驗。Phase 7 使用者已在 Portable 候選版與 Source 驗證 Bridge 管理與真實 Chrome 握手。移轉驗收在同一 Windows 主機的隔離環境覆蓋 Tracker／Archive 還原、Renamer 命名資料匯入與新路徑交接。yt-dlp EJS 實際求解、來源音訊封包逐位元比對、Clean Windows 與高 DPI 尚待驗證。此交付供私人使用，公開 Binary 分發需另行審查。
