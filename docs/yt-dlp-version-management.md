# yt-dlp 版本管理

## 頻道與資料層

`YtDlpVersionManager.ps1` 支援 Windows 的官方 `yt-dlp.exe`。Stable 使用 [yt-dlp/yt-dlp](https://github.com/yt-dlp/yt-dlp/releases/latest) 的日期版號，可帶[同日數字修訂號](https://github.com/yt-dlp/yt-dlp/blob/master/devscripts/utils.py)。Nightly 使用 [yt-dlp/yt-dlp-nightly-builds](https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/latest) 的日期加六位建置時間版號。每個頻道以自己的格式比較。跨頻道切換依使用者明確指定的頻道或儲存的偏好執行，即使目標日期較早。

在同一 PowerShell scope 載入管理腳本，並將 `-Path` 指向受信任 checkout 的 yt-dlp 執行檔：

- `Get-YtDlpInstallation` 查詢已安裝版號、頻道、偏好、回退狀態及異常資訊。管理過的安裝會核對磁碟雜湊。既有未管理的執行檔只讀取回報的版號，來源頻道顯示 `Unknown`。
- `Get-YtDlpUpdate [-Channel Stable|Nightly]` 查詢官方 Release 並回傳 `Install`、`Current`、`Update`、`Switch` 或 `Replace`。查詢不改動版本或偏好，可能建立互斥檔以協調程序。
- `Set-YtDlpPreferredChannel -Channel Stable|Nightly` 單獨儲存偏好，不替換執行檔。
- `Initialize-YtDlpInstallation` 只在執行檔缺少時安裝，無偏好則用 Nightly。既有安裝無須連網或移轉。
- `Install-YtDlpUpdate [-Channel Stable|Nightly]` 執行明確安裝或更新。優先採指定頻道，其次為偏好，再採已知的安裝頻道。未管理的日期或短修訂號版型保留 Stable 更新路徑，其他未知來源須明確指定頻道。
- `Restore-YtDlpPreviousVersion` 重新核對上一版備份的 hash 和版號，再發布回退版本。更新偏好保持原值，回退前的版本成為新的上一版。

## 驗證與復原

程式只從固定的兩個官方 repository 查詢最新 Release，取同一 tag 下的 `SHA2-256SUMS` 和 `yt-dlp.exe`。候選檔放在目的地同一磁碟，先核對 checksum，再執行 `--ignore-config --version`，發布後重驗版號與 hash。這些是資產完整性及安裝結果檢查，沒有驗證數位簽章或實際媒體下載相容性。

工作資料放在執行檔旁的 `yt-dlp.exe.management/`。偏好和已安裝狀態分開記錄。上一版的身份包含 hash、版號和可驗證的備份檔名。來源未知的舊版可在版號與 hash 已記錄後作本機回退，頻道仍為 `Unknown`。無法查證版號的舊檔可作為證據保留，不能自動回退。舊備份不自動清除。

發布前建立 `mutation.pending`。普通驗證或寫入失敗會盡可能恢復原本的執行檔與狀態，並檢查復原結果。遇到不明目的檔、無法完成復原或未能清除中斷標記時，保留備份及標記供診斷。執行與替換會拒絕未處理的 `mutation.pending`。這項機制沒有跨檔 crash safety 保證。

## 執行互斥

- 同一條受管理的執行檔路徑使用共享的 Windows 檔案鎖執行，安裝、更新和回退則需要獨占。讀端亦持有執行檔的唯讀 handle，拒絕其他程序刪除或寫入。遇到衝突立即回報忙碌，沒有等待鎖的迴圈。
- GUI 下載、Monitor worker、直接 Headless、格式探測、Tracker 初始清單探測與 Cookie Bridge 驗證受此契約協調。Downloader 持鎖呼叫已建置的 Bridge；更新後重建的 Bridge 單獨執行時也會使用同一套協定。下載進入既有 Job Object，正常結束或取消後，確認子程序退出才清除 `use-*.pending`。
- 需要同時持有 Tracker 與 yt-dlp 鎖時，先取得 Tracker 狀態鎖，再取得 yt-dlp 鎖。版本寫入路徑不取得 Tracker 鎖。
- 遇到崩潰或無法確認子程序退出時，殘留 `use-*.pending` 會阻擋替換。檢查時先關閉該 checkout 的程序並確認沒有存活的 yt-dlp 或 Bridge，再保留並核對標記、執行檔與備份。程式不自行移除中斷證據。舊版 checkout、未重建的獨立 Bridge 和外部啟動或手動置換不受此協定保障。

## 版本與依賴視窗

「工具與維護」的「版本與依賴」可分別查看已安裝與偏好頻道。選擇頻道後可直接手動查詢，點選「儲存偏好」才會保存選擇及啟動檢查設定。安裝、更新或切換須確認當次查詢的官方 tag。發布前在獨占鎖內再次核對已安裝檔案，回退同時核對上一版備份身分。其他程序先變更版本時，請重新查詢或讀取本機狀態。

啟動檢查預設開啟。相同 checkout 的 GUI 共用 `startup-check.json`，取得檢查資格後先記錄時間，再進行網路查詢。失敗的嘗試也計入 24 小時節流，手動查詢可隨時重試。GUI 在背景查詢，頻道選擇變更會淘汰先前的結果。主視窗關閉時會等待有界的讀取工作結束，版本寫入中則需等作業完成後再次關閉。Headless 與 Monitor 不執行啟動通知。

依賴狀態只執行有界的本機版本探測及 loopback `/ping`。EJS 版本來自 yt-dlp 的本機診斷輸出。Plugin 檔案存在、EJS 版本及 HTTP 200 都分別顯示其探測範圍，實際載入、求解能力與服務身分仍需另外確認。這些檢查不啟動 provider、安裝其他依賴或下載媒體。

## 官方 Release 驗收

2026-12-05 在 Repository 外的 Windows 隔離環境，使用與 WinForms 確認後相同的版本管理入口取得、驗證並發布下列官方資產。歷史 Stable tag 用來建立同頻道更新的起點。

| 頻道與 tag | 官方資產 | 實測 `yt-dlp.exe` SHA-256 |
| --- | --- | --- |
| Stable `2026.10.26` | [執行檔](https://github.com/yt-dlp/yt-dlp/releases/download/2026.10.26/yt-dlp.exe) · [checksum](https://github.com/yt-dlp/yt-dlp/releases/download/2026.10.26/SHA2-256SUMS) | `f5389d3698ecde4ef06f4e6b1ce0294fe9ac1396228c8990b8d3416d6d177a7d` |
| Stable `2026.11.23` | [執行檔](https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.23/yt-dlp.exe) · [checksum](https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.23/SHA2-256SUMS) | `622ed48023cac1daa52a3bf3a6ac38f03514de214b5f0fa069389fd0f6d17e5c` |
| Nightly `2026.12.04.232701` | [執行檔](https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/2026.12.04.232701/yt-dlp.exe) · [checksum](https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/2026.12.04.232701/SHA2-256SUMS) | `6edbdb4b3aa4a98361d6023e911a391ae5c10e1a3188ede9889f62b966bdb647` |

官方 latest 查到 Stable `2026.11.23` 與 Nightly `2026.12.04.232701`。從空目錄安裝 Stable `2026.10.26`，更新至 `2026.11.23`，再手動回退。回退後由實際執行檔重新讀取的版號、SHA-256 和持久化狀態均與 `2026.10.26` 一致。隨後切換至 Nightly，再切回 Stable。重新載入管理器確認 Nightly 偏好可與已安裝的 Stable 並存，切換也保留該偏好。

原生 WinForms 抽驗顯示已安裝的 Stable、獨立的 Nightly 偏好、Nightly 啟動通知及指定 Nightly tag 的回退確認。回退的實際寫入與雜湊核對已由上述版本管理入口完成。

本次以 `--ignore-config --version` 驗證官方執行檔。真實媒體下載、EJS 求解、plugin 載入及 provider 身分仍待驗證。
