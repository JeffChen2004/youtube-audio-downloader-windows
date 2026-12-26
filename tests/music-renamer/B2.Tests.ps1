param(
    [Parameter(Mandatory=$true)][string]$EvidenceRoot,
    [string]$RenamerRoot
)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$helper=Join-Path $repo 'integrations/music-renamer/MusicRenamerLauncher.ps1'
New-Item -ItemType Directory -Path $EvidenceRoot -ErrorAction Stop | Out-Null
foreach ($key in @('APPDATA','LOCALAPPDATA','TEMP','TMP')) {
    $path=Join-Path $EvidenceRoot $key
    New-Item -ItemType Directory -Path $path | Out-Null
    [Environment]::SetEnvironmentVariable($key,$path,'Process')
}
. $helper
$script:checks=0
function Assert($Condition,[string]$Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
    $script:checks++
    Write-Output "PASS: $Message"
}
function Reject([scriptblock]$Action,[string]$Message) {
    $caught=$false
    try { & $Action | Out-Null } catch { $caught=$true }
    Assert $caught $Message
}
function Await-Child($Session) {
    $deadline=[DateTime]::UtcNow.AddSeconds(30)
    do {
        $result=Receive-MusicRenamerGuiExit $Session
        if ($null -ne $result) { return $result }
        Start-Sleep -Milliseconds 20
    } while ([DateTime]::UtcNow -lt $deadline)
    throw 'Child did not finish within 30 seconds (not killed).'
}
function Write-Utf8([string]$Path,[string]$Text) {
    [IO.File]::WriteAllText($Path,$Text,[Text.UTF8Encoding]::new($true))
}
$session=New-MusicRenamerGuiSession
Assert (-not ([AppDomain]::CurrentDomain.GetAssemblies().GetName().Name -contains 'System.Windows.Forms')) 'helper has no WinForms load side effect'
Assert ($session.Mode -eq 'Exe' -and $session.Path -eq '' -and $session.SettingsError -eq '') 'first run defaults to recommended EXE mode without guessing a path'
foreach ($state in @('Idle','Running','Paused','Stopping')) {
    Assert ((Test-MusicRenamerGuiAdmission $session $state $null $false 0) -eq ($state -eq 'Idle')) "admission state $state"
}
Assert (-not (Test-MusicRenamerGuiAdmission $session Idle ([pscustomobject]@{HasExited=$false}) $false 0)) 'active process rejects'
Assert (Test-MusicRenamerGuiAdmission $session Idle ([pscustomobject]@{HasExited=$true}) $false 0) 'exited process admits'
Assert (-not (Test-MusicRenamerGuiAdmission $session Idle $null $true 0)) 'tracker batch rejects'
Assert (-not (Test-MusicRenamerGuiAdmission $session Idle $null $false 1)) 'queued tracker rejects'
$session.Pending=$true
Assert (-not (Test-MusicRenamerGuiAdmission $session Idle $null $false 0)) 'pending selection rejects reentry'
$session.Pending=$false
$session.Child=[pscustomobject]@{}
Assert (-not (Test-MusicRenamerGuiAdmission $session Idle $null $false 0)) 'child ownership rejects duplicate even before exit drain'
$session.Child=$null

$folder=Join-Path $EvidenceRoot "中文 歌曲 & (demo) ! 100% ^ '單引號'"
New-Item -ItemType Directory -Path $folder | Out-Null
$literalFolder=Join-Path $EvidenceRoot '%PATH% $(not-code) `literal [data]'
[void][IO.Directory]::CreateDirectory($literalFolder)
$file=Join-Path $EvidenceRoot 'file.txt';Write-Utf8 $file 'fixture'
foreach ($invalid in @('', ' ', '.', 'C:relative', '\root-relative', (Join-Path $EvidenceRoot 'absent'), $file)) {
    Reject {Assert-MusicRenamerGuiPath $invalid} "reject folder [$invalid]"
}
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'YoutubeAudioDownloader.ps1'),[ref]$tokens,[ref]$errors)
Assert ($errors.Count -eq 0) 'Downloader parser'
$encoder=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'ConvertTo-ProcessArgument'},$true)
. ([scriptblock]::Create($encoder.Extent.Text))
Reject {Assert-MusicRenamerGuiPath 'C:\invalid"folder'} 'literal double quote is not a valid Windows folder'

