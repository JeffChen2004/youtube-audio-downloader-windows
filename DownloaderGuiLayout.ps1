# Dot-sourced after the Headless entry point returns. Each page owns one persistent control tree.

$Script:DownloaderTheme = Read-DownloaderTheme
$shellLayout = New-DownloaderTable 2
[void]$shellLayout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Absolute',168))
[void]$shellLayout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
$form.Controls.Add($shellLayout)
$navigation = New-DownloaderTable 1 14
$navigation.Tag = 'surface'
[void]$navigation.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
$shellLayout.Controls.Add($navigation,0,0)
$pageHost = [Windows.Forms.Panel]@{ Dock='Fill'; Padding=[Windows.Forms.Padding]::new(20,14,20,14) }
$shellLayout.Controls.Add($pageHost,1,0)
Add-DownloaderRow $navigation (New-DownloaderLabel '音訊下載器' 'section')
$Script:DownloaderPages = [ordered]@{}
$navGlyphs = @{ '下載音訊'=0xE896; '播放清單'=0xE8FD; '自動追蹤'=0xE787; '工具與維護'=0xE713 }
function New-DownloaderNavigationButton([string]$Text) {
    $button=New-DownloaderButton $Text 'navigation'
    $button.Dock='Top'
    $button.Margin=[Windows.Forms.Padding]::new(0,2,0,5)
    $button.TextAlign='MiddleLeft'
    $button.ImageAlign='MiddleLeft'
    $button.TextImageRelation='ImageBeforeText'
    return $button
}
foreach ($name in '下載音訊','播放清單','自動追蹤','工具與維護') {
    $page = New-DownloaderTable
    $page.Visible = $false
    $pageHost.Controls.Add($page)
    $nav = New-DownloaderNavigationButton $name
    $nav.Add_Click({ param($sender) Show-DownloaderPage $sender.Text })
    Add-DownloaderRow $navigation $nav
    Add-DownloaderRow $page (New-DownloaderLabel $name 'heading')
    $Script:DownloaderPages[$name] = @{ Panel=$page; Button=$nav; Icon=[char]$navGlyphs[$name] }
}
Add-DownloaderRow $navigation ([Windows.Forms.Panel]::new()) 100
$themeButton = New-DownloaderNavigationButton ''
Add-DownloaderRow $navigation $themeButton
$toolTip = [Windows.Forms.ToolTip]::new()
$form.Add_FormClosed({
    $toolTip.Dispose()
    if ($themeButton.Image) { $themeButton.Image.Dispose() }
    foreach ($item in $Script:DownloaderPages.Values) {
        if ($item.Button.Image) { $item.Button.Image.Dispose() }
    }
})

function Show-DownloaderPage([string]$Name) {
    foreach ($entry in $Script:DownloaderPages.GetEnumerator()) {
        $active = $entry.Key -eq $Name
        $entry.Value.Panel.Visible = $active
        $entry.Value.Button.Tag = if ($active) { 'selected' } else { 'navigation' }
        $entry.Value.Button.AccessibleDescription = if ($active) { '目前頁面' } else { '' }
        Set-DownloaderWindowTheme $entry.Value.Button
    }
    $Script:DownloaderCurrentPage=$Name
    $Script:DownloaderPages[$Name].Panel.BringToFront()
}

function Update-DownloaderThemeButton {
    $themeButton.Text = if ($Script:DownloaderTheme -eq 'Dark') { '切換淺色' } else { '切換深色' }
    $color=(Get-DownloaderTheme $Script:DownloaderTheme).Text
    foreach ($item in $Script:DownloaderPages.Values) { Set-DownloaderNavigationIcon $item.Button $item.Icon $color }
    $glyph = if ($Script:DownloaderTheme -eq 'Dark') { 0xE706 } else { 0xE708 }
    Set-DownloaderNavigationIcon $themeButton ([char]$glyph) $color
}
$themeButton.Add_Click({
    $next = if ($Script:DownloaderTheme -eq 'Dark') { 'Light' } else { 'Dark' }
    try {
        Save-DownloaderTheme $next
        $Script:DownloaderTheme = $next
        Set-DownloaderWindowTheme $form
        foreach ($owned in $form.OwnedForms) { if (-not $owned.IsDisposed) { Set-DownloaderWindowTheme $owned } }
        Update-DownloaderThemeButton
    } catch {
        [void][Windows.Forms.MessageBox]::Show($form,$_.Exception.Message,'無法儲存主題','OK','Warning')
    }
})

