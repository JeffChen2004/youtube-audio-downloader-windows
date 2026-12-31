function Test-CookieBridgeGuiIdle {
    return (-not $Script:GuiDownloadCoordinator.Work -and -not $Script:GuiDownloadCoordinator.Auxiliary -and
        $Script:DownloadState -eq 'Idle' -and -not $Script:TrackerBatchActive)
}

function Update-CookieBridgeView {
    $view = $Script:CookieBridgeView
    $busy = $null -ne $view.Work
    $status = $view.Status
    $registration = $status.Registration
    $exeLabel = switch ($status.ExeState) {
        Ready {'存在，可執行新版管理診斷'}
        Missing {'找不到'}
        Legacy {'可執行，但舊版 Host 不支援管理'}
        Failed {'無法啟動 Host 或管理探測失敗'}
        default {'尚未檢查'}
    }
    $registrationLabel = switch ($registration.State) {
        Unregistered {'尚未註冊'}
        Current {'登錄指向目前安裝'}
        Other {'登錄指向其他安裝'}
        Invalid {'路徑不存在或 Manifest 無效'}
        default {'無法確認'}
    }
    $connection = switch ($view.Connection) {
        Connected {'本次 Chrome Extension 與目前 Host 已完成握手'}
        Legacy {'偵測到舊版 Extension，請在 chrome://extensions 重新載入新版'}
        Timeout {'等待逾時。請確認 Chrome 開啟、擴充功能已啟用並重新載入新版'}
        default {'尚未確認'}
    }
    $lines = @(
        "目前安裝的 Host EXE：$exeLabel"
        "登錄狀態：$registrationLabel"
        "登錄來源：$($registration.Source)"
        "生效 Manifest（依登錄順序）：$($registration.Manifest)"
        "生效 Host EXE（依登錄順序）：$($registration.Host)"
        "預期 Host EXE：$($registration.ExpectedExe)"
        "Extension：$connection"
    )
    if ($registration.Detail) { $lines += $registration.Detail }
    if ($status.ExeState -in @('Missing','Legacy','Failed')) {
        if (Test-Path -LiteralPath (Join-Path $AppRoot '.git')) {
            $lines += 'Source checkout：先停止相關作業，從本目錄用 Windows PowerShell 5.1 執行 .\tools\cookie-bridge\build.ps1，再按「重新整理」。'
        } else {
            $lines += 'Portable：請檢查 Manifest 與 Host 是否齊全，必要時將完整相容的候選版解壓至新目錄，再從該目錄啟動。'
        }
    }
    $text = @($lines | ForEach-Object { Protect-DownloaderLog $_ }) -join [Environment]::NewLine
    if ($view.Details.Text -cne $text) { $view.Details.Text = $text }
    $view.Message.Text = Protect-DownloaderLog $view.MessageText
    $view.Refresh.Enabled = -not $busy
    if ($view.CheckDrain) {
        $view.CheckDrain.Enabled = !$busy -and (Test-CookieBridgeGuiIdle)
        $view.Recover.Enabled = $view.CheckDrain.Enabled -and !!$view.Ticket
    }
    $view.Install.Enabled = (-not $busy -and $status.ExeState -eq 'Ready' -and
        $registration.State -ne 'Unknown' -and (Test-CookieBridgeGuiIdle))
    $view.Diagnose.Enabled = ($view.Install.Enabled -and $registration.State -eq 'Current')
}

