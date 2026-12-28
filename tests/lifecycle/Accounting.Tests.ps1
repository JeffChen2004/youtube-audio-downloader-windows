param(
    [string]$RunLogPath,
    [int]$ChildExitCode = 0
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$sourcePath = Join-Path $repoRoot 'YoutubeAudioDownloader.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($sourcePath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw 'Downloader parser errors' }
# Load actual function definitions, without executing startup, GUI, or persistence.
foreach ($name in @('New-DownloadStatistics', 'Register-DownloadStart', 'Get-DownloadItemKey', 'Test-BrowserCookieDatabaseLocked',
                    'Resolve-DownloadResults', 'Write-PreferredFormatSelectionLog', 'Write-DownloadProcessLine',
                    'Get-DownloadFormatCounts', 'Get-SourceFormatEvidence',
                    'Write-DownloadSummary', 'Get-DownloadJobProjection', 'Complete-DownloadSession')) {
    $function = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $true)
    if ($null -eq $function) { throw "Missing production function: $name" }
    Invoke-Expression $function.Extent.Text
}

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "Assertion failed: $Message" }
}
function Write-Log([string]$Message) { }
function Drain-DownloadProcessOutput($Context) { }
function Write-DownloadTiming {}
function Close-DownloadJob { }
function Write-TrackedPlaylistSummary($Configuration, $Statistics, $Stopped, $ProcessFailed) { }
function Update-TrackedPlaylistTimestamps($Path, $Success) { $script:TimestampSuccess = $Success }
function Start-NextTrackedPlaylistCheck { }

$a='{"id":"first","playlist_index":1,"format_id":"251"}'
$b='{"id":"second","playlist_index":2,"format_id":"141"}'
$start="__YAD_ITEM_START__$a"
$done="__YAD_ITEM_SUCCESS__$a"
$meta='__YAD_FINALIZED__{"id":"first","playlist_index":1}'
$err='ERROR: Postprocessing: fixture failed'
$failures=0
function Check($label,$events,$expected,$stop=$false,$bad=$false) {
    $s=New-DownloadStatistics
    foreach($line in $events){Write-DownloadProcessLine $line $false $s}
    Write-DownloadSummary $s $stop $bad $true
    $sum=$s.Success.Count+$s.Failed.Count+$s.Skipped.Count+$s.Cancelled.Count+$s.Unknown.Count
    Assert-True ($sum -eq $s.Items.Count) "$label total"
    foreach($key in $s.Items){
        Assert-True (@('Success','Failed','Skipped','Cancelled','Unknown' | Where-Object {$s.$_.Contains($key)}).Count -eq 1) "$label exclusive"
    }
    $job=Get-DownloadJobProjection $s $stop $bad
    $actual="$($s.Items.Count)/$($s.Success.Count)/$($s.Failed.Count)/$($s.Skipped.Count)/$($s.Unknown.Count)/$($s.Cancelled.Count)/$($job.status)"
    if ($actual -ne $expected) { $script:failures++; "RED $label $actual expected $expected" } else { "PASS $label" }
}
Check A @($start,$err,$meta,$done) '1/0/1/0/0/0/failed'
Check B @($start,$meta,$done,$err) '1/0/1/0/0/0/failed'
Check C @($start,$meta,$done,$done) '1/1/0/0/0/0/completed'
Check D @('[download] Downloading item 1 of 1',$start,$meta,$done) '1/1/0/0/0/0/completed'
Check E @($start,'[download] Skipping fragment 2',$meta,$done) '1/1/0/0/0/0/completed'
Check F @($start) '1/0/0/0/0/1/cancelled' $true
Check G @('ERROR: extraction failed') '0/0/0/0/0/0/failed' $false $true
Check H @($start,$meta) '1/0/0/0/1/0/failed'
$two=@($start,$meta,$done,"__YAD_ITEM_START__$b",'__YAD_FINALIZED__{"id":"second","playlist_index":2}',"__YAD_ITEM_SUCCESS__$b")
Check I ($two+'ERROR: [youtube] first: failed') '2/1/1/0/0/0/failed'
Check J ($two+$err) '2/0/0/0/2/0/failed'
Check repeat (($two -replace 'second','first')) '2/2/0/0/0/0/completed'
Check optional @($start,'WARNING: no thumbnail',$meta,$done) '1/1/0/0/0/0/completed'
Check skip @('[download] Downloading item 1 of 1','[download] first has already been recorded in the archive') '1/0/0/1/0/0/completed'
Check missing @($start,$done) '1/0/0/0/1/0/failed'
Check exit @($start,$meta,$done) '1/0/0/0/1/0/failed' $false $true
Check empty @('__YAD_PLAYLIST_FINISHED__{"id":"local","playlist_count":0}') '0/0/0/0/0/0/completed'
Check archived @('[download] first: first has already been recorded in the archive','[download] second: second has already been recorded in the archive','__YAD_PLAYLIST_FINISHED__{"id":"local","playlist_count":2}') '2/0/0/2/0/0/completed'
Check interrupted @('__YAD_PLAYLIST_FINISHED__{"id":"local","playlist_count":2}') '0/0/0/0/0/0/failed'
Check unrelated ($two+'ERROR: [youtube] other: unavailable') '2/2/0/0/0/0/failed' $false $true
Check title @($start,"[download] Destination: $meta",$done) '1/0/0/0/1/0/failed'
Check malformed @($start,'__YAD_FINALIZED__{"id":["first"],"playlist_index":1}',$done) '1/0/0/0/1/0/failed'
Check silent @() '0/0/0/0/0/0/failed'
Check delayed (@('ERROR: [youtube] first: failed')+$two) '2/1/1/0/0/0/failed'
foreach ($value in @('NA','None','null','unknown','0',0,$null,'',('x'*33),'x/y',"bad`n",$true,@('774'),@{})) {
    Assert-True (!(Get-SourceFormatEvidence ([pscustomobject]@{yad_format=$value;format_id='774'}))) 'rejected snapshot'
    Assert-True (!(Get-SourceFormatEvidence ([pscustomobject]@{format_id=$value}))) 'unsafe legacy format'
}
Assert-True ((Get-SourceFormatEvidence ([pscustomobject]@{yad_format='140';format_id='774'})) -eq '140') 'snapshot precedence'
Assert-True ((Get-SourceFormatEvidence ([pscustomobject]@{format_id=141})) -eq '141') 'legacy numeric'
$reject='ERROR: YAD destination already exists {"id":"second","playlist_index":2}'
Check conflict @($reject,$start,$meta,$done,$reject) '2/1/1/0/0/0/failed' $false $true
Check required @($start,'__YAD_OUTPUT_FAILED__{"id":"first","playlist_index":1}',$done) '1/0/1/0/0/0/failed'
Check retry @($start,'WARNING: retrying fragment',$meta,$done) '1/1/0/0/0/0/completed'
Check ambiguous @($start,$meta,$done,'ERROR: process failure') '1/0/0/0/1/0/failed'
Check noStart @($done) '0/0/0/0/0/0/failed'
Check cancelPartial @($start,$meta,$done,"__YAD_ITEM_START__$b") '2/1/0/0/0/1/cancelled' $true
Check progress @($start,'[download] 100%') '1/0/0/0/1/0/failed'
Check differentAttempt @($start,$meta,$done) '1/1/0/0/0/0/completed'
if($failures){throw "$failures accounting failures"}
$mixed=New-DownloadStatistics
$i=0
foreach($format in @('774','141','251','140',$null,'NA','unknown','774')){
    $i++
    $marker=@{id="v$i";playlist_index=$i}
    $identity=$marker|ConvertTo-Json -Compress
    if($format){$marker.format_id=$format}
    Write-DownloadProcessLine ('__YAD_ITEM_START__'+($marker|ConvertTo-Json -Compress)) $false $mixed
    if($i -eq 8){Write-DownloadProcessLine ('__YAD_OUTPUT_FAILED__'+$identity) $false $mixed}
    else {Write-DownloadProcessLine ('__YAD_FINALIZED__'+$identity) $false $mixed}
    1..2|ForEach-Object {Write-DownloadProcessLine ('__YAD_ITEM_SUCCESS__'+$identity) $false $mixed}
}
foreach($id in 'v1','v1','v3'){Write-DownloadProcessLine "WARNING: [youtube] ${id}: fixture" $false $mixed}
Resolve-DownloadResults $mixed $false $false
$counts=Get-DownloadFormatCounts $mixed
Assert-True ($mixed.Success.Count -eq 7 -and $mixed.Failed.Count -eq 1 -and
    $counts['774'] -eq 1 -and $counts['141'] -eq 1 -and $counts['251'] -eq 1 -and
    $counts.fallback -eq 1 -and $counts.unknown -eq 3) 'format partition excludes failures'
