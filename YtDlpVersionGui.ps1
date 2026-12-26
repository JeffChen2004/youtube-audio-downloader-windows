# WinForms view and a single application-owned worker slot.

function Format-YtDlpGuiVersion($Record) {
    if (-not $Record) { return '—' }
    $version = if ($Record.Version) { $Record.Version } else { '版號未確認' }
    $channel = if ($Record.Channel -in @('Stable','Nightly')) { $Record.Channel } else { '未知頻道' }
    return "$version · $channel"
}

function Get-YtDlpGuiAction([string]$Action) {
    switch ($Action) {
        'Install' { '安裝' }
        'Update' { '更新' }
        'Switch' { '切換頻道' }
        'Replace' { '替換現有版本' }
        'Current' { '已是相同或較新版本' }
    }
}

function Update-YtDlpVersionView {
    $model = $Script:YtDlpVersionGui
    $view = $model.View
    if (-not $view -or $view.Dialog.IsDisposed -or $model.Closing) { return }

    $status = $model.Status
    $view.Installed.Text = '已安裝：' + $(if (-not $status) { '尚未讀取' } elseif (-not $status.Exists) { '未安裝' } else { Format-YtDlpGuiVersion $status.Installed })
    $view.Preferred.Text = '已儲存偏好：' + $(if ($status.PreferenceProblem) { '無法讀取' } elseif ($model.Preference) { $model.Preference } else { '尚未設定' })
    $view.Previous.Text = '上一版：' + $(if ($status.Previous) {
        (Format-YtDlpGuiVersion $status.Previous) + $(if (-not $status.RollbackAvailable) { '（備份缺少或驗證不符）' })
    } else { '—' })

    $work = $model.Work
    $mutating = $work.Kind -in @('Apply','Rollback')
    $plan = $model.Plan
    if ($plan -and $plan.Release.Channel -ne $view.Channel.SelectedItem) { $plan = $null }
    $view.Latest.Text = '最新可用：' + $(if ($plan) {
        "$($plan.Release.Version) · $($plan.Release.Channel)  |  $(Get-YtDlpGuiAction $plan.Action)"
    } else { '尚無本次選擇的檢查結果' })
    $view.Apply.Text = if ($plan -and $plan.Action -ne 'Current') { Get-YtDlpGuiAction $plan.Action } else { '安裝／更新' }
    $view.Check.Enabled = -not $work
    $view.Refresh.Enabled = -not $work
    $downloadBusy = $null -ne $Script:GuiDownloadCoordinator.Work
    $view.Apply.Enabled = -not $downloadBusy -and -not $work -and -not $status.StateProblem -and $plan -and $plan.Action -ne 'Current'
    $view.Rollback.Enabled = -not $downloadBusy -and -not $work -and [bool]$status.RollbackAvailable
    $view.Channel.Enabled = -not $mutating
    $view.Auto.Enabled = -not $mutating
    $view.Save.Enabled = -not $mutating
    $dependencyRows = $model.Dependencies -join [Environment]::NewLine
    if ($view.DependencyRows -cne $dependencyRows) {
        $view.DependencyRows = $dependencyRows
        $view.Dependencies.Rows.Clear()
        foreach ($line in $model.Dependencies) {
            $parts = (Protect-DownloaderLog $line) -split '：',2
            if ($parts.Count -eq 1) { [void]$view.Dependencies.Rows.Add('狀態',$parts[0]) }
            else { [void]$view.Dependencies.Rows.Add($parts[0],$parts[1]) }
        }
    }
    $lines = @($model.Message)
    if ($status.StateProblem -and $status.StateProblem -ne $model.Message) { $lines += $status.StateProblem }
    if ($status.OtherUseMarkersPresent) { $lines += '偵測到使用標記。執行中或中斷未處理時，版本替換會被拒絕。' }
    $view.Notice.Text = @($lines | ForEach-Object { Protect-DownloaderLog $_ }) -join [Environment]::NewLine
}

