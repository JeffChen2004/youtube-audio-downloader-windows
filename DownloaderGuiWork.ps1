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
        throw '單支模式需要包含明確影片 ID 的 YouTube 影片網址。純播放清單請選擇「播放清單」。'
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
                if (!(Get-PlaylistLocation $line -AllowVideo)) { throw '無法辨識播放清單。' }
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
        else { "第 ${numbers} 行缺少有效影片 ID。純播放清單請選擇「播放清單」。" }
    } elseif ($WholePlaylist -and $urls.Count -gt 1) { '播放清單模式一次只接受一個網址。' }
    elseif (-not $urls.Count) { '請貼上影片或播放清單網址。' }
    [pscustomobject]@{ Urls=$urls.ToArray(); ValidCount=$seen.Count; DuplicateCount=$duplicates; InvalidCount=$invalid.Count; Problem=$problem }
}

function Get-PlaylistLocation([string]$Text, [switch]$AllowVideo) {
    $uri=$null
    if (!$Text -or $Text -match '[\r\n\\]' -or ![uri]::TryCreate($Text.Trim(),[UriKind]::Absolute,[ref]$uri) -or
        $uri.Scheme -notin 'http','https' -or !$uri.IsDefaultPort -or $uri.UserInfo) { return }
    $playlistPage=$uri.Host -in 'youtube.com','www.youtube.com','m.youtube.com','music.youtube.com' -and
        $uri.AbsolutePath -ceq '/playlist'
    if (!$playlistPage) { try { [void](Resolve-SingleDownloadUrl $Text) } catch { return } }
    $query = [Collections.Specialized.NameValueCollection]::new([StringComparer]::Ordinal)
    foreach ($part in ($uri.Query -replace '^\?', '').Split('&')) {
        $pair = $part -split '=',2
        $query.Add([Net.WebUtility]::UrlDecode($pair[0]),[Net.WebUtility]::UrlDecode([string]$pair[1]))
    }
    $list = $query['list']
    if ($null -eq $list -and $AllowVideo -and !$playlistPage) { return [pscustomobject]@{Id=$null;Index=0} }
    if ($list -cnotmatch '^[a-zA-Z0-9_-]+\z') { return }
    $index = 0
    if ($query['index'] -notmatch '^[0-9]+\z' -or ![int]::TryParse($query['index'],[ref]$index)) { $index=0 }
    $mix=$list.StartsWith('RD',[StringComparison]::Ordinal)
    if ($mix) { $index=0 }
    [pscustomobject]@{Id=$list; Index=$index; Dynamic=$mix}
}

function Get-PlaylistRange([string]$First,[string]$Last) {
    $start=0; $end=0
    if ($First.Trim() -notmatch '^[0-9]+$' -or ![int]::TryParse($First.Trim(),[ref]$start) -or !$start) {
        throw '起始項目請填入 1 至 2147483647 的整數。'
    }
    if ($Last.Trim()) {
        if ($Last.Trim() -notmatch '^[0-9]+$' -or ![int]::TryParse($Last.Trim(),[ref]$end) -or !$end) {
            throw '結束項目請填正整數，或留空至最後一項。'
        }
        if ($end -lt $start) { throw '結束項目不得小於起始項目。' }
    }
    $spec = "$start" + ':' + $(if ($end) { "$end" } else { '' })
    $hint = if ($end) { "將下載第 $start 至 $end 項，最多 $($end-$start+1) 項。" }
            else { "將下載第 $start 項至最後一項（結束留空）。" }
    @{Start=$start;End=$end;Spec=$spec;Hint=$hint}
}

