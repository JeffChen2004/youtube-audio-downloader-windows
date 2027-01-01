# YouTube 音訊下載器

Windows PowerShell WinForms 工具，可下載一支或多支 YouTube 影片及播放清單的音訊、追蹤播放清單新增項目，並透過 Windows Task Scheduler 定期執行無介面 Monitor。

請只下載你有權存取及保存的內容，並遵守 YouTube 服務條款、著作權法與內容授權。本工具不會繞過 DRM。

## 7I-7F 升級

請同步更新下載器、Bridge CLI 與 Native Host。要使用通知加速，請確認 Chrome 載入正式目錄的 Extension 0.3.0，並在 Bridge 管理核對 Host 路由及連線。詳見[私人版移轉](docs/private-portable.md)。

重新認證、接續及整體下載分開顯示結果。接續成功仍可能有先前失敗項目，請檢查整體摘要與待處理清單。既有輸出不會因接續而被覆寫。

## 系統需求

- Windows 10/11
- Windows PowerShell 5.1（GUI、Monitor 與 Task Scheduler 預設使用）
- 網路連線
- Chrome（只有 Chrome Cookie Bridge 模式需要）
- Git（首次安裝 bgutil PO Token provider 時需要）
- .NET Framework 4.x 的 64-bit C# compiler（建置 Cookie Bridge 時需要）
- 資料夾交接可選擇獨立的 `MusicRenamer.exe`（推薦），或具有專屬 `.venv` 的 Music Renamer Source checkout

程式會在需要時下載官方 `yt-dlp.exe`、FFmpeg、Deno 及 bgutil provider/plugin 到 `tools/`。這些 runtime dependency 與編譯輸出不納入 source repository。

## 啟動

私人 Portable 解壓後可雙擊 `YouTubeAudioDownloader.exe`。啟動與換機方式見 [私人 Portable 使用說明](docs/private-portable.md)。

雙擊：

```text
啟動下載器.cmd
```

