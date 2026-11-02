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
foreach ($invalid in @('', '.', $folder, $file, (Join-Path $EvidenceRoot 'absent.ps1'))) {
    Reject {Assert-MusicRenamerGuiPath $invalid -Launcher} "reject launcher [$invalid]"
}

$launcher=Join-Path $folder "啟動 Music Renamer '100%' !^.ps1"
Write-Utf8 $launcher @'
param([string]$Folder)
[IO.File]::WriteAllText($env:B2_CAPTURE,($Folder | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
if ($env:B2_DELAY) { Start-Sleep -Milliseconds ([int]$env:B2_DELAY) }
if ($env:B2_RELEASE) {
    $deadline=[DateTime]::UtcNow.AddSeconds(15)
    while (-not [IO.File]::Exists($env:B2_RELEASE) -and [DateTime]::UtcNow -lt $deadline) {Start-Sleep -Milliseconds 25}
}
if ($env:B2_MARKER) { [IO.File]::WriteAllText($env:B2_MARKER,'finished') }
[Console]::Error.WriteLine('fixture diagnostic 中文')
exit 7
'@
$env:B2_CAPTURE=Join-Path $EvidenceRoot 'transport.json'
$priorLauncher=$env:YAD_RENAMER_GUI_LAUNCHER
$priorFolder=$env:YAD_RENAMER_GUI_FOLDER
$transport=@($EvidenceRoot,$folder,($folder+'\'),($folder+'\\'),[IO.Path]::GetPathRoot($folder),$literalFolder)
$transportEvidence=@()
foreach ($value in $transport) {
    $session.Child=Start-MusicRenamerGuiProcess $launcher $value
    $info=$session.Child.Process.StartInfo
    Assert ($info.FileName -eq (Join-Path ([Environment]::GetFolderPath('System')) 'WindowsPowerShell\v1.0\powershell.exe')) 'explicit PS 5.1 executable'
    Assert (-not $info.UseShellExecute -and $info.Arguments -notmatch 'ExecutionPolicy| -File ') 'fixed encoded transport, no policy override'
    $result=Await-Child $session
    $received=[IO.File]::ReadAllText($env:B2_CAPTURE) | ConvertFrom-Json
    Assert ($received -ceq $value) "exact PS transport [$value]"
    Assert ($result.ExitCode -eq 7 -and $result.Stderr.Contains('fixture diagnostic 中文')) 'child exit and UTF-8 diagnostics preserved'
    $transportEvidence+=@{caller=$value;received=$received;exit=$result.ExitCode;stderr=$result.Stderr}
}
Write-Utf8 (Join-Path $EvidenceRoot 'transport-evidence.json') ($transportEvidence | ConvertTo-Json -Depth 5)
Assert ($env:YAD_RENAMER_GUI_LAUNCHER -ceq $priorLauncher -and $env:YAD_RENAMER_GUI_FOLDER -ceq $priorFolder) 'parent transport environment unchanged'
Assert (-not (Test-Path -LiteralPath (Join-Path $EvidenceRoot 'absent'))) 'no implicit directory creation'
Reject {Start-MusicRenamerGuiProcess (Join-Path $EvidenceRoot 'missing.ps1') $folder} 'missing launcher startup fails'
$priorPolicy=$env:PSExecutionPolicyPreference
$priorCapture=$env:B2_CAPTURE
$policyCapture=Join-Path $EvidenceRoot 'policy-script-ran.json'
try {
    $env:PSExecutionPolicyPreference='Restricted'
    # Query the effective policy in a separate PS 5.1 child with the same
    # inherited process environment, not merely the requested environment value.
    $policyInfo=[Diagnostics.ProcessStartInfo]::new()
    $policyInfo.FileName=Join-Path ([Environment]::GetFolderPath('System')) 'WindowsPowerShell\v1.0\powershell.exe'
    $policyInfo.Arguments='-NoLogo -NoProfile -NonInteractive -Command Get-ExecutionPolicy'
    $policyInfo.UseShellExecute=$false;$policyInfo.CreateNoWindow=$true
    $policyInfo.RedirectStandardOutput=$true;$policyInfo.RedirectStandardError=$true
    $policyProcess=[Diagnostics.Process]::new();$policyProcess.StartInfo=$policyInfo
    try {
        [void]$policyProcess.Start()
        $policyOutput=$policyProcess.StandardOutput.ReadToEndAsync()
        $policyErrors=$policyProcess.StandardError.ReadToEndAsync()
        if (-not $policyProcess.WaitForExit(10000)) {throw 'Effective policy query timed out.'}
        $effectivePolicy=$policyOutput.GetAwaiter().GetResult().Trim()
        Assert ($policyProcess.ExitCode -eq 0 -and $effectivePolicy -eq 'Restricted' -and
            -not $policyErrors.GetAwaiter().GetResult()) 'PS 5.1 child effective policy is Restricted'
    } finally {$policyProcess.Dispose()}
    $env:B2_CAPTURE=$policyCapture
    $session.Child=Start-MusicRenamerGuiProcess $launcher $folder
} finally {
    $env:PSExecutionPolicyPreference=$priorPolicy
    $env:B2_CAPTURE=$priorCapture
}
$result=Await-Child $session
Assert ($result.ExitCode -eq 1) 'policy rejection exit differs from fixture exit 7'
Assert ($result.Stderr.Contains($launcher+' cannot be loaded because running scripts is disabled on this system.')) 'rejection diagnostic identifies policy and selected launcher'
Assert (-not (Test-Path -LiteralPath $policyCapture)) 'Restricted policy prevented the launcher first statement'
Write-Utf8 (Join-Path $EvidenceRoot 'policy-evidence.json') (@{
    effective_policy=$effectivePolicy;exit_code=$result.ExitCode;stderr=$result.Stderr
    launcher_executed=(Test-Path -LiteralPath $policyCapture)
} | ConvertTo-Json)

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
Initialize-MusicRenamerFolderHandoff
$form.Show()
function Select-MusicRenamerGuiLauncher { return $script:selection }
$script:selection=$null
$before=@(Get-ChildItem -LiteralPath $EvidenceRoot -Recurse).Count
Invoke-MusicRenamerFolderHandoff
Assert ($null -eq $Script:RenamerGuiSession.Child -and $Script:RenamerGuiSession.Launcher -eq '' -and -not $Script:RenamerGuiSession.Pending) 'selection cancel has no session effect'
Assert (@(Get-ChildItem -LiteralPath $EvidenceRoot -Recurse).Count -eq $before) 'selection cancel has no file effects'
$script:selection=$file
Invoke-MusicRenamerFolderHandoff
Assert ($null -eq $Script:RenamerGuiSession.Child -and $renamerFolderStatus.Text.Contains('啟動失敗')) 'invalid selection reports startup failure'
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
$productionStart=${function:Start-MusicRenamerGuiProcess}
function Start-MusicRenamerGuiProcess {throw 'fixture Process.Start failure'}
$script:selection=$launcher
Invoke-MusicRenamerFolderHandoff
Assert ($null -eq $Script:RenamerGuiSession.Child -and $startButton.Enabled -and $renamerFolderStatus.Text.Contains('fixture Process.Start failure')) 'process start exception releases admission and reports error'
Set-Item Function:Start-MusicRenamerGuiProcess $productionStart
$startButton.Enabled=$false
Invoke-MusicRenamerFolderHandoff
Assert ($null -eq $Script:RenamerGuiSession.Child) 'pre-job setup interval rejects handoff'
$startButton.Enabled=$true
$script:selection=$launcher
# Reentrant download attempts while picker owns admission must not reach pipeline.
function Select-MusicRenamerGuiLauncher {
    Start-Download; Start-TrackedPlaylistBatch
    return $script:selection
}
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
Assert ($renamerFolderStatus.Text.Contains('Exit Code=7') -and $renamerFolderStatus.Text.Contains('fixture diagnostic')) 'terminal exit/stderr visible outside download accounting'
Assert ($startButton.Enabled -and $trackCheckButton.Enabled -and $trackSelectedButton.Enabled -and $renamerFolderButton.Enabled) 'controls restored after terminal result'
Assert ($Script:RenamerGuiSession.Launcher -ceq $launcher -and (New-MusicRenamerGuiSession).Launcher -eq '') 'selection retained only within this session'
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

# Headless production startup in a relocated checkout: no normal settings touched.
$headless=Join-Path $EvidenceRoot 'headless'
$integration=Join-Path $headless 'integrations/music-renamer'
New-Item -ItemType Directory -Path $integration -Force | Out-Null
foreach ($name in @('YoutubeAudioDownloader.ps1','PlaylistTracker.ps1')) {Copy-Item -LiteralPath (Join-Path $repo $name) -Destination $headless}
foreach ($name in @('MusicRenamerSettings.psm1','MusicRenamerIntegration.psm1')) {Copy-Item -LiteralPath (Join-Path $repo "integrations/music-renamer/$name") -Destination $integration}
Write-Utf8 (Join-Path $integration 'MusicRenamerLauncher.ps1') "throw 'headless must not load launcher'"
$headlessResult=Join-Path $EvidenceRoot 'headless.json'
& powershell.exe -NoProfile -File (Join-Path $headless 'YoutubeAudioDownloader.ps1') -HeadlessTrackedConfig (Join-Path $headless 'missing.json') -HeadlessResultPath $headlessResult | Out-Null
$headlessEnvelope=[IO.File]::ReadAllText($headlessResult) | ConvertFrom-Json
Assert ($LASTEXITCODE -eq 1 -and -not $headlessEnvelope.winforms_loaded -and -not $headlessEnvelope.reason.Contains('headless must not load')) 'real headless path excludes WinForms and launcher'

# Full production GUI wiring in the same relocated checkout, then actual owner
# process exit while its independent Renamer child is still running.
foreach ($name in @('MusicRenamerLauncher.ps1','MusicRenamerGui.ps1')) {
    Copy-Item -LiteralPath (Join-Path $repo "integrations/music-renamer/$name") -Destination $integration
}
$owner=Join-Path $EvidenceRoot 'full-gui-owner.ps1'
Write-Utf8 $owner @'
param([string]$Folder)
$env:YAD_TEST_NO_SHOW='1'
. $env:B2_MAIN_COPY
$folderBox.Text=$Folder
function Select-MusicRenamerGuiLauncher {return $env:B2_SELECTED}
$form.Show()
$renamerFolderButton.PerformClick()
if ($null -eq $Script:RenamerGuiSession.Child) {throw 'production button did not launch child'}
if ($startButton.Enabled -or $trackCheckButton.Enabled -or $trackSelectedButton.Enabled) {throw 'production download controls not blocked'}
$visible=$form.RectangleToScreen($form.ClientRectangle)
$buttonBounds=[Drawing.Rectangle]::new($renamerFolderButton.PointToScreen([Drawing.Point]::Empty),$renamerFolderButton.Size)
if (-not $visible.Contains($buttonBounds)) {throw 'production handoff button clipped'}
$bitmap=[Drawing.Bitmap]::new($form.Width,$form.Height)
try {$form.DrawToBitmap($bitmap,$form.ClientRectangle);$bitmap.Save($env:B2_FULL_SCREENSHOT)} finally {$bitmap.Dispose()}
[IO.File]::WriteAllText($env:B2_CHILD_PID,[string]$Script:RenamerGuiSession.Child.Process.Id)
$form.Close();$form.Dispose()
exit 0
'@
$env:B2_MAIN_COPY=Join-Path $headless 'YoutubeAudioDownloader.ps1'
$env:B2_SELECTED=$launcher
$env:B2_FULL_SCREENSHOT=Join-Path $EvidenceRoot 'full-downloader-gui.png'
$env:B2_CHILD_PID=Join-Path $EvidenceRoot 'independent-child.pid'
$env:B2_RELEASE=Join-Path $EvidenceRoot 'release-independent-child'
$env:B2_MARKER=Join-Path $EvidenceRoot 'exited-owner-child-finished'
$session.Child=Start-MusicRenamerGuiProcess $owner $folder
$deadline=[DateTime]::UtcNow.AddSeconds(10)
while (-not $session.Child.Process.HasExited -and [DateTime]::UtcNow -lt $deadline) {Start-Sleep -Milliseconds 25}
$ownerExited=$session.Child.Process.HasExited
$alive=$false
if (Test-Path -LiteralPath $env:B2_CHILD_PID) {
    try {
        $independent=[Diagnostics.Process]::GetProcessById([int][IO.File]::ReadAllText($env:B2_CHILD_PID))
        $alive=-not $independent.HasExited
    } catch { $alive=$false }
}
# Release even if the assertion below fails; do not leave a fixture waiting.
[IO.File]::WriteAllText($env:B2_RELEASE,'release')
$result=Await-Child $session
Assert ($result.ExitCode -eq 0) ('full GUI production wiring and owner process exit: '+$result.Stderr)
Assert $ownerExited 'actual Downloader owner process exits before child is released'
Assert $alive 'Renamer child survives actual Downloader owner process exit'
try {
    Assert ($independent.WaitForExit(15000)) 'independent child exits naturally within bound'
} finally {$independent.Dispose()}
Assert (Test-Path -LiteralPath $env:B2_MARKER) 'independent child completed after parent exit'
Remove-Item Env:B2_MARKER,Env:B2_RELEASE

if ($RenamerRoot) {
    # Formal B1 launcher + Python validation + native Qt, using committed test-only instrumentation.
    $bootstrap=Join-Path $EvidenceRoot 'bootstrap'
    New-Item -ItemType Directory -Path $bootstrap | Out-Null
    Copy-Item -LiteralPath (Join-Path $RenamerRoot 'tests/startup_folder_probe.py') -Destination (Join-Path $bootstrap 'sitecustomize.py')
    $env:PYTHONPATH=$bootstrap+[IO.Path]::PathSeparator+(Join-Path $RenamerRoot 'src')
    $env:PYTHONDONTWRITEBYTECODE='1';$env:QT_QPA_PLATFORM='windows'
    $env:MUSIC_RENAMER_B1_FOLDER=$folder
    $official=Join-Path $RenamerRoot '啟動 Music Renamer.ps1'
    $native=@()
    foreach ($value in @($folder,($folder+'\'),($folder+'\\'),[IO.Path]::GetPathRoot($folder),$literalFolder)) {
        $env:MUSIC_RENAMER_B1_CAPTURE_ONLY='1'
        $env:MUSIC_RENAMER_B1_RESULT=Join-Path $EvidenceRoot ('argv-'+[guid]::NewGuid().ToString('N')+'.json')
        $session.Child=Start-MusicRenamerGuiProcess $official $value
        $result=Await-Child $session
        $received=[IO.File]::ReadAllText($env:MUSIC_RENAMER_B1_RESULT) | ConvertFrom-Json
        Assert ($result.ExitCode -eq 0 -and $received.argv.Count -eq 2 -and $received.argv[1] -ceq $value) "official B1 Python argv exact [$value]"
        $native+=@{caller=$value;received=$received;exit=$result.ExitCode}
    }
    Remove-Item Env:MUSIC_RENAMER_B1_CAPTURE_ONLY
    $env:MUSIC_RENAMER_B1_RESULT=Join-Path $EvidenceRoot 'native-gui.json'
    $session.Child=Start-MusicRenamerGuiProcess $official ($folder+'\')
    $result=Await-Child $session
    $gui=[IO.File]::ReadAllText($env:MUSIC_RENAMER_B1_RESULT) | ConvertFrom-Json
    Assert ($result.ExitCode -eq 0 -and $gui.platform -eq 'windows' -and $gui.folder -ceq $folder -and $gui.no_operations -and $gui.closed) 'official B1 native GUI selects folder, no operations, closes'
    # Bypass admission only in an isolated transport probe to test real app rejection.
    $invalidLauncher=Join-Path $EvidenceRoot 'invalid-folder-probe.ps1'
    Write-Utf8 $invalidLauncher @'
param([string]$Folder)
& $env:B2_OFFICIAL -Folder $env:B2_INVALID
exit $LASTEXITCODE
'@
    $env:B2_OFFICIAL=$official
    $validation=@()
    foreach ($value in @('.',(Join-Path $EvidenceRoot 'missing-directory'),$file,'')) {
        $env:B2_INVALID=$value
        $env:MUSIC_RENAMER_B1_RESULT=Join-Path $EvidenceRoot ('not-created-'+[guid]::NewGuid().ToString('N')+'.json')
        $session.Child=Start-MusicRenamerGuiProcess $invalidLauncher $folder
        $result=Await-Child $session
        Assert ($result.ExitCode -eq 2 -and $result.Stderr.Contains('existing absolute directory') -and -not (Test-Path -LiteralPath $env:MUSIC_RENAMER_B1_RESULT)) 'real Python rejects invalid path before GUI'
        $validation+=@{input=$value;exit=$result.ExitCode;stderr=$result.Stderr}
    }
    Write-Utf8 (Join-Path $EvidenceRoot 'python-argv-evidence.json') ($native | ConvertTo-Json -Depth 8)
    Write-Utf8 (Join-Path $EvidenceRoot 'python-validation-evidence.json') ($validation | ConvertTo-Json -Depth 5)
}
Assert (@(Get-ChildItem -LiteralPath $env:APPDATA -Recurse).Count -eq 0) 'isolated APPDATA unchanged'
Write-Utf8 (Join-Path $EvidenceRoot 'summary.json') (@{checks=$checks;status='PASS';native=[bool]$RenamerRoot;ps_version=$PSVersionTable.PSVersion.ToString()} | ConvertTo-Json)
Write-Output "B2 PASS: $checks assertions; evidence=$EvidenceRoot"
