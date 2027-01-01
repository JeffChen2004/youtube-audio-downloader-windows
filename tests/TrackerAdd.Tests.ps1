param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$root=(New-Item -ItemType Directory -Path $EvidenceRoot).FullName
$env:LOCALAPPDATA=$root
$repo=Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'PlaylistTracker.ps1')
Initialize-PlaylistTrackerStorage $root
$source=[IO.File]::ReadAllText((Join-Path $repo 'YoutubeAudioDownloader.ps1'))
# Substitute only the modal responses. Exercise the actual add click and snapshot code.
$source=$source -replace '(?m)\[System.Windows.Forms.MessageBox\]::Show\([^\r\n]*?\)(?= \| Out-Null\s*$|\r?$)', '(Read-TestDialog)'
$source=$source.Replace('[System.Windows.Forms.DialogResult]::Yes',"'Yes'")
$ast=[Management.Automation.Language.Parser]::ParseInput($source,[ref]$null,[ref]$null)
foreach ($d in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and
    $n.Name -in 'Get-TrackedPlaylistSnapshot','Add-TrackedPlaylist','Start-TrackedPlaylistBatch','Start-SavedTrackerBackfill','Invoke-TrackedPlaylistCheck','Enter-CookieBridgeDownloadLease','Close-BridgeDownloadLease'},$true)) {
    . ([scriptblock]::Create($d.Extent.Text))
}
$eventNode=$ast.Find({param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
    $n.Extent.Text.StartsWith('$trackAddButton.Add_Click(')},$true)
