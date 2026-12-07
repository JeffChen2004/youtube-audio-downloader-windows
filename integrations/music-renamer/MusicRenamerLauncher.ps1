# GUI-only, user-triggered handoff. No Core adapter or download Job Object.
function Get-MusicRenamerLauncherSettingsPath {
    if ([string]::IsNullOrWhiteSpace($env:APPDATA)) { throw '找不到 APPDATA，無法讀寫 Music Renamer 啟動設定。' }
    return Join-Path $env:APPDATA 'YouTube Audio Downloader\music-renamer-launcher.json'
}

function New-MusicRenamerLauncherSettings { return [pscustomobject]@{ Version=1; Mode='Exe'; Path='' } }

function Read-MusicRenamerLauncherSettings {
    $path=Get-MusicRenamerLauncherSettingsPath
    if (-not [IO.File]::Exists($path)) { return New-MusicRenamerLauncherSettings }
    try { $value=[IO.File]::ReadAllText($path,[Text.Encoding]::UTF8) | ConvertFrom-Json }
    catch { throw "Music Renamer 啟動設定不是有效的 JSON：$($_.Exception.Message)" }
    if ([int]$value.Version -ne 1 -or [string]$value.Mode -notin @('Exe','Source') -or
        $null -eq $value.Path -or $value.Path -isnot [string]) {
        throw 'Music Renamer 啟動設定格式無效；請從「工具與維護」重新指定。'
    }
    return [pscustomobject]@{ Version=1; Mode=[string]$value.Mode; Path=[string]$value.Path }
}

function Save-MusicRenamerLauncherSettings([string]$Mode, [string]$Path) {
    if ($Mode -notin @('Exe','Source')) { throw '不支援的 Music Renamer 啟動模式。' }
    Assert-MusicRenamerLaunchTarget $Mode $Path
    $settingsPath=Get-MusicRenamerLauncherSettingsPath
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($settingsPath))
    $temporary="$settingsPath.$([guid]::NewGuid().ToString('N')).tmp"
    $json=[ordered]@{version=1;mode=$Mode;path=$Path} | ConvertTo-Json
    try {
        [IO.File]::WriteAllText($temporary,$json,[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($settingsPath)) { [IO.File]::Replace($temporary,$settingsPath,[NullString]::Value) }
        else { [IO.File]::Move($temporary,$settingsPath) }
    } finally { [IO.File]::Delete($temporary) }
}

function New-MusicRenamerGuiSession {
    $settings=New-MusicRenamerLauncherSettings
    $settingsError=''
    try { $settings=Read-MusicRenamerLauncherSettings } catch { $settingsError=$_.Exception.Message }
    return [pscustomobject]@{ Pending=$false; Child=$null; Mode=$settings.Mode; Path=$settings.Path; SettingsError=$settingsError }
}

function Test-MusicRenamerGuiBusy($Session) {
    return ($null -ne $Session -and ($Session.Pending -or $null -ne $Session.Child))
}

function Test-MusicRenamerGuiAdmission($Session, [string]$DownloadState, $ActiveProcess,
                                      [bool]$TrackerBatchActive, [int]$QueueCount) {
    return ($DownloadState -eq 'Idle' -and
        -not ($ActiveProcess -and -not $ActiveProcess.HasExited) -and
        -not $TrackerBatchActive -and $QueueCount -eq 0 -and
        -not (Test-MusicRenamerGuiBusy $Session))
}

function Assert-MusicRenamerGuiPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or
        $Path -notmatch '^(?:[a-zA-Z]:[\\/]|\\\\[^\\/]+\\[^\\/]+(?:[\\/]|$))') {
        throw '請指定已存在的絕對路徑；不會建立資料夾或使用預設位置。'
    }
    if (-not [IO.Directory]::Exists($Path)) { throw '資料夾必須已存在；不會建立或猜測下載位置。' }
}

