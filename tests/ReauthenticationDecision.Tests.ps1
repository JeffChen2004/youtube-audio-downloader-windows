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
function Get-ResumeMap($Job,$Authentication){
    $trace.snapshot++
    if(!$Job.Attempt -and $case -eq 'degraded'){return}
    $map=ConvertTo-ResumeMap PLtest 1 0 $rows
    if($Job.Attempt){
        switch($case){
            'snapshot' {return}
            'total' {$map.Total++}
            'identity' {$map.Ids[94]='fixture0999'}
            'reorder' {$map.Ids[94],$map.Ids[95]=$map.Ids[95],$map.Ids[94]}
        }
    }
    $map
}
function Invoke-PreparedDownload {
    $trace.media++
    $s=$downloadStatistics
    $q=[Collections.Concurrent.ConcurrentQueue[string]]::new()
    $ctx=@{PreserveSource=$true;Statistics=$s;LoggedProcess=@{Lines=$q;TagDiagnostics=$true};Authentication=@{Mode='CookieBridge'}}
    $map=ConvertTo-ResumeMap PLtest 1 0 $rows
    foreach($i in 1..94){
        $id=$map.Ids[$i-1]
        $q.Enqueue("O[download] Downloading item $i of 181")
        $f=if($i -in 1,4,37,39,41,42,94){251}else{774}
        $j='{"id":"'+$id+'","playlist_index":'+$i+'}'
        $q.Enqueue('O__YAD_PREFERRED_FORMAT__'+$j.Replace('}',',"playlist_count":181,"format_id":"'+$f+'"}'))
        if($i -lt 94){
            $q.Enqueue('O__YAD_FINALIZED__'+$j)
            $q.Enqueue('O__YAD_ITEM_SUCCESS__'+$j)
        }
    }
    if($case -in 'R28','R29','R30'){
        $prefix=switch($case){'R28' {'WARNING:'} 'R29' {'ERROR: [youtube] fixture0095:'} 'R30' {'ERROR:'}}
        $q.Enqueue("E$prefix HTTP Error 403: Forbidden")
        $q.Enqueue('O[download] Downloading item 95 of 181')
    }
    $q.Enqueue("E$expiry")
    Drain-DownloadProcessOutput $ctx
    Resolve-DownloadResults $s $false $true
    $s.TreeExited=$s.Drained=$resumeJob.Released=$true
    if($case -eq 'settlement'){throw 'PRIVATE_CANARY'}
    $resumeJob.Result=$s
    $resumeJob.Failed=$true
    $script:DownloadState='Idle'
}
$expiry='WARNING: [youtube] The provided YouTube account cookies are no longer valid. They have likely been rotated in the browser as a security measure. For tips on how to effectively export YouTube cookies, refer to  https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies .'
$rows=@(1..181|ForEach-Object{"PLtest 181 $_ fixture"+$_.ToString('0000')})
$Script:HeadlessMode=$true
$startButton=@{};$cancelButton=@{}
$ToolsRoot=$MetadataPluginRoot=$EvidenceRoot
$Script:GuiDownloadWorker=@{Stop=@{IsSet=$false};Events=[Collections.Concurrent.ConcurrentQueue[object]]::new()}
$expected=[ordered]@{settlement='SettlementInterrupted';R28='ActiveItemMismatch';R29='UnboundVideoError,ActiveItemMismatch';R30='UnboundVideoError,ActiveItemMismatch'
    timeout='ReauthenticationTimeout';snapshot='ResumeSnapshotFailed';total='PlaylistChanged';identity='PlaylistChanged'
    reorder='PlaylistChanged';degraded='InitialSnapshotUnavailable'}
