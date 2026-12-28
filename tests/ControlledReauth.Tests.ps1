param([string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot -Parent
. "$repo\LogPrivacy.ps1"
$ast=[Management.Automation.Language.Parser]::ParseFile("$repo\YoutubeAudioDownloader.ps1",[ref]$null,[ref]$null)
foreach($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){. ([scriptblock]::Create($fn.Extent.Text))}
function Check($value,$msg){if(!$value){throw $msg};"PASS $msg"}
function Write-Log([string]$Message,[switch]$ProcessOutput){}
function New-ItemSet($first,$last,$cut){
    $s=New-DownloadStatistics
    for($i=$first;$i -le [Math]::Min($last,$cut);$i++){
        $k="playlist:$i";[void]$s.Items.Add($k);$s.VideoIds[$k]=$map.Ids[$i-$map.First]
        $s.SelectedByItem[$k]='774'
        if($i -eq $cut){[void]$s.Unknown.Add($k);$s.ActiveKey=$k}
        else{[void]$s.Success.Add($k)}
    }
    $s.Settled=$true
    return $s
}
foreach($case in @(@(1,175,106),@(106,123,110),@(50,100,75),@(106,175,150),@(105,105,105),@(1,175,175))){
    $first,$last,$cut=$case
    $map=ConvertTo-ResumeMap 'PLtest' $first $last @($first..$last|ForEach-Object {"PLtest 175 $_ fixture0001"})
    $one=New-ItemSet $first $last $cut
    $one.JobFailureCategory='AuthenticationExpired'
    $one.TrustedExpiry=$true
    $one.TreeExited=$true
    Check ((Get-ResumePosition $map $one) -eq $cut) "position $first $last $cut"
    $two=New-ItemSet $cut $last ($last+1)
    Merge-ResumeResults $map $one $two $cut
    Check ($two.Success.Count -eq ($last-$first+1) -and $two.Items.Count -eq $two.Success.Count -and (Get-DownloadFormatCounts $two)['774'] -eq $two.Success.Count) 'unique merged successes'
}

function Test-StopEvidence($lines){
    $s=New-DownloadStatistics
    $queue=[Collections.Concurrent.ConcurrentQueue[string]]::new()
    foreach($line in $lines){$queue.Enqueue($line)}
    Drain-DownloadProcessOutput @{PreserveSource=$true;Statistics=$s;LoggedProcess=@{Lines=$queue;TagDiagnostics=$true};Authentication=@{Mode='CookieBridge'}}
    Resolve-DownloadResults $s $false $true
    $s.TreeExited=$true
    return $s
}
$map=ConvertTo-ResumeMap 'PLtest' 1 0 @('PLtest 2 1 fixture0001','PLtest 2 2 fixture0002')
$expiry='WARNING: [youtube] The provided YouTube account cookies are no longer valid. They have likely been rotated in the browser as a security measure. For tips on how to effectively export YouTube cookies, refer to  https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies .'
foreach($line in "O$expiry","EWARNING: title $expiry",'EERROR: HTTP Error 403','EERROR: HTTP 429','EERROR: Private video','EWARNING: Premium unknown','EWARNING: 251'){
    $s=Test-StopEvidence @($line)
    Check (!$s.TrustedExpiry -and !(Get-ResumePosition $map $s)) 'no false trigger'
}
$s=Test-StopEvidence @("E$expiry","E$expiry")
Check ($s.ExpirySignals -eq 2 -and (Get-ResumePosition $map $s) -eq 1) 'expiry before first media'
$s.TreeExited=$false
Check (!(Get-ResumePosition $map $s)) 'unconfirmed tree exit'
foreach($line in 'O__YAD_UNSAFE_PLAYLIST__','O__YAD_RESIDUAL__','EERROR: Postprocessing: failed'){
    $s=Test-StopEvidence @($line,"E$expiry")
    Check (!(Get-ResumePosition $map $s)) 'unsafe retry rejected'
}
foreach($rows in @('PLtest 2 1 fixture0001','PLtest NA 1 fixture0001','PLtest 1 1 NA')){
    Check (!(ConvertTo-ResumeMap 'PLtest' 1 0 @($rows))) 'missing evidence'
}
foreach($row in 'PLother 1 1 fixture0001','PLtest 2 2 fixture0001','PLtest 1 2 NA'){
    $blocked=$false
    try{[void](ConvertTo-ResumeMap 'PLtest' 1 0 @($row))}catch{$blocked=$true}
    Check $blocked 'contradiction aborts'
}
$one=New-ItemSet 1 2 3
$one.TrustedExpiry=$one.TreeExited=$true
$one.JobFailureCategory='AuthenticationExpired'
Check (!(Get-ResumePosition $map $one)) 'no remaining items'
$one=New-ItemSet 1 2 2
$one.TrustedExpiry=$one.TreeExited=$true
$one.JobFailureCategory='AuthenticationExpired'
[void]$one.Success.Remove('playlist:1')
[void]$one.Failed.Add('playlist:1')
[void]$one.Warned.Add('playlist:1')
$two=New-ItemSet 2 2 3
Merge-ResumeResults $map $one $two 2
Check ($two.Success.Count -eq 1 -and $two.Failed.Count -eq 1 -and $two.Warned.Count -eq 1) 'permanent failure and warning retained'

$two=New-ItemSet 2 2 3
$two.VideoIds['playlist:2']='fixture0001'
Merge-ResumeResults $map $one $two 2
Check ($two.JobFailureCategory -eq 'UnsafeResume' -and !$two.Success.Count -and $two.Unknown.Count -eq 1) 'conflicting attempt identity'

foreach($n in 0,1,175,500,1000,1499,1500,1501){
    $rows=@(for($j=1;$j -le $n;$j++){"PLtest $n $j fixture0001"})
    $snap=ConvertTo-ResumeMap PLtest 1 0 $rows
    Check ($snap.Ids.Count -eq $(if($n -gt 1500){0}else{$n})) "capacity $n"
}
$rows=@(106..123|ForEach-Object {"PLtest 999999 $_ fixture0001"})
Check ((ConvertTo-ResumeMap PLtest 106 123 $rows).Ids.Count -eq 18) 'large source limited selection'
$blocked=$false
try { [void](ConvertTo-ResumeMap PLtest 1 0 @('NA','PLwrong 2 2 fixture0001')) } catch { $blocked=$true }
Check $blocked 'missing row cannot hide wrong playlist'
foreach($line in 'EWARNING: The provided YouTube account cookies are no longer valid',
    'EWARNING: [youtube] The provided YouTube account cookies are no longer valid.',
    'EWARNING: Title: The provided YouTube account cookies are no longer valid (quote)',
    "E$($expiry.TrimEnd('.'))","E$expiry quoted","EERROR: $expiry","O$expiry",'EWARNING: [youtube] client does not support cookies',
    'EERROR: PO Token provider failed','EERROR: Postprocessing: nonzero','EWARNING: 774 unavailable'){
    $s=Test-StopEvidence @($line)
    Check (!$s.TrustedExpiry) 'reject imprecise expiry'
}
$one=New-ItemSet 1 2 2
$one.SelectedByItem['playlist:2']='251'
$two=New-ItemSet 2 2 3
Merge-ResumeResults $map $one $two 2
$counts=Get-DownloadFormatCounts $two
Check ($counts['774'] -eq 2 -and !$counts['251']) 'supersede uncompleted 251'

# yt-dlp pads playlist_index to the width of the last requested position.
foreach($bounds in @(@(61,64),@(61,0),@(1,0),@(1,148),@(65,148),@(99,102))){
    $first,$last=$bounds
    $end=if($last){$last}else{148}
    $rows=@($first..$end|ForEach-Object {"PLtest 148 $($_.ToString('D'+$end.ToString().Length)) a_B-cD_Ef09"})
    $plan=ConvertTo-ResumeMap PLtest $first $last $rows
    Check ($plan.First -eq $first -and $plan.Last -eq $end -and $plan.Ids.Count -eq ($end-$first+1) -and $plan.Ids[0] -ceq 'a_B-cD_Ef09') "padded positions $first to $last"
}
foreach($sample in @(@('PLtest 148 061 NA','VIDEO'),@('PLtest NA 061 fixture0061','TOTAL'),@('PLtest 148 061 fixture0061','COUNT'),@('secret-test-marker','FORMAT'))){
    $diag=@{}
    $plan=ConvertTo-ResumeMap PLtest 61 64 @($sample[0]) $diag
    Check (!$plan -and $diag.Code -eq $sample[1] -and ($diag|ConvertTo-Json) -notmatch 'secret-test-marker') "safe diagnostic $($sample[1])"
}
foreach($bad in '000','062','065'){
    $blocked=$false
    try{[void](ConvertTo-ResumeMap PLtest 61 64 @("PLtest 148 $bad fixture0061"))}catch{$blocked=$true}
    Check $blocked "reject contradictory padded position $bad"
}
