# GUI-only, session-owned handoff. No settings, Core adapter, or download Job Object.
function New-MusicRenamerGuiSession {
    return [pscustomobject]@{ Checkout=''; Pending=$false; Child=$null }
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

function Assert-MusicRenamerGuiPath([string]$Path) {
    # IsPathRooted alone accepts drive-relative/root-relative Windows paths.
    if ([string]::IsNullOrWhiteSpace($Path) -or
        $Path -notmatch '^(?:[a-zA-Z]:[\\/]|\\\\[^\\/]+\\[^\\/]+(?:[\\/]|$))') {
        throw '請指定已存在的絕對路徑；不會建立資料夾或使用預設位置。'
    }
    if (-not [IO.Directory]::Exists($Path)) {
        throw '資料夾必須已存在；不會建立或猜測下載位置。'
    }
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

function Start-MusicRenamerGuiProcess([string]$Checkout, [string]$Folder) {
    Assert-MusicRenamerGuiPath $Folder
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=Resolve-MusicRenamerGuiPython $Checkout
    $info.WorkingDirectory=$Checkout
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true
    $info.RedirectStandardError=$true
    $info.StandardOutputEncoding=[Text.Encoding]::UTF8
    $info.StandardErrorEncoding=[Text.Encoding]::UTF8
    # -I ignores ambient Python paths. The GUI package and Qt must be installed
    # in the selected environment; Python reports import failures via stderr.
    $info.Arguments='-I -B -X utf8 -m music_renamer_gui --folder '+(ConvertTo-ProcessArgument $Folder)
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

function Select-MusicRenamerGuiCheckout {
    $picker=[System.Windows.Forms.FolderBrowserDialog]::new()
    try {
        $picker.Description='請選擇受信任的 Music Renamer checkout（會執行該目錄的 Python 與已安裝的 GUI）。'
        $picker.ShowNewFolderButton=$false
        if ($picker.ShowDialog($form) -eq 'OK') { return $picker.SelectedPath }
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
        $checkout=$Script:RenamerGuiSession.Checkout
        if ([string]::IsNullOrEmpty($checkout)) { $checkout=Select-MusicRenamerGuiCheckout }
        if ([string]::IsNullOrEmpty($checkout)) { return }
        $child=Start-MusicRenamerGuiProcess $checkout $folder
        $Script:RenamerGuiSession.Checkout=$checkout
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
        Text='只交接目前輸入框的資料夾，不推定最近下載位置。首次需選擇受信任的 Renamer checkout（需已安裝 GUI 的 .venv）；不自動掃描或改名。'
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
            if ($result.ExitCode -ne 0 -and $result.Stderr -match 'No module named [''"]?(?:music_renamer_gui|PySide6)\b') {
                $message+=' 請確認選定 checkout 的 .venv 已安裝 Music Renamer GUI 與 Qt。'
            }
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