function Resolve-MusicRenamerGuiPython([string]$Checkout) {
    Assert-MusicRenamerGuiPath $Checkout
    if (-not [IO.File]::Exists((Join-Path $Checkout 'pyproject.toml')) -or
        -not [IO.File]::Exists((Join-Path $Checkout 'src\music_renamer_gui\__main__.py'))) {
        throw '所選目錄缺少 Music Renamer 專案結構。請選擇受信任的 checkout 根目錄。'
    }
    $python=Join-Path $Checkout '.venv\Scripts\python.exe'
    if (-not [IO.File]::Exists($python) -or -not [IO.File]::Exists((Join-Path $Checkout '.venv\pyvenv.cfg'))) {
        throw '找不到 Music Renamer 的 .venv\Scripts\python.exe 或 pyvenv.cfg。請先在該 checkout 建立專屬 GUI 環境。'
    }
    return $python
}

function Resolve-MusicRenamerExecutable([string]$Executable) {
    if ([string]::IsNullOrWhiteSpace($Executable) -or
        $Executable -notmatch '^(?:[a-zA-Z]:[\\/]|\\\\[^\\/]+\\[^\\/]+(?:[\\/]|$))') {
        throw '請指定受信任 MusicRenamer.exe 的絕對路徑。'
    }
    if ([IO.Path]::GetFileName($Executable) -ine 'MusicRenamer.exe') { throw '請選擇名稱為 MusicRenamer.exe 的受信任執行檔。' }
    if (-not [IO.File]::Exists($Executable)) { throw '指定的 MusicRenamer.exe 已不存在；請從「工具與維護」重新指定。' }
    return [IO.Path]::GetFullPath($Executable)
}

function Assert-MusicRenamerLaunchTarget([string]$Mode, [string]$Path) {
    if ($Mode -eq 'Exe') { [void](Resolve-MusicRenamerExecutable $Path); return }
    if ($Mode -eq 'Source') { [void](Resolve-MusicRenamerGuiPython $Path); return }
    throw '不支援的 Music Renamer 啟動模式。'
}

function New-MusicRenamerChild($Info) {
    $process=[Diagnostics.Process]::new(); $process.StartInfo=$Info
    try {
        [void]$process.Start()
        return [pscustomobject]@{ Process=$process; Output=$process.StandardOutput.ReadToEndAsync(); Errors=$process.StandardError.ReadToEndAsync() }
    } catch { $process.Dispose(); throw }
}

function Start-MusicRenamerGuiProcess([string]$Checkout, [string]$Folder) {
    Assert-MusicRenamerGuiPath $Folder
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=Resolve-MusicRenamerGuiPython $Checkout; $info.WorkingDirectory=$Checkout
    $info.UseShellExecute=$false; $info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true; $info.RedirectStandardError=$true
    $info.StandardOutputEncoding=[Text.Encoding]::UTF8; $info.StandardErrorEncoding=[Text.Encoding]::UTF8
    # -I ignores ambient Python paths. Never fall back to system Python.
    $info.Arguments='-I -B -X utf8 -m music_renamer_gui --folder '+(ConvertTo-ProcessArgument $Folder)
    return New-MusicRenamerChild $info
}

function Start-MusicRenamerExeProcess([string]$Executable, [string]$Folder) {
    Assert-MusicRenamerGuiPath $Folder
    $executablePath=Resolve-MusicRenamerExecutable $Executable
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=$executablePath; $info.WorkingDirectory=[IO.Path]::GetDirectoryName($executablePath)
    $info.UseShellExecute=$false; $info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true; $info.RedirectStandardError=$true
    $info.StandardOutputEncoding=[Text.Encoding]::UTF8; $info.StandardErrorEncoding=[Text.Encoding]::UTF8
    $info.Arguments='--folder '+(ConvertTo-ProcessArgument $Folder)
    return New-MusicRenamerChild $info
}

