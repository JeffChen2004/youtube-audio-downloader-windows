# YouTube Audio Downloader Current State

## Current Work

- **7I-7F** 保存 Provider 啟動改善、Bridge 受控通知與受管認證檔。維持公開原始碼、私人 Portable，Phase 8 暫停。
- **7I-7E 使用者人工驗收** A1～A7 完成，安全收尾正常。預熱 48 秒後通知等待 519 ms、匯出 1117 ms。自然失效後重新匯出 1137 ms、Provider 準備 6356 ms，至接續約 26 秒（前次個案約 79 秒）。不同工作個案，非固定效能保證。
- **摘要修正** 取消後沿用同一輸出目錄，181 項中前六項拒絕覆寫，126～181 全部接續成功，整體 175 成功、6 失敗。原候選版錯把先前失敗算入接續結果。修正後以合成事件驗證接續成功 56 項、整體仍部分失敗，另涵蓋接續失敗、取消、再次失效與未知結果。未以修正後版本重跑線上下載。

- **7I-7C-3** Bridge 每次受管匯出獨立建檔，使用鎖持有到清理結束。下載器、CLI 與註冊的 Native Host 需同步更新，Extension 不變。詳見 [受管認證檔](../tools/cookie-bridge/README.md)。

- **7I-7C-2** GUI 選用 Bridge 時預熱 90 秒，下載期間以有期限的本機事件通知獨立監聽埠。Extension 0.3.0 不增加權限，維持原本 30 秒 Alarm。通知不授權匯出，工作仍走一次性請求、完整驗證與 Pending 保護。GUI 取消會撤銷本次匯出。獨立 Chrome for Testing 已驗證 Native Messaging 與合成回覆，候選版另有上述人工驗收。升級、舊版相容性及認證檔殘留風險見 [Bridge 說明](../tools/cookie-bridge/README.md)。

- **7I-7B 獨立複審** 保留原本的 Deno 原始碼啟動方式。GUI 的 ProviderPreparation 包含 ProviderAssets、ProviderPlugin、ProviderDependencies、ProviderPreflight、ProviderSpawn、ProviderReadyWait、ProviderReadyCheck、ProviderConfirm。子計時只記已走到的階段，勿與外層或 ResumePreparation 重複加總。只接受本工作啟動的 Deno 持有 IPv4 loopback 監聽埠，啟動探測前後及派送前核對程序。空埠略過 HTTP，外部服務占用或無法確認所有權時停止，不接管或終止其他工作。
- **Provider 外掛快取** 以 plugin-cache-v2.txt 記錄 ZIP SHA-256、獨立目錄及修補後檔案樹摘要。升級後首次重建，舊收據不沿用。變更修補規則時須升級快取版本。缺檔、目錄或內容變動、外掛更新會重新建置，失敗不回退舊外掛。舊目錄可能仍被其他工作使用，不自動清除。摘要用於比對本機完整性，不提供供應來源驗證。
- **7I-6F** 保存 7I-6A 至 7I-6E 的受控接續、程序排空、安全復原及工作階段補下載。維持公開原始碼、私人 Portable，Phase 8 暫停。
- **使用者人工驗收（7I-6E）** 真實清單首次完成 90 項。15:13:45 自然收到認證失效通知，自動重新認證一次，登入及 Premium 驗證成功。15:15:04 從原始第 91 項完整接續，間隔約 79 秒，再完成 91 項。最終 181/181，失敗、跳過、未執行均為 0。774 共 157 項、141 共 1 項、251 共 23 項。JobTotal 為 1,353,425 ms。未直接確認瀏覽器登出、憑證輪替機制或固定有效期。
- **離線驗收** R28 部分接續保留第 94 項疑義，先完成 180 項，人工單獨補下載該項後待處理歸零。這兩項功能的驗收來自合成程序與隔離 GUI，另有離線媒體測試。