或在專案目錄執行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\YoutubeAudioDownloader.ps1
```

下載結果預設位於 `downloads/`。

### 如何解讀下載結果

- 成功需要同一項目的開始、移動後來源標籤處理成功、影片完成三項證據，並在程序結束後核對錯誤。進度達 100%、檔案存在或 Archive 已記錄都不能單獨證明成功。
- 缺少選用欄位、來源未提供封面、可恢復的重試警告不會額外計入失敗。實際轉檔、嵌入或寫檔錯誤優先於一般完成訊息。若錯誤無法可靠歸屬，請查看工作紀錄及「無法確認」項目。
- 跳過只計整項，跳過片段不算整首。取消保留已確認的結果，只把正在處理且因取消中止的項目列為已取消。多網址依去重後輸入計算未執行數。播放清單分列來源總數與已辨識項目，無法確認剩餘範圍時顯示「未執行：未知」。
- 收到明確的帳號 Cookie 失效通知後停止目前程序，絕不切換匿名。失效警告可能屬於整份工作，所以有警告的項目數仍可能為零。
- **7I-6 驗收** 使用者在 181 項真實工作中遇到一次自然認證失效，前 90 項完成後重新驗證，從第 91 項完整接續，最終全部完成。部分接續與人工補下載另以離線案例驗證。實際接續仍取決於清單身分、程序收尾與檔案狀態。
- **自動接續** 僅適用於一般 GUI 搭配 Chrome Cookie Bridge 的固定播放清單，包含全部或指定範圍、保留來源或重新編碼。首次驗證後會多一次輕量清單查詢，可能增加開始前的等待。若未能取得完整順序，會提示本次停用接續，仍可正常下載。清單身分、要求範圍有明確衝突或認證失效時會停止。
- 下載程序回報可信的 Cookie 失效訊號時，若有完整初始快照、可能仍有工作且舊程序及資源已安全收尾，每份工作最多自動重新取得一次 Chrome Cookie，即使尚無法確認中斷位置也可重新認證。完整驗證登入和 Premium 後，會重新比對原選定範圍。優先從可安全重試的位置完整接續。如果只有已辨識前段末尾的一項或連續數項無法確認，且寫入前的身分核對、原始位置與完成紀錄能證明後續範圍安全，會保留這些項目的原有資料，自動從下一項接續。請依摘要中的原始序號人工核對「無法確認」項目。部分接續不會重試或清除這些項目。無法界定錯誤影響範圍時仍會停止。若摘要顯示「重新認證結果：成功」與「自動接續結果：未執行」，請先檢查未確認項目及輸出資料夾。這不代表瀏覽器帳號已登出。可隨時停止。若再次失效、清單變動或碰到殘留檔案，請檢查登入、清單順序與輸出資料夾，再自行決定接續範圍。程式不會代為清除殘留檔案。兩次下載依原始位置及影片 ID 合併結果，取消不會清除先前成功的項目。
- 部分接續另要求首次程序寫入前的逐位置記錄與完整輸出事件相符。記錄只存在該次工作的 Windows 共用記憶體，含工作識別戳記與位置旗標。若證據缺失或不一致，停用部分接續。程序收尾異常時記錄程序樹、雙通道讀取狀態、佇列筆數與等待時間，保留安全鎖。
- 播放清單結束後，可在工作狀態按 **查看待處理項目**，切換本次程式開啟期間的工作。勾選原始序號，再按 **補下載選取項目**。可全選、取消全選、複製目前工作清單或開啟原輸出資料夾。關閉程式即清空清單。
- 補下載沿用原工作設定，重新核對身分並單獨統計。未確認身分的列無法勾選。清單變動或輸出衝突時會停止，請先核對原檔。補下載不會自動清理殘留，也不會重寫原工作摘要。
- 若出現「無法完整核對程序輸出」，程式會保留已確認結果並停止接續。請到 **工具與維護 → Cookie Bridge 管理 → 檢查安全收尾**。若顯示可以復原，再按 **安全復原**。完成後可重新檢查，並自行開始新工作。復原不會重新下載、取得 Cookie 或修改媒體。
- pending 用來避免未確認退出的程序繼續使用認證或工具時，被另一份工作或工具更新干擾。仍在使用時請等工作結束再查。若記錄來自舊版、只剩一份、內容損壞、環境已變更或復原失敗，請保留現況並提供已去識別的錯誤代碼給維護者。不要自行刪除保護檔、認證資料或重新安裝 Bridge 嘗試解鎖。
- 單次 HTTP 403 或來源格式變更不代表登入失效。清單中有連續三個位置、可唯一辨識的不同影片各自回報 403 錯誤，或多網址連續三個不同項目因 403 失敗時，停止工作並提示檢查權限。無法歸屬的 403 不按訊息行數累計。
- Tracker 遇到失敗或無法確認時不更新上次成功時間。yt-dlp 可能已在後處理錯誤後寫入 Archive，重試時仍可能跳過，請先核對輸出。下載器不會自動刪除或重建 Archive。

## Music Renamer 資料夾交接（選用）

下載並累積歌曲後，可按「使用 Music Renamer 整理目前資料夾」。首次使用會要求設定受信任的 `MusicRenamer.exe`（推薦），也可保留既有 Source checkout 模式；啟動模式與明確指定的路徑保存在使用者 APPDATA。以 `--folder` 交接目前輸入框中的既存絕對資料夾，不猜測最近下載位置或 Tracker 位置、不建立資料夾。

Renamer 只會選取資料夾；請自行掃描、預覽、確認後批次改名。EXE 模式直接啟動指定檔案；Source 模式的 GUI Python runtime 由獨立 Renamer checkout 管理。設定視窗／本次開啟的 Renamer 存活期間，本 GUI 不開始新下載或 Tracker batch；關閉 Downloader 不會終止 Renamer。詳見 [folder handoff 說明](integrations/music-renamer/README.md)。

「工具與維護」可重新指定模式與路徑。Downloader 每次啟動前重驗路徑；失效時不執行、不搜尋替代 EXE，也不從 EXE 靜默切到 Source 或系統 Python。此設定只描述啟動目標，與已退休的 `data/music-renamer.json` 自動改名設定無關。

此精簡版已移除下載後自動命名、舊第三分頁、Core adapter 與 managed Core runtime 接線。舊 `data/music-renamer.json` 不再讀取，無論 enabled 值或檔案是否損壞，都不會啟動自動改名；檔案與舊 runtime 留在原處並維持 ignored，不自動清理。舊 `-EnableMusicRenamer`／`-MusicRenamerConfigPath` 參數會在工作開始前明確拒絕（exit 2）。

下載仍保留 Metadata／封面、來源 ID 檔名、Tracker 與 yt-dlp archive。Headless 保留 `rename_requested=false`、空 `rename_results` 等相容欄位，不需要 Music Renamer Core runtime。

## 下載與品質

左側導覽分為「下載音訊」、「播放清單」、「自動追蹤」及「工具與維護」。未儲存偏好時使用深色主題，左下方可切換淺色或深色，選擇會儲存在程式根目錄的 `data/gui-theme.txt`。標題列、原生捲動條、下拉箭頭與 Windows 系統對話框沿用系統外觀。預設與最小視窗已在隔離環境的既有顯示縮放下驗證，高 DPI 尚未驗證。

「下載音訊」支援：

- 單支／多支影片，或一次一份完整播放清單
- 保留來源音訊（優先高音質）或重新編碼
- Opus、MP3、M4A、FLAC、WAV
- Chrome Cookie Bridge（預設）、Cookie 檔案、瀏覽器直接讀取或不登入。啟動時只選擇登入方式，Cookie 匯出仍由需要認證的操作觸發

選擇「單支／多支影片」後，每行貼一個含明確影片 ID 的 YouTube 網址。Downloader 會移除播放清單上下文，依影片 ID 去重並保留首次出現的順序。畫面顯示有效、重複及無效數量，有無效行時須修正後才能開始。「播放清單」一次接受一個網址。品質探測位於「進階音質」，一次接受一個網址。

**播放清單預設全部下載。** 要從中斷處手動接續，貼上含 `list` 的播放清單網址，選「指定範圍」。從 1 開始計數，包含起點與終點。起始填 106、結束留空會從第 106 項下載至最後，結束填 123 則最多處理 18 項。超過清單末尾的部分不會下載。只有確認清單長度時才提示起點超出範圍。

每次快照最多等候 60 秒，限制為 262,144 字元及 1,500 項。看到 `SNAP-` 診斷代碼時，請核對範圍，必要時縮小範圍另開工作。快照不完整時，後續登入失效會停止，摘要會說明未執行重新認證。回報時只需提供代碼及數量，請勿分享認證資料。

連續三個能可靠辨識的不同項目出現 HTTP 403 時會停止，但單憑 403 不會重新認證。

若網址含有效的 `index`，按「從此項開始」可填入起點並清空終點。貼上網址本身不會採用該位置。清單可能重新排序，請先核對要接續的項目。動態 Mix（清單 ID 以 `RD` 開頭）不提供位置快捷操作或指定範圍。換到另一份可辨識的固定清單或重新啟動後預設全部下載。無法辨識目標時，指定範圍會拒絕啟動。

一般 GUI 的「播放清單」在全部下載及指定範圍時均忽略外部 yt-dlp 設定檔，避免意外改變順序、篩選或輸出。若依賴設定檔中的代理等選項，這兩種模式也不會套用。開始工作後範圍固定，不套用至 Tracker、補齊、Monitor 或排程。

檔名與 Metadata 保留原始播放清單序號。第 106 項可能是本次第 1 項。摘要只結算本次範圍，範圍外項目不列入跳過或未執行。來源總數、實際範圍或未執行數無法確認時顯示未知。下載仍遵守既有防覆寫規則。手動指定範圍啟動的是新工作，不會讀取上一次工作的快照。

多支影片使用相同的音質、認證與輸出設定。背景工作共用依賴準備、Cookie Bridge 匯出與登入／Premium 驗證，以及保留來源模式所需的 Provider。各支影片依序核對 ID 並獨立處理。原生瀏覽器認證仍由各 yt-dlp 子程序讀取。單項下載失敗會繼續下一支，明確的認證失敗、Provider 致命錯誤或取消會停止批次。工作區顯示成功、跳過、失敗與未執行項目。

工作狀態會隨實際準備階段更新。保留來源時，選定來源後才顯示預計輸出格式。完成時若有警告，展開紀錄可查看安全摘要。「有警告的項目」依項目去重，不另計為失敗。等待較久時可查看該階段已等待的秒數。登入與 Premium 資格在同一次探測中確認。按「結束下載」後，介面會等候相關程序安全收尾。

「展開完整執行紀錄」可查看各項結果、來源格式、傳輸進度及摘要。百分比只代表該項傳輸，達到 100% 時仍可能有後處理。紀錄會略過重複進度與未辨識的外部程序輸出，並隱藏可能含認證資料的訊息。分享診斷前仍請檢查本機路徑、播放清單名稱及其他個人資訊。

工作期間可切換頁面與查看紀錄，子程序啟動後可暫停或繼續。結束或關閉視窗時會等待目前步驟和程序收尾。GUI 紀錄中的 `[Timing]` 行僅包含階段名稱及毫秒數。

「保留來源音訊（優先高音質）」會對每支影片獨立使用以下優先順序：

```text
774 > 141 > 251 > 其他原始音訊 fallback
```

- 各影片可用格式不同，優先序不保證所有來源的絕對音質。保留模式只選支援的純音訊，沒有安全選項時會回報錯誤，不改抓含影片的格式。
- WebM 內為 Opus 時只換容器成 `.opus`，AAC／M4A 保持原格式。格式 ID 本身不能證明編碼或容器。
- 換容器會保留壓縮音訊封包。容器記錄時間與尾端裁切的方式可能不同，不保證播放器解碼後的取樣數完全相同。
- 只有「重新編碼」模式才依 GUI 指定格式與 bitrate 轉碼。

來源允許時，輸出會嵌入標題、演出者／頻道、專輯、YouTube ID、來源 URL、實際 format ID／codec／ABR／client、播放清單資訊及縮圖。Metadata 與封面處理不會重新編碼保留模式的音訊串流。

### 預設檔名與重複下載

保留既有清單序號與來源標題，在最後的影片 ID 前加入逐項選中的來源格式。例：

```text
Artist - Title [774] [VIDEO_ID].opus
Artist - Title [141] [VIDEO_ID].m4a
Artist - Title [774] [VIDEO_ID].mp3
```

最後一例是從 774 明確轉成 MP3。副檔名表示最終輸出，格式 ID 與 `SOURCE_FORMAT_ID` 表示轉碼前的來源。標題原有的方括號保留。檔名標題最多 160 個 UTF-16 單位，完整標題仍供標籤使用。來源 ID 缺失、占位值或不符合安全字元與長度限制時使用 `[unknown]`，來源標籤留空，成功項目歸入未知。

一般下載不掃描資料夾推測歷史。舊名稱、手動改名或同影片的其他來源格式可與新檔共存，因此可能再次下載。不追溯改名或更新舊檔標籤。

下載前若同名來源檔、目標檔、封面或常見暫存檔已存在，該項會回報衝突失敗。即使是空檔或中斷留下的 `.part`，也不自動續傳或清除。請先核對檔案或選用空資料夾。檢查後仍請避免其他程式同時寫入相同路徑。

Tracker 仍由 yt-dlp 依 Archive 辨識影片。換檔名或來源格式不會觸發已封存影片重新下載。後處理失敗時 Archive 仍可能已有紀錄，請核對摘要與實檔，勿將 Archive 當作成功證明。

## yt-dlp 版本管理

首次需要 yt-dlp 時，會驗證並安裝官方 GitHub Release。尚無偏好時預設 Nightly，既有執行檔會繼續使用。「工具與維護」的「版本與依賴」可查看已安裝版本與頻道、儲存 Stable／Nightly 更新偏好、手動檢查更新，以及確認後安裝、更新、切換或回退。舊安裝的來源頻道無法確認時會顯示未知。

「儲存偏好」決定後續自動檢查的頻道。改選頻道後也可直接按「檢查更新」，再確認所顯示的版本。啟動自動檢查預設開啟，每 24 小時至多嘗試一次，結果顯示於執行紀錄。

安裝及更新會核對同一 Release 的 SHA-256 與執行檔版本，發布後再驗證一次。執行中的下載或探測會阻擋替換。「回退上一版」會驗證備份並保留已儲存的頻道偏好。遇到中斷標記或回復不完整時，請先保留提示指向的檔案供檢查。

「讀取本機依賴」可查看 FFmpeg、FFprobe、Deno、EJS、PO Token Provider 與 plugin 的探測結果。檔案、版號與本機服務回應各自只證明所顯示的狀態。隔離環境已用官方 Release 驗證首次安裝、更新、頻道切換與回退。資產、雜湊與操作限制見 [yt-dlp 版本管理契約](docs/yt-dlp-version-management.md)。

## Chrome Cookie Bridge

Cookie Bridge 讓 Chrome 自己透過 Native Messaging 匯出限定 YouTube／Google domain 的登入 Cookie，不直接讀取可能被 Chrome 鎖定的 SQLite database。

### 建置

日常使用私人 Portable 時，從固定的安裝目錄啟動 YouTubeAudioDownloader.exe。Source checkout 仍可獨立使用。部署、換機與回退方式見 [私人 Portable](docs/private-portable.md)。

Source checkout 更新 `tools/cookie-bridge/CookieBridge.cs` 後，須同步重建本機 Host。先關閉 Downloader 並等候 Bridge 作業結束，再從 repository 根目錄執行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\cookie-bridge\build.ps1
.\tools\cookie-bridge\dist\cookie-bridge.exe self-test
.\tools\cookie-bridge\dist\cookie-bridge.exe management-probe
```

