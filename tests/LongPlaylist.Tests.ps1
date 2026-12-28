# Synthetic events only. Exercise production queue, accounting and summaries without running startup.
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot -Parent
. "$repo\LogPrivacy.ps1"
$ast=[Management.Automation.Language.Parser]::ParseFile("$repo\YoutubeAudioDownloader.ps1",[ref]$null,[ref]$null)
foreach($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){
    . ([scriptblock]::Create($fn.Extent.Text))
}
$script:reds=0
$expired='WARNING: [youtube] The provided YouTube account cookies are no longer valid. PRIVATE_FIXTURE'
$http='ERROR: unable to download video data: HTTP Error 403: Forbidden'
function New-Case {
    $script:s=New-DownloadStatistics
    $script:q=[Collections.Concurrent.ConcurrentQueue[string]]::new()
    $script:ctx=@{PreserveSource=$false;Statistics=$s;LoggedProcess=@{Lines=$q};Authentication=@{Mode='CookieFile'};PlaylistRequested=$true}
    $script:GuiDownloadWorker=@{Events=[Collections.Concurrent.ConcurrentQueue[object]]::new()}
}
function Add-ItemEvent($i,$kind='success',$id="v$i"){
    $q.Enqueue("[download] Downloading item $i of 175")
    $identity='{"id":"'+$id+'","playlist_index":'+$i+'}'
    $format=if($i -eq 105){251}else{774}
    $q.Enqueue('__YAD_ITEM_START__'+$identity.Replace('}',',"playlist_count":175,"format_id":"'+$format+'"}'))
    if($kind -eq 'success'){
        $q.Enqueue('__YAD_FINALIZED__'+$identity)
        $q.Enqueue('__YAD_ITEM_SUCCESS__'+$identity)
    } elseif($kind -eq 'failed'){ $q.Enqueue("ERROR: [youtube] $($id): unavailable") }
    elseif($kind -eq '403'){ $q.Enqueue("ERROR: [youtube] $($id): HTTP Error 403: Forbidden") }
}
function Finish-Case($label,$expected,[bool]$stop=$false,[bool]$bad=$false){
    Drain-DownloadProcessOutput $ctx
    Write-DownloadSummary $s $stop $bad $true
    Resolve-DownloadResults $s $stop $bad
    $status=(Get-DownloadJobProjection $s $stop $bad).status
    $actual="$($s.Success.Count)/$($s.Failed.Count)/$($s.Skipped.Count)/$($s.Cancelled.Count)/$($s.Unknown.Count)/$status"
    $counts=Get-DownloadFormatCounts $s
    if(($counts.Values|Measure-Object -Sum).Sum -ne $s.Success.Count){throw 'format total'}
    foreach($key in $s.Items){
        if(@('Success','Failed','Skipped','Cancelled','Unknown'|Where-Object {$s.$_.Contains($key)}).Count -ne 1){throw 'partition'}
    }
    $script:messages=$GuiDownloadWorker.Events.ToArray().Text -join '|'
    if($messages -match 'PRIVATE_FIXTURE'){throw 'privacy'}
    if($actual -ne $expected){$script:reds++; "RED $label $actual expected $expected"}else{"PASS $label $actual"}
}
function Confirm-Case($ok,$label){if($ok){"PASS $label"}else{$script:reds++;"RED $label"}}
New-Case
1..105|ForEach-Object {Add-ItemEvent $_}
1..4|ForEach-Object {$q.Enqueue($expired)}
Finish-Case A '105/0/0/0/0/failed'
Confirm-Case ($s.JobFailureCategory -eq 'AuthenticationExpired' -and $messages -match '工作級警告' -and $messages -match '重複 3 次') 'J expired warning dedup'
New-Case
1..105|ForEach-Object {Add-ItemEvent $_}
106..123|ForEach-Object {Add-ItemEvent $_ failed; $q.Enqueue($http)}
Add-ItemEvent 124 active
Finish-Case B '105/18/0/1/0/cancelled' $true $true
Confirm-Case ($messages -match '播放清單總數：175' -and $messages -match '未執行：51' -and $messages -match '774：104' -and $messages -match '251：1') '175 partition and format'
# Replay already-buffered lines from the incident shape. No ID on the 403
# means an incomplete historical selection is unknown, not an invented failure.
New-Case
1..105|ForEach-Object {Add-ItemEvent $_}
106..123|ForEach-Object {Add-ItemEvent $_ active; $q.Enqueue($expired); $q.Enqueue($http)}
$q.Enqueue('[download] Downloading item 124 of 175')
Finish-Case incident '105/0/0/0/18/failed' $true $true
Confirm-Case ($messages -match '未執行：未知' -and $messages -match '重複 17 次') 'incident uncertain tail'
New-Case
1..100|ForEach-Object {Add-ItemEvent $_}
Finish-Case C '100/0/0/0/0/cancelled' $true $true
New-Case
1..100|ForEach-Object {Add-ItemEvent $_}
$q.Enqueue($http)
Finish-Case D '100/0/0/0/0/failed' $false $true
New-Case
Add-ItemEvent 1;Add-ItemEvent 2
$q.Enqueue('__YAD_OUTPUT_FAILED__{"id":"v1","playlist_index":1}')
Finish-Case E '1/1/0/0/0/failed'
New-Case
$q.Enqueue('[download] x: x has already been recorded in the archive')
Add-ItemEvent 2;Add-ItemEvent 3 failed;Add-ItemEvent 4 active;Add-ItemEvent 5 active
Finish-Case F '1/1/1/1/1/cancelled' $true
New-Case
Add-ItemEvent 1 success x;Add-ItemEvent 2 success x
Finish-Case G '2/0/0/0/0/completed'
New-Case
Add-ItemEvent 1 failed;Add-ItemEvent 2
Finish-Case H '1/1/0/0/0/failed' $false $true
New-Case
Add-ItemEvent 1;Add-ItemEvent 2 active;$q.Enqueue($expired)
Finish-Case K '1/0/0/0/1/failed' $true $true
New-Case
Finish-Case L '0/0/0/0/0/failed'
New-Case
1..3|ForEach-Object {Add-ItemEvent $_ 403}
Finish-Case M '0/3/0/0/0/failed'
Confirm-Case ($s.JobFailureCategory -eq 'Consecutive403') 'three distinct forbidden items'
New-Case
Add-ItemEvent 1 403
1..4|ForEach-Object {$q.Enqueue('ERROR: [youtube] v1: HTTP Error 403: Forbidden')}
Add-ItemEvent 2;Add-ItemEvent 3 403;Add-ItemEvent 4 403
Finish-Case '403 retry and gap' '1/3/0/0/0/failed'
Confirm-Case (!$s.JobFailureCategory) 'no false stop'
New-Case
$q.Enqueue('WARNING: optional thumbnail');Add-ItemEvent 1
Finish-Case N '1/0/0/0/0/completed'
Confirm-Case ($messages -match '工作級警告' -and !$s.Warned.Count) 'unbound warning visible'
New-Case
Add-ItemEvent 1; Add-ItemEvent 2 active
$q.Enqueue('ERROR: unable to download video data: connection reset')
Finish-Case 'unbound transport' '1/0/0/0/1/failed' $false $true
New-Case
Add-ItemEvent 1;Add-ItemEvent 2 active
$q.Enqueue('ERROR: [youtube] v2: The provided YouTube account cookies are no longer valid.')
Finish-Case 'attributed expiry' '1/1/0/0/0/failed'
New-Case
Add-ItemEvent 1;Add-ItemEvent 2 active
$q.Enqueue('__YAD_OUTPUT_FAILED__{"id":"v2","playlist_index":2}')
$q.Enqueue('ERROR: Postprocessing: fixture failed')
Finish-Case 'unbound required error remains conservative' '0/1/0/0/1/failed' $false $true
New-Case
Add-ItemEvent 1 success x;Add-ItemEvent 2 success x;Add-ItemEvent 3
$q.Enqueue('ERROR: [youtube] x: unavailable')
Finish-Case 'ambiguous duplicate IDs scoped' '1/0/0/0/2/failed' $false $true
New-Case
Add-ItemEvent 1
$q.Enqueue('ERROR: extraction failed')
Finish-Case 'job extraction failure' '1/0/0/0/0/failed' $false $true
New-Case
Add-ItemEvent 1
$q.Enqueue('__YAD_PLAYLIST_FINISHED__{"id":"fixture","playlist_count":1}')
Finish-Case 'changed source count' '1/0/0/0/0/failed'
Confirm-Case ($messages -match '播放清單總數：未知' -and $messages -match '未執行：未知') 'conflicting terminal count'
New-Case
Add-ItemEvent 1 403; Add-ItemEvent 2 403
$q.Enqueue('ERROR: [youtube] v3: HTTP Error 403: Forbidden. Retrying in 1s')
Add-ItemEvent 3
Finish-Case 'retry recovered' '1/2/0/0/0/failed' $false $true
Confirm-Case (!$s.JobFailureCategory) 'retry not terminal'
New-Case
Add-ItemEvent 1 403;Add-ItemEvent 2 403
$q.Enqueue('[download] x: x has already been recorded in the archive')
Add-ItemEvent 4 403
Finish-Case 'archive gap' '0/3/1/0/0/failed'
Confirm-Case (!$s.JobFailureCategory) 'archive interrupts streak'
New-Case
Add-ItemEvent 1 403 x; Add-ItemEvent 2 403 x; Add-ItemEvent 3 403 y; Add-ItemEvent 4 403 z
Finish-Case 'repeated ID' '0/2/0/0/2/failed'
Confirm-Case (!$s.JobFailureCategory) 'no repeated identity vote'
New-Case
Add-ItemEvent 1 403;Add-ItemEvent 2 failed;Add-ItemEvent 3 403;Add-ItemEvent 4 403
1..3 | ForEach-Object {$q.Enqueue($http)}
Finish-Case 'anonymous and mixed' '0/4/0/0/0/failed'
Confirm-Case (!$s.JobFailureCategory) 'no anonymous votes'
New-Case
Add-ItemEvent 1;Add-ItemEvent 3 active
Finish-Case 'gap cancel' '1/0/0/1/0/cancelled' $true
Confirm-Case ($messages -match '未執行：未知') 'no inferred tail across holes'
New-Case
Add-ItemEvent 1 active
$q.Enqueue('[download] Downloading item 2 of 175')
Finish-Case 'position only' '0/0/0/0/1/cancelled' $true
New-Case
Add-ItemEvent 1;Add-ItemEvent 2
$q.Enqueue('ERROR: Postprocessing: failed with HTTP Error 403')
Finish-Case 'unscoped postprocess 403' '0/0/0/0/2/failed'
New-Case
Add-ItemEvent 1 active
$q.Enqueue('__YAD_PLAYLIST_FINISHED__{"id":"fixture","playlist_count":175}')
Finish-Case 'cancel after enumeration finished' '0/0/0/0/1/cancelled' $true
# A final stderr callback may be delivered only by WaitForExit after HasExited.
New-Case
Add-ItemEvent 1
$Script:ActiveProcess=[pscustomobject]@{HasExited=$true;ExitCode=0}
$Script:ActiveProcess | Add-Member ScriptMethod WaitForExit { $script:q.Enqueue($script:expired) }
$downloadTimer=[pscustomobject]@{}
$downloadTimer | Add-Member ScriptMethod Stop {}
$startButton=[pscustomobject]@{Enabled=$false}
$cancelButton=[pscustomobject]@{Enabled=$true;Text=''}
function Close-DownloadJob {}
function Write-DownloadTiming {}
function Publish-DownloadWorkerStatus {}
$Script:DownloadCancelled=$true
Complete-DownloadSession $ctx
Complete-DownloadSession $ctx
Confirm-Case ($s.Settled -and $s.Success.Count -eq 1 -and $s.ExpirySignals -eq 1 -and
    $s.JobFailureCategory -eq 'AuthenticationExpired' -and !$Script:DownloadCancelled -and
    $Script:DownloadFatalStop -and $q.IsEmpty) 'late expiry on natural exit beats cancel once'
if($reds){throw "$reds failures"}