$portable=Join-Path $EvidenceRoot 'portable fixture'
[void][IO.Directory]::CreateDirectory($portable)
$fakeExe=Join-Path $portable 'MusicRenamer.exe'
Copy-Item -LiteralPath (Join-Path ([Environment]::SystemDirectory) 'where.exe') -Destination $fakeExe
Assert ((Resolve-MusicRenamerExecutable $fakeExe) -ceq $fakeExe) 'explicit MusicRenamer.exe accepted'
Reject {Resolve-MusicRenamerExecutable (Join-Path $portable 'Other.exe')} 'unknown executable name rejected'
Reject {Resolve-MusicRenamerExecutable (Join-Path $EvidenceRoot 'missing\MusicRenamer.exe')} 'missing executable rejected'
Save-MusicRenamerLauncherSettings Exe $fakeExe
$saved=Read-MusicRenamerLauncherSettings
Assert ($saved.Mode -eq 'Exe' -and $saved.Path -ceq $fakeExe) 'EXE mode and path persist in isolated APPDATA'
$session.Child=Start-MusicRenamerExeProcess $fakeExe $folder
$exeInfo=$session.Child.Process.StartInfo
Assert ($exeInfo.FileName -ceq $fakeExe -and -not $exeInfo.UseShellExecute -and $exeInfo.WorkingDirectory -ceq $portable) 'EXE launches directly without shell or discovery'
Assert ($exeInfo.Arguments -ceq ('--folder '+(ConvertTo-ProcessArgument $folder))) 'EXE uses Windows-safe folder argument quoting'
[void](Await-Child $session)

