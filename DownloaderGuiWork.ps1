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

function Get-GuiDownloadInput([string]$Text, [bool]$WholePlaylist) {
    $urls = [Collections.Generic.List[string]]::new()
    $invalid = [Collections.Generic.List[int]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $duplicates = 0
    $lines = $Text -split '\r\n|\n|\r'
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i].Trim()
        if (-not $line) { continue }
        try {
            if ($WholePlaylist) {
                $uri = $null
                if (-not [uri]::TryCreate($line,[UriKind]::Absolute,[ref]$uri) -or
                    $uri.Scheme -notin @('http','https') -or -not $uri.IsDefaultPort -or $uri.UserInfo -or
                    $uri.Host -notin @('youtube.com','www.youtube.com','m.youtube.com','music.youtube.com','youtu.be')) {
                    throw '請輸入 YouTube 網址。'
                }
                if ($uri.Query -notmatch '(?:\?|&)list=[A-Za-z0-9_-]+(?:&|$)') {
                    [void](Resolve-SingleDownloadUrl $line)
                }
                # Count exact repeats for display, but keep every line for the single-input guard.
                if (-not $seen.Add($line)) { $duplicates++ }
                $urls.Add($line)
            } else {
                $canonical = Resolve-SingleDownloadUrl $line
                if ($seen.Add($canonical)) { $urls.Add($canonical) } else { $duplicates++ }
            }
        } catch { $invalid.Add($i + 1) }
    }
    $problem = if ($invalid.Count) {
        $numbers = @($invalid | Select-Object -First 8) -join '、'
        if ($invalid.Count -gt 8) { $numbers += ' 等' }
        if ($WholePlaylist) { "第 ${numbers} 行無效，請輸入 YouTube 影片或播放清單網址。" }
        else { "第 ${numbers} 行缺少有效影片 ID。純播放清單請選擇「整份播放清單」。" }
    } elseif ($WholePlaylist -and $urls.Count -gt 1) { '整份播放清單模式一次只接受一個網址。' }
    elseif (-not $urls.Count) { '請貼上影片或播放清單網址。' }
    [pscustomobject]@{ Urls=$urls.ToArray(); ValidCount=$seen.Count; DuplicateCount=$duplicates; InvalidCount=$invalid.Count; Problem=$problem }
}

function Update-GuiDownloadInput {
    if (-not $urlInputSummary) { return }
    $inputState = Get-GuiDownloadInput $urlBox.Text $playlistCheck.Checked
    $urlInputSummary.Text = "有效 $($inputState.ValidCount)　重複 $($inputState.DuplicateCount)　無效 $($inputState.InvalidCount)"
    $urlInputProblem.Text = [string]$inputState.Problem
    $urlInputProblem.Visible = [bool]($urlBox.Text.Trim() -and $inputState.Problem)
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
        $wholePlaylist = [bool]$playlistCheck.Checked
        $inputState = Get-GuiDownloadInput $urlBox.Text $wholePlaylist
        if ($inputState.Problem) { throw $inputState.Problem }
        $destination = $folderBox.Text.Trim()
        if ($destination) { $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($destination) }
        Start-GuiDownloadWork @{
            Url=$inputState.Urls[0]; Urls=$inputState.Urls; Playlist=$wholePlaylist; Destination=$destination
            Format=$formatBox.SelectedItem.ToString().ToLowerInvariant()
            QualityMode=$qualityModeBox.SelectedItem.ToString(); Quality=$qualityBox.SelectedItem.ToString()
            Authentication=(Get-SelectedAuthenticationContext)
        }
    } catch {
        Write-Log $_.Exception.Message
        Update-DownloadGuiStatus $null '無法開始下載'
    }
}

function Request-GuiDownloadStop {
    $model = $Script:GuiDownloadCoordinator
    if (-not $model.Work) { return }
    $model.Work.Stop.Set()
    $Script:DownloadState = 'Stopping'
    Update-DownloadGuiStatus $model.Statistics
}

function Send-GuiDownloadCommand([string]$Command) {
    $model = $Script:GuiDownloadCoordinator
    if (-not $model.Work) { return }
    if ($model.Statistics.IsVideoBatch) { $Command += ":$($model.Statistics.Items.Count)" }
    $model.Work.Commands.Enqueue($Command)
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
        elseif ($event.Kind -eq 'Phase') {
            if ($work.Stop.IsSet) { continue }
            $work.Phase = $event.Label
            $work.PhaseClock = [Diagnostics.Stopwatch]::StartNew()
            if ($Script:DownloadState -eq 'Paused') { $work.PhaseClock.Stop() }
        }
        elseif ($event.Kind -eq 'Status') {
            $model.Statistics = $event.Statistics
            if ($event.Result) {
                # A mixed Tracker batch must retain any failed item result.
                if ($model.Result -ne 'failed' -or $event.Result -eq 'cancelled') { $model.Result = $event.Result }
            } elseif (-not $work.Stop.IsSet) {
                if ($work.PhaseClock -and $event.State -ne $Script:DownloadState) {
                    if ($event.State -eq 'Paused') { $work.PhaseClock.Stop() }
                    elseif ($Script:DownloadState -eq 'Paused') { $work.PhaseClock.Start() }
                }
                $Script:DownloadState = $event.State
            }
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
    $message = if ($stopped -or $model.Result -eq 'cancelled') { '使用者已取消' }
        elseif ($model.Statistics.Unknown.Count) { '部分結果無法確認' }
        elseif ($model.Result -eq 'failed' -and $model.Statistics.Success.Count) { '部分下載失敗' }
        elseif ($model.Result -eq 'failed') { '下載有錯誤' }
        elseif ($model.Result -eq 'completed' -and $model.Statistics.WarningSeen -and $model.Statistics.Success.Count) { '下載完成，過程中有警告。' }
        elseif ($model.Result -eq 'completed') { '下載已完成' }
        else { '無可下載項目' }
    Update-DownloadGuiStatus $model.Statistics $message
    if ($model.Closing) { $form.Close(); return }
    if ($work.Request.TrackerPaths) { Refresh-TrackedPlaylistGrid }
    Update-GuiDownloadAdmission
}