function Update-GuiDownloadInput {
    if (-not $urlInputSummary) { return }
    $inputState = Get-GuiDownloadInput $urlBox.Text $playlistCheck.Checked
    $location=Get-PlaylistLocation $urlBox.Text.Trim()
    # Never switch an invalid/incomplete selection to an unrestricted download.
    if ($Script:RangeListId -and $location.Id -and !$location.Dynamic -and $Script:RangeListId -cne $location.Id) {
        $Script:RangeListId=$null
        $allEntries.Checked=$true
        $rangeStart.Text='1'
        $rangeEnd.Clear()
    }
    if ($location.Id -and !$location.Dynamic) { $Script:RangeListId=$location.Id }
    $scopeRow.Visible=$playlistCheck.Checked
    $indexRow.Visible=[bool]($playlistCheck.Checked -and $location.Index)
    $indexHint.Text=if ($location.Index) { "偵測到網址指定第 $($location.Index) 項" } else { '' }
    $specified=$playlistCheck.Checked -and $chooseEntries.Checked
    $rangeRow.Visible=$specified
    $rangeHint.Visible=$specified
    if ($specified) {
        try {
            if (!$location) { throw '指定範圍需要含有效 list 的播放清單網址。' }
            if ($location.Dynamic) { throw '動態 Mix 沒有穩定序號，不支援指定範圍。' }
            $rangeHint.Text=(Get-PlaylistRange $rangeStart.Text $rangeEnd.Text).Hint
        }
        catch { $rangeHint.Text=$_.Exception.Message }
    }
    $urlInputSummary.Text = "有效 $($inputState.ValidCount)　重複 $($inputState.DuplicateCount)　無效 $($inputState.InvalidCount)"
    $urlInputProblem.Text = [string]$inputState.Problem
    $urlInputProblem.Visible = [bool]($urlBox.Text.Trim() -and $inputState.Problem)
}

function Update-GuiDownloadAdmission {
    $busy = $null -ne $Script:GuiDownloadCoordinator.Work
    foreach ($control in @($scopeRow,$rangeRow,$indexRow,$playlistCheck,$videoScope,$urlBox,$probeButton,$trackAddButton,$maintenanceImport,$maintenanceExport,
        $taskApplyButton,$taskRemoveButton,$taskRunNowButton,$taskRefreshButton,$updateButton,$cookieBridgeManage)) {
        $control.Enabled = -not $busy
    }
    $startButton.Enabled = -not $busy -and -not (Test-MusicRenamerGuiBusy $Script:RenamerGuiSession)
    if ($pendingButton) { $pendingButton.Enabled=$startButton.Enabled }
    $trackCheckButton.Enabled = $startButton.Enabled
    Update-TrackerSelectionDetails
    Update-MusicRenamerGuiControls
    Update-YtDlpVersionView
}

# A kernel handle expresses temporary interest, never permission to export.
function Open-BridgeNotification([string]$Root) {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        try { $key = $identity.User.Value + '|' + [IO.Path]::GetFullPath($Root).TrimEnd('\','/').ToUpperInvariant() }
        finally { $identity.Dispose() }
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key))).Replace('-','') }
        finally { $sha.Dispose() }
        $prefix = "Local\YAD.Bridge.1.$hash."
        $handle = [Threading.EventWaitHandle]::new($false,'ManualReset',$prefix+'demand')
        return @{Handle=$handle; Wake=$prefix+'wake'}
    } catch { return $null }
}

function Close-BridgeNotification($Lease) {
    if (!$Lease) { return }
    $Lease.Handle.Dispose()
    try {
        $wake = [Threading.EventWaitHandle]::OpenExisting($Lease.Wake)
        try { [void]$wake.Set() } finally { $wake.Dispose() }
    } catch { } # A missing listener simply leaves Alarm as the fallback.
}


function Stop-BridgeWarmup {
    if ($Script:BridgeWarmupTimer) {
        $Script:BridgeWarmupTimer.Stop()
        $Script:BridgeWarmupTimer.Dispose()
        $Script:BridgeWarmupTimer = $null
    }
    Close-BridgeNotification $Script:BridgeWarmup
    $Script:BridgeWarmup = $null
}