看到 `cookie-bridge-management-v1` 後，可重新開啟管理視窗核對路徑。Portable 隨包提供 Host；若檔案缺失或版本不符，請核對 Manifest 或改從完整相容的 Portable 目錄啟動。

### 載入 extension

1. 開啟 `chrome://extensions`。
2. 開啟「開發人員模式」。
3. 選擇「載入未封裝項目」。
4. 選擇本專案的 `tools\cookie-bridge\extension`。

Extension ID 由 manifest public key 固定；該 ID 不是登入憑證。

### 註冊 Native Messaging host

開啟「工具與維護 → Cookie Bridge 管理」，檢查生效的 Manifest 與 Host EXE 路徑。首次註冊或切換到新安裝時，確認比較視窗中的舊、新路徑。這會變更目前 Windows 帳號的 Native Messaging host 指向。關閉其他 Downloader 並等候相關下載、CLI 匯出及排程工作結束後，再確認註冊。

保持 Chrome 開啟，載入或重新載入 `0.3.0` Extension，再按「Bridge 連線檢查」。這次檢查只測原生握手。0.2.0 仍支援原本的輪詢與連線檢查。0.3.0 可在 GUI 選用 Bridge 時預先連線，不會提前匯出。詳見 [通知與備援](tools/cookie-bridge/README.md)。