function Start-MusicRenamerConfiguredProcess([string]$Mode, [string]$Path, [string]$Folder) {
    if ($Mode -eq 'Exe') { return Start-MusicRenamerExeProcess $Path $Folder }
    if ($Mode -eq 'Source') { return Start-MusicRenamerGuiProcess $Path $Folder }
    throw '不支援的 Music Renamer 啟動模式。'
}

function Receive-MusicRenamerGuiExit($Session) {
    $child=$Session.Child
    if ($null -eq $child -or -not $child.Process.HasExited -or
        -not $child.Output.IsCompleted -or -not $child.Errors.IsCompleted) { return $null }
    try { return [pscustomobject]@{ ExitCode=$child.Process.ExitCode; Stdout=$child.Output.GetAwaiter().GetResult(); Stderr=$child.Errors.GetAwaiter().GetResult() } }
    finally { $child.Process.Dispose(); $Session.Child=$null }
}

function Select-MusicRenamerGuiCheckout([string]$InitialPath='') {
    $picker=[System.Windows.Forms.FolderBrowserDialog]::new()
    try {
        $picker.Description='請選擇受信任的 Music Renamer checkout（會執行該目錄的專屬 Python 與 GUI）。'; $picker.ShowNewFolderButton=$false
        if ([IO.Directory]::Exists($InitialPath)) { $picker.SelectedPath=$InitialPath }
        if ($picker.ShowDialog($form) -eq 'OK') { return $picker.SelectedPath }; return $null
    } finally { $picker.Dispose() }
}

function Select-MusicRenamerExecutable([string]$InitialPath='') {
    $picker=[System.Windows.Forms.OpenFileDialog]::new()
    try {
        $picker.Title='選擇受信任的 MusicRenamer.exe'; $picker.Filter='Music Renamer (MusicRenamer.exe)|MusicRenamer.exe'
        $picker.CheckFileExists=$true; $picker.Multiselect=$false
        if ([IO.File]::Exists($InitialPath)) { $picker.InitialDirectory=[IO.Path]::GetDirectoryName($InitialPath) }
        if ($picker.ShowDialog($form) -eq 'OK') { return $picker.FileName }; return $null
    } finally { $picker.Dispose() }
}

function Get-MusicRenamerModeLabel([string]$Mode) { if ($Mode -eq 'Source') { return 'Source checkout' }; return 'MusicRenamer.exe（推薦）' }

function Update-MusicRenamerSettingsStatus {
    if (-not $script:renamerSettingsStatus) { return }
    $session=$Script:RenamerGuiSession
    if (-not [string]::IsNullOrEmpty($session.SettingsError)) { $renamerSettingsStatus.Text='設定讀取失敗：'+$session.SettingsError }
    elseif ([string]::IsNullOrWhiteSpace($session.Path)) { $renamerSettingsStatus.Text='尚未設定；建議選擇已核對來源的 Portable MusicRenamer.exe。' }
    else {
        try { Assert-MusicRenamerLaunchTarget $session.Mode $session.Path; $renamerSettingsStatus.Text=('目前：{0} — {1}' -f (Get-MusicRenamerModeLabel $session.Mode),$session.Path) }
        catch { $renamerSettingsStatus.Text='設定路徑已失效：'+$_.Exception.Message }
    }
    $renamerSettingsStatus.Visible=$true
}