function Start-CookieBridgeGuiWork([string]$Kind) {
    $view = $Script:CookieBridgeView
    if ($view.Work -or $view.Closing) { return }
    if ($Kind -ne 'Refresh' -and -not (Test-CookieBridgeGuiIdle)) {
        $view.MessageText='下載或 Tracker 工作進行中，請稍後重試。'
        Update-CookieBridgeView
        return
    }
    $engine = [PowerShell]::Create()
    try {
        $runner = {
            param($Root,$Kind,$Identity)
            $ErrorActionPreference='Stop'
            if ($Kind -in 'InspectDrain','RecoverDrain') {
                . (Join-Path $Root 'YtDlpVersionManager.ps1')
                return Invoke-DrainInspection $Identity
            }
            . (Join-Path $Root 'CookieBridgeManagement.ps1')
            Invoke-CookieBridgeManagementWork $Root $Kind $Identity
        }
        $identity=switch ($Kind) {
            InspectDrain {''}
            RecoverDrain {$view.Ticket}
            default {$view.Status.Identity}
        }
        $view.Ticket=$null
        [void]$engine.AddScript($runner.ToString()).AddArgument($AppRoot).AddArgument($Kind).AddArgument([string]$identity)
        $view.Work = @{ Kind=$Kind; Engine=$engine; Handle=$engine.BeginInvoke() }
        $view.Connection = 'Unconfirmed'
        $view.MessageText = switch ($Kind) {
            InspectDrain {'正在檢查下載安全收尾…'}
            RecoverDrain {'正在重新核對並復原…'}
            Install {'正在註冊並重讀狀態…'}
            Diagnose {'正在等待 Chrome Extension 握手（約 45 秒）…'}
            default {'正在讀取 Cookie Bridge 狀態…'}
        }
        $view.Timer.Start()
    } catch {
        $engine.Dispose()
        $view.MessageText='無法開始 Cookie Bridge 作業。'
    }
    Update-CookieBridgeView
}

function Receive-CookieBridgeGuiWork {
    $view = $Script:CookieBridgeView
    $work = $view.Work
    if (-not $work -or -not $work.Handle.IsCompleted) { return }
    $view.Timer.Stop()
    try {
        $result = $work.Engine.EndInvoke($work.Handle) | Select-Object -Last 1
        if ($work.Kind -in 'InspectDrain','RecoverDrain' -and $result.State) {
            if ($result.State -eq 'Recoverable') { $view.Ticket=$result.Ticket }
            $view.MessageText=$result.Message
        } else {
            if (-not $result -or -not $result.Status) { throw 'Missing management status' }
            $view.Status = $result.Status
            $view.Connection = $result.Connection
            $view.MessageText = $result.Message
        }
    } catch {
        $view.Status = $null
        $view.Connection = 'Unconfirmed'
        $view.MessageText = '作業未完成，請重新整理。若 Bridge 正在使用，請等待其他工作結束。'
    } finally {
        $work.Engine.Dispose()
        $view.Work = $null
    }
    if ($view.Closing) { $view.Dialog.Close() } else { Update-CookieBridgeView }
}

function Confirm-CookieBridgeRegistration {
    $view = $Script:CookieBridgeView
    if (-not $view.Install.Enabled -or -not (Test-CookieBridgeGuiIdle)) { return }
    $registration=$view.Status.Registration
    $before = if ($registration.Host) { $registration.Host } else { '未能確認，請參考下列 Manifest' }
    $text = @(
        "原 Host：$before"
        "原 Manifest：$($registration.Manifest)"
        "新 Host：$($registration.ExpectedExe)"
        "新 Manifest：$($registration.ExpectedManifest)"
        '同一 Windows 帳號的其他 Downloader 安裝也會受到切換影響。請先關閉其他版本，並確認沒有下載、Tracker、排程執行或 CLI 匯出。'
    ) -join [Environment]::NewLine
    if (Show-DownloaderConfirmation $view.Dialog '安裝／重新註冊 Cookie Bridge' $text '確認註冊' 'primary' -LongMessage) {
        Start-CookieBridgeGuiWork 'Install'
    }
}