手動 CLI 入口仍可使用：

```powershell
.\tools\cookie-bridge\dist\cookie-bridge.exe install
```

Installer 會依 executable 與專案實際位置動態產生 Native Messaging manifest，並只在目前使用者的 HKCU 登錄。沒有需要提交的固定本機絕對路徑。

更完整的架構、權限與驗證說明見 [`tools/cookie-bridge/README.md`](tools/cookie-bridge/README.md)。

## Cookie 與 Credential 安全

下載器自動匯出的暫存檔會在最後使用結束後移除。異常中斷時請先到「工具與維護 → Cookie Bridge 管理 → 檢查安全收尾」，只在允許時執行安全復原。不要手動清空認證目錄。舊版固定檔、獨立 CLI 輸出及自備 Cookie 均保留。這項清理不保證實體資料不可復原。升級時請同步更新下載器和 Native Host。

`data/auth/youtube.cookies.txt` 等 Cookie 檔具有帳號登入權限，等同敏感憑證：

- 不要分享、貼到 issue、上傳雲端或提交 Git。
- 不要將 verbose auth log 公開。
- 懷疑外洩時，請從 Google 帳號安全設定撤銷相關 session。
- Cookie Bridge 匯出或驗證失敗時，下載器會停止，不會匿名 fallback 或沿用舊 Cookie。
- 匯出成功只表示已取得資料。新版驗證要求配套的 v2 驗證器，舊 Host 的成功文字無法通過。僅辨識到本機帳號 Cookie 無法確認登入。Cookie Bridge 暫時依賴 Premium 肯定訊號確認登入，缺少此訊號時連重新編碼也會停止。這是暫時限制，不能據此判定沒有 Premium。其他認證方式維持原有行為。