foreach($case in $expected.Keys){
    $logs=[Collections.Generic.List[string]]::new()
    $trace=@{export=0;validate=0;snapshot=0;provider=0;media=0}
    $Script:DownloadState='Idle'
    $request=@{Playlist=$true;ResumeId='PLtest';Url='fixture';Authentication=@{Mode='CookieBridge'}
        QualityMode='保留來源最佳品質';Format='opus';Quality='0';Destination=$EvidenceRoot}
    Invoke-RecoverablePlaylist $request
    Check (!($logs -match 'PRIVATE_CANARY')) "$case exception privacy"
    $probes=if($case -in 'timeout','degraded','settlement'){1}else{2}
    $exports=if($case -in 'degraded','settlement'){1}else{2}
    Check ($trace.export -eq $exports -and $trace.validate -eq $probes -and $trace.snapshot -eq $probes -and
        $trace.provider -eq 1 -and $trace.media -eq 1 -and $trace.result -eq 'failed') "$case admission and child counts"
    $s=$trace.final
    $counts=Get-DownloadFormatCounts $s
    Check ($s.Success.Count -eq 93 -and !$s.Failed.Count -and $s.Unknown.Count -eq 1 -and
        $counts['774'] -eq 87 -and $counts['251'] -eq 6 -and $null -eq $s.VerifiedRemaining) "$case preserved accounting"
    Check (($logs -match $expected[$case]) -and !($logs -match '^\[Recovery\].*(fixture|PLtest)')) "$case reason and privacy"
    if($case -cmatch '^R[0-9]+$'){
        Check (($logs -match 'ReauthenticationSucceeded=True ResumeStarted=False') -and
            ($logs -match 'ResumeAllowed=False') -and $request.ReauthUsed) "$case revalidated without dispatch"
    }
}
$job=@{Map=(ConvertTo-ResumeMap PLtest 1 0 $rows);First=1;Last=0;Attempt=0;Released=$true}
$stats=New-DownloadStatistics
$stats.TreeExited=$stats.Drained=$stats.TrustedExpiry=$stats.Settled=$true
$stats.JobFailureCategory='AuthenticationExpired'
function Decision {Get-ReauthenticationDecision $request $job $stats $Script:GuiDownloadWorker}
Check ((Decision).Allowed -and (Get-ResumePosition $job.Map $stats) -eq 1) 'before first identity'
$request.ReauthUsed=$true
Check ((Decision).PrimaryReason -eq 'RetryLimitReached') 'worker reconstruction cannot reset budget'
$request.ReauthUsed=$false
$stats.TreeExited=$false
Check ((Decision).PrimaryReason -eq 'ProcessTreeNotExited') 'tree exit required'
$stats.TreeExited=$true;$stats.Drained=$false
Check ((Decision).PrimaryReason -eq 'OutputDrainIncomplete') 'stream drain required'
$stats.Drained=$true;$job.Released=$false
Check ((Decision).PrimaryReason -eq 'ResourceCleanupFailed') 'release required'
$job.Released=$true;$request.Authentication.Mode='CookieFile'
Check ((Decision).PrimaryReason -eq 'UnsupportedAuthentication') 'file mode excluded'
$request.Authentication.Mode='CookieBridge';$request.ResumeId='RDfixture'
Check ((Decision).PrimaryReason -eq 'UnsupportedJob') 'Mix excluded'
$request.ResumeId='PLtest';$stats.VideoIds['playlist:1']='fixture0999'
Check ((Decision).PrimaryReason -eq 'InitialIdentityConflict') 'initial mismatch'
$stats.VideoIds.Clear()
$Script:GuiDownloadWorker.Stop.IsSet=$true
Check ((Decision).PrimaryReason -eq 'UserCancelled') 'stop prevents new export'
$request.WindowClosing=$true
Check ((Decision).PrimaryReason -eq 'WindowClosing') 'closing overrides stop'
$request.WindowClosing=$false;$Script:GuiDownloadWorker.Stop.IsSet=$false
foreach($cut in 106,123){
    $job.First=106;$job.Last=123
    $job.Map=ConvertTo-ResumeMap PLtest 106 123 $rows[105..122]
    $stats=New-DownloadStatistics
    $stats.TreeExited=$stats.Drained=$stats.TrustedExpiry=$stats.Settled=$true
    $stats.JobFailureCategory='AuthenticationExpired'
    for($i=106;$i -le $cut;$i++){
        $key="playlist:$i"
        [void]$stats.Items.Add($key)
        $stats.VideoIds[$key]=$job.Map.Ids[$i-106]
        if($i -lt $cut){[void]$stats.Success.Add($key)}
        else{[void]$stats.Unknown.Add($key);$stats.ActiveKey=$key}
    }
    Check ((Decision).Allowed -and (Get-ResumePosition $job.Map $stats) -eq $cut) "range interrupted at $cut"
    $stats.ActiveKey=$null
    $stats.OtherVideoError=$true
    $d=Get-DownloadResumeDecision $job.Map $stats
    Check ((Decision).Allowed -and !$d.Allowed -and $d.PrimaryReason -eq 'UnboundVideoError' -and
        ($d.BlockingReasons -join ',') -eq 'UnboundVideoError,ActiveItemMismatch') "independent gates at $cut"
    $again=Get-DownloadResumeDecision $job.Map $stats
    Check (($again.BlockingReasons -join ',') -eq ($d.BlockingReasons -join ',')) "deterministic blockers at $cut"
}

foreach($field in 'Attempt','Released'){
    $broken=$job.Clone()
    $broken.Remove($field)
    Check (!(Get-ReauthenticationDecision $request $broken $stats $GuiDownloadWorker).Allowed) "missing $field"
}
Check (!(Get-ReauthenticationDecision $request $job $stats @{}).Allowed) 'missing cancellation channel'
$job.Released='False'
Check (!(Decision).Allowed) 'string release is invalid'
$job.Released=$true
$stats.TrustedExpiry='PRIVATE_CANARY'
Check (!(Decision).Allowed) 'string expiry is invalid'
Write-RecoveryDecision (Decision) $stats
Check (!($logs -match 'PRIVATE_CANARY')) 'diagnostics reject malformed flags'
foreach($suffix in [char]0,[char]0x200B){
    $probe=New-DownloadStatistics
    $queue=[Collections.Concurrent.ConcurrentQueue[string]]::new()
    $queue.Enqueue("E$expiry"+$suffix)
    Drain-DownloadProcessOutput @{Statistics=$probe;LoggedProcess=@{TagDiagnostics=$true;Lines=$queue};Authentication=@{Mode='CookieBridge'}}
    Check (!$probe.TrustedExpiry) "non-ordinal suffix $([int]$suffix)"
    $probe.Settled=$true
    $queue.Enqueue("E$expiry")
    Drain-DownloadProcessOutput @{Statistics=$probe;LoggedProcess=@{TagDiagnostics=$true;Lines=$queue};Authentication=@{Mode='CookieBridge'}}
    Check (!$probe.TrustedExpiry) 'settled attempt ignores late expiry'
}
$retry=New-DownloadStatistics
[void]$retry.Items.Add($key)
[void]$retry.Skipped.Add($key)
$retry.VideoIds[$key]=$stats.VideoIds[$key]
Merge-ResumeResults $job.Map $stats $retry $cut
Check ($retry.Unknown.Contains($key) -and !$retry.Skipped.Contains($key)) 'skip cannot resolve prior unknown'
$prior=$trace.export
Invoke-RecoverablePlaylist $request
Check ($trace.export -eq $prior) 'same request cannot start twice'