function Start-BridgeWarmup {
    Stop-BridgeWarmup
    if ($authModeBox.SelectedItem -ne 'Chrome Cookie Bridge' -or $Script:GuiDownloadCoordinator.Work) { return }
    $Script:BridgeWarmup = Open-BridgeNotification $AppRoot
    if (!$Script:BridgeWarmup) { return }
    $Script:BridgeWarmupTimer = [Windows.Forms.Timer]::new()
    $Script:BridgeWarmupTimer.Interval = 90000
    $Script:BridgeWarmupTimer.Add_Tick({ Stop-BridgeWarmup })
    $Script:BridgeWarmupTimer.Start()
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
        if ($Request.Playlist -and !$Request.ManualSelection -and !$Request.TrackerPaths) {
            $Request.OriginalSettings=$Request.Clone()
            if (!$Request.Destination) { $Request.OriginalSettings.Destination=$OutputRoot }
        }
        $channel = @{
            Request=$Request
            Events=[Collections.Concurrent.ConcurrentQueue[object]]::new()
            Commands=[Collections.Concurrent.ConcurrentQueue[string]]::new()
            Stop=[Threading.ManualResetEventSlim]::new($false)
            ExportControl=[hashtable]::Synchronized(@{})
        }
        $work = @{
            Request=$Request; Events=$channel.Events; Commands=$channel.Commands; Stop=$channel.Stop; Engine=$engine; ExportControl=$channel.ExportControl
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
        # The UI hint owns no authentication data or worker resources.
        if (!$Request.TrackerPaths -and $Request.Authentication.Mode -eq 'CookieBridge') {
            $work.Notification = Open-BridgeNotification $AppRoot
        }
        Stop-BridgeWarmup
        $work.Handle = $engine.BeginInvoke()
        $downloadTimer.Start()
    } catch {
        $engine.Dispose()
        if ($work) { Close-BridgeNotification $work.Notification; $work.Stop.Dispose() }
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
        $range=$null
        $target=$inputState.Urls[0]
        $location=if ($wholePlaylist) { Get-PlaylistLocation $target }
        if ($wholePlaylist -and $chooseEntries.Checked) {
            $location=Get-PlaylistLocation $target
            if (!$location) { throw '指定範圍需要含有效 list 的播放清單網址。' }
            if ($location.Dynamic) { throw '動態 Mix 沒有穩定序號，不支援指定範圍。' }
            $range=Get-PlaylistRange $rangeStart.Text $rangeEnd.Text
            $target="https://www.youtube.com/playlist?list=$($location.Id)"
        }
        $destination = $folderBox.Text.Trim()
        if ($destination) { $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($destination) }
        Start-GuiDownloadWork @{
            ResumeId=$(if ($location.Id -and !$location.Dynamic) { $location.Id })
            Url=$target; Range=$range; Urls=$inputState.Urls; Playlist=$wholePlaylist; Destination=$destination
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
    $signal = $model.Work.ExportControl.Signal
    if ($signal) { try { [void]$signal.Set() } catch [ObjectDisposedException] {} }
    Close-BridgeNotification $model.Work.Notification
    $model.Work.Notification = $null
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
        Close-BridgeNotification $work.Notification
        $work.Stop.Dispose()
        $model.Work = $null
        $Script:TrackerBatchActive = $false
        $Script:DownloadState = 'Idle'
    }
    $message = if ($model.Statistics.StopCategory -eq 'Consecutive403') { '連續 403，已停止' }
        elseif ($model.Statistics.StopCategory -eq 'Provider') { '下載服務異常，已停止' }
        elseif ($model.Statistics.RecoveryAttempted -and !$stopped -and !$model.Statistics.RecoveryStarted) {
            if ($model.Statistics.RecoveryValidated) { '認證成功，未接續下載' }
            else { '重新認證未通過' }
        }
        elseif ($model.Statistics.RecoveryStarted -and $model.Statistics.StopCategory -eq 'AuthenticationExpired') { '認證再次失效，已停止' }
        elseif ($model.Statistics.RecoveryStarted -and $model.Result -eq 'completed') { '已接續並完成下載' }
        elseif ($model.Statistics.StopCategory -eq 'UnsafeResume') { '無法安全繼續，請查看紀錄' }
        elseif ($model.Statistics.StopCategory) { '認證失敗，已停止' }
        elseif ($stopped -or $model.Result -eq 'cancelled') { '使用者已取消' }
        elseif ($model.Statistics.PartialCompleted) { '已接續，部分項目需確認' }
        elseif ($model.Statistics.Unknown.Count) { '部分結果無法確認' }
        elseif ($model.Result -eq 'failed' -and $model.Statistics.Success.Count) { '部分下載失敗' }
        elseif ($model.Result -eq 'failed') { '下載有錯誤' }
        elseif ($model.Result -eq 'completed' -and !$model.Statistics.Items.Count -and $model.Statistics.RangeProgress) { '範圍內沒有項目' }
        elseif ($model.Result -eq 'completed' -and $model.Statistics.WarningSeen -and $model.Statistics.Success.Count) { '下載完成，過程中有警告。' }
        elseif ($model.Result -eq 'completed') { '下載已完成' }
        else { '無可下載項目' }
    Update-DownloadGuiStatus $model.Statistics $message
    if ($model.Closing) { $form.Close(); return }
    if ($work.Request.Playlist -and !$work.Request.TrackerPaths -and $pendingButton) { Complete-PlaylistReview $work.Request }
    if ($work.Request.TrackerPaths) { Refresh-TrackedPlaylistGrid }
    Update-GuiDownloadAdmission
}

$Script:PendingPlaylists=[Collections.Generic.List[object]]::new()

function Complete-PlaylistReview($Request) {
    if ($Request.ManualSelection) {
        foreach($pos in $Request.Resolved) {
            foreach($entry in $Request.ManualSelection) {
                if ($entry.Position -eq $pos) { [void]$Request.Batch.Rows.Remove($entry) }
            }
        }
        if (!$Request.Batch.Rows.Count) { [void]$Script:PendingPlaylists.Remove($Request.Batch) }
        Write-Log "本次補下載已確認 $($Request.Resolved.Count) 項，原工作仍待處理 $($Request.Batch.Rows.Count) 項。"
    } elseif ($Request.PendingRows.Count) {
        $Script:PendingPlaylists.Add(@{Rows=$Request.PendingRows;Settings=$Request.OriginalSettings
            Map=$Request.OriginalMap;Time=(Get-Date -Format 'HH:mm:ss')})
    }
    $pendingButton.Visible=$Script:PendingPlaylists.Count -gt 0
}

function Show-PendingPlaylist {
    if ($Script:GuiDownloadCoordinator.Work -or !$Script:PendingPlaylists.Count) { return }
    $dialog=[Windows.Forms.Form]@{Text='待處理項目';Font=$form.Font;StartPosition='CenterParent'
        Size=[Drawing.Size]::new(900,520);MinimumSize=[Drawing.Size]::new(710,380);ShowInTaskbar=$false;AutoScaleMode='Font'}
    $layout=New-DownloaderTable 1 15
    $dialog.Controls.Add($layout)
    $choices=for($i=0;$i -lt $Script:PendingPlaylists.Count;$i++){
        $batch=$Script:PendingPlaylists[$i]
        "工作 $($i+1)　$($batch.Time)　待處理 $($batch.Rows.Count) 項"
    }
    $jobs=New-DownloaderChoice @($choices) 310 ($Script:PendingPlaylists.Count-1)
    $all=New-DownloaderButton '全選'
    $none=New-DownloaderButton '取消全選'
    Add-DownloaderRow $layout (New-DownloaderActions @($jobs,$all,$none))
    $grid=[Windows.Forms.DataGridView]@{Dock='Fill';AllowUserToAddRows=$false;AllowUserToDeleteRows=$false
        RowHeadersVisible=$false;SelectionMode='FullRowSelect';MultiSelect=$false;AutoSizeColumnsMode='Fill'
        AutoSizeRowsMode='AllCells';ColumnHeadersHeightSizeMode='AutoSize';AccessibleName='待處理項目'}
    $grid.DefaultCellStyle.WrapMode='True'
    $grid.RowTemplate.MinimumHeight=32
    [void]$grid.Columns.Add([Windows.Forms.DataGridViewCheckBoxColumn]@{Name='Pick';HeaderText='選取';FillWeight=46})
    foreach ($col in @(@('Index','原序號',66),@('Song','歌曲名稱',185),@('State','狀態',82),@('Why','原因',225))) {
        [void]$grid.Columns.Add([Windows.Forms.DataGridViewTextBoxColumn]@{Name=$col[0];HeaderText=$col[1]
            FillWeight=$col[2];ReadOnly=$true;SortMode='NotSortable'})
    }
    Add-DownloaderRow $layout $grid 100
    $notice=New-DownloaderLabel '只保留至程式關閉。補下載會重新驗證，既有檔案不會覆寫。' 'muted'
    Add-DownloaderRow $layout $notice
    $retry=New-DownloaderButton '補下載選取項目' 'primary'
    $copy=New-DownloaderButton '複製待處理清單'
    $open=New-DownloaderButton '開啟輸出資料夾'
    $close=New-DownloaderButton '關閉'
    Add-DownloaderRow $layout (New-DownloaderActions @($retry,$copy,$open,$close))
    $dialog.CancelButton=$close
    $refresh={
        $grid.Rows.Clear()
        $grid.Tag=$Script:PendingPlaylists[$jobs.SelectedIndex]
        foreach ($entry in ($grid.Tag.Rows|Sort-Object { [int]$_.Position })) {
            $pos=if($entry.Position){[string]$entry.Position}else{'—'}
            $title=if($entry.Title){$entry.Title}else{'（未取得名稱）'}
            $n=$grid.Rows.Add([object[]]@($false,$pos,$title,$entry.State,$entry.Reason))
            $grid.Rows[$n].Tag=$entry
            $grid.Rows[$n].Cells[0].ReadOnly=!$entry.Eligible
        }
        $retry.Enabled=$false
    }
    $jobs.Add_SelectedIndexChanged($refresh)
    & $refresh
    $grid.Add_CurrentCellDirtyStateChanged({
        if ($grid.IsCurrentCellDirty) { [void]$grid.CommitEdit([Windows.Forms.DataGridViewDataErrorContexts]::Commit) }
    })
    $grid.Add_CellValueChanged({
        if ($grid.RowCount -eq 0) { return }
        $retry.Enabled=$false
        foreach($line in $grid.Rows){if($line.Tag.Eligible -and $line.Cells[0].Value){$retry.Enabled=$true;break}}
    })
    $all.Add_Click({foreach($line in $grid.Rows){$line.Cells[0].Value=[bool]$line.Tag.Eligible}})
    $none.Add_Click({foreach($line in $grid.Rows){$line.Cells[0].Value=$false}})
    $copy.Add_Click({
        $lines=foreach($line in $grid.Rows){ (1..4 | ForEach-Object { $line.Cells[$_].Value }) -join '　' }
        try { [Windows.Forms.Clipboard]::SetText(($lines -join [Environment]::NewLine)); $notice.Text='已複製本工作待處理清單。' }
        catch { $notice.Text='無法使用剪貼簿，請稍後再試。' }
    })
    $open.Add_Click({
        try {
            $dir=$grid.Tag.Settings.Destination
            if (![IO.Directory]::Exists($dir)) {throw 'missing'}
            Start-Process explorer.exe -ArgumentList ('"'+$dir+'"')
        } catch { $notice.Text='無法開啟原輸出資料夾。' }
    })
    $retry.Add_Click({
        $selected=@(foreach($line in $grid.Rows){if($line.Tag.Eligible -and $line.Cells[0].Value){$line.Tag}})
        if (!$selected.Count) { return }
        $job=$grid.Tag.Settings.Clone()
        $job.Batch=$grid.Tag
        $job.OriginalMap=$grid.Tag.Map
        $job.ManualSelection=$selected
        $dialog.Tag=$job
        $dialog.DialogResult='OK'
    })
    Set-DownloaderWindowTheme $dialog
    try {
        if ($dialog.ShowDialog($form) -eq 'OK' -and $dialog.Tag) { Start-GuiDownloadWork $dialog.Tag }
    } finally { $dialog.Dispose() }
}
if ($pendingButton) { $pendingButton.Add_Click({ Show-PendingPlaylist }) }