Repository 的 `.gitignore` 排除 `data/auth/`、常見 Cookie filename、logs、downloads、tracker runtime state 與第三方 binary。公開前仍應使用 `git status` 及 secret scan 再確認一次。

## 播放清單追蹤

GUI 的「播放清單」可：

- 加入、編輯、啟用／停用或移除 tracker 設定
- 查看上次檢查／成功時間、Auth Mode、輸出資料夾及 archive 項目數
- 立即檢查全部或選定的 tracker

新增時選「補齊目前播放清單」，儲存後只會要求一次該清單的背景檢查。若工作取得鎖時設定已變更或移除，會停止補齊並記錄原因。若顯示已儲存但未啟動，請重新確認清單後再執行檢查。儲存時原樣保留既有封存（含孤立或空檔）。補齊前若末行缺少換行，會補上分隔，避免新舊紀錄黏合。缺檔及下載紀錄由 yt-dlp 管理。

「從現在開始追蹤」不立即下載。程式在暫存副本上由 yt-dlp 加入目前項目，不重設既有歷史。兩種模式遇到已有設定或封存時都需確認，取消不變更兩檔。初始化在追蹤鎖內先發布封存再保存設定；一般保存失敗會嘗試回復，沒有跨檔原子性或斷電保證。若提示回復不完整，請先暫停該清單的檢查，保留錯誤所列設定、封存及備份，核對後再恢復使用。