- **7I-6C-2** 一般 GUI 播放清單結算後，依工作在記憶體保留未解決項目與原始請求設定。原工作與補下載分開結算，不改寫原摘要。成功與跳過排除，身分不足不可勾選。未執行位置須有原範圍快照。無快照時只允許已由項目事件取得可靠清單、位置與影片身分者重新核對。
- 補下載是使用者主動建立的新工作。沿用原認證方式、品質及輸出，重取使用鎖，重新認證及核對原範圍。有原快照時核對完整序列及總數。媒體程序僅收到勾選位置，manual guard 對應位置及影片身分，在寫入前逐項檢查衝突。共用記憶體旗標以選取序位索引，事件與結算仍使用原始位置。不得因失效改派連續尾段。只在排空、守衛、結算及最終完成證據齊全後移除對應列。不跨程序保存。
- 7I-6D 整合通過。Monitor 兩次未重現間歇失敗，雙視窗同一份保護僅復原一次。Junction 與硬連結拒絕，符號連結、未知重解析標籤及斷電情境未驗證。

- **Phase 7I-6C-1** 一般固定清單 GUI 的一次重認證額度由完整及部分接續共用。完整接續優先。初次受守衛保護的 pre_process 完成快照身分核對後，依 BoundaryV3 選項發出只有原始位置的 __YAD_BOUNDARY__，只作為可能開始寫入的界線，不能認列成功。只有已辨識前段完全連續、末尾為連續 Unknown、下一位置僅有進度且未通過寫入前守衛、無全域或未歸屬錯誤時，才可隔離疑義並派送原範圍內連續尾段。舊 plugin 沒有新證據時不允許部分接續。第二次遇到衝突仍停止，沒有第三次程序。部分恢復完成保留原 Unknown，不能算整份清單成功。部分接續未在真實工作自然觸發。
- 部分接續另要求首次程序寫入前的逐位置記錄與完整輸出事件相符。記錄只存在該次工作的 Windows 共用記憶體，含工作識別戳記與位置旗標。若證據缺失或不一致，停用部分接續。程序收尾異常時記錄程序樹、雙通道讀取狀態、佇列筆數與等待時間，保留安全鎖。
- **7I-6C-1A** 受控程序採用 Windows 指定繼承清單。主程序、Job 樹、雙側 EOF、讀者完成與故障、最終佇列及結算分開檢查。未完整排空時禁止重派。BoundaryV3 在媒體寫入前先核對映射識別戳記，再寫位置旗標、送出事件並 flush。舊版不提供相符證據時停用部分接續。
- 受管 Bridge 在匯出前獨占建立並刷寫保護記錄，涵蓋驗證、媒體程序及認證檔清理。建立失敗（Pending=ReservationFailed）不啟動媒體程序。程序樹退出且兩個讀取器與佇列排空後，依原控制代碼移除預留記錄。排空不完整時沿用該記錄，只有完成安全收尾才封存復原證明。若程序突然終止、記錄不完整或解除失敗（Pending=ReleaseFailed），請保留現況交由維護者檢查，勿手動清除。
- **工具與維護 → Cookie Bridge 管理 → 檢查安全收尾 → 安全復原** 只處理具可信收尾證明的成對 pending。若包含受管認證檔，先核對卷、檔案 ID、建立時間和單一連結，依獨占控制代碼移除，才解除保護。工作結束證明使用 Windows CurrentUser 資料保護，綁定原工具及兩份檔案身分。讀者未離開時持有獨占控制代碼。復原重取 Bridge 與工具排他鎖，拒絕舊格式、不完整、額外衝突、重解析路徑及身分不符。未確認時保留阻擋，請由維護者檢查。復原不處理 mutation.pending，也不重新判定下載結果。
- 歷史兩次自然排空異常仍未確定根因。受控故障及 Windows 隔離驗收不能代替私人候選版的真實登入、Provider、長清單、關窗與多實例人工驗收。

- **Phase 7I-6B** 一般 GUI 固定清單的重新認證與下載派送分開判定。一次額度由工作請求保存，匯出前消耗。未綁定影片錯誤及非活動 Unknown 可進入重新驗證，但仍阻擋派送。新快照必須與原選定範圍完全一致，保留逐項及寫入前守衛。詳細紀錄分列 ReauthenticationAllowed、ResumeAllowed、BlockingReasons 與 StopReason。驗收使用合成認證與隔離程序，真實 Chrome 輪替未驗證。

- **Phase 7I** 使用者已驗收 GUI、範圍、進度、取消、快照及長清單下載。7I-4A 以十進位解析補零的原始序號，保留身分及連續性檢查。當時修正版在真實環境的自然失效接續為 NOT_TRIGGERED，接續證據來自離線整合及故障注入。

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
