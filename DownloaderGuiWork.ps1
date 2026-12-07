# Only the UI runspace owns controls. A job's worker owns the download pipeline,
# processes and leases until it publishes its final result and exits.
function Resolve-SingleDownloadUrl([string]$Text) {
    $uri = $null
    $videoId = ''
    if ([uri]::TryCreate($Text, [UriKind]::Absolute, [ref]$uri) -and
        $uri.Scheme -in @('http','https') -and $uri.IsDefaultPort -and -not $uri.UserInfo) {
        if ($uri.Host -eq 'youtu.be' -and $uri.AbsolutePath -cmatch '^/([A-Za-z0-9_-]{11})/?$') {
            $videoId = $Matches[1]
        } elseif ($uri.Host -in @('youtube.com','www.youtube.com','m.youtube.com','music.youtube.com')) {
            if ($uri.AbsolutePath -eq '/watch') {
                $ids = [regex]::Matches($uri.Query, '(?:\?|&)v=([^&]*)')
                if ($ids.Count -eq 1 -and $ids[0].Groups[1].Value -cmatch '^[A-Za-z0-9_-]{11}$') {
                    $videoId = $ids[0].Groups[1].Value
                }
            } elseif ($uri.AbsolutePath -cmatch '^/(?:shorts|live|embed)/([A-Za-z0-9_-]{11})/?$') {
                $videoId = $Matches[1]
            }
        }
    }
    if (-not $videoId) {
        throw '單支模式需要包含明確影片 ID 的 YouTube 影片網址。純播放清單請勾選「下載整份播放清單」。'
    }
    return "https://www.youtube.com/watch?v=$videoId"
}

function Update-GuiDownloadAdmission {
    $busy = $null -ne $Script:GuiDownloadCoordinator.Work
    foreach ($control in @($probeButton,$trackAddButton,$maintenanceImport,$maintenanceExport,
        $taskApplyButton,$taskRemoveButton,$taskRunNowButton,$taskRefreshButton,$updateButton,$cookieBridgeManage)) {
        $control.Enabled = -not $busy
    }
    $startButton.Enabled = -not $busy -and -not (Test-MusicRenamerGuiBusy $Script:RenamerGuiSession)
    $trackCheckButton.Enabled = $startButton.Enabled
    Update-TrackerSelectionDetails
    Update-MusicRenamerGuiControls
    Update-YtDlpVersionView
}

function Start-GuiDownloadWork([hashtable]$Request) {
    if ($Script:GuiDownloadCoordinator.Work -or $Script:GuiDownloadCoordinator.Closing -or $Script:GuiDownloadCoordinator.Auxiliary -or
        (Test-MusicRenamerGuiBusy $Script:RenamerGuiSession) -or
        ($Script:YtDlpVersionGui.Work -and $Script:YtDlpVersionGui.Work.Kind -in @('Apply','Rollback'))) {
        Write-Log '其他作業進行中，請等候作業結束。'
        return
    }
    $engine = [PowerShell]::Create()
    try {
        $channel = @{
            Request=$Request
            Events=[Collections.Concurrent.ConcurrentQueue[object]]::new()
            Commands=[Collections.Concurrent.ConcurrentQueue[string]]::new()
            Stop=[Threading.ManualResetEventSlim]::new($false)
        }
        $work = @{
            Request=$Request; Events=$channel.Events; Commands=$channel.Commands; Stop=$channel.Stop; Engine=$engine
        }
        [void]$engine.AddCommand((Join-Path $AppRoot 'YoutubeAudioDownloader.ps1')).AddParameter('GuiDownloadWorker',$channel)
        $Script:GuiDownloadCoordinator.Work = $work
        $Script:GuiDownloadCoordinator.Statistics = $null
        $Script:GuiDownloadCoordinator.Result = ''
        $Script:GuiLogChannel = if ($Request.TrackerPaths) {'Tracker'} else {'Download'}
        $Script:TrackerBatchActive = [bool]$Request.TrackerPaths
        $Script:DownloadState = 'PreparingDependencies'
        Update-GuiDownloadAdmission
        Update-DownloadGuiStatus
        $work.Handle = $engine.BeginInvoke()
        $downloadTimer.Start()
    } catch {
        $engine.Dispose()
        if ($work) { $work.Stop.Dispose() }
        $Script:GuiDownloadCoordinator.Work = $null
        $Script:TrackerBatchActive = $false
        $Script:DownloadState = 'Idle'
        Update-GuiDownloadAdmission
        Update-DownloadGuiStatus $null '無法啟動下載工作'
        Write-Log "無法啟動下載工作：$($_.Exception.Message)"
    }
}

