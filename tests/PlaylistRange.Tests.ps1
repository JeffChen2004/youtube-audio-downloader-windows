param([string]$ReplayRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot -Parent
. "$repo\DownloaderGuiWork.ps1"
. "$repo\LogPrivacy.ps1"
$ast=[Management.Automation.Language.Parser]::ParseFile("$repo\YoutubeAudioDownloader.ps1",[ref]$null,[ref]$null)
foreach($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Check($ok,$label){if(!$ok){throw $label};"PASS $label"}
foreach($u in 'youtube.com/playlist?list=PL&index=106','music.youtube.com/watch?v=abcdefghijk&index=106&list=PL','youtu.be/abcdefghijk?index=106&list=PL'){
    Check ((Get-PlaylistLocation "https://$u").Index -eq 106) $u
}
foreach($u in 'youtube.com/watch?v=abcdefghijk&index=2','youtube.com/playlist?list=PL','youtube.com/playlist?list=PL&index=1&index=2','youtube.com/playlist?list=PL&x=https://site/?index=2','other.com/playlist?list=PL&index=2','youtu.be/invalid?list=PL&index=2'){
    Check (!(Get-PlaylistLocation "https://$u").Index) "reject $u"
}
foreach($u in 'youtube.com/playlist?list=PL1&list=PL2','youtube.com/playlist?list=X&%6cist=X','youtube.com/redirect?list=PL','youtube.com.example/playlist?list=PL'){
    Check ([bool](Get-GuiDownloadInput "https://$u" $true).Problem) "reject ambiguous target $u"
}
$encoded='https://www.youtube.com/playlist?list=%50Ltest&index=%31%30%36'
Check ((Get-PlaylistLocation $encoded).Index -eq 106 -and !(Get-GuiDownloadInput $encoded $true).Problem) 'encoded identity'
$mix=Get-PlaylistLocation 'https://music.youtube.com/watch?v=abcdefghijk&list=RDtest&index=7'
Check ($mix.Dynamic -and !$mix.Index) 'no dynamic mix shortcut'
Check ((Get-PlaylistRange ' 0001 ' '2147483647').Spec -eq '1:2147483647') 'compact maximum range'
foreach($v in '0','-1','1.5','NaN','1e2','１２','2147483648',''){
    Check (!(Get-PlaylistLocation "https://youtube.com/playlist?list=PL&index=$v").Index) "index $v"
    $bad=$false
    try { $null=Get-PlaylistRange $v '' } catch { $bad=$true }
    Check $bad "reject first $v"
    if ($v) {
        $bad=$false
        try { $null=Get-PlaylistRange 1 $v } catch { $bad=$true }
        Check $bad "reject last $v"
    }
}
$bad=$false
try { $null=Get-PlaylistRange 3 2 } catch { $bad=$true }
Check $bad 'reversed'
Check ((Get-PlaylistRange ' 106 ' ' ').Spec -eq '106:') 'open'
Check ((Get-PlaylistRange ' 106 ' ' 123 ').Spec -eq '106:123') 'inclusive'
function Write-Log([string]$Message,[switch]$ProcessOutput){$script:lines.Add($Message)}
function Begin-Selection($first,$last){
    $script:lines=[Collections.Generic.List[string]]::new()
    $script:s=New-DownloadStatistics
    $s.Range=Get-PlaylistRange $first $last
}
function Add-Entry($pos,$n,$count,$source=175,$kind='ok'){
    Write-DownloadProcessLine "[download] Downloading item $n of $count" $false $s
    $info=@{id='repeated';playlist_index=$pos;n_entries=$count;format_id='774'}
    if($source){$info.playlist_count=$source}
    $event=$info|ConvertTo-Json -Compress
    Write-DownloadProcessLine "__YAD_ITEM_START__$event" $false $s
    if($kind -eq 'active'){return}
    $identity=@{id='repeated';playlist_index=$pos}|ConvertTo-Json -Compress
    Write-DownloadProcessLine "__YAD_FINALIZED__$identity" $false $s
    Write-DownloadProcessLine "__YAD_ITEM_SUCCESS__$identity" $false $s
}
function Finish-Selection($count,$cancel=$false,$failed=$false){
    if($null -ne $count){Write-DownloadProcessLine ('__YAD_PLAYLIST_FINISHED__{"id":"PL","playlist_count":'+$count+'}') $false $s}
    Write-DownloadSummary $s $cancel $failed $true
    Resolve-DownloadResults $s $cancel $failed
    $script:summary=$lines -join '|'
    $script:status=(Get-DownloadJobProjection $s $cancel $failed).status
    if(($s.Success.Count+$s.Failed.Count+$s.Skipped.Count+$s.Cancelled.Count+$s.Unknown.Count) -ne $s.Items.Count){throw 'partition'}
    if(((Get-DownloadFormatCounts $s).Values|Measure-Object -Sum).Sum -ne $s.Success.Count){throw 'source counts'}
}
foreach($case in @(@(1,'',175),@(106,'',70),@(106,123,18),@(105,105,1),@(1,50,50),@(175,175,1),@(160,200,16),@(176,'',0))){
    $first,$last,$count=$case
    Begin-Selection $first $last
    for($n=1;$n -le $count;$n++){Add-Entry ($first+$n-1) $n $count}
    Finish-Selection 175
    Check ($s.Success.Count -eq $count -and $status -eq 'completed' -and $s.RangeCount -eq $count -and $summary -match '未執行：0') "range $first to $last count $count"
}
Check ($summary -match '超出') 'confirmed past end'
Begin-Selection 106 ''
Finish-Selection 175 $false $true
Check ($summary -notmatch '超出' -and $status -eq 'failed') 'failure is not empty'
Begin-Selection 1 ''
Finish-Selection 0
Check ($summary -match '沒有項目' -and $status -eq 'completed') 'empty'
Begin-Selection 106 ''
Add-Entry 106 1 70
Add-Entry 107 2 70 175 active
Finish-Selection $null $true
Check ($s.Success.Count -eq 1 -and $s.Cancelled.Count -eq 1 -and $summary -match '未執行：68') 'cancel offset'
Begin-Selection 106 ''
Add-Entry 106 1 70
Add-Entry 109 2 70 175 active
Finish-Selection $null $true
Check ($summary -match '未執行：未知') 'gap'
Begin-Selection 106 107
Add-Entry 106 1 2 $null
Add-Entry 107 2 2 $null
Write-DownloadProcessLine '__YAD_PLAYLIST_FINISHED__{"id":"PL","n_entries":2}' $false $s
Finish-Selection $null
Check ($status -eq 'completed' -and $summary -match '播放清單總數：未知' -and $s.RangeCount -eq 2) 'unknown source'
Begin-Selection 106 107
Add-Entry 106 1 2
Add-Entry 107 2 2 176
Finish-Selection 176
Check ($status -eq 'failed' -and $summary -match '播放清單總數：未知') 'source changed'
Begin-Selection 106 108
Add-Entry 106 1 3
Write-DownloadProcessLine 'ERROR: [youtube] unavailable: private video' $false $s
Add-Entry 108 3 3
Finish-Selection 175 $false $true
Check ($status -eq 'failed' -and $s.Success.Count -eq 2 -and $summary -match '未執行：未知') 'unavailable entry'
Begin-Selection 106 108
Add-Entry 106 1 3
Add-Entry 107 2 3 175 active
$s.JobFailureCategory='AuthenticationExpired'
Finish-Selection $null $true $true
Check ($status -eq 'failed' -and $s.Success.Count -eq 1 -and !$s.Cancelled.Count -and $s.Unknown.Count -eq 1) 'expiry wins over cancel'
Begin-Selection 106 108
foreach ($n in 1..3) {
    $pos=105+$n
    Write-DownloadProcessLine "[download] Downloading item $n of 3" $false $s
    $line='__YAD_ITEM_START__'+(@{id="v$pos";playlist_index=$pos;playlist_count=175;n_entries=3;format_id='251'}|ConvertTo-Json -Compress)
    $queue=[Collections.Concurrent.ConcurrentQueue[string]]::new()
    $queue.Enqueue($line)
    $queue.Enqueue("ERROR: [youtube] v${pos}: HTTP Error 403: Forbidden")
    Drain-DownloadProcessOutput @{PreserveSource=$false;Statistics=$s;LoggedProcess=@{Lines=$queue}}
}
Finish-Selection $null $false $true
Check ($s.JobFailureCategory -eq 'Consecutive403' -and $s.Failed.Count -eq 3) '403 uses original positions'
Begin-Selection 106 108
Finish-Selection $null $true
Check (!$s.Items.Count -and $summary -match '未執行：未知') 'cancel before enumeration'
Begin-Selection 106 108
Add-Entry 106 1 3 175 active
Finish-Selection $null $true
Check ($s.Cancelled.Count -eq 1 -and $summary -match '未執行：2') 'first item cancelled'
Begin-Selection 106 108
Add-Entry 106 1 3
Add-Entry 109 4 3
Write-DownloadProcessLine 'ERROR: YAD destination already exists {"id":"bad","playlist_index":105}' $false $s
Write-DownloadProcessLine '[download] bad has already been downloaded' $false $s
Finish-Selection 175
Check ($s.Items.Count -eq 1 -and $s.Success.Count -eq 1 -and $status -eq 'failed') 'outside events excluded'
foreach ($mode in 'cancel','total','metadata','transport','private'){
    Begin-Selection 106 108
    1..3|ForEach-Object {Add-Entry (105+$_) $_ 3}
    Write-DownloadProcessLine '__YAD_ITEM_SUCCESS__{"id":"repeated","playlist_index":108}' $false $s
    switch($mode){
        total {Write-DownloadProcessLine '__YAD_PLAYLIST_FINISHED__{"id":"PL","playlist_count":175,"n_entries":2}' $false $s}
        metadata {Write-DownloadProcessLine '__YAD_OUTPUT_FAILED__{"id":"repeated","playlist_index":107}' $false $s}
        transport {Write-DownloadProcessLine 'ERROR: HTTP Error 403: Forbidden' $false $s}
        private {Write-DownloadProcessLine 'ERROR: [youtube] Private video' $false $s}
    }
    Finish-Selection $null ($mode -eq 'cancel')
    if ($mode -eq 'cancel'){Check ($s.Success.Count -eq 3 -and $summary -match '未執行：0') 'late cancel'}
    elseif ($mode -eq 'metadata'){Check ($s.Success.Count -eq 2 -and $s.Failed.Count -eq 1) 'late metadata failure'}
    else {Check ($s.Success.Count -eq 3 -and $status -eq 'failed') "preserve success $mode"}
}
Begin-Selection 106 106
Write-DownloadProcessLine 'ERROR: [youtube] repeated: HTTP Error 403: Forbidden. Retrying in 1s' $false $s
Add-Entry 106 1 1
Finish-Selection 175
Check ($s.Success.Count -eq 1 -and $s.Warned.Count -eq 1) 'successful retry'
Begin-Selection 160 200
160..175|ForEach-Object {Add-Entry $_ ($_-159) 16}
Finish-Selection 175
Check ($summary -match '下載範圍：第 160 至 200 項' -and $summary -match '實際範圍：第 160 至 175 項') 'clipped caption'
if($ReplayRoot){
    foreach($case in @(@('range',106,108,3,0),@('past',176,'',0,0),@('tail',175,'',1,0),@('single',105,105,1,0),@('clip',174,200,2,0),@('unsafe',105,105,0,1),@('conflict',106,108,0,3),@('empty',1,'',0,0))){
        $name,$first,$last,$ok,$bad=$case
        Begin-Selection $first $last
        foreach($line in Get-Content "$ReplayRoot\$name.log" -Encoding UTF8){Write-DownloadProcessLine $line $true $s}
        Finish-Selection $null $false ([bool]$bad)
        Check ($s.Success.Count -eq $ok -and $s.Failed.Count -eq $bad -and ($status -eq 'failed') -eq [bool]$bad) "replay $name $status $($s.Success.Count)/$($s.Failed.Count)"
    }
}
