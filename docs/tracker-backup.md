# Tracker／Archive 備份還原

Phase 3B 資料層以 Windows PowerShell 5.1 為執行基準。先在同一個 script scope 載入 `PlaylistTracker.ps1` 與 `PlaylistTrackerBackup.ps1`。匯出和匯入使用 `Initialize-PlaylistTrackerStorage` 選定的 Downloader 狀態目錄。只讀驗證及預覽可獨立執行。

在「工具與維護」使用「匯出備份」或「匯入備份」。匯入預覽列出配對、空封存、缺少封存及孤立封存。選取清單，在右側逐項指定新下載路徑與認證方式，填妥後按「確認還原」。取消預覽不會寫入。還原的 Tracker 會停用，Archive 也不代表媒體仍存在。

## ZIP v1

- 根目錄只有 `manifest.json` 與宣告的 `items/<id>.json`、`items/<id>.archive.txt` 項目。Manifest 的 `format` 為 `youtube-audio-downloader-tracker-backup`，`version` 為整數 1，`items` 記錄 ID、`tracker_sha256` 和 `archive_sha256`。雜湊欄位為 `null` 表示對應檔案不存在。
- 可攜 JSON 只含播放清單 ID、標題、品質模式、音訊格式、轉碼品質、建立及兩個歷史時間戳。缺少品質欄位的舊設定採 GUI 既有預設。還原依 ID 建立標準 YouTube 播放清單網址，舊 URL 的 query、fragment 和登入資訊均不移轉。
- 原始 Archive 逐 byte 保存，包括空檔、合法 UTF-8 註解及換行。獨立 Archive 無對應 Tracker 時仍照原名保留。沒有 Archive 的 Tracker 保持無 Archive。備份會拒絕非預期的 Archive 文字格式、二進位檔及 Netscape Cookie 檔。
- Cookie、認證設定、舊下載路徑、媒體、日誌、runtime 和排程不納入 ZIP。播放清單 ID、標題及 Archive 仍可能透露私人清單與歷史。ZIP 未加密，SHA-256 用於內容完整性核對，不代表來源身分。使用者自行寫入標題或 Archive 註解的自由文字會保留。
- 版本、欄位、路徑、大小、重複項目及每個 payload 的 SHA-256 全部驗證後才允許還原。上限為 1,000 項、manifest 1 MiB、Tracker JSON 1 MiB、單一 Archive 64 MiB、解壓總量 120 MiB、ZIP 128 MiB。支援檔、鎖檔及暫存檔不納入備份。看似正式但無法驗證的來源設定會中止匯出，避免遺漏。

## 資料層呼叫

- `Export-TrackerBackup -Path <zip>` 讀取一致的 Tracker 狀態並回傳預覽。使用狀態目錄以外的新 ZIP 路徑。寫入同目錄暫存檔，驗證後以不覆寫的移動發布。
- `Get-TrackerBackupPreview -Path <zip>` 以唯讀方式完整驗證，每個項目回傳 ID、可攜設定、Archive 是否存在、大小及孤立狀態。失敗會拋出錯誤。
- `Import-TrackerBackup -Path <zip> -ExpectedFingerprint <preview.Fingerprint> -TrackerSettings <hashtable> -Confirmed` 重驗 ZIP、綁定預覽及逐項確認，再於鎖內重查衝突。Hashtable 的 key 為 Tracker ID，每項必須指定既存的絕對 `OutputFolder` 與 `AuthMode`。模式使用 `None`、`CookieFile`、`CookieBridge` 或 `Browser`，依模式指定 `CookieFilePath` 或 `Browser`。資料層確認必要設定，實際登入驗證仍由 Downloader 執行。孤立 Archive 無設定項目。
- GUI 可在預覽中提示孤立 Archive、私人資料與確認欄位，再將使用者確認的指紋及設定傳入匯入函式。Busy、驗證失敗、衝突和落盤後的復原狀態應各自顯示。成功後重新讀取 Tracker 清單，匯入項目一律停用。

## 互斥與失敗契約

同一個狀態目錄的 `.tracker-state.lock` 用 Windows 獨占檔案 handle 協調。鎖檔留在原處，handle 的開關才代表鎖狀態。操作遇到已持有的鎖會立即失敗，可在下載或其他操作完成後重試。

- GUI 建立持鎖跨 Archive 初始化及 JSON 寫入。編輯提交、切換、移除和時間戳更新在鎖內讀寫。
- GUI 批次、Monitor worker 和直接 Headless 共用 Tracker 執行入口。GUI 批次由背景 runspace 逐項執行，自讀取 Tracker 起持鎖，涵蓋原生 yt-dlp 寫 Archive、正常結束及最終時間戳寫入。正常關窗會要求 worker 停止，等子程序退出並釋放鎖後關閉。Monitor 可先枚舉設定，但每個 worker 會持鎖重新讀取並檢查停用狀態。原有 Monitor 互斥照常保留。
- 匯入先檢查整批衝突。原本的 JSON、Archive 或對應 ID 任一已存在就拒絕。暫存檔不符合 Monitor 讀取規則。先發布所有 Archive，再以同目錄移動逐一發布完整且停用的 Tracker JSON。
- 驗證、衝突和鎖定失敗會拋出錯誤。發布階段成功回傳 `Restored`。失敗時反向移除本次發布的檔並回傳 `RolledBack`；復原或暫存清理不完整則回傳 `RecoveryIncomplete` 與 `ResidualPaths`，保留未能移除的 Tracker 所需 Archive。檢查殘留狀態後才能重試。
- 多檔發布與回復沒有跨檔原子性或 crash safety 保證。突然中止可能留下暫存檔、孤立 Archive 或已發布的停用 Tracker。舊版程式、外部直接編輯及非正常終止後存活的外部程序不受這項協定保障。備份與還原前應關閉共用此目錄的舊版程序。