function Start-SelectedGuiDownload {
    try {
        $url = $urlBox.Text.Trim()
        if (-not $url) { throw '請貼上影片或播放清單網址。' }
        $wholePlaylist = [bool]$playlistCheck.Checked
        if (-not $wholePlaylist) { $url = Resolve-SingleDownloadUrl $url }
        $destination = $folderBox.Text.Trim()
        if ($destination) { $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($destination) }
        Start-GuiDownloadWork @{
            Url=$url; Playlist=$wholePlaylist; Destination=$destination
            Format=$formatBox.SelectedItem.ToString().ToLowerInvariant()
            QualityMode=$qualityModeBox.SelectedItem.ToString(); Quality=$qualityBox.SelectedItem.ToString()
            Authentication=(Get-SelectedAuthenticationContext)
        }
    } catch {
        Write-Log $_.Exception.Message
        Update-DownloadGuiStatus $null $_.Exception.Message
    }
}

function Request-GuiDownloadStop {
    $model = $Script:GuiDownloadCoordinator
    if (-not $model.Work) { return }
    $model.Work.Stop.Set()
    $Script:DownloadState = 'Stopping'
    Update-DownloadGuiStatus $model.Statistics
}

function Receive-GuiDownloadWork {
    $model = $Script:GuiDownloadCoordinator
    $work = $model.Work
    if (-not $work) { return }
    $batch = [Text.StringBuilder]::new()
    $budget = [Diagnostics.Stopwatch]::StartNew()
    $event = $null
    for ($i=0; $i -lt 512 -and $budget.ElapsedMilliseconds -lt 20 -and $work.Events.TryDequeue([ref]$event); $i++) {
        if ($event.Kind -eq 'Log') { [void]$batch.AppendLine($event.Text) }
        elseif ($event.Kind -eq 'Status') {
            $model.Statistics = $event.Statistics
            if ($event.Result) {
                # A mixed Tracker batch must retain any failed item result.
                if ($model.Result -ne 'failed' -or $event.Result -eq 'cancelled') { $model.Result = $event.Result }
            } elseif (-not $work.Stop.IsSet) { $Script:DownloadState = $event.State }
        }
    }
    if ($batch.Length) {
        $target = if ($work.Request.TrackerPaths) { $trackerLog } else { $log }
        $target.AppendText($batch.ToString())
        if ($target.Visible) { $target.SelectionStart = $target.TextLength; $target.ScrollToCaret() }
    }
    if (-not $work.Handle.IsCompleted -or -not $work.Events.IsEmpty) {
        Update-DownloadGuiStatus $model.Statistics
        return
    }

    $downloadTimer.Stop()
    try { [void]$work.Engine.EndInvoke($work.Handle) }
    catch { $model.Result = 'failed'; Write-Log "下載工作失敗：$($_.Exception.Message)" }
    finally {
        $work.Engine.Dispose()
        $stopped = $work.Stop.IsSet
        $work.Stop.Dispose()
        $model.Work = $null
        $Script:TrackerBatchActive = $false
        $Script:DownloadState = 'Idle'
    }
    $message = if ($stopped -or $model.Result -eq 'cancelled') { '下載工作已結束' }
        elseif ($model.Result -eq 'failed') { '下載工作有錯誤，請查看執行紀錄' }
        elseif ($model.Result -eq 'completed') { '下載工作已完成' }
        else { '沒有可執行的下載項目，請查看執行紀錄' }
    Update-DownloadGuiStatus $model.Statistics $message
    if ($model.Closing) { $form.Close(); return }
    if ($work.Request.TrackerPaths) { Refresh-TrackedPlaylistGrid }
    Update-GuiDownloadAdmission
}