「自動追蹤」分開顯示目前生效的 Windows 排程及尚未套用的編輯。選擇固定間隔、每日或每週後，按「套用排程」才會更新排程。「立即執行自動追蹤」會在背景檢查目前啟用的播放清單，可在「追蹤執行紀錄」查看結果。「移除排程」會停用定期執行。

「啟用播放清單」只決定 Monitor 執行時是否檢查該清單；「自動追蹤」則決定 Windows 是否定期啟動 Monitor，兩者是不同設定。

Runtime 設定與 yt-dlp download archive 位於：

```text
data/tracked-playlists/<playlist_id>.json
data/tracked-playlists/<playlist_id>.archive.txt
```

這些檔案可能包含私人播放清單、輸出路徑與觀看／下載狀態，因此不納入 Git。公開格式範例見 [`examples/tracked-playlist.example.json`](examples/tracked-playlist.example.json)。

### Tracker 備份與還原

1. 在「工具與維護」選擇「匯出備份」，將 Tracker 設定和 Archive 儲存為新的 ZIP。
2. 在目標 Downloader 選擇「匯入備份」，開啟 ZIP 並核對預覽。孤立 Archive 也會顯示，還原時會保留原檔。
3. 為每個 Tracker 指定既存的絕對下載路徑與認證方式，再按「確認還原」。還原後 Tracker 預設停用，請核對設定後再啟用。Windows 排程需另行設定。

預覽會區分已配對、空封存、缺少封存與孤立封存，並標示各 Tracker 的設定是否已填寫。確認後由備份還原程序驗證設定及備份指紋。