function Show-MusicRenamerSettingsDialog {
    $dialog=[Windows.Forms.Form]@{ Text='Music Renamer 設定'; StartPosition='CenterParent'; ClientSize=[Drawing.Size]::new(650,260); MinimumSize=[Drawing.Size]::new(650,300); Font=$form.Font; ShowInTaskbar=$false; FormBorderStyle='FixedDialog'; MaximizeBox=$false; MinimizeBox=$false; AutoScaleMode='Font' }
    $layout=New-DownloaderTable 1 14; $dialog.Controls.Add($layout)
    Add-DownloaderRow $layout (New-DownloaderLabel 'Music Renamer 啟動方式' 'section')
    Add-DownloaderRow $layout (New-DownloaderLabel '只會啟動你明確指定的路徑；不會搜尋未知 EXE 或改用系統 Python。' 'muted')
    $selected=if ($Script:RenamerGuiSession.Mode -eq 'Source') {1} else {0}
    $modeBox=New-DownloaderChoice @('MusicRenamer.exe（推薦）','Source checkout') 250 $selected; Add-DownloaderRow $layout $modeBox
    $pathBox=[Windows.Forms.TextBox]@{ Dock='Top'; Text=[string]$Script:RenamerGuiSession.Path; AccessibleName='Music Renamer 路徑' }; Add-DownloaderRow $layout $pathBox
    $browse=New-DownloaderButton '重新指定…'; Add-DownloaderRow $layout (New-DownloaderActions @($browse))
    $validation=New-DownloaderLabel '' 'muted'; $validation.MaximumSize=[Drawing.Size]::new(610,0); Add-DownloaderRow $layout $validation
    $save=New-DownloaderButton '儲存設定' 'primary'; $cancel=New-DownloaderButton '取消'; Add-DownloaderRow $layout (New-DownloaderActions @($save,$cancel))
    $dialog.AcceptButton=$save; $dialog.CancelButton=$cancel
    $cancel.Add_Click({ $dialog.DialogResult='Cancel'; $dialog.Close() })
    $browse.Add_Click({
        $choice=if ($modeBox.SelectedIndex -eq 0) { Select-MusicRenamerExecutable $pathBox.Text } else { Select-MusicRenamerGuiCheckout $pathBox.Text }
        if (-not [string]::IsNullOrEmpty($choice)) { $pathBox.Text=$choice; $validation.Text='' }
    })
    $modeBox.Add_SelectedIndexChanged({ $pathBox.Text=''; $validation.Text='' })
    $save.Add_Click({
        try {
            $mode=if ($modeBox.SelectedIndex -eq 0) {'Exe'} else {'Source'}
            Save-MusicRenamerLauncherSettings $mode $pathBox.Text
            $Script:RenamerGuiSession.Mode=$mode; $Script:RenamerGuiSession.Path=$pathBox.Text; $Script:RenamerGuiSession.SettingsError=''
            $dialog.DialogResult='OK'; $dialog.Close()
        } catch { $validation.Text=$_.Exception.Message }
    })
    Set-DownloaderWindowTheme $dialog
    try { return $dialog.ShowDialog($form) -eq 'OK' } finally { $dialog.Dispose() }
}

function Show-MusicRenamerGuiNotice([string]$Text) {
    $renamerFolderStatus.Text=$Text; $renamerFolderStatus.Visible=$true
    Write-Log ('[Renamer GUI] '+$Text)
}

function Update-MusicRenamerGuiControls {
    $busy=Test-MusicRenamerGuiBusy $Script:RenamerGuiSession
    if ($busy) { $startButton.Enabled=$false; $trackCheckButton.Enabled=$false; $trackSelectedButton.Enabled=$false }
    elseif ($Script:RenamerGuiControlsBlocked) {
        $idle=$Script:DownloadState -eq 'Idle' -and -not ($Script:ActiveProcess -and -not $Script:ActiveProcess.HasExited) -and -not $Script:TrackerBatchActive -and $Script:TrackedPlaylistQueue.Count -eq 0
        $startButton.Enabled=$idle; $trackCheckButton.Enabled=$idle; $trackSelectedButton.Enabled=$idle
    }
    $Script:RenamerGuiControlsBlocked=$busy
    $renamerFolderButton.Enabled=$startButton.Enabled -and (Test-MusicRenamerGuiAdmission $Script:RenamerGuiSession $Script:DownloadState $Script:ActiveProcess $Script:TrackerBatchActive $Script:TrackedPlaylistQueue.Count)
    if ($script:renamerSettingsButton) { $renamerSettingsButton.Enabled=-not $busy }
}

