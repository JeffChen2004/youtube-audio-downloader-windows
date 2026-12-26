param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot -Parent
. (Join-Path $repo 'LogPrivacy.ps1')
function Assert-PrivateTest($ok,$label) {
    if (!$ok) {throw "FAIL $label"}
    "PASS $label"
}
foreach ($file in 'YoutubeAudioDownloader.ps1','PlaylistMonitor.ps1') {
    $tree=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repo $file),[ref]$null,[ref]$null)
    foreach($definition in $tree.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){
        . ([scriptblock]::Create($definition.Extent.Text))
    }
}
$samples=@(
    '{"PO\u005fToken":"PRIVATEX"}','{"cookie"\u003a"PRIVATEX"}',
    'https://cdn.invalid/file?Policy=PRIVATEX&Key-Pair-Id=test','--po-token PRIVATEX',
    '"Authorization\u0022\u003a PRIVATEX','Cookie："PRIVATEX"','Set-Cookie: k=PRIVATEX',
    'Netscape.test TRUE / TRUE 0 SID PRIVATEX','Authorization: Basic PRIVATEX',
    'exception: --password=PRIVATEX','{"refreshToken":"PRIVATEX',
    'Cookie: SID=PRIVATEX; value=PRIVATEX','sEt-CoOkie: x=PRIVATEX',
    'Authorization: Bearer PRIVATEX','bearer PRIVATEX','po_token=PRIVATEX',
    '{"IntegrityToken":"PRIVATEX"}','{"sessionId":"PRIVATEX"}',
    'https://cdn.invalid/v?x=1&sig=PRIVATEX','https://x.googlevideo.com/videoplayback/PRIVATEX',
    'yt-dlp.exe --cookies "D:\PRIVATEX" --add-header data','PRIVATEX@example.invalid',
    "header`r`nAuthorization:`r`n PRIVATEX","example.invalid`tTRUE`t/`tFALSE`t0`tk`tPRIVATEX",
    'x=\"AccessToken\":\"PRIVATEX','https://x.invalid/?X-Amz-Signature=PRIVATEX',
    'session_id=PRIVATEX','PO Token: PRIVATEX','{"name":"SID","value":"PRIVATEX"}',
    'https://x.invalid/?foo=1%26signature%3DPRIVATEX','{"accountId":"PRIVATEX"}'
)
$Script:GuiDownloadWorker=@{Events=[Collections.Concurrent.ConcurrentQueue[object]]::new()}
foreach($sample in $samples){Write-Log $sample}
Assert-PrivateTest ($Script:GuiDownloadWorker.Events.Count -eq $samples.Count -and !(($Script:GuiDownloadWorker.Events.ToArray().Text -join '') -match 'PRIVATEX')) 'synthetic secrets filtered before worker queue'
foreach($safe in 'Chrome Cookie Bridge','PO Token Retry：0','D:\音樂\Track [774].opus','實際來源格式：141','Tracker storage is busy','成功 1；失敗 0'){
    Assert-PrivateTest ((Protect-DownloaderLog $safe) -ceq $safe) "preserve $safe"
}
$s=New-DownloadStatistics
foreach($eventLine in '__YAD_ITEM_START__{"id":"fixture","format_id":"251"}','__YAD_FINALIZED__{"id":"fixture"}','__YAD_ITEM_SUCCESS__{"id":"fixture"}','ERROR: [youtube] fixture: Authorization: Bearer PRIVATEX','PRIVATEX'){
    Write-DownloadProcessLine $eventLine $false $s
}
Resolve-DownloadResults $s $false $false
Assert-PrivateTest ($s.Failed.Count -eq 1 -and !$s.Success.Count -and !(($Script:GuiDownloadWorker.Events.ToArray().Text -join '') -match 'PRIVATEX')) 'late attributable failure survives projection and raw continuation is discarded'
Assert-PrivateTest (!(Protect-PoTokenLogLine 'PRIVATEX') -and (Protect-PoTokenLogLine 'ERROR: PRIVATEX') -notmatch 'PRIVATEX') 'provider continuation and errors'
$start=$Script:GuiDownloadWorker.Events.Count
for($i=0;$i -lt 3000;$i++){Write-Log ("[download] "+[math]::Floor($i/30)+"% PRIVATEX") -ProcessOutput}
Write-Log '[download] 100% PRIVATEX' -ProcessOutput
Assert-PrivateTest ($Script:GuiDownloadWorker.Events.Count -eq $start+11 -and !(($Script:GuiDownloadWorker.Events.ToArray().Text -join '') -match 'PRIVATEX')) '3001 progress messages become 11 item milestones'
[void][IO.Directory]::CreateDirectory($EvidenceRoot)
$Script:MonitorLogPath=Join-Path $EvidenceRoot 'monitor.log'
Write-MonitorLine "worker error`nIntegrityToken=PRIVATEX"
Write-MonitorLine 'Checked: 2'
Write-MonitorWorkerOutput ("[01:02:03] Authorization: Basic" + [Environment]::NewLine + "PRIVATEX" + [Environment]::NewLine + "[01:02:04] safe worker")
$stored=[IO.File]::ReadAllText($Script:MonitorLogPath)
Assert-PrivateTest ($stored -notmatch 'PRIVATEX' -and $stored -match 'Checked: 2' -and $stored -match 'safe worker') 'monitor file and safe summary'
Assert-PrivateTest ((Protect-DownloaderLog 'D:\中文 & 空白\Basic Mix [774].opus') -ceq 'D:\中文 & 空白\Basic Mix [774].opus') 'ordinary Basic filename'
foreach($pair in @(
    @('No space left on device','磁碟空間'),@('Permission denied','存取遭拒'),@('WinError 32','其他程序'),
    @('Requested format is not available','格式'),@('connection reset','網路'),@('ffmpeg exited with code 7','代碼 7')
)){
    $safe=Get-DownloadLogMessage "ERROR: $($pair[0]) Cookie: PRIVATEX"
    Assert-PrivateTest ($safe -match $pair[1] -and $safe -notmatch 'PRIVATEX') "actionable $($pair[0])"
}
$queue=[Collections.Concurrent.ConcurrentQueue[string]]::new()
$ctx=@{LoggedProcess=@{Lines=$queue};Statistics=(New-DownloadStatistics);PreserveSource=$true}
foreach($line in '[download] Downloading item 1 of 2','[download] Downloading item 2 of 2',
    '[download] 100%','[download] 15%','[download] Unknown%','[download] Downloading item 1 of 3','[download] 12%',
    'ERROR: [youtube] one: failed','ERROR: [youtube] two: failed',
    '__YAD_PREFERRED_FORMAT__{"id":"one","format_id":"251","ext":"m4a","acodec":"aac"}',
    '__YAD_PREFERRED_FORMAT__{"id":"two","format_id":"774","ext":"webm","acodec":"opus","formats":[{"format_id":"774","vcodec":"none","acodec":"opus"},{"format_id":"141","vcodec":"none","acodec":"aac"},{"format_id":"251","vcodec":"none","acodec":"opus"}]}'){
    $queue.Enqueue($line)
}
$Script:GuiDownloadWorker.Events=[Collections.Concurrent.ConcurrentQueue[object]]::new()
Drain-DownloadProcessOutput $ctx
$events=$Script:GuiDownloadWorker.Events.ToArray()
$logs=$events.Text -join '|'
Assert-PrivateTest (@($events|Where-Object Kind -eq Phase).Count -eq 7) 'new items restart the phase even when label repeats'
Assert-PrivateTest ($logs -match '傳輸 100%' -and $logs -match '傳輸 12%' -and $logs -notmatch '15%|Unknown%' -and !$ctx.Statistics.Success.Count) 'reset, regression and unknown sizes'
Assert-PrivateTest (@($events|Where-Object Text -like '*yt-dlp 回報錯誤*').Count -eq 2) 'distinct errors remain visible'
Assert-PrivateTest ($logs -match 'M4A' -and $logs -match 'AAC' -and $logs -match '774、141、251' -and $logs -match '實際來源格式：774' -and $logs -match 'Opus' -and $logs -match '僅轉換容器') 'format and planned processing from actual fields'