$downloadPage = $Script:DownloaderPages['下載音訊'].Panel
$downloadColumns = New-DownloaderTable 2
[void]$downloadColumns.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',62))
[void]$downloadColumns.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',38))
Add-DownloaderRow $downloadPage $downloadColumns 100

$inputScroll = [Windows.Forms.Panel]@{ Dock='Fill'; AutoScroll=$true; Margin=[Windows.Forms.Padding]::new(0,0,12,0) }
$input = New-DownloaderTable 1 14
$input.Tag='surface'
$input.Dock = 'Top'
$input.AutoSize = $true
$inputScroll.Controls.Add($input)
$downloadColumns.Controls.Add($inputScroll,0,0)
Add-DownloaderRow $input (New-DownloaderLabel '下載設定' 'section')
$urlBox = [Windows.Forms.TextBox]@{
    Dock='Top'; AccessibleName='YouTube 網址，每行一個'; Multiline=$true; ScrollBars='Vertical'; Height=70
    Margin=[Windows.Forms.Padding]::new(0,2,0,5)
}
Add-DownloaderRow $input (New-DownloaderLabel 'YouTube 網址（每行一個）')
Add-DownloaderRow $input $urlBox
$videoScope = [Windows.Forms.RadioButton]@{ Text='單支／多支影片'; AutoSize=$true }
$playlistCheck = [Windows.Forms.RadioButton]@{ Text='播放清單'; Checked=$true; AutoSize=$true }
Add-DownloaderRow $input (New-DownloaderActions @($videoScope,$playlistCheck))
$allEntries = [Windows.Forms.RadioButton]@{ Text='全部下載'; Checked=$true; AutoSize=$true }
$chooseEntries = [Windows.Forms.RadioButton]@{ Text='指定範圍'; AutoSize=$true }
$scopeRow = New-DownloaderActions @($allEntries,$chooseEntries)
Add-DownloaderRow $input $scopeRow
$indexHint = New-DownloaderLabel '' 'muted'
$useIndex = New-DownloaderButton '從此項開始'
$indexRow = New-DownloaderActions @($indexHint,$useIndex)
Add-DownloaderRow $input $indexRow
$rangeStart = [Windows.Forms.TextBox]@{ AccessibleName='起始項目'; Text='1'; Width=78 }
$rangeEnd = [Windows.Forms.TextBox]@{ AccessibleName='結束項目，留空至最後'; Width=78 }
$rangeRow = New-DownloaderActions @((New-DownloaderLabel '起始項目'),$rangeStart,(New-DownloaderLabel '結束項目'),$rangeEnd)
Add-DownloaderRow $input $rangeRow
$rangeHint = New-DownloaderLabel '' 'muted'
$rangeHint.MaximumSize = [Drawing.Size]::new(340,0)
Add-DownloaderRow $input $rangeHint
$urlInputSummary = New-DownloaderLabel '有效 0　重複 0　無效 0' 'muted'
$urlInputProblem = New-DownloaderLabel '' 'muted'
$urlInputProblem.MaximumSize = [Drawing.Size]::new(340,0)
$urlInputProblem.Visible = $false
Add-DownloaderRow $input $urlInputSummary
Add-DownloaderRow $input $urlInputProblem
Add-DownloaderRow $input (New-DownloaderLabel '音質模式')
$qualityModeBox = New-DownloaderChoice @('保留來源最佳品質','重新編碼') 270
Add-DownloaderRow $input $qualityModeBox
$formatBox = New-DownloaderChoice @('opus','mp3','m4a','flac','wav') 100
$qualityBox = New-DownloaderChoice @('0（最佳）','64K','96K','128K','160K','192K','256K','320K') 120
$formatBox.AccessibleName='音訊格式'; $qualityBox.AccessibleName='轉碼品質'
$transcodeRow = New-DownloaderActions @((New-DownloaderLabel '格式'),$formatBox,(New-DownloaderLabel '品質'),$qualityBox)
Add-DownloaderRow $input $transcodeRow