$click=[scriptblock]::Create($eventNode.Arguments[0].Extent.Text.Trim().Substring(1).TrimEnd('}'))
function Assert($Condition,$Message) {
    if(!$Condition){throw "FAIL $Message"}
    "PASS $Message"
}
function Read-TestDialog { if($script:confirm){'Yes'}else{'No'} }
function Show-TrackerUrlDialog {'https://www.youtube.com/playlist?list=PLTEST'}
function Show-TrackerAddModeDialog { $script:mode }
function Test-MusicRenamerGuiBusy { $false }
function Ensure-Tools {}
function Get-SelectedAuthenticationContext { @{Mode='None'} }
function Resolve-AuthenticationContextValue { @{Mode='None'} }
function Add-YtDlpAccessArguments {}
function Write-Log($message) { $script:messages.Add($message) }
function Start-GuiDownloadWork($request) {
    if($Script:GuiDownloadCoordinator.Auxiliary -or $Script:GuiDownloadCoordinator.Closing -or
        $Script:GuiDownloadCoordinator.Work -or $script:reject){return}
    $script:starts++
    $Script:GuiDownloadCoordinator.Work=@{Request=$request}
}
function Invoke-CapturedProcess($file,$arguments,$YtDlpUsePath) {
    if($script:bridgeTest){
        $competing=$null
        try { $competing=Enter-CookieBridgeDownloadLease } catch { $script:blocked++ }
        if($competing){$competing.Dispose();throw 'snapshot was unprotected'}
    }
    $id=$script:id
    $pos=[array]::IndexOf($arguments,'--download-archive')
    if($pos -ge 0){
        if($script:wrongId){$id='different'}
        if(!$script:empty){[IO.File]::AppendAllText($arguments[$pos+1],"youtube fresh`n")}
    }
    $entries=if($script:empty){'[]'}else{'[{"id":"fresh"}]'}
    @{ExitCode=0;Stdout=@(('{{"id":"{0}","title":"fixture","entries":{1}}}' -f $id,$entries))}
}
$Script:GuiDownloadCoordinator=@{Work=$null;Closing=$false;Auxiliary=$false}
$Script:DownloadState='Idle'
$trackAddButton=@{Enabled=$true};$form=@{IsDisposed=$false;Disposing=$false}
$folderBox=@{Text=$root};$qualityModeBox=@{SelectedItem='重新編碼'}
$qualityBox=@{SelectedItem='192K'};$formatBox=@{SelectedItem='opus'}
$messages=[Collections.Generic.List[string]]::new()
$id='PLTEST';$mode='Backfill';$confirm=$true;$starts=0
$paths=Get-TrackedPlaylistStatePaths $id
$archive=$paths.ArchivePath;$config=$paths.ConfigPath
& $click
$newOk=$starts -eq 1 -and [IO.File]::Exists($config) -and ![IO.File]::Exists($archive)
$Script:GuiDownloadCoordinator.Work=$null
[IO.File]::WriteAllText($archive,"# history`r`nyoutube old`r`n")
$original=(Get-FileHash $archive).Hash
& $click
$preserved=[IO.File]::Exists($archive) -and (Get-FileHash $archive).Hash -eq $original
"BackfillStarted=$newOk ArchivePreserved=$preserved"
Assert $newOk 'new backfill starts once after save, archive left to yt-dlp'
Assert ($preserved -and $starts -eq 2) 'existing archive SHA-256 preserved during backfill'
& $click
Assert ($starts -eq 2) 'busy click does not redispatch'
$Script:GuiDownloadCoordinator.Work=$null
$saved=(Get-FileHash $config).Hash
$confirm=$false
& $click
Assert ($starts -eq 2 -and (Get-FileHash $config).Hash -eq $saved -and (Get-FileHash $archive).Hash -eq $original) 'cancel replacement leaves both files intact'
$confirm=$true
$mode=$null
& $click
Assert ($starts -eq 2 -and (Get-FileHash $config).Hash -eq $saved) 'cancel mode does not save or start'
$mode='Backfill'
$ticket=Add-TrackedPlaylist 'fixture'
Start-SavedTrackerBackfill $ticket
$Script:GuiDownloadCoordinator.Work=$null
Start-SavedTrackerBackfill $ticket
Assert ($starts -eq 3) 'same callback consumed once even after worker exits'
$Script:GuiDownloadCoordinator.Closing=$true
Start-SavedTrackerBackfill @{Path=$config}
Assert ($starts -eq 3) 'closing blocks dispatch'
$Script:GuiDownloadCoordinator.Closing=$false
$reject=$true
$mode='Backfill'
& $click
Assert ($starts -eq 3 -and $messages[-1] -match '已儲存.*未啟動') 'worker rejection reports saved but not started'
$reject=$false
$saved=(Get-FileHash $config).Hash
$mode='FromNow'
$wrongId=$true
& $click
Assert ((Get-FileHash $archive).Hash -eq $original -and (Get-FileHash $config).Hash -eq $saved) 'identity mismatch before publication'
$wrongId=$false
& {
    function Publish-TrackerArchive { throw 'publish fault' }
    & $click
    Assert (($messages -match 'publish fault') -and (Get-FileHash $archive).Hash -eq $original -and
        (Get-FileHash $config).Hash -eq $saved) 'archive publication failure preserves both'
}
& {
    function Save-TrackedPlaylistConfiguration {
        $script:locked = & powershell.exe -NoProfile -Command "try { [IO.File]::Open('$Script:TrackedPlaylistsRoot\.tracker-state.lock','Open','ReadWrite','None').Dispose(); 'free' } catch { 'busy' }"
        throw 'save fault'
    }
    & $click
    Assert ($locked -eq 'busy' -and ($messages -match 'save fault') -and (Get-FileHash $archive).Hash -eq $original -and
        (Get-FileHash $config).Hash -eq $saved) 'cross-process lease held during save and existing bytes restored'
    $mode='Backfill'
    & $click
    Assert ($starts -eq 3 -and (Get-FileHash $archive).Hash -eq $original) 'failed save blocks backfill'
    $mode='FromNow'
    function Restore-TrackerArchive {
        $script:rollbackLocked = & powershell.exe -NoProfile -Command "try { [IO.File]::Open('$Script:TrackedPlaylistsRoot\.tracker-state.lock','Open','ReadWrite','None').Dispose(); 'free' } catch { 'busy' }"
        throw 'rollback fault'
    }
    & $click
    $bak=Get-ChildItem $Script:TrackedPlaylistsRoot -Filter '*.bak'
    Assert ($rollbackLocked -eq 'busy' -and ($messages -match 'save fault.*rollback fault.*\.bak') -and
        (Get-FileHash $bak.FullName).Hash -eq $original) 'incomplete recovery keeps original cause, rollback error and original backup under lock'
}
function Select-Fixture($key) {
    $script:id=$key
    $script:paths=Get-TrackedPlaylistStatePaths $key
    $script:archive=$paths.ArchivePath
    $script:config=$paths.ConfigPath
}
Select-Fixture 'PLNEW'
& {
    function Save-TrackedPlaylistConfiguration { throw 'new save fault' }
    & $click
    Assert (![IO.File]::Exists($archive) -and ![IO.File]::Exists($config)) 'new archive removed after failed config'
}
& $click
Assert ($starts -eq 3 -and [IO.File]::ReadAllText($archive) -eq "youtube fresh`n") 'from now creates archive without dispatch'
[IO.File]::Delete($archive)
& $click
Assert ([IO.File]::Exists($archive) -and $starts -eq 3) 'tracker missing archive initialized'
Select-Fixture 'PLORPHAN'
[IO.File]::WriteAllText($archive,"# old`r`nyoutube old")
& $click
Assert ([IO.File]::ReadAllText($archive) -ceq "# old`r`nyoutube old`nyoutube fresh`n" -and $starts -eq 3) 'orphan history retained before yt-dlp additions'
Select-Fixture 'PLEMPTY'
$empty=$true
& $click
Assert ([IO.File]::Exists($archive) -and (Get-Item $archive).Length -eq 0) 'empty playlist creates zero-byte archive'
$mode='Backfill'
& $click
Assert ((Get-Item $archive).Length -eq 0 -and $starts -eq 4) 'empty archive preserved for backfill'
Assert (@(Get-ChildItem $Script:TrackedPlaylistsRoot -Filter '*.tmp').Count -eq 0) 'staging files cleaned'

