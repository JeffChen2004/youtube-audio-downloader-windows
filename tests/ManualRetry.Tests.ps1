# Windows PowerShell 5.1, synthetic in-memory playlist, no GUI or external process.
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
foreach($file in 'YoutubeAudioDownloader.ps1','DownloaderGuiWork.ps1'){
    $errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile("$repo\$file",[ref]$null,[ref]$errors)
    if($errors){throw $errors[0]}
    foreach($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and
        $n.Name -in 'Resolve-DownloadResults','Register-DownloadStart','Set-RangeRunTotal','New-DownloadStatistics','New-ManualPlaylistPlan','Publish-PlaylistReview','Complete-PlaylistReview',
            'Test-SelectedPosition','Test-PlaylistBoundary','New-PlaylistBoundary'},$true)){
        . ([scriptblock]::Create($fn.Extent.Text))
    }
}
function Check($ok,$name){if(!$ok){throw $name};"PASS $name"}
function Write-Log($text){}
$map=@{Id='PLTEST';First=91;Last=96;Total=181;Ids=@('fixture0091','fixture0092','fixture0093','fixture0094','fixture0093','fixture0096')}
$s=New-DownloadStatistics
$s.Settled=$s.Drained=$true
foreach($i in 91..95){
    $k="playlist:$i"
    [void]$s.Items.Add($k)
    $s.VideoIds[$k]=$map.Ids[($i-91)]
    $state=@('Success','Skipped','Failed','Unknown','Cancelled')[($i-91)]
    [void]$s.$state.Add($k)
}
$s.ItemTitles['playlist:94']='合成測試'
$q=@{Playlist=$true;ResumeId=$map.Id}
Publish-PlaylistReview $q $s $map
$rows=@($q.PendingRows|Sort-Object { [int]$_.Position })
Check (($rows.Position -join ',') -eq '93,94,95,96') 'success and skip excluded'
Check (($rows.State -join ',') -eq '失敗,無法確認,已取消,未執行' -and $rows[1].Title -eq '合成測試') 'states and title'
$sel=@($rows[0],$rows[2])
$plan=New-ManualPlaylistPlan $map $sel
Check (($plan.Positions -join ',') -eq '93,95' -and $plan.Ids[0] -ceq $plan.Ids[1]) 'sparse duplicate identity'
foreach($bad in @(@($sel[1],$sel[0]),@($sel[0],$sel[0]),@{Position=93;Id='Fixture0093';Eligible=$true},
    @{Position=90;Id='fixture0093';Eligible=$true},@{Position=93;Id='fixture0093';Eligible=$false})){
    $blocked=$false
    try{$null=New-ManualPlaylistPlan $map $bad}catch{$blocked=$true}
    Check $blocked 'reject order, duplicate, changed identity, outside scope or disabled'
}
function Test-ManualOrder($delayed){
    $resumeJob=@{Map=$plan}
    $ledger=New-DownloadStatistics
    $ledger.Range=@{Start=93;End=95;Positions=$plan.Positions}
    $item=@{playlist_index=93;playlist_count=181;n_entries=2}
    if(!$delayed){$ledger.BoundaryPositions.Add(93)}
    Register-DownloadStart $ledger 'playlist:93' $item
    if($delayed){$ledger.BoundaryPositions.Add(93)}
    Check ($ledger.BoundaryInvalid -eq $delayed) "first boundary delayed=$delayed"
    $ledger.BoundaryVerified=$ledger.Drained=$ledger.TreeExited=$true
    $ledger.JobFailureCategory='AuthenticationExpired'
    foreach($pos in 93,95){
        $key="playlist:$pos"
        [void]$ledger.Items.Add($key)
        $ledger.VideoIds[$key]=$map.Ids[($pos-91)]
    }
    $ledger.SelectedByItem['playlist:93']='774'
    [void]$ledger.Finalized.Add('playlist:93')
    [void]$ledger.Finished.Add('playlist:93')
    Resolve-DownloadResults $ledger $false $true
    $request=@{Playlist=$true;ManualSelection=$sel}
    Publish-PlaylistReview $request $ledger $plan
    Check ($ledger.Success.Count -eq [int](!$delayed) -and $request.Resolved.Count -eq [int](!$delayed) -and
        $ledger.Unknown.Count -eq (1+[int]$delayed)) "expiry accounting delayed=$delayed"
}
Test-ManualOrder $false
Test-ManualOrder $true
$manual=New-DownloadStatistics
$manual.Range=@{Start=93;End=95;Positions=$plan.Positions}
Check (!(Test-SelectedPosition $manual 94)) 'reject gap'
$manual.InconsistentTotal=$false
$manual.Settled=$manual.TreeExited=$manual.Drained=$true
$b=New-PlaylistBoundary 2
try{
    $manual.BoundaryPositions.Add(93)
    $b.View.Write(1,[byte]1)
    Check (Test-PlaylistBoundary $b $manual) 'sparse boundary'
    $b.View.Write(2,[byte]1)
    Check (!(Test-PlaylistBoundary $b $manual)) 'missing boundary event'
    $manual.BoundaryPositions.Add(95)
    $manual.BoundaryVerified=Test-PlaylistBoundary $b $manual
}finally{$b.View.Dispose();$b.Memory.Dispose()}
$job=@{Playlist=$true;ManualSelection=$sel;Batch=@{Rows=$q.PendingRows}}
foreach($pos in 93,95){
    $key="playlist:$pos"
    $manual.VideoIds[$key]='fixture0093'
    [void]$manual.Success.Add($key)
    [void]$manual.Finished.Add($key)
}
Publish-PlaylistReview $job $manual $plan
Check (!$job.Resolved.Count) 'missing metadata cannot resolve'
[void]$manual.Finalized.Add('playlist:95')
Publish-PlaylistReview $job $manual $plan
$pendingButton=@{}
$Script:PendingPlaylists=[Collections.Generic.List[object]]::new()
$Script:PendingPlaylists.Add($job.Batch)
Complete-PlaylistReview $job
Complete-PlaylistReview $job
Check (($job.Resolved -join ',') -eq '95' -and $job.Batch.Rows.Count -eq 3 -and $s.Cancelled.Count -eq 1) 'idempotent independent settlement'
$unknown=@{Playlist=$true}
Publish-PlaylistReview $unknown $s $null
Check (!@($unknown.PendingRows|Where-Object Eligible).Count) 'unverified identity disabled'