$authModeBox = New-DownloaderChoice @('不使用登入','Cookie 檔案','Chrome Cookie Bridge','瀏覽器直接讀取') 200 2
$browserBox = New-DownloaderChoice @('Chrome','Edge','Firefox','Brave') 100
$browserBox.AccessibleName='瀏覽器'
$authModeBox.AccessibleName='登入方式'
Add-DownloaderRow $input (New-DownloaderLabel '登入方式')
Add-DownloaderRow $input (New-DownloaderActions @($authModeBox,$browserBox))
$cookieLine = New-DownloaderTable 2
$cookieLine.AutoSize=$true
[void]$cookieLine.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',100))
[void]$cookieLine.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('AutoSize'))
$cookieFileBox = [Windows.Forms.TextBox]@{ Dock='Fill'; AccessibleName='Cookie 檔案路徑' }
$cookieBrowseButton = New-DownloaderButton '選擇 Cookie…'
$cookieLine.Controls.Add($cookieFileBox,0,0); $cookieLine.Controls.Add($cookieBrowseButton,1,0)
Add-DownloaderRow $input $cookieLine
$cookieBrowseButton.Add_Click({
    $picker = [Windows.Forms.OpenFileDialog]@{ Filter='Cookie 檔案 (*.txt)|*.txt|所有檔案 (*.*)|*.*'; Title='選擇 Netscape cookies.txt' }
    try {
        if ($picker.ShowDialog($form) -eq 'OK') { $cookieFileBox.Text=$picker.FileName; $authModeBox.SelectedItem='Cookie 檔案' }
    } finally { $picker.Dispose() }
})

Add-DownloaderRow $input (New-DownloaderLabel '輸出資料夾')
$folderBox = [Windows.Forms.TextBox]@{ Dock='Top'; Text=$OutputRoot; AccessibleName='輸出資料夾' }
Add-DownloaderRow $input $folderBox
$browseButton = New-DownloaderButton '選擇…'
$openButton = New-DownloaderButton '開啟資料夾'
$renamerFolderButton = New-DownloaderButton '使用 Music Renamer 整理目前資料夾'
Add-DownloaderRow $input (New-DownloaderActions @($browseButton,$openButton,$renamerFolderButton))
$renamerFolderStatus=New-DownloaderLabel '' 'muted'
$renamerFolderStatus.MaximumSize=[Drawing.Size]::new(325,0)
Add-DownloaderRow $input $renamerFolderStatus
$renamerFolderStatus.Visible=$false
$toolTip.SetToolTip($renamerFolderButton,'將此欄中的既有資料夾交給已設定的受信任 MusicRenamer.exe 或 Source checkout。請在 Renamer 手動掃描及確認。')
$browseButton.Add_Click({
    $picker = [Windows.Forms.FolderBrowserDialog]@{ SelectedPath=$folderBox.Text }
    try { if ($picker.ShowDialog($form) -eq 'OK') { $folderBox.Text=$picker.SelectedPath } } finally { $picker.Dispose() }
})
$startButton = New-DownloaderButton '開始下載' 'primary'
$advancedButton = New-DownloaderButton '進階音質'
Add-DownloaderRow $input (New-DownloaderActions @($advancedButton))
$probeButton = New-DownloaderButton '檢查可用品質'
$advancedRow = New-DownloaderTable
$advancedRow.AutoSize=$true
Add-DownloaderRow $advancedRow (New-DownloaderActions @($probeButton))
$advancedHint = New-DownloaderLabel '保留來源逐項依序選擇 774、141、251，最後使用可用的原始音訊。' 'muted'
$advancedHint.MaximumSize=[Drawing.Size]::new(325,0)
Add-DownloaderRow $advancedRow $advancedHint
Add-DownloaderRow $input $advancedRow
$advancedRow.Visible=$false
$advancedButton.Add_Click({ $advancedRow.Visible=-not $advancedRow.Visible; $advancedButton.Text=if ($advancedRow.Visible) {'收合進階音質'} else {'進階音質'} })
function Update-QualityControls {
    $reencode = $qualityModeBox.SelectedItem -eq '重新編碼'
    $transcodeRow.Visible=$reencode; $formatBox.Enabled=$reencode; $qualityBox.Enabled=$reencode
}
function Update-AuthenticationControls {
    $cookieMode = $authModeBox.SelectedItem -eq 'Cookie 檔案'
    $browserMode = $authModeBox.SelectedItem -eq '瀏覽器直接讀取'
    $cookieLine.Visible=$cookieMode; $cookieFileBox.Enabled=$cookieMode; $cookieBrowseButton.Enabled=$cookieMode
    $browserBox.Visible=$browserMode; $browserBox.Enabled=$browserMode
}
$qualityModeBox.Add_SelectedIndexChanged({ Update-QualityControls })
$urlBox.Add_TextChanged({ $Script:FormatProbeCache=$null })
$cookieFileBox.Add_TextChanged({ $Script:FormatProbeCache=$null })
$browserBox.Add_SelectedIndexChanged({ $Script:FormatProbeCache=$null })
$authModeBox.Add_SelectedIndexChanged({ $Script:FormatProbeCache=$null; Update-AuthenticationControls })

