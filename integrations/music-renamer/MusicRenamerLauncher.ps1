# GUI-only, session-owned handoff. No settings, Core adapter, or download Job Object.
function New-MusicRenamerGuiSession {
    return [pscustomobject]@{ Launcher=''; Pending=$false; Child=$null }
}

function Test-MusicRenamerGuiBusy($Session) {
    # Retain ownership until exit AND redirected output have been collected.
    return ($null -ne $Session -and ($Session.Pending -or $null -ne $Session.Child))
}

function Test-MusicRenamerGuiAdmission($Session, [string]$DownloadState, $ActiveProcess,
                                      [bool]$TrackerBatchActive, [int]$QueueCount) {
    return ($DownloadState -eq 'Idle' -and
        -not ($ActiveProcess -and -not $ActiveProcess.HasExited) -and
        -not $TrackerBatchActive -and $QueueCount -eq 0 -and
        -not (Test-MusicRenamerGuiBusy $Session))
}

function Assert-MusicRenamerGuiPath([string]$Path, [switch]$Launcher) {
    # IsPathRooted alone accepts drive-relative/root-relative Windows paths.
    if ([string]::IsNullOrWhiteSpace($Path) -or
        $Path -notmatch '^(?:[a-zA-Z]:[\\/]|\\\\[^\\/]+\\[^\\/]+(?:[\\/]|$))') {
        throw '請指定已存在的絕對路徑；不會建立資料夾或使用預設位置。'
    }
    if ($Launcher) {
        if (-not [IO.File]::Exists($Path) -or [IO.Path]::GetExtension($Path) -ine '.ps1') {
            throw '請選擇受信任的 Music Renamer 正式 PowerShell (.ps1) 入口。'
        }
    } elseif (-not [IO.Directory]::Exists($Path)) {
        throw '目前輸入框必須指定已存在的資料夾；不會建立或猜測下載位置。'
    }
}