function Show-CookieBridgeManagement {
    if ($Script:CookieBridgeView) { return }
    $dialog = [Windows.Forms.Form]@{
        Text='Cookie Bridge 管理'; StartPosition='CenterParent'; Size=[Drawing.Size]::new(760,525)
        MinimumSize=[Drawing.Size]::new(690,475); Font=$form.Font; AutoScaleMode='Font'; ShowInTaskbar=$false
    }
    $layout = New-DownloaderTable 1 15
    $dialog.Controls.Add($layout)
    Add-DownloaderRow $layout (New-DownloaderLabel 'Cookie Bridge 管理' 'heading')
    $guide = New-DownloaderLabel '請在 Chrome 開啟 chrome://extensions，手動載入或重新載入本目錄的 Extension。連線檢查不會匯出 Cookie，也不驗證 YouTube 登入或 Premium。' 'muted'
    $guide.MaximumSize=[Drawing.Size]::new(640,0)
    Add-DownloaderRow $layout $guide
    $details = [Windows.Forms.TextBox]@{
        Dock='Fill'; Multiline=$true; ReadOnly=$true; ScrollBars='Vertical'; AccessibleName='Cookie Bridge 狀態'
    }
    Add-DownloaderRow $layout $details 100
    $message = New-DownloaderLabel '' 'muted'
    $message.MaximumSize=[Drawing.Size]::new(640,0)
    Add-DownloaderRow $layout $message
    $install=New-DownloaderButton '安裝／重新註冊' 'primary'
    $diagnose=New-DownloaderButton 'Bridge 連線檢查'
    $refresh=New-DownloaderButton '重新整理'
    Add-DownloaderRow $layout (New-DownloaderActions @($install,$diagnose,$refresh))
    $checkDrain=New-DownloaderButton '檢查安全收尾'
    $recover=New-DownloaderButton '安全復原'
    $checkDrain.Add_Click({ Start-CookieBridgeGuiWork 'InspectDrain' })
    $recover.Add_Click({
        if ($Script:CookieBridgeView.Ticket -and !$Script:CookieBridgeView.Work) {
            Start-CookieBridgeGuiWork 'RecoverDrain'
        }
    })
    $folder=New-DownloaderButton '開啟 Extension 資料夾'
    $close=New-DownloaderButton '關閉'
    Add-DownloaderRow $layout (New-DownloaderActions @($checkDrain,$recover,$folder,$close))
    $dialog.CancelButton = $close
    $timer = [Windows.Forms.Timer]@{Interval=120}
    $Script:CookieBridgeView = @{
        Dialog=$dialog; Timer=$timer; Work=$null; Closing=$false; Status=$null
        Connection='Unconfirmed'; MessageText=''; Details=$details
        Message=$message; CheckDrain=$checkDrain; Recover=$recover; Ticket=$null; Refresh=$refresh; Install=$install; Diagnose=$diagnose
    }
    $timer.Add_Tick({ Receive-CookieBridgeGuiWork })
    $dialog.Add_Shown({ Start-CookieBridgeGuiWork 'Refresh' })
    $dialog.Add_FormClosing({
        param($sender,$event)
        if ($Script:CookieBridgeView.Work) {
            $event.Cancel=$true
            $Script:CookieBridgeView.Closing=$true
            $Script:CookieBridgeView.MessageText='正在等待背景作業收尾…'
            Update-CookieBridgeView
        }
    })
    $install.Add_Click({ Confirm-CookieBridgeRegistration })
    $diagnose.Add_Click({ Start-CookieBridgeGuiWork 'Diagnose' })
    $refresh.Add_Click({ Start-CookieBridgeGuiWork 'Refresh' })
    $close.Add_Click({ $Script:CookieBridgeView.Dialog.Close() })
    $folder.Add_Click({
        $path = Join-Path $AppRoot 'tools\cookie-bridge\extension'
        if ([IO.Directory]::Exists($path)) { Start-Process -FilePath $path }
        else {
            $Script:CookieBridgeView.MessageText='找不到 Extension 資料夾。'
            Update-CookieBridgeView
        }
    })
    Set-DownloaderWindowTheme $dialog
    Update-CookieBridgeView
    try { [void]$dialog.ShowDialog($form) }
    finally { $timer.Dispose(); $dialog.Dispose(); $Script:CookieBridgeView=$null }
}