$statusPanel = New-DownloaderTable 1 14
$statusPanel.Tag='surface'
$statusPanel.Dock='Top'
$statusPanel.AutoSize=$true
$downloadColumns.Controls.Add($statusPanel,1,0)
Add-DownloaderRow $statusPanel (New-DownloaderLabel '工作狀態' 'muted')
$downloadStatusLabel = New-DownloaderLabel '就緒' 'heading'
$downloadProgressLabel = New-DownloaderLabel '尚無下載工作' 'muted'
# Reserve wrapped headings and up to three progress lines without resizing the card on every tick.
foreach ($field in $downloadStatusLabel,$downloadProgressLabel) {
    $field.AutoSize=$false
    $field.Dock='Top'
    $field.Height=$field.Font.Height * $(if ($field -eq $downloadStatusLabel) { 2 } else { 3 }) + 4
}
Add-DownloaderRow $statusPanel $downloadStatusLabel
Add-DownloaderRow $statusPanel $downloadProgressLabel
$downloadCounts = @{}
$countStrip = New-DownloaderTable 3 8
$countStrip.AutoSize=$true
$countStrip.Tag='log'
for ($i=0; $i -lt 3; $i++) { [void]$countStrip.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',33.333)) }
$i=0
foreach ($item in @(@('Success','成功'),@('Skipped','跳過'),@('Failed','失敗'))) {
    $label = New-DownloaderLabel '0' 'section'
    $label.AccessibleName=$item[1]
    $downloadCounts[$item[0]]=$label
    $countStrip.Controls.Add((New-DownloaderLabel $item[1] 'muted'),$i,0)
    $countStrip.Controls.Add($label,$i,1)
    $i++
}
Add-DownloaderRow $statusPanel $countStrip
$pendingButton=New-DownloaderButton '查看待處理項目'
$pendingButton.Visible=$false
Add-DownloaderRow $statusPanel $pendingButton
$cancelButton = New-DownloaderButton '暫停'
$resumeButton = New-DownloaderButton '繼續'
$endButton = New-DownloaderButton '結束下載' 'danger'
Add-DownloaderRow $statusPanel (New-DownloaderActions @($cancelButton,$resumeButton,$endButton))
$downloadVersionNotice=New-DownloaderLabel '' 'muted'
$downloadVersionNotice.MaximumSize=[Drawing.Size]::new(200,0)
Add-DownloaderRow $statusPanel $downloadVersionNotice
$downloadVersionNotice.Visible=$false
$logToggle = New-DownloaderButton '展開完整執行紀錄'
Add-DownloaderRow $downloadPage (New-DownloaderActions @($startButton,$logToggle))
$log = New-DownloaderLog '下載執行紀錄'
$log.Height=128
Add-DownloaderRow $downloadPage $log
$log.Visible=$false
$logToggle.Add_Click({
    $log.Visible=-not $log.Visible
    $logToggle.Text=if ($log.Visible) {'收合完整執行紀錄'} else {'展開完整執行紀錄'}
    if ($log.Visible) { $log.SelectionStart=$log.TextLength; $log.ScrollToCaret() }
})

$playlistPage = $Script:DownloaderPages['播放清單'].Panel
$trackAddButton = New-DownloaderButton '新增播放清單' 'primary'
$trackCheckButton = New-DownloaderButton '檢查所有已啟用清單'
$trackEditButton = New-DownloaderButton '編輯'
$trackToggleButton = New-DownloaderButton '啟用／停用'
$trackRemoveButton = New-DownloaderButton '移除' 'danger'
$trackSelectedButton = New-DownloaderButton '檢查此清單'
Add-DownloaderRow $playlistPage (New-DownloaderActions @($trackAddButton,$trackCheckButton))
$trackerGrid = [Windows.Forms.DataGridView]@{
    Dock='Fill'; ReadOnly=$true; AllowUserToAddRows=$false; AllowUserToDeleteRows=$false
    AllowUserToResizeRows=$false; RowHeadersVisible=$false; SelectionMode='FullRowSelect'
    MultiSelect=$false; AutoSizeColumnsMode='Fill'; ColumnHeadersHeightSizeMode='AutoSize'; AccessibleName='追蹤播放清單'
}
foreach ($item in @(@('Title','播放清單',46),@('Enabled','狀態',12),@('LastChecked','上次檢查',28),@('ArchiveCount','封存項目',14))) {
    [void]$trackerGrid.Columns.Add($item[0],$item[1])
    $trackerGrid.Columns[$item[0]].FillWeight=$item[2]
}
$trackerGrid.RowTemplate.Height=29
Add-DownloaderRow $playlistPage $trackerGrid 100
$detailsPanel = New-DownloaderTable 1 10
$detailsPanel.AutoSize=$true
$detailsPanel.Tag='surface'
Add-DownloaderRow $detailsPanel (New-DownloaderLabel '選取的播放清單' 'section')
$trackerDetails = [Windows.Forms.TextBox]@{ AccessibleName='選取清單詳細資料'; Dock='Fill'; Height=102; Multiline=$true; ReadOnly=$true; ScrollBars='Vertical' }
Add-DownloaderRow $detailsPanel $trackerDetails
Add-DownloaderRow $detailsPanel (New-DownloaderActions @($trackEditButton,$trackToggleButton,$trackRemoveButton,$trackSelectedButton))
Add-DownloaderRow $playlistPage $detailsPanel

$schedulePage = $Script:DownloaderPages['自動追蹤'].Panel
$activeSchedule = New-DownloaderTable 1 10
$activeSchedule.AutoSize=$true
$activeSchedule.Tag='surface'
Add-DownloaderRow $activeSchedule (New-DownloaderLabel '目前生效的 Windows 排程' 'section')
$automationStatusLabel = New-DownloaderLabel '正在讀取排程狀態…'
Add-DownloaderRow $activeSchedule $automationStatusLabel
$taskRefreshButton = New-DownloaderButton '重新讀取狀態'
Add-DownloaderRow $activeSchedule (New-DownloaderActions @($taskRefreshButton))
Add-DownloaderRow $schedulePage $activeSchedule
$editSchedule = New-DownloaderTable 1 10
$editSchedule.AutoSize=$true
Add-DownloaderRow $editSchedule (New-DownloaderLabel '編輯排程' 'section')
$scheduleDraftLabel = New-DownloaderLabel '' 'muted'
Add-DownloaderRow $editSchedule $scheduleDraftLabel
$scheduleModeBox = New-DownloaderChoice @('固定間隔','每日固定時間','每週指定時間') 155
$scheduleModeBox.AccessibleName='排程模式'
Add-DownloaderRow $editSchedule (New-DownloaderActions @((New-DownloaderLabel '模式'),$scheduleModeBox))
$intervalBox = New-DownloaderChoice @('30 分鐘','60 分鐘','120 分鐘','180 分鐘','360 分鐘','720 分鐘','1440 分鐘') 120 1
$intervalBox.AccessibleName='檢查間隔'
$intervalSettingsPanel = New-DownloaderActions @((New-DownloaderLabel '檢查間隔'),$intervalBox)
Add-DownloaderRow $editSchedule $intervalSettingsPanel
$dailyTimeBox = [Windows.Forms.MaskedTextBox]@{ Mask='00:00'; Width=65; Text='2000'; AccessibleName='每日執行時間' }
$dailySettingsPanel = New-DownloaderActions @((New-DownloaderLabel '執行時間'),$dailyTimeBox)
Add-DownloaderRow $editSchedule $dailySettingsPanel
$weekdayChecks = [ordered]@{}
$weeklySettingsPanel = New-DownloaderActions @((New-DownloaderLabel '星期'))
$days = @('Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday')
for ($i=0; $i -lt $days.Count; $i++) {
    $day = [string]'一二三四五六日'[$i]
    $check = [Windows.Forms.CheckBox]@{ Text=$day; AccessibleName="星期$day"; AutoSize=$true; Margin=[Windows.Forms.Padding]::new(0,5,7,0) }
    $weekdayChecks[$days[$i]]=$check
    $weeklySettingsPanel.Controls.Add($check)
}
$weeklyTimeBox = [Windows.Forms.MaskedTextBox]@{ Mask='00:00'; Width=65; Text='2000'; AccessibleName='每週執行時間' }
$weeklySettingsPanel.Controls.AddRange(@((New-DownloaderLabel '時間'),$weeklyTimeBox))
Add-DownloaderRow $editSchedule $weeklySettingsPanel
$taskApplyButton = New-DownloaderButton '套用排程' 'primary'
$taskRemoveButton = New-DownloaderButton '移除排程' 'danger'
$toolTip.SetToolTip($taskRemoveButton,'移除 Windows 排程以停用自動追蹤，保留個別播放清單的啟用狀態。')
$taskRunNowButton = New-DownloaderButton '立即執行自動追蹤'
Add-DownloaderRow $editSchedule (New-DownloaderActions @($taskApplyButton,$taskRemoveButton,$taskRunNowButton))
Add-DownloaderRow $editSchedule (New-DownloaderLabel '不必等待下次排程，立即在背景檢查目前已啟用的播放清單。' 'muted')
Add-DownloaderRow $schedulePage $editSchedule
Add-DownloaderRow $schedulePage (New-DownloaderLabel '追蹤執行紀錄' 'section')
$trackerLog = New-DownloaderLog '追蹤執行紀錄'
Add-DownloaderRow $schedulePage $trackerLog 100

$maintenancePage = $Script:DownloaderPages['工具與維護'].Panel
$versionCard = New-DownloaderTable 1 14
$versionCard.AutoSize=$true
$versionCard.Tag='surface'
Add-DownloaderRow $versionCard (New-DownloaderLabel 'yt-dlp 與依賴' 'section')
Add-DownloaderRow $versionCard (New-DownloaderLabel '查看安裝頻道、檢查更新或回退上一版。' 'muted')
$updateButton = New-DownloaderButton '版本與依賴' 'primary'
Add-DownloaderRow $versionCard (New-DownloaderActions @($updateButton))
Add-DownloaderRow $maintenancePage $versionCard
$bridgeCard = New-DownloaderTable 1 14
$bridgeCard.Tag='surface'
$bridgeCard.AutoSize=$true
$bridgeCard.Margin=[Windows.Forms.Padding]::new(0,8,0,0)
Add-DownloaderRow $bridgeCard (New-DownloaderLabel 'Cookie Bridge' 'section')
$cookieBridgeManage = New-DownloaderButton 'Cookie Bridge 管理'
Add-DownloaderRow $bridgeCard (New-DownloaderActions @($cookieBridgeManage))
Add-DownloaderRow $maintenancePage $bridgeCard
$backupCard = New-DownloaderTable 1 14
$backupCard.AutoSize=$true
$backupCard.Tag='surface'
$backupCard.Margin=[Windows.Forms.Padding]::new(0,10,0,0)
Add-DownloaderRow $backupCard (New-DownloaderLabel '播放清單備份' 'section')
Add-DownloaderRow $backupCard (New-DownloaderLabel 'ZIP 包含追蹤設定及封存記錄，排除媒體、下載路徑和認證資料。' 'muted')
$maintenanceExport = New-DownloaderButton '匯出備份'
$maintenanceImport = New-DownloaderButton '匯入備份'
Add-DownloaderRow $backupCard (New-DownloaderActions @($maintenanceExport,$maintenanceImport))
Add-DownloaderRow $maintenancePage $backupCard
$renamerCard = New-DownloaderTable 1 14
$renamerCard.AutoSize=$true
$renamerCard.Tag='surface'
$renamerCard.Margin=[Windows.Forms.Padding]::new(0,10,0,0)
Add-DownloaderRow $renamerCard (New-DownloaderLabel 'Music Renamer' 'section')
Add-DownloaderRow $renamerCard (New-DownloaderLabel '設定受信任的 Portable EXE（推薦）或既有 Source checkout；下載頁可一鍵交接目前資料夾。' 'muted')
$renamerSettingsButton = New-DownloaderButton 'Music Renamer 設定' 'primary'
Add-DownloaderRow $renamerCard (New-DownloaderActions @($renamerSettingsButton))
$renamerSettingsStatus = New-DownloaderLabel '' 'muted'
$renamerSettingsStatus.MaximumSize=[Drawing.Size]::new(760,0)
Add-DownloaderRow $renamerCard $renamerSettingsStatus
Add-DownloaderRow $maintenancePage $renamerCard
Add-DownloaderRow $maintenancePage ([Windows.Forms.Panel]::new()) 100

Update-QualityControls
Update-AuthenticationControls
Update-DownloaderThemeButton
Set-DownloaderWindowTheme $form
Show-DownloaderPage '下載音訊'

function Update-DownloadGuiStatus($Statistics, [string]$Result = '') {
    $state=$Script:DownloadState
    $cancelButton.Enabled=$state -eq 'Running'
    $cancelButton.Text='暫停'
    $resumeButton.Enabled=$state -eq 'Paused'
    $endButton.Enabled=$state -in @('PreparingDependencies','Authenticating','PreparingProvider','PreparingNextVideo','Running','Paused')
    $heading = switch ($state) {
        'PreparingDependencies' {'檢查下載依賴'}
        'Authenticating' {'準備登入方式'}
        'PreparingProvider' {'準備下載服務'}
        'PreparingNextVideo' {'準備下一支影片…'}
        'Running' {'下載中'}
        'Paused' {'已暫停'}
        'Stopping' {'結束中…'}
        default { if ($Result) { $Result } else { '就緒' } }
    }
    $work = $Script:GuiDownloadCoordinator.Work
    $waiting = ''
    if ($work.Phase -and $state -in 'Running','Authenticating','PreparingDependencies','PreparingProvider') {
        $heading = $work.Phase
        $elapsed = [math]::Floor($work.PhaseClock.Elapsed.TotalSeconds)
        if ($elapsed -ge 3 -and $work.Phase -ne '下載中') { $waiting = "已等待 $elapsed 秒" }
    }
    if ($Statistics) {
        $total=$Statistics.ExpectedTotal
        $count=$Statistics.Items.Count
        $detailText=if ($Statistics.IsVideoBatch) {
            "已開始 $count／$total 項" + [Environment]::NewLine + "未執行 $($total - $count) 項"
        } elseif ($Statistics.RangeProgress) { $Statistics.RangeProgress }
        elseif ($total -gt 0) { "已發現 $count 項／來源回報 $total 項" } else { "已發現 $count 項" }
    } else { $detailText='尚無下載工作' }
    if ($Statistics.Unknown.Count -or $Statistics.Cancelled.Count) {
        $detailText="取消 $($Statistics.Cancelled.Count)／無法確認 $($Statistics.Unknown.Count)" +
            $(if ($Statistics.IsVideoBatch) { [Environment]::NewLine + "未執行 $($total - $count) 項" })
    }
    if ($waiting) {
        $detailText = if (!$Statistics.Items.Count) { $waiting } else { $detailText + [Environment]::NewLine + $waiting }
    }
    if ($downloadStatusLabel.Text -cne $heading) { $downloadStatusLabel.Text=$heading }
    if ($downloadProgressLabel.Text -cne $detailText) { $downloadProgressLabel.Text=$detailText }
    $downloadCounts.Success.Text=[string][int]$Statistics.Success.Count
    $downloadCounts.Skipped.Text=[string][int]$Statistics.Skipped.Count
    $downloadCounts.Failed.Text=[string][int]$Statistics.Failed.Count
}
