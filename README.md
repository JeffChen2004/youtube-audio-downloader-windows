# YouTube 音訊下載器

Windows PowerShell WinForms 工具，可下載單支 YouTube 影片或播放清單的音訊、追蹤播放清單新增項目，並透過 Windows Task Scheduler 定期執行無介面 Monitor。

請只下載你有權存取及保存的內容，並遵守 YouTube 服務條款、著作權法與內容授權。本工具不會繞過 DRM。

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

## Music Renamer 資料夾交接（選用）

下載並累積歌曲後，可按「使用 Music Renamer 整理目前資料夾」。首次使用會要求設定受信任的 `MusicRenamer.exe`（推薦），也可保留既有 Source checkout 模式；啟動模式與明確指定的路徑保存在使用者 APPDATA。以 `--folder` 交接目前輸入框中的既存絕對資料夾，不猜測最近下載位置或 Tracker 位置、不建立資料夾。

Renamer 只會選取資料夾；請自行掃描、預覽、確認後批次改名。EXE 模式直接啟動指定檔案；Source 模式的 GUI Python runtime 由獨立 Renamer checkout 管理。設定視窗／本次開啟的 Renamer 存活期間，本 GUI 不開始新下載或 Tracker batch；關閉 Downloader 不會終止 Renamer。詳見 [folder handoff 說明](integrations/music-renamer/README.md)。

「工具與維護」可重新指定模式與路徑。Downloader 每次啟動前重驗路徑；失效時不執行、不搜尋替代 EXE，也不從 EXE 靜默切到 Source 或系統 Python。此設定只描述啟動目標，與已退休的 `data/music-renamer.json` 自動改名設定無關。

此精簡版已移除下載後自動命名、舊第三分頁、Core adapter 與 managed Core runtime 接線。舊 `data/music-renamer.json` 不再讀取，無論 enabled 值或檔案是否損壞，都不會啟動自動改名；檔案與舊 runtime 留在原處並維持 ignored，不自動清理。舊 `-EnableMusicRenamer`／`-MusicRenamerConfigPath` 參數會在工作開始前明確拒絕（exit 2）。

下載仍保留 Metadata／封面、來源 ID 檔名、Tracker 與 yt-dlp archive。Headless 保留 `rename_requested=false`、空 `rename_results` 等相容欄位，不需要 Music Renamer Core runtime。

## 下載與品質

左側導覽分為「下載音訊」、「播放清單」、「自動追蹤」及「工具與維護」。未儲存偏好時使用深色主題，左下方可切換淺色或深色，選擇會儲存在程式根目錄的 `data/gui-theme.txt`。標題列、原生捲動條、下拉箭頭與 Windows 系統對話框沿用系統外觀。預設與最小視窗已在隔離環境的既有顯示縮放下驗證，高 DPI 尚未驗證。

「下載音訊」支援：

- 單支影片或整個播放清單
- 保留來源最佳品質或重新編碼
- Opus、MP3、M4A、FLAC、WAV
- Chrome Cookie Bridge（預設）、Cookie 檔案、瀏覽器直接讀取或不登入。啟動時只選擇登入方式，Cookie 匯出仍由需要認證的操作觸發

單支模式需要能辨識明確影片 ID 的網址，會排除播放清單上下文。純播放清單網址請勾選「下載整份播放清單」。GUI 在背景準備依賴、確認登入、啟動 Provider 及執行下載，工作期間可切換頁面與查看紀錄。下載子程序啟動後可暫停或繼續。結束或關閉時會等待目前步驟與程序收尾。工作區顯示成功、跳過與失敗計數，品質探測位於「進階音質」。

「保留來源最佳品質」會對每支影片獨立使用以下優先順序：

```text
774 > 141 > 251 > 其他原始音訊 fallback
```

- 774／251：保留原始 Opus，必要時只從 WebM remux 成 `.opus`。
- 141：保留原始 AAC／M4A。
- 只有「重新編碼」模式才依 GUI 指定格式與 bitrate 轉碼。

來源允許時，輸出會嵌入標題、演出者／頻道、專輯、YouTube ID、來源 URL、實際 format ID／codec／ABR／client、播放清單資訊及縮圖。Metadata 與封面處理不會重新編碼保留模式的音訊串流。

## yt-dlp 版本管理

首次需要 yt-dlp 時，會驗證並安裝官方 GitHub Release。尚無偏好時預設 Nightly，既有執行檔會繼續使用。「工具與維護」的「版本與依賴」可查看已安裝版本與頻道、儲存 Stable／Nightly 更新偏好、手動檢查更新，以及確認後安裝、更新、切換或回退。舊安裝的來源頻道無法確認時會顯示未知。

「儲存偏好」決定後續自動檢查的頻道。改選頻道後也可直接按「檢查更新」，再確認所顯示的版本。啟動自動檢查預設開啟，每 24 小時至多嘗試一次，結果顯示於執行紀錄。

安裝及更新會核對同一 Release 的 SHA-256 與執行檔版本，發布後再驗證一次。執行中的下載或探測會阻擋替換。「回退上一版」會驗證備份並保留已儲存的頻道偏好。遇到中斷標記或回復不完整時，請先保留提示指向的檔案供檢查。

「讀取本機依賴」可查看 FFmpeg、FFprobe、Deno、EJS、PO Token Provider 與 plugin 的探測結果。檔案、版號與本機服務回應各自只證明所顯示的狀態。隔離環境已用官方 Release 驗證首次安裝、更新、頻道切換與回退。資產、雜湊與操作限制見 [yt-dlp 版本管理契約](docs/yt-dlp-version-management.md)。

## Chrome Cookie Bridge

Cookie Bridge 讓 Chrome 自己透過 Native Messaging 匯出限定 YouTube／Google domain 的登入 Cookie，不直接讀取可能被 Chrome 鎖定的 SQLite database。

### 建置

日常可從 Source checkout 啟動。私人 Portable 用於保存穩定版本、換機與備用，部署方式見 [私人 Portable](docs/private-portable.md)。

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

保持 Chrome 開啟，載入或重新載入 `0.2.0` Extension，再按「Bridge 連線檢查」。這次檢查只測原生握手。舊版 Extension 仍相容既有匯出流程，使用連線檢查前需更新。

手動 CLI 入口仍可使用：

```powershell
.\tools\cookie-bridge\dist\cookie-bridge.exe install
```

Installer 會依 executable 與專案實際位置動態產生 Native Messaging manifest，並只在目前使用者的 HKCU 登錄。沒有需要提交的固定本機絕對路徑。

更完整的架構、權限與驗證說明見 [`tools/cookie-bridge/README.md`](tools/cookie-bridge/README.md)。

## Cookie 與 Credential 安全

`data/auth/youtube.cookies.txt` 等 Cookie 檔具有帳號登入權限，等同敏感憑證：

- 不要分享、貼到 issue、上傳雲端或提交 Git。
- 不要將 verbose auth log 公開。
- 懷疑外洩時，請從 Google 帳號安全設定撤銷相關 session。
- Cookie Bridge 匯出或驗證失敗時，下載器會停止，不會匿名 fallback 或沿用舊 Cookie。

Repository 的 `.gitignore` 排除 `data/auth/`、常見 Cookie filename、logs、downloads、tracker runtime state 與第三方 binary。公開前仍應使用 `git status` 及 secret scan 再確認一次。

## 播放清單追蹤

GUI 的「播放清單」可：

- 加入、編輯、啟用／停用或移除 tracker 設定
- 查看上次檢查／成功時間、Auth Mode、輸出資料夾及 archive 項目數
- 立即檢查全部或選定的 tracker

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