$Script:GuiDownloadCoordinator.Work=$null
$ticket=Add-TrackedPlaylist 'fixture'
foreach($bad in @($null,'',' ',(Join-Path $root 'missing.json'),(Get-TrackedPlaylistStatePaths 'PLNEW').ConfigPath)){
    $invalid=$ticket.Clone()
    $invalid.Path=$bad
    Start-SavedTrackerBackfill $invalid
    Assert (!$Script:GuiDownloadCoordinator.Work -and $messages[-1] -match '未啟動') 'invalid ticket never selects other trackers'
}
Start-TrackedPlaylistBatch -ConfigPaths @()
Assert (!$Script:GuiDownloadCoordinator.Work) 'explicit empty selection cannot run all'
Start-TrackedPlaylistBatch
Assert ($Script:GuiDownloadCoordinator.Work.Request.TrackerPaths.Count -gt 1) 'check all remains explicit'
$Script:GuiDownloadCoordinator.Work=$null
Start-SavedTrackerBackfill $ticket
$Script:GuiDownloadWorker=$Script:GuiDownloadCoordinator.Work
function Start-NextTrackedPlaylistCheck {}
function Publish-DownloadWorkerStatus {}
function Start-Download {
    $script:ran++
    [IO.File]::AppendAllText($paths.ArchivePath,"youtube next`n")
}
$ran=0
$bytes=[IO.File]::ReadAllBytes($config)
$c=Read-TrackedPlaylistConfiguration $config
$c.output_folder='replacement'
Save-TrackedPlaylistConfiguration $c $config
$changed=(Get-FileHash $config).Hash
Invoke-TrackedPlaylistCheck $config
Assert (!$ran -and (Get-FileHash $config).Hash -eq $changed -and $messages[-1] -match '未啟動') 'worker rejects replacement without timestamp write'
[IO.File]::Delete($config)
Invoke-TrackedPlaylistCheck $config
Assert (!$ran -and ![IO.File]::Exists($config) -and $messages[-1] -match '未啟動') 'removed tracker stays removed'
[IO.File]::WriteAllBytes($config,$bytes)
[IO.File]::WriteAllText($archive,'youtube old')
$lease=Enter-TrackedPlaylistStorage
try { Invoke-TrackedPlaylistCheck $config } finally { $lease.Dispose() }
Assert (!$ran -and $messages[-1] -match '未啟動') 'busy worker reports rejected backfill'
Invoke-TrackedPlaylistCheck $config
Assert ($ran -eq 1 -and [IO.File]::ReadAllText($archive) -ceq "youtube old`nyoutube next`n") 'worker separates unterminated line before append'
& {
    $body=(Get-Command Save-TrackedPlaylistConfiguration).Definition.Replace('[IO.File]::Delete($temporaryPath)',"throw 'cleanup fault'")
    . ([scriptblock]::Create("function Save-TrackedPlaylistConfiguration {$body}"))
    $c.playlist_title='committed'
    $stage="$archive.tmp"
    [IO.File]::WriteAllText($stage,"youtube committed`n")
    $lease=Enter-TrackedPlaylistStorage
    try { Save-TrackerInitialization $c $paths $lease $stage } finally { $lease.Dispose() }
    Assert ((Read-TrackedPlaylistConfiguration $config).playlist_title -eq 'committed' -and
        [IO.File]::ReadAllText($archive) -ceq "youtube committed`n") 'no cleanup of consumed JSON temp after commit'
}
& {
    $replace='[IO.File]::Replace($temporaryPath, $Path, [NullString]::Value)'
    $body=(Get-Command Save-TrackedPlaylistConfiguration).Definition.Replace($replace,"$replace; throw 'ambiguous replace'")
    . ([scriptblock]::Create("function Save-TrackedPlaylistConfiguration {$body}"))
    $stage="$archive.unknown.tmp"
    [IO.File]::WriteAllText($stage,"youtube updated`n")
    $lease=Enter-TrackedPlaylistStorage
    try { Save-TrackerInitialization $c $paths $lease $stage } catch { $reason=$_.Exception.Message } finally { $lease.Dispose() }
    Assert ($reason -match 'ambiguous replace.*\.bak' -and [IO.File]::ReadAllText($archive) -ceq "youtube updated`n" -and
        [IO.File]::ReadAllText("$stage.bak") -ceq "youtube committed`n") 'ambiguous publication retains both archive versions and original cause'
}
& {
    $save=(Get-Command Save-TrackedPlaylistConfiguration).ScriptBlock
    function Save-TrackedPlaylistConfiguration {
        $script:held=[IO.File]::Open("$stage.bak",'Open','Read','Read')
        & $save @args
    }
    $stage="$archive.locked.tmp"
    [IO.File]::WriteAllText($stage,"youtube final`n")
    $c.playlist_title='final'
    $lease=Enter-TrackedPlaylistStorage
    try { $warning=Save-TrackerInitialization $c $paths $lease $stage 3>&1 }
    finally { $lease.Dispose(); if ($script:held) { $script:held.Dispose() } }
    Assert ("$warning" -match 'locked.tmp.bak' -and (Read-TrackedPlaylistConfiguration $config).playlist_title -eq 'final' -and
        [IO.File]::ReadAllText($archive) -ceq "youtube final`n" -and [IO.File]::Exists("$stage.bak")) 'locked backup cleanup warns and leaves committed pair intact'
}
& {
    $script:bridgeTest=$true
    $script:blocked=0
    $script:mode='FromNow'
    $Script:GuiDownloadCoordinator.Work=$null
    function Get-SelectedAuthenticationContext { @{Mode='CookieBridge'} }
    function Enter-YtDlpUse { 'use' }
    function Exit-YtDlpUse {}
    function Resolve-AuthenticationContextValue {
        if(!$trackerLease.CanWrite -or !$bridgeLease.CanWrite){throw 'missing lease before authentication'}
        @{Mode='CookieBridge'}
    }
    Select-Fixture 'PLBRIDGE'
    & $click
    Assert ($script:blocked -eq 2 -and [IO.File]::Exists($config)) 'both initialization snapshots hold Bridge lease'
    (Enter-CookieBridgeDownloadLease).Dispose()
}