foreach($case in @(
    @('Some formats may be missing','部分來源格式'),
    @('Skipping client tv since it does not support cookies','用戶端不相容'),
    @('Some web formats have been skipped as they are missing a url','缺少必要資訊'),
    @('Missing optional metadata','非必要'),
    @('Unable to download thumbnail: HTTP Error 404','封面'),
    @('Connection reset. Retrying (1/3)','正在重試'),
    @('Other diagnostic','無法辨識')
)){
    $safe=Get-DownloadLogMessage "WARNING: $($case[0]) Authorization: Bearer PRIVATEX"
    Assert-PrivateTest ($safe -match $case[1] -and $safe -notmatch 'PRIVATEX') "safe warning $($case[1])"
}
foreach($result in 'completed','failed','cancelled'){
    $s=New-DownloadStatistics
    $s.WarningSeen=$true
    [void]$s.Success.Add('item')
    [void]$s.Warned.Add('item')
    $Script:GuiDownloadWorker.Events=[Collections.Concurrent.ConcurrentQueue[object]]::new()
    Write-VideoBatchResult @{Statistics=$s} $result
    $summary=$Script:GuiDownloadWorker.Events.ToArray().Text -join '|'
    Assert-PrivateTest ($summary -match '有警告的項目：1' -and (($summary -match '下載完成，過程中有警告。') -eq ($result -eq 'completed'))) "warning summary $result"
}