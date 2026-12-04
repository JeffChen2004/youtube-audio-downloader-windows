# YouTube Audio Downloader Current State

## Current Work

- **已確認事實**：本輪是 Phase 3A 開發基準刷新，只修改 `README.md`、`AGENTS.md` 與本檔；Production、Tests、正式使用者資料均不在修改範圍。證據：`git diff --name-only`、本輪授權。
- **已確認事實**：README 已對齊目前的 Music Renamer Source checkout 交接與 yt-dlp Stable Updater，並加入目前產品策略與 Roadmap。證據：`README.md`。
- **已確認事實**：AGENTS 只補入自主隔離 GUI 驗收、比例適當驗證及有界問題調查原則，未改動既有產品契約。證據：`AGENTS.md`。

## Recent Decisions

- **已確認事實**：Music Renamer 自動下載後命名、Core adapter、managed runtime 接線及舊 GUI 分頁已移除。舊 `data/music-renamer.json` 不再讀取，舊 CLI opt-in 會在工作開始前以 exit 2 拒絕。證據：commit `bc3cfbf`、`YoutubeAudioDownloader.ps1`、`tests/music-renamer/LeanStage1.Tests.ps1`。
- **已確認事實**：現行 Renamer 功能是 GUI 明確觸發的資料夾交接。使用者選擇受信任的 Source checkout；Downloader 直接執行其 `.venv\Scripts\python.exe -I -B -X utf8 -m music_renamer_gui --folder ...`。選擇只保留於目前 GUI Session。證據：commits `f3d6308`、`178c7fc`、`integrations/music-renamer/MusicRenamerLauncher.ps1`。
- **已確認事實**：交接只接受既存絕對資料夾，不建立或猜測路徑，不要求自動 Scan／Rename／Undo／設定保存；本 GUI 擁有的 picker 或 Renamer process 存活時會阻擋本 GUI 的新下載與 Tracker batch。Renamer 不加入 Downloader Job Object，關閉 Downloader 不終止 Renamer。證據：`integrations/music-renamer/MusicRenamerLauncher.ps1`、`AGENTS.md`。
- **已確認事實**：目前沒有 Renamer EXE／Portable ZIP 啟動支援；既有實作要求 Source checkout 的專屬 `.venv`。Downloader 私人 Portable 與 Renamer EXE 交接仍是 Roadmap 第四項。證據：`Resolve-MusicRenamerGuiPython`、`README.md`。
- **已確認事實**：Stable Updater 查詢 yt-dlp 官方 latest release，比較既有版本，驗證 release SHA-256 與候選／安裝後版本，並在替換或驗證失敗時嘗試安全復原。它不更新其他依賴，也不使用 nightly。證據：commit `d6b8c55`、`Install-YtDlpUpdate`、`tests/Updater.Tests.ps1`。
- **已確認事實**：產品策略是公開原始碼、私人使用 Binary；公開 EXE／ZIP Release 是長期可選項，不再是目前開發閘門。公開原始碼仍受本專案 MIT License 與第三方元件各自授權義務約束。證據：本輪產品決策、`LICENSE`、`README.md`。

## Repository Health