function Start-MusicRenamerGuiProcess([string]$Launcher, [string]$Folder) {
    Assert-MusicRenamerGuiPath $Launcher -Launcher
    Assert-MusicRenamerGuiPath $Folder
    # All executable text is fixed. Paths are data, never interpolated as code.
    # No cmd bridge and no ExecutionPolicy override; effective policy still applies.
    $bootstrap=@'
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
try {
    $launcher=$env:YAD_RENAMER_GUI_LAUNCHER
    $folder=$env:YAD_RENAMER_GUI_FOLDER
    Remove-Item Env:YAD_RENAMER_GUI_LAUNCHER,Env:YAD_RENAMER_GUI_FOLDER
    & $launcher -Folder $folder
    if ($null -ne $LASTEXITCODE) { exit $LASTEXITCODE }
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
'@
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=Join-Path ([Environment]::GetFolderPath('System')) 'WindowsPowerShell\v1.0\powershell.exe'
    $info.WorkingDirectory=Split-Path -Parent $Launcher
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true
    $info.RedirectStandardError=$true
    $info.StandardOutputEncoding=[Text.Encoding]::UTF8
    $info.StandardErrorEncoding=[Text.Encoding]::UTF8
    # Child console output uses UTF-8, independent of the parent's code page.
    $bootstrap="[Console]::OutputEncoding=[Text.UTF8Encoding]::new(`$false)`r`n"+$bootstrap
    $info.Arguments='-NoLogo -NoProfile -NonInteractive -EncodedCommand '+
        [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($bootstrap))
    $info.EnvironmentVariables['YAD_RENAMER_GUI_LAUNCHER']=$Launcher
    $info.EnvironmentVariables['YAD_RENAMER_GUI_FOLDER']=$Folder
    $process=[Diagnostics.Process]::new()
    $process.StartInfo=$info
    try {
        [void]$process.Start()
        return [pscustomobject]@{ Process=$process; Output=$process.StandardOutput.ReadToEndAsync();
                                  Errors=$process.StandardError.ReadToEndAsync() }
    } catch { $process.Dispose(); throw }
}

function Receive-MusicRenamerGuiExit($Session) {
    $child=$Session.Child
    if ($null -eq $child -or -not $child.Process.HasExited -or
        -not $child.Output.IsCompleted -or -not $child.Errors.IsCompleted) { return $null }
    try {
        return [pscustomobject]@{ ExitCode=$child.Process.ExitCode;
            Stdout=$child.Output.GetAwaiter().GetResult(); Stderr=$child.Errors.GetAwaiter().GetResult() }
    } finally { $child.Process.Dispose(); $Session.Child=$null }
}

function Select-MusicRenamerGuiLauncher {
    $picker=[System.Windows.Forms.OpenFileDialog]::new()
    try {
        $picker.Title='選擇受信任的 Music Renamer 正式入口（會執行此腳本）'
        $picker.Filter='Music Renamer launcher (啟動 Music Renamer.ps1)|啟動 Music Renamer.ps1|PowerShell (*.ps1)|*.ps1'
        $picker.CheckFileExists=$true
        if ($picker.ShowDialog($form) -eq 'OK') { return $picker.FileName }
        return $null
    } finally { $picker.Dispose() }
}

function Show-MusicRenamerGuiNotice([string]$Text) {
    $renamerFolderStatus.Text=$Text
    # This is a separate GUI handoff diagnostic, never a rename/download event.
    Write-Log ('[Renamer GUI] '+$Text)
}

function Update-MusicRenamerGuiControls {
    $busy=Test-MusicRenamerGuiBusy $Script:RenamerGuiSession
    if ($busy) {
        $startButton.Enabled=$false
        $trackCheckButton.Enabled=$false
        $trackSelectedButton.Enabled=$false
    } elseif ($Script:RenamerGuiControlsBlocked) {
        $idle=$Script:DownloadState -eq 'Idle' -and
            -not ($Script:ActiveProcess -and -not $Script:ActiveProcess.HasExited) -and
            -not $Script:TrackerBatchActive -and $Script:TrackedPlaylistQueue.Count -eq 0
        $startButton.Enabled=$idle
        $trackCheckButton.Enabled=$idle
        $trackSelectedButton.Enabled=$idle
    }
    $Script:RenamerGuiControlsBlocked=$busy
    $renamerFolderButton.Enabled=$startButton.Enabled -and (Test-MusicRenamerGuiAdmission `
        $Script:RenamerGuiSession $Script:DownloadState $Script:ActiveProcess `
        $Script:TrackerBatchActive $Script:TrackedPlaylistQueue.Count)
}

function Invoke-MusicRenamerFolderHandoff {
    # Repeat the actual admission in the handler; disabled buttons are not a guard.
    # startButton also excludes the pre-job setup interval before state=Running.
    if (-not $startButton.Enabled -or -not (Test-MusicRenamerGuiAdmission `
        $Script:RenamerGuiSession $Script:DownloadState $Script:ActiveProcess `
        $Script:TrackerBatchActive $Script:TrackedPlaylistQueue.Count)) {
        Show-MusicRenamerGuiNotice '請先結束下載／追蹤批次及已開啟的 Music Renamer。'
        return
    }
    $folder=[string]$folderBox.Text
    $Script:RenamerGuiSession.Pending=$true
    Update-MusicRenamerGuiControls
    try {
        Assert-MusicRenamerGuiPath $folder
        $launcher=$Script:RenamerGuiSession.Launcher
        if ([string]::IsNullOrEmpty($launcher)) { $launcher=Select-MusicRenamerGuiLauncher }
        if ([string]::IsNullOrEmpty($launcher)) { return }
        $child=Start-MusicRenamerGuiProcess $launcher $folder
        $Script:RenamerGuiSession.Launcher=$launcher
        $Script:RenamerGuiSession.Child=$child
        Show-MusicRenamerGuiNotice '已送出目前資料夾的開啟請求（尚未確認 GUI 就緒）。請在 Renamer 手動掃描並確認。'
    } catch { Show-MusicRenamerGuiNotice ('啟動失敗：'+$_.Exception.Message) }
    finally {
        $Script:RenamerGuiSession.Pending=$false
        Update-MusicRenamerGuiControls
    }
}

function Initialize-MusicRenamerFolderHandoff {
    $Script:RenamerGuiSession=New-MusicRenamerGuiSession
    $Script:RenamerGuiControlsBlocked=$false
    $script:renamerFolderButton=[System.Windows.Forms.Button]@{
        Text='使用 Music Renamer 整理目前資料夾'; AutoSize=$true }
    $script:renamerFolderStatus=[System.Windows.Forms.Label]@{
        Text='只交接目前輸入框的資料夾，不推定最近下載位置。首次需選擇受信任的 Renamer .ps1；不自動掃描或改名。'
        AutoSize=$true; MaximumSize=[System.Drawing.Size]::new(700,0) }
    $buttonLine.Controls.Add($renamerFolderButton)
    $buttonLine.SetFlowBreak($renamerFolderButton,$true)
    $buttonLine.Controls.Add($renamerFolderStatus)
    $renamerFolderButton.Add_Click({ Invoke-MusicRenamerFolderHandoff })
    $script:renamerGuiTimer=[System.Windows.Forms.Timer]::new()
    $renamerGuiTimer.Interval=150
    $renamerGuiTimer.Add_Tick({
        $result=Receive-MusicRenamerGuiExit $Script:RenamerGuiSession
        if ($null -ne $result) {
            $message='Renamer 程序已結束，Exit Code='+$result.ExitCode+'（不代表已執行改名）。'
            if ($result.Stderr) { $message+=' '+$result.Stderr.Trim() }
            Show-MusicRenamerGuiNotice $message
        }
        Update-MusicRenamerGuiControls
    })
    # Only stop our UI polling. Never wait, kill, or attach the GUI to a Job Object.
    $form.Add_FormClosed({ $renamerGuiTimer.Stop(); $renamerGuiTimer.Dispose() })
    Update-MusicRenamerGuiControls
    $renamerGuiTimer.Start()
}