Assert-True ($mixed.Warned.Count -eq 2) 'distinct warned items'
'PASS format partition and warning deduplication'
if ($RunLogPath) {
    $stats = New-DownloadStatistics
    foreach ($line in Get-Content -LiteralPath $RunLogPath) {
        Write-DownloadProcessLine $line $true $stats
    }
    $downloadTimer = [pscustomobject]@{}
    $downloadTimer | Add-Member -MemberType ScriptMethod -Name Stop -Value { }
    $startButton = [pscustomobject]@{ Enabled=$false }
    $cancelButton = [pscustomobject]@{ Enabled=$true; Text='' }
    $Script:ActiveProcess = [pscustomobject]@{ ExitCode=$ChildExitCode }
    $Script:HeadlessMode = $true
    $Script:DownloadCancelled = $false
    $context = [pscustomobject]@{
        PreserveSource=$false; HealthRequest=$null; ProviderFailure=$null; ProviderSession=$null
        Statistics=$stats; PlaylistRequested=$true; TrackerConfiguration=[pscustomobject]@{ playlist_title='fixture' }
        TrackerConfigPath='test-only-no-write'
    }
    Complete-DownloadSession $context
    $firstResult=$Script:HeadlessLastResult
    Complete-DownloadSession $context
    Assert-True ([object]::ReferenceEquals($firstResult,$Script:HeadlessLastResult)) 'duplicate terminal callback ignored'
    $report = [ordered]@{
        child_exit_code=$ChildExitCode
        success_count=$stats.Success.Count
        failed_count=$stats.Failed.Count
        unknown_count=$stats.Unknown.Count
        skipped_count=$stats.Skipped.Count
        current_tracker_success=$Script:HeadlessLastResult.success
        production_job_status=$Script:HeadlessLastResult.status
        production_requires_attention=$Script:HeadlessLastResult.requires_attention
        production_download_success=$Script:HeadlessLastResult.download_success
        production_rename_results=@($Script:HeadlessLastResult.rename_results)
        timestamp_success=$Script:TimestampSuccess
    }
    Write-Output ('__YAD_ACCOUNTING__' + ($report | ConvertTo-Json -Depth 6 -Compress))
} else {
    Write-Output 'Accounting contract PASS'
}