function Start-YtDlpVersionWork([string]$Kind, [string]$Channel, $Selection, [switch]$KeepMessage) {
    $model = $Script:YtDlpVersionGui
    if ($model.Work -or $model.Closing) { return }
    if ($Kind -in @('Apply','Rollback') -and ($Script:GuiDownloadCoordinator.Work -or $Script:GuiDownloadCoordinator.Auxiliary)) { return }
    if ($Kind -eq 'Check') { $model.Plan = $null }
    $engine = [PowerShell]::Create()
    try {
        $runner = {
            param($Root, $Target, $Kind, $Channel, $Selection)
            $ErrorActionPreference = 'Stop'
            . (Join-Path $Root 'YtDlpVersionManager.ps1')
            . (Join-Path $Root 'YtDlpVersionTasks.ps1')
            Invoke-YtDlpVersionTask $Kind $Target $Channel $Selection
        }
        [void]$engine.AddScript($runner.ToString()).AddArgument($AppRoot).AddArgument($YtDlp)
        [void]$engine.AddArgument($Kind).AddArgument($Channel).AddArgument($Selection)
        $handle = $engine.BeginInvoke()
        $model.Work = @{
            Engine=$engine; Handle=$handle; Kind=$Kind; Epoch=$model.Epoch
            LastMessage=if ($KeepMessage) { $model.Message }
        }
        $model.Message = switch ($Kind) {
            'Auto' { '正在背景檢查更新…' }
            'Local' { '正在讀取本機狀態…' }
            'Check' { '正在檢查官方 Release…' }
            'Apply' { '正在驗證及發布版本…' }
            'Rollback' { '正在驗證並回退…' }
        }
        $model.Timer.Start()
    } catch {
        $engine.Dispose()
        $model.Message = "無法啟動作業：$($_.Exception.Message)"
    }
    Update-YtDlpVersionView
}

function Receive-YtDlpVersionWork {
    $model = $Script:YtDlpVersionGui
    $work = $model.Work
    if (-not $work -or -not $work.Handle.IsCompleted) { return }
    $model.Timer.Stop()
    try {
        $result = $work.Engine.EndInvoke($work.Handle) | Select-Object -Last 1
        if (-not $result) { throw '版本作業未回傳結果。' }
    } catch { $result = [pscustomobject]@{ Problem=$_.Exception.Message } }
    finally { $work.Engine.Dispose(); $model.Work = $null }

    if ($model.Closing) {
        $model.Owner.Close()
        return
    }
    if ($result.Status) {
        $model.Status = $result.Status
        if ($model.View -and -not $model.View.ChannelTouched -and $work.Epoch -eq $model.Epoch) {
            $model.View.SettingChannel = $true
            try { $model.View.Channel.SelectedItem = Get-YtDlpDisplayTarget $result.Status }
            finally { $model.View.SettingChannel = $false }
        }
    }
    if ($null -ne $result.Dependencies) {
        $model.Dependencies = $result.Dependencies
        $model.NeedsLocal = $false
    }
    if ($work.Kind -in @('Apply','Rollback')) {
        if (-not $result.Status) { $model.Status = $null }
        $model.Plan = $null
        $model.Dependencies = @('版本作業已結束。可重新讀取依賴狀態。')
        $Script:FormatProbeCache = $null
    }
    if ($work.Epoch -eq $model.Epoch) {
        if ($result.Plan) { $model.Plan = $result.Plan }
        $model.Message = if ($result.Outcome) {
            $installed = '已驗證安裝：' + (Format-YtDlpGuiVersion $result.Outcome.Installed)
            if ($result.Problem) { $installed + [Environment]::NewLine + $result.Problem } else { $installed }
        } elseif ($result.Problem) {
            if ($result.Problem -match '\bbusy\b') { "yt-dlp 忙碌，請稍後重試。$($result.Problem)" }
            else { "作業未完成：$($result.Problem)" }
        } elseif ($result.Plan) {
            "檢查完成：$(Get-YtDlpGuiAction $result.Plan.Action)。"
        } elseif ($result.Skip -eq 'Disabled') {
            '啟動自動檢查已停用。'
        } elseif ($result.Skip) {
            '啟動自動檢查略過。近期已有嘗試或另一程序正在記錄。'
        } elseif ($work.Kind -eq 'Local' -and $work.LastMessage) {
            $work.LastMessage
        } else { '本機狀態已讀取。' }

        if ($work.Kind -eq 'Auto' -and -not $result.Skip -and ($result.Problem -or ($result.Plan -and $result.Plan.Action -ne 'Current'))) {
            $notice = if ($result.Problem) { "背景更新檢查未完成：$($result.Problem)" }
            else { "yt-dlp 可用版本：$($result.Plan.Release.Version) · $($result.Plan.Release.Channel)。請開啟「版本與依賴」。" }
            $log.AppendText((Protect-DownloaderLog $notice) + [Environment]::NewLine)
            $downloadVersionNotice.Text = if ($result.Problem) { '背景版本檢查未完成。可到工具與維護重試。' } else {
                "yt-dlp $($result.Plan.Release.Version) 可用。前往工具與維護查看。"
            }
            $downloadVersionNotice.Visible=$true
        }
    }
    if ($model.View -and $model.NeedsLocal -and $work.Kind -ne 'Local') {
        Start-YtDlpVersionWork 'Local' -KeepMessage
    } else { Update-YtDlpVersionView }
}

