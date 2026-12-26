# YouTube Cookie Bridge

Cookie Bridge 使用 Chrome Native Messaging 與 Chrome Extension API。匯出由明確的下載或 CLI 請求觸發。

## 架構

1. Task Scheduler 執行 `cookie-bridge export`，建立具有 256-bit 隨機 nonce 的短效匯出請求並刪除舊 Cookie 檔。
2. Chrome extension 透過每 30 秒一次的 alarm 連接 Native Messaging host。
3. Host 驗證固定 extension origin，再把本次 nonce 傳給 extension。
4. Extension 只讀取會套用於 `www.youtube.com`、`music.youtube.com`、`accounts.google.com` 的 Cookie。
5. Host 驗證 domain，輸出 UTF-8、CRLF 的 `data/auth/youtube.cookies.txt`。

沒有 localhost listener、外部 server、telemetry 或匿名下載 fallback。

## 建置與安裝

Source checkout 更新 `CookieBridge.cs` 後，需用下列命令重建本機 `dist`。Git 不追蹤該目錄，Portable Builder 的建置也只輸出到候選目錄。先關閉 Downloader、Monitor 並等候 Bridge 作業結束。若需回退，先在安裝目錄外備份原 EXE。從 repository 根目錄以 Windows PowerShell 執行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\cookie-bridge\build.ps1
.\tools\cookie-bridge\dist\cookie-bridge.exe self-test
.\tools\cookie-bridge\dist\cookie-bridge.exe management-probe
```

新版 Host 回傳 `cookie-bridge-management-v1`。管理介面分別標示缺檔、舊版及探測失敗；Host 狀態與登錄指向各自核對。Portable 隨包提供相容 Host，遇到缺檔或版本不符時請核對 Manifest，必要時將完整套件解壓至新目錄。

同一使用者可保留多份安裝。日常使用 Source 時，請確認登錄指向該 checkout。重建或解壓本身不會切換 Host、Extension 或 Windows 排程。

1. 開啟 `chrome://extensions`。
2. 開啟「開發人員模式」。
3. 選擇「載入未封裝項目」，指定 `tools\cookie-bridge\extension`。
4. 此 extension 透過 manifest public key 固定 ID 為 `fijankghajiibgecbhcplneaebaijgma`。
5. 在「工具與維護 → Cookie Bridge 管理」比較原路徑與新路徑，確認「安裝／重新註冊」。GUI 使用下列既有 CLI，並於程序結束後重讀登錄：

```powershell
.\tools\cookie-bridge\dist\cookie-bridge.exe install
```

`install` 只寫入 HKCU 的 Chrome Native Messaging host 登錄以及被 `.gitignore` 排除的 `data/auth` 設定。

### 路徑切換與連線檢查

- 狀態按 Google Chrome 預設查找順序讀取：允許使用者層級 Host 時先 HKCU 後 HKLM，同一 hive 先查 32-bit view。Manifest 的名稱、`stdio`、Host EXE 與固定 allowed origin 都需符合。特殊登錄值、存取失敗或已知政策限制會顯示無法確認。瀏覽器或企業政策的實際行為以真實握手為準。
- 註冊前先關閉同帳號其他 Downloader，等候下載、Tracker、Monitor、排程及 CLI 匯出結束。GUI 檢查本身作業與可辨識的舊程序，沿用 Monitor mutex 協調切換。新版 Host 的操作鎖排除已開始的新版匯出、驗證或診斷，下載鎖涵蓋新版 Downloader 使用 Bridge 的下載。舊版或外部程序可能不遵守這些鎖，請先確實停止它們。
- 「Bridge 連線檢查」會等待約 45 秒。Chrome 要保持開啟，Extension 約每 30 秒輪詢一次。只有收到符合本次 nonce 的回覆才顯示連線成功。此能力從 Extension `0.2.0` 開始。若偵測舊版或逾時，請在 `chrome://extensions` 確認已啟用並重新載入本目錄的新版 Extension，再試一次。
- 診斷使用獨立 `data/bridge-diagnostic/` 暫存狀態與短效 nonce，成功、拒絕或逾時均不碰 Cookie 檔和 export 請求。新版 Extension 的能力欄位與舊版 Host 的 hello 相容。診斷連線結果只代表 Extension／Host 本機通訊，登入與 Premium 仍由下載流程各自驗證。

## 匯出

Chrome 必須正在執行且 extension 已啟用：

```powershell
.\tools\cookie-bridge\dist\cookie-bridge.exe export --timeout 120
```

成功時 exit code 為 `0`，並產生：

```text
data/auth/youtube.cookies.txt
```

失敗或逾時為非零；舊 Cookie 檔會先被移除，因此不會默默沿用舊登入資料。若不想等待下一個 30 秒 alarm，可在執行 `export` 後按 extension 圖示，再按「立即檢查匯出請求」。

## yt-dlp 登入／Premium 驗證