- **本輪已確認**：檢查四個待同步 Commit 的 commit range、diff、相關 Production／Tests／文件，以及 HEAD tracked blob inventory；本輪未修改 Production 或 Tests。證據：`git log 84c095a..HEAD`、`git diff --stat 84c095a..HEAD`、`git ls-tree -r -l HEAD`。
- **本輪已確認**：待同步範圍是純文字 source／test／documentation；沒有 tracked executable、ZIP 或音訊媒體。新增內容的敏感字串掃描未發現正式 Cookie、Token、private key、使用者家目錄或私人 checkout 絕對路徑。命中內容限於安全規則、被忽略的 runtime 路徑及測試 fixture。證據：commit-range `git diff --numstat`、`git grep`、added-line regex scan。
- **本輪已確認**：`.gitignore` 排除 `data/auth/`、`data/tracked-playlists/`、`downloads/`、logs、常見 Cookie 檔、runtime executable、provider runtime 與 ZIP；HEAD tracked inventory 未包含這些正式使用者資料。證據：`.gitignore`、`git ls-files`。
- **既有驗收資產**：`tests/music-renamer/B2.Tests.ps1` 覆蓋 checkout／`.venv` 驗證、固定 Python module argv、session ownership、admission、process lifetime、headless 不載入 launcher 等；`tests/music-renamer/LeanStage1.Tests.ps1` 覆蓋移除自動命名及相容欄位；`tests/Updater.Tests.ps1` 覆蓋版本比較、hash／版本驗證、替換、復原與備份保留。證據：上述 committed test files。
- **歷史紀錄**：使用者回報 Music Renamer 私人 Portable ZIP 已完成建置與驗收。這是 Renamer 成品狀態，不等同 Downloader 已支援 Renamer EXE 交接。
- **未知／待確認**：repository 內沒有保存上述 focused suites 的執行 transcript 或 PASS artifact；本輪依要求未重跑完整測試，也未把 committed test coverage 升格為本輪執行 PASS。
- **未知／待確認**：本輪未操作實際 WinForms GUI、真實 Renamer checkout、網路 Updater 或正式 Tracker／Archive；這些 runtime 行為沒有新增本輪驗收證據。

## Git / Release State

- **歷史紀錄**：Phase 3A 收尾提交前，`main` 位於 `178c7fccb51d23074c52ae39f5c648504fc8776b`，GitHub `main` 位於 `84c095a3ec5d0f7dfa9ae85d1b188a0c08f90389`。證據為提交前的 `git rev-parse HEAD` 與 `git ls-remote origin refs/heads/main`。
- **已確認事實**：文件提交之前的四個功能 Commit 依序為：
  1. `f3d6308` — `feat(gui): add Music Renamer folder handoff`：加入明確 GUI 資料夾交接與 B2 focused tests。
  2. `bc3cfbf` — `refactor(downloader): remove legacy automatic renaming`：移除舊 adapter／hook／runtime／設定 UI，保留 fail-closed CLI 相容拒絕與 lean regression。
  3. `d6b8c55` — `fix(updater): restore yt-dlp version checks and safe recovery`：恢復 stable 版本比較、hash／版本驗證、替換後驗證及復原測試。
  4. `178c7fc` — `fix(integration): launch Music Renamer directly via Python`：由 `.ps1` bridge 改為選定 checkout 的專屬 `.venv` Python 固定 module 啟動。
- **歷史紀錄**：收尾開始時只有 `README.md`、`AGENTS.md` 與本檔三份未提交文件，staging 為空。查詢目前工作樹與同步狀態時，以 `git status --short --branch` 和實際遠端 ref 為準。
- **已確認事實**：目前本地 tag `music-renamer-integration-2026-10-08` 不在 HEAD；本輪不建立、移動或發布 tag。證據：`git tag -n99`、`git tag --points-at HEAD`。
- **公開同步風險**：本輪靜態檢查未發現待推送的正式使用者資料、憑證、私人路徑、媒體或 binary。剩餘風險是靜態字串掃描無法保證所有語意性機密；同步前仍應以最終 diff 與 GitHub push preview 為準。

## Next Likely Step

- **建議順序 1**：Tracker／Archive 備份還原與換機移轉；先定義相容格式、敏感資料範圍、原子寫入與失敗復原契約。
- **建議順序 2**：yt-dlp 更新及依賴管理；把目前只處理 stable yt-dlp 的能力與 FFmpeg、Deno、provider lifecycle 明確分界。
- **建議順序 3**：WinForms GUI 使用體驗與外觀優化；GUI 驗收使用授權的隔離環境並保存 native evidence。
- **建議順序 4**：Downloader 私人 Portable 打包與 Renamer EXE 交接；在實作前明確定義 runtime、版本、路徑、信任與失敗邊界，不以現行 Source checkout 流程冒充 EXE 支援。
- **建議順序 5**：換機及升級驗收；涵蓋 Tracker／Archive、排程、認證模式、runtime dependency 與兩個私人 Portable 的交接。
- **建議順序 6**：作品集整理與後續實用功能。
- **已確認限制**：公開 Binary Release 不列為必要目標；若未來選擇發布，仍須另做第三方授權、Corresponding Source／notice、乾淨機器與升級路徑驗收。