function Save-YtDlpVersionViewSettings {
    $model = $Script:YtDlpVersionGui
    $view = $model.View
    if (-not $view -or $model.Work.Kind -in @('Apply','Rollback')) { return }
    try {
        if ($model.Preference -ne [string]$view.Channel.SelectedItem) {
            Set-YtDlpPreferredChannel $YtDlp ([string]$view.Channel.SelectedItem)
            $model.Preference = [string]$view.Channel.SelectedItem
        }
        Set-YtDlpStartupCheck $YtDlp $view.Auto.Checked
        $model.Message = '偏好已儲存。'
    } catch { $model.Message = "儲存未完成：$($_.Exception.Message)" }
    Update-YtDlpVersionView
}

function Confirm-YtDlpVersionAction([switch]$Rollback) {
    $model = $Script:YtDlpVersionGui
    if ($model.Work -or -not $model.View) { return }
    $selection = if ($Rollback) { $model.Status } else { $model.Plan }
    if (-not $selection) { return }
    if ($Rollback) {
        if (-not $selection.RollbackAvailable) { return }
        $name = '回退'
        $target = Format-YtDlpGuiVersion $selection.Previous
    } else {
        if ($selection.Action -eq 'Current' -or $selection.Release.Channel -ne $model.View.Channel.SelectedItem) { return }
        $name = Get-YtDlpGuiAction $selection.Action
        $target = "$($selection.Release.Version) · $($selection.Release.Channel)"
    }
    $message = "確認$name 到 $target？"
    if (-not (Show-DownloaderConfirmation $model.View.Dialog "確認$name" $message $name)) {
        $model.Message = "已取消$name。"
        Update-YtDlpVersionView
        return
    }
    if ($Rollback) { Start-YtDlpVersionWork 'Rollback' -Selection $selection }
    else { Start-YtDlpVersionWork 'Apply' -Selection $selection }
}