只執行 `--print %(id)s -v --skip-download --no-playlist` 探測，停用外部設定及 plugin，不下載音訊：

```powershell
.\tools\cookie-bridge\dist\cookie-bridge.exe validate `
  --url "https://www.youtube.com/watch?v=VIDEO_ID" `
  --require-premium
```

正常完成時，驗證器的 stdout 格式如下。Downloader 只接受退出碼 0、stderr 空白且下列三行完全符合成功格式的結果。

```text
cookie-bridge-validation-v2
Authentication validation successful/failed
Premium validation successful/failed
```

不會轉印 yt-dlp verbose output 或 Cookie value。yt-dlp 必須成功退出，stdout 只含一筆影片 ID，stderr 必須同時出現指定的 YouTube 帳號 Cookie 與 Premium 偵測行，且沒有錯誤或認證相關警告。前者僅證明本機辨識，後者是目前採用的伺服器頁面訊號，仍可能隨上游變更。沒有獨立可靠的一般登入肯定訊號，因此 Bridge 暫時也會停止無法取得 Premium 肯定訊號的重新編碼工作。重新編碼的產品需求仍是可靠登入，不要求 Premium。缺少訊號不等於確認沒有 Premium。舊版管理探測仍相容，舊版驗證結果不予採信。

Tracker 狀態鎖（若需要）、yt-dlp 使用鎖、Bridge 使用鎖依序取得。下載、品質探測與 Tracker 初始化持有 Bridge 使用鎖至最後使用結束。受委派的匯出與驗證加入該次使用，獨立 CLI 及管理操作遇忙即拒絕。若無法確認子程序退出，保留使用標記並阻擋後續操作，請先確認相關程序已結束再人工檢查 `%LOCALAPPDATA%\YouTube Audio Downloader\cookie-bridge-download.lock.pending` 及 yt-dlp 管理目錄。成功匯出的檔案仍依原設計留在受限目錄，下次匯出前清除，不作跨工作認證快取。

驗證目標須是明確的 YouTube 影片網址，回傳 ID 須與目標逐字相同（區分大小寫）。清單工作由 Downloader 選擇驗證影片。單一用戶端不支援 Cookie 的固定跳過警告不代表整個登入失效，仍須滿足其餘全部肯定條件。管理握手 v1 無法證明驗證器支援 v2。看到舊驗證器提示時，Source checkout 應使用配套原始碼重建 Host，Portable 則應使用同一版本的完整包。

若出現中斷標記，先停止新工作，確認所有相關 Downloader、Monitor、Host 及 yt-dlp 已結束。無法辨識擁有者時維持阻擋。確認無使用者後，先保留標記供排查，只處理已核實屬於中斷工作的使用標記。不要清除更新交易標記或沿用前次認證。

## Task Scheduler

排程動作可使用：

```text
Program: C:\Path\To\YoutubeAudioDownloader\tools\cookie-bridge\dist\cookie-bridge.exe
Arguments: export --timeout 120
Start in: C:\Path\To\YoutubeAudioDownloader
```

只有 exit code `0` 時才執行下一步：

```text
cookie-bridge.exe validate --url <probe URL> --require-premium
```

驗證成功後才執行 playlist check。Chrome 未執行、extension 未啟用、Native host 未註冊或匯出失敗時都會以非零結束，不會匿名執行 yt-dlp。

## 權限與 domain

Extension permissions：

- `cookies`：讀取限定 host permissions 的 Cookie。
- `nativeMessaging`：只傳到本機已註冊的 host。
- `alarms`：在 Chrome 執行期間輪詢 Task Scheduler 建立的匯出請求。

Host permissions 僅有：

- `https://*.youtube.com/*`
- `https://*.google.com/*`

Chrome Cookie API 要求 extension 對 Cookie 所屬 domain 具備 host permission；這兩個 wildcard 對應允許匯出的 `.youtube.com` 與 `.google.com`。Extension 仍只查詢 `www.youtube.com`、`music.youtube.com`、`accounts.google.com` 三個 URL，native host 也會再次拒絕不在明確 domain allowlist 的 Cookie。

允許的 Cookie domain：

- `.youtube.com`、`youtube.com`、`www.youtube.com`、`music.youtube.com`
- `.google.com`、`google.com`、`accounts.google.com`

沒有加入 `googleusercontent.com`、其他網站或全 profile Cookie 權限。

## 安全性

- Native host manifest 的 `allowed_origins` 是固定 extension ID，不使用 wildcard。
- 每次匯出使用一次性 256-bit nonce，過期或不相符即拒絕。
- Cookie 值只存在 Chrome → Native Messaging stdin → `youtube.cookies.txt`，不寫 console/log/result JSON。
- `data/auth` 和 Cookie 檔透過 Windows ACL 限制為目前使用者。
- `data/auth/`、編譯輸出及所有 Cookie 檔均被 Git 忽略。
- 不開 HTTP port、不 bind `0.0.0.0`、不連外上傳。