function Invoke-MusicRenamerFolderHandoff {
    if (-not $startButton.Enabled -or -not (Test-MusicRenamerGuiAdmission $Script:RenamerGuiSession $Script:DownloadState $Script:ActiveProcess $Script:TrackerBatchActive $Script:TrackedPlaylistQueue.Count)) {
        Show-MusicRenamerGuiNotice '請先結束下載／追蹤批次及已開啟的 Music Renamer。'; return
    }
    $folder=[string]$folderBox.Text; $Script:RenamerGuiSession.Pending=$true; Update-MusicRenamerGuiControls
    try {
        Assert-MusicRenamerGuiPath $folder
        $needsSettings=[string]::IsNullOrWhiteSpace($Script:RenamerGuiSession.Path) -or -not [string]::IsNullOrEmpty($Script:RenamerGuiSession.SettingsError)
        if (-not $needsSettings) {
            try { Assert-MusicRenamerLaunchTarget $Script:RenamerGuiSession.Mode $Script:RenamerGuiSession.Path }
            catch { $needsSettings=$true; Show-MusicRenamerGuiNotice ('啟動路徑已失效：'+$_.Exception.Message) }
        }
        if ($needsSettings -and -not (Show-MusicRenamerSettingsDialog)) { Show-MusicRenamerGuiNotice '已取消設定；未啟動 Music Renamer。'; return }
        $Script:RenamerGuiSession.Child=Start-MusicRenamerConfiguredProcess $Script:RenamerGuiSession.Mode $Script:RenamerGuiSession.Path $folder
        Show-MusicRenamerGuiNotice ('已透過 {0} 送出目前資料夾（尚未確認 GUI 就緒）。請在 Renamer 手動掃描並確認。' -f (Get-MusicRenamerModeLabel $Script:RenamerGuiSession.Mode))
    } catch { Show-MusicRenamerGuiNotice ('啟動失敗：'+$_.Exception.Message) }
    finally { $Script:RenamerGuiSession.Pending=$false; Update-MusicRenamerSettingsStatus; Update-MusicRenamerGuiControls }
}

function Initialize-MusicRenamerFolderHandoff($Button, $Status, $SettingsButton=$null, $SettingsStatus=$null) {
    $Script:RenamerGuiSession=New-MusicRenamerGuiSession; $Script:RenamerGuiControlsBlocked=$false
    $script:renamerFolderButton=$Button; $script:renamerFolderStatus=$Status; $script:renamerSettingsButton=$SettingsButton; $script:renamerSettingsStatus=$SettingsStatus
    $renamerFolderButton.Add_Click({ Invoke-MusicRenamerFolderHandoff })
    if ($renamerSettingsButton) { $renamerSettingsButton.Add_Click({ [void](Show-MusicRenamerSettingsDialog); Update-MusicRenamerSettingsStatus }) }
    $script:renamerGuiTimer=[System.Windows.Forms.Timer]::new(); $renamerGuiTimer.Interval=150
    $renamerGuiTimer.Add_Tick({
        $result=Receive-MusicRenamerGuiExit $Script:RenamerGuiSession
        if ($null -ne $result) {
            $message='Renamer 程序已結束，Exit Code='+$result.ExitCode+'（不代表已執行改名）。'
            if ($result.ExitCode -ne 0 -and $result.Stderr -match 'No module named [''"]?(?:music_renamer_gui|PySide6)\b') { $message+=' 請確認選定 Source checkout 的 .venv 已安裝 Music Renamer GUI 與 Qt。' }
            if ($result.Stderr) { $message+=' '+$result.Stderr.Trim() }; Show-MusicRenamerGuiNotice $message
        }
        Update-MusicRenamerGuiControls
    })
    $form.Add_FormClosed({ $renamerGuiTimer.Stop(); $renamerGuiTimer.Dispose() })
    Update-MusicRenamerSettingsStatus; Update-MusicRenamerGuiControls; $renamerGuiTimer.Start()
}