function Show-YtDlpVersionWindow {
    $model = $Script:YtDlpVersionGui
    if ($model.View) { $model.View.Dialog.Activate(); return }
    $dialog = [System.Windows.Forms.Form]@{
        Name='YtDlpVersionDialog'; Text='版本與依賴'; StartPosition='CenterParent'
        ClientSize=[Drawing.Size]::new(810,565); MinimumSize=[Drawing.Size]::new(720,540)
        Font=$model.Owner.Font; AutoScaleMode='Font'
    }
    $layout = New-DownloaderTable 1 14
    $dialog.Controls.Add($layout)
    $view = @{ Dialog=$dialog; ChannelTouched=$false; SettingChannel=$false; DependencyRows=$null }
    Add-DownloaderRow $layout (New-DownloaderLabel 'yt-dlp 版本' 'section')
    $versions = New-DownloaderTable 2 8
    $versions.AutoSize=$true
    $versions.Tag='surface'
    [void]$versions.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',50))
    [void]$versions.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',50))
    foreach ($pair in @(@('Installed',0,0),@('Preferred',1,0),@('Previous',0,1),@('Latest',1,1))) {
        $label = New-DownloaderLabel ''
        $label.MaximumSize=[Drawing.Size]::new(300,0)
        $versions.Controls.Add($label,$pair[1],$pair[2])
        $view[$pair[0]] = $label
    }
    Add-DownloaderRow $layout $versions
    $view.Channel = New-DownloaderChoice @('Stable','Nightly') 105
    $view.Channel.Name='UpdateChannel'
    $view.Channel.AccessibleName='更新頻道'
    $preferred = if ($model.Preference) { $model.Preference } else { Get-YtDlpDisplayTarget $model.Status }
    $view.Channel.SelectedItem = $preferred
    $view.Auto = [System.Windows.Forms.CheckBox]@{ Name='StartupCheck'; AutoSize=$true; Text='啟動時自動檢查（每 24 小時至多一次）' }
    try { $view.Auto.Checked = (Read-YtDlpStartupSettings $YtDlp).Enabled }
    catch { $model.Message = $_.Exception.Message }
    $view.Save = New-DownloaderButton '儲存偏好'
    Add-DownloaderRow $layout (New-DownloaderActions @((New-DownloaderLabel '更新頻道'),$view.Channel,$view.Auto,$view.Save))

    foreach ($pair in @(@('Check','檢查更新'),@('Apply','安裝／更新'),@('Rollback','回退上一版'),@('Refresh','讀取本機依賴'))) {
        $view[$pair[0]] = New-DownloaderButton $pair[1] $(if ($pair[0] -eq 'Apply') {'primary'} else {''})
        $view[$pair[0]].Name=$pair[0]
    }
    Add-DownloaderRow $layout (New-DownloaderActions @($view.Check,$view.Apply,$view.Rollback))
    $view.Notice = New-DownloaderLog '版本作業結果'
    $view.Notice.Name='VersionNotice'
    $view.Notice.Height=65
    Add-DownloaderRow $layout $view.Notice
    Add-DownloaderRow $layout (New-DownloaderActions @((New-DownloaderLabel '本機依賴' 'section'),$view.Refresh))
    $view.Dependencies = [Windows.Forms.DataGridView]@{
        Name='DependencyStatus'; AccessibleName='本機依賴狀態'; Dock='Fill'; ReadOnly=$true
        RowHeadersVisible=$false; AllowUserToAddRows=$false; AllowUserToDeleteRows=$false
        AutoSizeColumnsMode='Fill'; AutoSizeRowsMode='AllCells'; SelectionMode='FullRowSelect'
    }
    [void]$view.Dependencies.Columns.Add('Name','元件')
    [void]$view.Dependencies.Columns.Add('Status','探測結果')
    $view.Dependencies.Columns['Name'].FillWeight=30
    $view.Dependencies.Columns['Status'].FillWeight=70
    $view.Dependencies.DefaultCellStyle.WrapMode='True'
    Add-DownloaderRow $layout $view.Dependencies 100
    $model.View = $view
    $view.Channel.Add_SelectedIndexChanged({
        $m = $Script:YtDlpVersionGui
        if ($m.View.SettingChannel) { return }
        $m.View.ChannelTouched = $true
        $m.Epoch++
        $m.Plan = $null
        $m.Message = '頻道選擇已變更。請檢查更新，需要時再儲存偏好。'
        Update-YtDlpVersionView
    })
    $view.Save.Add_Click({ Save-YtDlpVersionViewSettings })
    $view.Check.Add_Click({ Start-YtDlpVersionWork 'Check' ([string]$Script:YtDlpVersionGui.View.Channel.SelectedItem) })
    $view.Apply.Add_Click({ Confirm-YtDlpVersionAction })
    $view.Rollback.Add_Click({ Confirm-YtDlpVersionAction -Rollback })
    $view.Refresh.Add_Click({ Start-YtDlpVersionWork 'Local' })
    $dialog.Add_FormClosed({ $Script:YtDlpVersionGui.View = $null })
    $model.NeedsLocal = $true
    Update-YtDlpVersionView
    Set-DownloaderWindowTheme $dialog
    $dialog.Show($model.Owner)
    if (-not $model.Work) { Start-YtDlpVersionWork 'Local' }
}

function Initialize-YtDlpVersionGui($Owner) {
    $timer = [System.Windows.Forms.Timer]@{ Interval=120 }
    $Script:YtDlpVersionGui = [pscustomobject]@{
        Owner=$Owner; Timer=$timer; Work=$null; View=$null; Closing=$false; Epoch=0
        Status=$null; Preference=$null; Plan=$null; Dependencies=@('本機依賴尚未檢查。'); NeedsLocal=$false; Message=''
    }
    try { $Script:YtDlpVersionGui.Preference = Get-YtDlpPreference (Get-YtDlpManagementRoot $YtDlp) } catch { }
    $timer.Add_Tick({ Receive-YtDlpVersionWork })
    $Owner.Add_Shown({ Start-YtDlpVersionWork 'Auto' })
    $Owner.Add_FormClosing({
        param($sender,$event)
        $model = $Script:YtDlpVersionGui
        if (-not $model.Work) { return }
        $event.Cancel = $true
        if ($model.Work.Kind -in @('Apply','Rollback')) {
            $model.Message = '版本寫入中，請等作業完成再關閉。'
            if ($model.View) { Update-YtDlpVersionView }
            else { $log.AppendText($model.Message + [Environment]::NewLine) }
        } elseif (-not $model.Closing) {
            $model.Closing = $true
            # Defer closure until the bounded reader finishes and releases its child and lease.
        }
    })
    $Owner.Add_FormClosed({ $Script:YtDlpVersionGui.Timer.Dispose() })
}