備份不含媒體、舊下載路徑、Cookie 或舊認證設定。Archive 只是 yt-dlp 的記錄，仍需另外移轉及確認媒體檔案。ZIP 未加密，請妥善保存。

若目標已有同名 Tracker 或 Archive，會拒絕整批匯入。儲存區忙碌時，可在相關作業結束後重試。多檔還原不保證跨檔原子性或當機復原。若介面回報回復不完整，請先檢查列出的殘留路徑。詳見 [Tracker 備份與還原契約](docs/tracker-backup.md)。

## Headless Monitor

不開啟 GUI 檢查所有 `enabled=true` tracker：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\PlaylistMonitor.ps1 -CheckAll
```

也可使用 PowerShell 7 啟動入口；實際 downloader worker 仍使用 Windows PowerShell 5.1：

```powershell
pwsh.exe -NoProfile -File .\PlaylistMonitor.ps1 -CheckAll
```

Monitor 使用 `$PSScriptRoot` 定位專案，不依賴目前工作目錄。每次執行的 log 位於 `logs/playlist-monitor/`，named mutex 會阻止重疊執行。

## Windows Task Scheduler

Task 名稱固定為 `YoutubeAudioDownloader_PlaylistMonitor`，使用目前登入使用者、Interactive logon、Limited run level，且不要求系統管理員權限。

### 固定間隔

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\PlaylistMonitorTask.ps1 `
  -Install -Mode Interval -IntervalMinutes 60
```

### 每日固定時間

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\PlaylistMonitorTask.ps1 `
  -Install -Mode Daily -Time "20:00"
```

### 每週指定時間

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\PlaylistMonitorTask.ps1 `
  -Install -Mode Weekly -Days Monday,Wednesday,Friday -Time "20:00"
```

### 查詢、立即執行與移除

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\PlaylistMonitorTask.ps1 -Status
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\PlaylistMonitorTask.ps1 -RunNow
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\PlaylistMonitorTask.ps1 -Remove
```

重複 `-Install` 會更新同一個 Task。`-Remove` 只移除 Windows Task，不刪除 tracker JSON、archive、音訊、logs、Cookie Bridge 或 extension。

## 開發診斷工具

[`tools/diagnostics/Compare-YtDlpVersions.ps1`](tools/diagnostics/Compare-YtDlpVersions.ps1) 比較已安裝的 yt-dlp 與另外放置的 Nightly 參考版本，在相同 URL、Cookie 與 mweb 條件下可見的音訊格式。`-Url` 與 `-CookiePath` 須明確提供。

## 本機資料目錄

下列內容不應提交：

- `data/auth/`：Cookie、Native Messaging manifest、nonce／result 等認證狀態
- `data/tracked-playlists/`：tracker JSON 與 download archive
- `downloads/`：下載的音訊
- `logs/`：診斷與 Monitor logs
- `tools/*.exe`、provider runtime、plugin ZIP：下載或建置產物

## 開發路線與發布策略

專案維持公開原始碼，並遵守 MIT License 與所用第三方元件各自的授權義務。目前 Binary 策略是私人使用；公開 EXE／ZIP 發布是長期可選工作，不是目前開發或同步閘門。

後續順序：

1. Tracker／Archive 備份還原與換機移轉（Phase 3B 已完成）。
2. yt-dlp 版本管理與依賴狀態（Phase 4 已完成）。
3. Downloader GUI 使用體驗與外觀優化（Phase 5）。
4. Downloader 私人 Portable 打包與 Renamer EXE 交接（Phase 6）。
5. 換機與升級驗收（Phase 7）。
5. 換機及升級驗收。
6. 作品集整理與後續實用功能。

## 第三方元件

本專案會使用 yt-dlp、FFmpeg、Deno 與 bgutil-ytdlp-pot-provider。它們是獨立的第三方專案，各自由其上游授權條款規範；本 repository 不提交其下載 binary。請查看各上游專案的 license 與發行資訊。

## License

本專案原始碼採用 [MIT License](LICENSE)。第三方元件仍依其各自的授權條款提供。
