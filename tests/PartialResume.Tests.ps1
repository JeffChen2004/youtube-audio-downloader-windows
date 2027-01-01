# Exercise the production worker, validation-v2 parser, decisions and accounting.
# Replace only dependencies, child processes and resource handles.
param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot -Parent
. "$repo\LogPrivacy.ps1"
$ast=[Management.Automation.Language.Parser]::ParseFile("$repo\YoutubeAudioDownloader.ps1",[ref]$null,[ref]$null)
foreach($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Check($value,$label){ if(!$value){throw "FAIL $label"}; "PASS $label" }
function Write-Log([string]$Message,[switch]$ProcessOutput){$logs.Add($Message)}
function Publish-DownloadWorkerStatus($State,$Statistics,$Result){
    if($State -eq 'Idle'){$trace.final=$Statistics;$trace.result=$Result}
}
function Ensure-Tools {}
function Enter-YtDlpUse {}
function Enter-CookieBridgeDownloadLease {}
function Close-DownloadJob {}
function Ensure-PoTokenProvider { $trace.provider++; @{BaseUrl='fixture';PluginRoot=$EvidenceRoot} }
function Test-PoTokenProviderPing { $true }
function Stop-PoTokenProvider {}
function Invoke-CookieBridgeExport {
    $trace.export++
    if($resumeJob.Attempt -and $case -eq 'timeout'){
        $resumeJob.Reason='ReauthenticationTimeout'
        return @{Success=$false;Error='fixture'}
    }
    @{Success=$true;CookiePath='fixture';CookieCount=1}
}
function Invoke-CapturedProcess($Exe,$Arguments,$YtDlpUsePath){
    if($Arguments[0] -ne 'validate' -or $Arguments -notcontains '--require-premium'){throw 'Unexpected probe'}
    $trace.validate++
    @{ExitCode=0;Stdout=@('cookie-bridge-validation-v2','Authentication validation successful','Premium validation successful');Stderr=@()}
}
$expiry='WARNING: [youtube] The provided YouTube account cookies are no longer valid. They have likely been rotated in the browser as a security measure. For tips on how to effectively export YouTube cookies, refer to  https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies .'
function Get-ResumeMap($Job,$Authentication){
    $trace.snapshot++
    ConvertTo-ResumeMap PLtest $origin $end $rows
}
function EmitItem($i,$done){
    $id=$map.Ids[$i-$origin]
    $seq=$i-$start+1
    $q.Enqueue("O[download] Downloading item $seq of $size")
    if(!$resumeJob.Attempt){
        $resumeJob.Boundary.View.Write(($i-$origin+1),[byte]1)
        $q.Enqueue("O__YAD_BOUNDARY__$i")
    }
    $j='{"id":"'+$id+'","playlist_index":'+$i+'}'
    if($n -ge 12 -and ($i -le 6 -or ($n -eq 13 -and $i -eq 140))){
        $q.Enqueue("EERROR: YAD destination already exists $j")
        return
    }
    $q.Enqueue('O__YAD_PREFERRED_FORMAT__'+$j.Replace('}',',"playlist_count":'+$total+',"n_entries":'+$size+',"format_id":"251"}'))
    if($done){
        $q.Enqueue('O__YAD_FINALIZED__'+$j)
        $q.Enqueue('O__YAD_ITEM_SUCCESS__'+$j)
    }
}
function Invoke-PreparedDownload {
    $trace.media++
    $s=$downloadStatistics
    $map=$resumeJob.Map
    if(!$resumeJob.Attempt){$resumeJob.Boundary=New-PlaylistBoundary $map.Ids.Count}
    $q=[Collections.Concurrent.ConcurrentQueue[string]]::new()
    $ctx=@{Statistics=$s;PreserveSource=$true;LoggedProcess=@{Lines=$q;TagDiagnostics=$true};Authentication=@{Mode='CookieBridge'}}
    $start=if($resumeJob.Attempt){$resumeJob.Next}else{$origin}
    $size=$last-$start+1
    if(!$resumeJob.Attempt){
        foreach($i in $origin..$cut){EmitItem $i ($i -lt $cut)}
        if($n -eq 3){EmitItem ($cut+1) $false}
        if($n -eq 11){
            $resumeJob.Boundary.View.Write(($cut-$origin+2),[byte]1)
            $q.Enqueue("O__YAD_BOUNDA")
        }
        if($n -eq 4){$q.Enqueue('EERROR: HTTP Error 403: Forbidden')}
        if($n -lt 12 -and $n -ne 5 -and $cut -lt $last){$q.Enqueue("O[download] Downloading item $($cut-$origin+2+[int]($n -eq 3)) of $size")}
        if($n -in 8,9){$q.Enqueue('O__YAD_FINALIZED__{"id":"'+$map.Ids[-1]+'","playlist_index":'+$cut+'}')}
        $q.Enqueue("E$expiry")
    }else{
        $resumeJob.Started=$true
        $trace.next=$start
        if($n -in 10,15){EmitItem $start $false;$q.Enqueue("E$expiry")}
        elseif($n -eq 14){EmitItem $start $true; $Script:GuiDownloadWorker.Stop.IsSet=$true}
        else{
            foreach($i in $start..$last){EmitItem $i ($n -ne 16 -or $i -ne 140)}
            $q.Enqueue('O__YAD_PLAYLIST_FINISHED__{"id":"PLtest","playlist_count":'+$total+'}')
        }
    }
    Drain-DownloadProcessOutput $ctx
    $resumeJob.Failed=(!$resumeJob.Attempt -or $n -in 10,15)
    Resolve-DownloadResults $s $Script:GuiDownloadWorker.Stop.IsSet $resumeJob.Failed
    $s.TreeExited=$s.Drained=$resumeJob.Released=$true
    $s.BoundaryVerified=Test-PlaylistBoundary $resumeJob.Boundary $s
    $resumeJob.Result=$s
    $script:DownloadState='Idle'
}
$Script:HeadlessMode=$true
$startButton=@{};$cancelButton=@{}
$ToolsRoot=$MetadataPluginRoot=$EvidenceRoot
$Script:GuiDownloadWorker=@{Stop=@{IsSet=$false};Events=[Collections.Concurrent.ConcurrentQueue[object]]::new()}
$errors=0
foreach($n in 1..16){
    $Script:GuiDownloadWorker.Stop.IsSet=$false
    $origin=1;$end=0;$total=$last=181;$cut=94
    if($n -ge 12){$cut=126}
    if($n -eq 2){$origin=106;$end=$last=123;$cut=110}
    if($n -in 8,9){$origin=93;$last=$end=$cut=94}
    $rows=@($origin..$last|ForEach-Object {$id=if($n -eq 6 -and $_ -eq 97){94}else{$_};"PLtest $total $_ fixture"+$id.ToString('0000')})
    $logs=[Collections.Generic.List[string]]::new()
    $trace=@{export=0;validate=0;snapshot=0;provider=0;media=0;next=0}
    $Script:DownloadState='Idle'
    $request=@{Playlist=$true;ResumeId='PLtest';Url='fixture';Authentication=@{Mode='CookieBridge'}
        QualityMode='保留來源最佳品質';Format='opus';Quality='0';Destination=$EvidenceRoot}
    if($end){$request.Range=@{Start=$origin;End=$end;Spec="$origin-$end";Hint='fixture'}}
    Invoke-RecoverablePlaylist $request
    $s=$trace.final
    if($n -ge 12){
        $reason=switch($n){12 {'ResumeCompleted'} 14 {'UserCancelled'} 15 {'RetryLimitReached'} default {'ResumeAttemptFailed'}}
        $outcome=switch($n){12 {'成功完成'} 14 {'已取消'} 15 {'再次發生認證失效，已用完本次自動接續機會'} default {'未完成，請查看停止原因'}}
        $summary=@($logs -match '自動接續結果') -join ''
        $pass=$trace.next -eq 126 -and $trace.export -eq 2 -and $trace.validate -eq 2 -and $trace.media -eq 2 -and
            $trace.result -eq $(if($n -eq 14){'cancelled'}else{'failed'}) -and
            $s.Failed.Count -eq (6+[int]($n -eq 13)) -and !(1..6|Where-Object {!$s.Failed.Contains("playlist:$_")}) -and
            $summary.Contains("重新認證結果：成功。自動接續結果：$outcome。") -and
            ($logs -match "ResumeSucceeded=$($n -eq 12) StopReason=$reason ") -and
            ($n -ne 12 -or ($s.Success.Count -eq 175 -and !$s.Unknown.Count -and !$s.Skipped.Count -and
                $summary.Contains('接續後成功：56 項') -and $logs -contains '未執行：0')) -and
            ($n -ne 16 -or $s.Unknown.Contains('playlist:140'))
        if(!$pass){$errors++}
        "C$n pass=$pass overall=$($trace.result) success=$($s.Success.Count) failed=$($s.Failed.Count) unknown=$($s.Unknown.Count) $summary"
        continue
    }
    $actual="$($trace.next)/$($s.Success.Count)/$($s.Unknown.Count)"
    $want=switch($n){2 {'111/17/1'} 3 {'96/179/2'} 4 {'0/93/1'} 5 {'94/181/0'} 8 {'0/1/1'} 9 {'0/1/1'} 10 {'95/93/2'} 11 {'0/93/1'} default {'95/180/1'}}
    $pass=$actual -eq $want -and $trace.export -eq 2 -and $trace.validate -eq 2 -and $trace.snapshot -eq 2 -and
        $trace.media -eq (1+[int]($trace.next -gt 0)) -and $trace.provider -eq $trace.media -and
        ($n -eq 5 -or $s.Unknown.Contains("playlist:$cut"))
    if(!$pass){$errors++}
    "C$n pass=$pass actual=$actual expected=$want calls=$($trace.export)/$($trace.media)"
}
if($errors){throw "$errors cases failed"}

# All cases below use the same typed statistics as the worker. Old plugins
# produce no boundary events and may still use the original full decision.
foreach($case in 'safe','lost','legacy','gap','extra','post','finalized','missing','fatal','skip','total','entries','outside','badtype','noncontiguous','first','open','clamped','last','pendingWrite','wrongId','permanent','progress'){
    $first=if($case -eq 'open'){106}elseif($case -eq 'clamped'){160}else{1}
    $stop=if($case -eq 'clamped'){200}else{0}
    $cut=if($case -eq 'open'){150}elseif($case -eq 'clamped'){170}elseif($case -eq 'first'){1}elseif($case -eq 'last'){175}else{4}
    $rows=@($first..175|ForEach-Object {"PLtest 175 $_ fixture"+$_.ToString('0000')})
    $map=ConvertTo-ResumeMap PLtest $first $stop $rows
    $s=New-DownloadStatistics
    $s.TreeExited=$s.Drained=$s.Settled=$s.TrustedExpiry=$true
    $s.JobFailureCategory='AuthenticationExpired'
    $s.ReportedTotal=175
    $s.ExpectedTotal=$map.Ids.Count
    $s.PositionKey="playlist:$($cut+1)"
    foreach($i in $first..$cut){
        $k="playlist:$i"
        $s.BoundaryPositions.Add($i)
        [void]$s.Items.Add($k)
        $s.VideoIds[$k]=$map.Ids[$i-$first]
        $s.SelectedByItem[$k]='774'
        if($i -eq $cut -or ($case -eq 'noncontiguous' -and $i -eq 2)){[void]$s.Unknown.Add($k)}
        elseif($case -eq 'permanent' -and $i -eq 2){[void]$s.Failed.Add($k)}
        else{[void]$s.Success.Add($k)}
    }
    switch($case){
        # lost simulates entry at the next position without a delivered stdout record.
        'legacy' {$s.BoundaryPositions.Clear()}
        'gap' {$s.BoundaryPositions[1]=4}
        'extra' {$s.BoundaryPositions.Add(5)}
        'post' {$s.PostprocessError=$true}
        'finalized' {[void]$s.Finalized.Add($k)}
        'missing' {$s.SelectedByItem.Clear()}
        'fatal' {$s.FatalConflict=$true}
        'skip' {[void]$s.Success.Remove('playlist:1');[void]$s.Skipped.Add('playlist:1')}
        'total' {$s.ReportedTotal++}
        'entries' {$s.ExpectedTotal--}
        'outside' {[void]$s.Items.Add('playlist:176')}
        'badtype' {$s.Drained='true'}
        'pendingWrite' {$s.BoundaryInvalid=$true}
        'wrongId' {$s.VideoIds[$k]='fixture9999'}
        'progress' {$s.PositionKey='playlist:6'}
    }
    $boundary=New-PlaylistBoundary $map.Ids.Count
    try {
        foreach($i in $first..$cut){$boundary.View.Write(($i-$first+1),[byte]1)}
        if($case -eq "lost"){$boundary.View.Write(($cut-$first+2),[byte]1)}
        $s.BoundaryVerified=Test-PlaylistBoundary $boundary $s
        if($case -eq "lost" -and $s.BoundaryVerified){throw "unreported entry"}
    } finally {
        $boundary.View.Dispose()
        $boundary.Memory.Dispose()
    }
    $decision=Get-PlaylistDispatch $map $s
    $allow=$case -in 'safe','first','open','clamped','permanent'
    Check (!$decision.Allowed -eq !$allow -and (!$allow -or
        ($decision.Mode -eq 'PartialResume' -and $decision.ResumePosition -eq ($cut+1) -and
        $decision.IsolatedCount -eq 1))) "boundary $case"
}