$checkout=Join-Path $EvidenceRoot 'fixture checkout 中文'
$project=Join-Path $checkout 'src/music_renamer_gui'
[void][IO.Directory]::CreateDirectory($project)
Write-Utf8 (Join-Path $checkout 'pyproject.toml') '[project]'
Write-Utf8 (Join-Path $project '__main__.py') '# checkout marker'
Reject {Resolve-MusicRenamerGuiPython (Join-Path $EvidenceRoot 'missing')} 'missing checkout rejects'
Reject {Resolve-MusicRenamerGuiPython $folder} 'wrong checkout structure rejects'
Reject {Resolve-MusicRenamerGuiPython $checkout} 'missing venv rejects'
$fixturePython=if($RenamerRoot){Join-Path $RenamerRoot '.venv/Scripts/python.exe'}else{(Get-Command python -CommandType Application -ErrorAction Stop).Source}
& $fixturePython -I -B -m venv --without-pip (Join-Path $checkout '.venv')
Assert ($LASTEXITCODE -eq 0) 'isolated fixture venv created'
$python=Resolve-MusicRenamerGuiPython $checkout
Assert ($python -ceq (Join-Path $checkout '.venv\Scripts\python.exe')) 'explicit checkout Python'
$session.Child=Start-MusicRenamerGuiProcess $checkout $folder
$result=Await-Child $session
Assert ($result.ExitCode -ne 0 -and $result.Stderr.Contains('No module named music_renamer_gui')) 'uninstalled GUI module fails through child diagnostics'
$fixtureModule=Join-Path $checkout '.venv/Lib/site-packages/music_renamer_gui'
[void][IO.Directory]::CreateDirectory($fixtureModule)
[IO.File]::WriteAllText((Join-Path $fixtureModule '__main__.py'), @"
import json
import os
import sys
import time
from pathlib import Path

Path(os.environ['B2_CAPTURE']).write_text(json.dumps(sys.argv[1:]), encoding='utf-8')
if os.getenv('B2_OWNER_READY'):
    Path(os.environ['B2_OWNER_READY']).touch()
    deadline = time.monotonic() + 18
    while not Path(os.environ['B2_OWNER_RELEASE']).exists():
        if time.monotonic() >= deadline:
            sys.exit(8)
        time.sleep(0.025)
    Path(os.environ['B2_OWNER_DONE']).touch()
    sys.exit(0)
time.sleep(int(os.getenv('B2_DELAY', '0')) / 1000)
if os.getenv('B2_MARKER'):
    Path(os.environ['B2_MARKER']).write_text('finished', encoding='utf-8')
print(f"utf8_mode={sys.flags.utf8_mode}; stderr={sys.stderr.encoding}", file=sys.stderr)
print("中文診斷：資料夾啟動失敗", file=sys.stderr)
sys.exit(7)
"@, [Text.UTF8Encoding]::new($false))
$env:B2_CAPTURE=Join-Path $EvidenceRoot 'transport.json'
foreach ($value in @($EvidenceRoot,$folder,($folder+'\'),($folder+'\\'),[IO.Path]::GetPathRoot($folder),$literalFolder)) {
    $session.Child=Start-MusicRenamerGuiProcess $checkout $value
    $info=$session.Child.Process.StartInfo
    Assert ($info.FileName -ceq $python -and -not $info.UseShellExecute -and $info.Arguments.StartsWith('-I -B -X utf8 -m music_renamer_gui --folder ')) 'direct Python, fixed entry, no shell or B1 script'
    $result=Await-Child $session
    $received=([IO.File]::ReadAllText($env:B2_CAPTURE) | ConvertFrom-Json)
    Assert ($received.Count -eq 2 -and $received[0] -ceq '--folder' -and $received[1] -ceq $value) "exact Python argv [$value]"
    Assert ($result.ExitCode -eq 7 -and $result.Stderr.Contains('中文診斷：資料夾啟動失敗') -and $result.Stderr.Contains('utf8_mode=1; stderr=utf-8')) 'child exit and UTF-8 diagnostics preserved'
}
Assert (-not (Test-Path -LiteralPath (Join-Path $EvidenceRoot 'absent'))) 'no implicit directory creation'

# Exercise real production click handler, controls, process, and WinForms timer.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$form=[System.Windows.Forms.Form]@{Width=980;Height=400;Text='B2 isolated acceptance'}
$buttonLine=[System.Windows.Forms.FlowLayoutPanel]@{Dock='Fill';AutoSize=$true}
$form.Controls.Add($buttonLine)
$startButton=[System.Windows.Forms.Button]@{Text='Start';Enabled=$true}
$trackCheckButton=[System.Windows.Forms.Button]@{Enabled=$true}
$trackSelectedButton=[System.Windows.Forms.Button]@{Enabled=$true}
$folderBox=[System.Windows.Forms.TextBox]@{Text=$folder}
$buttonLine.Controls.AddRange(@($folderBox,$startButton,$trackCheckButton,$trackSelectedButton))
$Script:HeadlessMode=$false;$Script:DownloadState='Idle';$Script:ActiveProcess=$null
$Script:TrackerBatchActive=$false;$Script:TrackedPlaylistQueue=[Collections.Generic.Queue[object]]::new()
$Script:DownloadCancelled=$false
$Script:messages=[Collections.Generic.List[string]]::new()
function Write-Log([string]$Message) { $Script:messages.Add($Message) }
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'YoutubeAudioDownloader.ps1'),[ref]$tokens,[ref]$errors)
Assert ($errors.Count -eq 0) 'Downloader parser'
foreach ($name in @('Start-Download','Start-TrackedPlaylistBatch')) {
    $fn=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}
$handoffButton=[System.Windows.Forms.Button]@{Text='Music Renamer';AutoSize=$true}
$handoffStatus=[System.Windows.Forms.Label]@{AutoSize=$true}
$settingsButton=[System.Windows.Forms.Button]@{Text='Settings';AutoSize=$true}
$settingsStatus=[System.Windows.Forms.Label]@{AutoSize=$true}
$buttonLine.Controls.AddRange(@($handoffButton,$handoffStatus,$settingsButton,$settingsStatus))
[IO.File]::Delete((Get-MusicRenamerLauncherSettingsPath))
Initialize-MusicRenamerFolderHandoff $handoffButton $handoffStatus $settingsButton $settingsStatus
$form.Show()
$productionSettingsDialog=${function:Show-MusicRenamerSettingsDialog}
function Show-MusicRenamerSettingsDialog { return $false }
$before=@(Get-ChildItem -LiteralPath $EvidenceRoot -Recurse).Count
Invoke-MusicRenamerFolderHandoff
Assert ($null -eq $Script:RenamerGuiSession.Child -and $Script:RenamerGuiSession.Path -eq '' -and -not $Script:RenamerGuiSession.Pending -and $handoffStatus.Text.Contains('已取消設定')) 'first-run settings cancellation has no session effect'
Assert (@(Get-ChildItem -LiteralPath $EvidenceRoot -Recurse).Count -eq $before) 'selection cancel has no file effects'
Set-Item Function:Show-MusicRenamerSettingsDialog $productionSettingsDialog
Save-MusicRenamerLauncherSettings Source $checkout
$Script:RenamerGuiSession=New-MusicRenamerGuiSession
Assert ($Script:RenamerGuiSession.Mode -eq 'Source' -and $Script:RenamerGuiSession.Path -ceq $checkout) 'Source checkout mode persists and reloads'
$Script:RenamerGuiSession.Mode='Exe';$Script:RenamerGuiSession.Path=Join-Path $EvidenceRoot 'gone\MusicRenamer.exe'
function Show-MusicRenamerSettingsDialog { return $false }
Invoke-MusicRenamerFolderHandoff
Assert ($null -eq $Script:RenamerGuiSession.Child -and $settingsStatus.Text.Contains('設定路徑已失效')) 'missing persisted path is explicit and does not launch'
Set-Item Function:Show-MusicRenamerSettingsDialog $productionSettingsDialog
$Script:RenamerGuiSession.Mode='Source';$Script:RenamerGuiSession.Path=$checkout
foreach ($state in @('Running','Paused','Stopping')) {
    $Script:DownloadState=$state
    Update-MusicRenamerGuiControls
    Assert (-not $renamerFolderButton.Enabled) "button disabled $state"
    Invoke-MusicRenamerFolderHandoff
    Assert ($null -eq $Script:RenamerGuiSession.Child) "handler independently rejects $state"
}
$Script:DownloadState='Idle'
foreach ($case in @('active','batch','queue')) {
    $Script:ActiveProcess=if($case -eq 'active'){[pscustomobject]@{HasExited=$false}}else{$null}
    $Script:TrackerBatchActive=$case -eq 'batch'
    if ($case -eq 'queue') { $Script:TrackedPlaylistQueue.Enqueue('fixture') }
    Update-MusicRenamerGuiControls
    Assert (-not $renamerFolderButton.Enabled) "button disabled $case"
    Invoke-MusicRenamerFolderHandoff
    Assert ($null -eq $Script:RenamerGuiSession.Child) "click handler rejects $case"
    $Script:ActiveProcess=$null;$Script:TrackerBatchActive=$false;$Script:TrackedPlaylistQueue.Clear()
}
$folderBox.Text='.'
Invoke-MusicRenamerFolderHandoff
Assert ($null -eq $Script:RenamerGuiSession.Child -and $folderBox.Text -eq '.') 'click rejects relative folder without changing input'
$folderBox.Text=$folder
$productionStart=${function:Start-MusicRenamerConfiguredProcess}
function Start-MusicRenamerConfiguredProcess {throw 'fixture Process.Start failure'}
Invoke-MusicRenamerFolderHandoff
Assert ($null -eq $Script:RenamerGuiSession.Child -and $startButton.Enabled -and $renamerFolderStatus.Text.Contains('fixture Process.Start failure')) 'process start exception releases admission and reports error'
Set-Item Function:Start-MusicRenamerConfiguredProcess $productionStart
$startButton.Enabled=$false
Invoke-MusicRenamerFolderHandoff
Assert ($null -eq $Script:RenamerGuiSession.Child) 'pre-job setup interval rejects handoff'
$startButton.Enabled=$true
# Reentrant download attempts while picker owns admission must not reach pipeline.
function Show-MusicRenamerSettingsDialog {
    Start-Download; Start-TrackedPlaylistBatch
    $Script:RenamerGuiSession.Mode='Source';$Script:RenamerGuiSession.Path=$checkout
    return $true
}
$Script:RenamerGuiSession.Path=''
$env:B2_DELAY='800'
$folderSnapshot=$folderBox.Text
Invoke-MusicRenamerFolderHandoff
Assert ($null -ne $Script:RenamerGuiSession.Child -and -not $startButton.Enabled -and -not $trackCheckButton.Enabled -and -not $trackSelectedButton.Enabled) 'real child disables download and tracker starts'
$owned=$Script:RenamerGuiSession.Child
Invoke-MusicRenamerFolderHandoff
Start-Download;Start-TrackedPlaylistBatch
Assert ($Script:RenamerGuiSession.Child -eq $owned) 'duplicate click and direct download handlers preserve child ownership'
Assert ($Script:DownloadState -eq 'Idle' -and -not $Script:TrackerBatchActive -and -not $Script:DownloadCancelled -and $null -eq $Script:ActiveProcess -and $Script:TrackedPlaylistQueue.Count -eq 0) 'handoff never enters or mutates download pipeline/accounting'
Assert ($folderBox.Text -ceq $folderSnapshot) 'input folder unchanged'
$script:heartbeat=0
$heartbeatTimer=[Windows.Forms.Timer]::new();$heartbeatTimer.Interval=25
$heartbeatTimer.Add_Tick({$script:heartbeat++});$heartbeatTimer.Start()
$deadline=[DateTime]::UtcNow.AddSeconds(20)
while ($null -ne $Script:RenamerGuiSession.Child -and [DateTime]::UtcNow -lt $deadline) {
    [Windows.Forms.Application]::DoEvents();Start-Sleep -Milliseconds 10
}
$heartbeatTimer.Stop();$heartbeatTimer.Dispose()
Assert ($null -eq $Script:RenamerGuiSession.Child -and $heartbeat -gt 5) 'responsive UI heartbeat and production exit timer'
Assert ($renamerFolderStatus.Text.Contains('Exit Code=7') -and $renamerFolderStatus.Text.Contains('中文診斷：資料夾啟動失敗')) 'terminal exit/stderr visible outside download accounting'
Assert ($startButton.Enabled -and $trackCheckButton.Enabled -and $trackSelectedButton.Enabled -and $renamerFolderButton.Enabled) 'controls restored after terminal result'
Assert ((New-MusicRenamerGuiSession).Path -ceq $checkout) 'saved Source checkout survives a new session'
$bitmap=[Drawing.Bitmap]::new($form.Width,$form.Height)
try {$form.DrawToBitmap($bitmap,$form.ClientRectangle);$bitmap.Save((Join-Path $EvidenceRoot 'downloader-handoff.png'))} finally {$bitmap.Dispose()}
# Closing the real owning form stops polling, but does not stop the child.
$env:B2_DELAY='1800';$env:B2_MARKER=Join-Path $EvidenceRoot 'closed-owner-child-finished'
Invoke-MusicRenamerFolderHandoff
$child=$Script:RenamerGuiSession.Child
$form.Close();$form.Dispose()
Assert (-not $child.Process.HasExited) 'Downloader form close leaves child alive'
$result=Await-Child $Script:RenamerGuiSession
Assert (Test-Path -LiteralPath $env:B2_MARKER) 'child completes naturally after owner form closes'
Remove-Item Env:B2_MARKER,Env:B2_DELAY

# The fixture waits for release after signaling readiness, so owner exit cannot
# pass merely because the child happened to finish first.
$ownerRoot=Join-Path $EvidenceRoot 'owner-process'
[void][IO.Directory]::CreateDirectory($ownerRoot)
$ownerCode=@'
$ErrorActionPreference='Stop'
. ([scriptblock]::Create([IO.File]::ReadAllText($env:B2_OWNER_HELPER)))
. ([scriptblock]::Create($env:B2_OWNER_ENCODER))
$child=Start-MusicRenamerGuiProcess $env:B2_OWNER_CHECKOUT $env:B2_OWNER_FOLDER
[IO.File]::WriteAllText($env:B2_OWNER_PID,[string]$child.Process.Id)
$deadline=[DateTime]::UtcNow.AddSeconds(10)
while (-not [IO.File]::Exists($env:B2_OWNER_READY)) {
    if ($child.Process.HasExited -or [DateTime]::UtcNow -ge $deadline) { exit 1 }
    Start-Sleep -Milliseconds 25
}
exit 0
'@
$ownerInfo=[Diagnostics.ProcessStartInfo]::new()
$ownerInfo.FileName=Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$ownerInfo.Arguments='-NoProfile -NonInteractive -EncodedCommand '+[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($ownerCode))
$ownerInfo.UseShellExecute=$false
$ownerInfo.CreateNoWindow=$true
$ownerInfo.EnvironmentVariables['B2_OWNER_HELPER']=$helper
$ownerInfo.EnvironmentVariables['B2_OWNER_ENCODER']=$encoder.Extent.Text
$ownerInfo.EnvironmentVariables['B2_OWNER_CHECKOUT']=$checkout
$ownerInfo.EnvironmentVariables['B2_OWNER_FOLDER']=$folder
foreach ($name in 'PID','READY','RELEASE','DONE') {
    $ownerInfo.EnvironmentVariables["B2_OWNER_$name"]=Join-Path $ownerRoot $name
}
$owner=$null;$independent=$null
try {
    $owner=[Diagnostics.Process]::Start($ownerInfo)
    Assert ($owner.WaitForExit(12000) -and $owner.ExitCode -eq 0) 'independent Downloader owner exits normally after child startup'
    Assert (Test-Path -LiteralPath (Join-Path $ownerRoot 'READY')) 'Python fixture reached its ready handshake'
    $independent=[Diagnostics.Process]::GetProcessById([int][IO.File]::ReadAllText((Join-Path $ownerRoot 'PID')))
    [void]$independent.Handle
    Assert (-not $independent.HasExited) 'Renamer child survives actual owner process exit'
    [IO.File]::WriteAllText((Join-Path $ownerRoot 'RELEASE'),'release')
    Assert ($independent.WaitForExit(8000) -and $independent.ExitCode -eq 0 -and
        (Test-Path -LiteralPath (Join-Path $ownerRoot 'DONE'))) 'independent child completes normally after release'
} finally {
    [IO.File]::WriteAllText((Join-Path $ownerRoot 'RELEASE'),'release')
    if ($owner) {
        if (-not $owner.WaitForExit(2000)) { $owner.Kill(); [void]$owner.WaitForExit(3000) }
        $owner.Dispose()
    }
    if (-not $independent -and [IO.File]::Exists((Join-Path $ownerRoot 'PID'))) {
        try { $independent=[Diagnostics.Process]::GetProcessById([int][IO.File]::ReadAllText((Join-Path $ownerRoot 'PID'))) }
        catch [ArgumentException] { } # Already exited.
    }
    if ($independent) {
        if (-not $independent.WaitForExit(3000)) { $independent.Kill(); [void]$independent.WaitForExit(3000) }
        $independent.Dispose()
    }
}

# Headless production startup in a relocated checkout: no normal settings touched.
$headless=Join-Path $EvidenceRoot 'headless'
$integration=Join-Path $headless 'integrations/music-renamer'
New-Item -ItemType Directory -Path $integration -Force | Out-Null
foreach ($name in @('YoutubeAudioDownloader.ps1','LogPrivacy.ps1','PlaylistTracker.ps1','YtDlpVersionManager.ps1')) {Copy-Item -LiteralPath (Join-Path $repo $name) -Destination $headless}
Write-Utf8 (Join-Path $integration 'MusicRenamerLauncher.ps1') "throw 'headless must not load launcher'"
$headlessResult=Join-Path $EvidenceRoot 'headless.json'
& powershell.exe -NoProfile -File (Join-Path $headless 'YoutubeAudioDownloader.ps1') -HeadlessTrackedConfig (Join-Path $headless 'missing.json') -HeadlessResultPath $headlessResult | Out-Null
$headlessEnvelope=[IO.File]::ReadAllText($headlessResult) | ConvertFrom-Json
Assert ($LASTEXITCODE -eq 1 -and -not $headlessEnvelope.winforms_loaded -and -not $headlessEnvelope.reason.Contains('headless must not load')) 'real headless path excludes WinForms and launcher'

$appDataFiles=@(Get-ChildItem -LiteralPath $env:APPDATA -File -Recurse)
Assert ($appDataFiles.Count -eq 1 -and $appDataFiles[0].FullName -ceq (Get-MusicRenamerLauncherSettingsPath)) 'isolated APPDATA contains only explicit Renamer launcher setting'
Write-Utf8 (Join-Path $EvidenceRoot 'summary.json') (@{checks=$checks;status='PASS';native=$false;ps_version=$PSVersionTable.PSVersion.ToString()} | ConvertTo-Json)
Write-Output "B2 PASS: $checks assertions; evidence=$EvidenceRoot"
