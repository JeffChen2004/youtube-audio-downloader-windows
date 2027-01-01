# Windows PowerShell 5.1 -STA. Only a private synthetic tree; no real registration.
param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
[void](New-Item -ItemType Directory -Path $EvidenceRoot)
foreach($var in 'TEMP','TMP','APPDATA','LOCALAPPDATA'){
    $dir=[IO.Directory]::CreateDirectory((Join-Path $EvidenceRoot $var))
    [Environment]::SetEnvironmentVariable($var,$dir.FullName,'Process')
}
$app=Join-Path $EvidenceRoot 'app'
[void][IO.Directory]::CreateDirectory("$app\integrations\music-renamer")
foreach($file in 'YoutubeAudioDownloader.ps1','DownloaderGuiStyle.ps1','DownloaderGuiLayout.ps1','DownloaderGuiWork.ps1','LogPrivacy.ps1','PlaylistTracker.ps1','YtDlpVersionManager.ps1','YtDlpVersionTasks.ps1','YtDlpVersionGui.ps1','CookieBridgeGui.ps1','CookieBridgeManagement.ps1','integrations/music-renamer/MusicRenamerLauncher.ps1'){
    Copy-Item -LiteralPath "$repo\$file" -Destination "$app\$file"
}
[IO.File]::WriteAllText("$app\PlaylistMonitorTask.ps1",'param([switch]$Status) if (!$Status) {exit 2}; "Task Exists: False"')
$env:YAD_TEST_NO_SHOW='1'
$env:COOKIE_BRIDGE_ROOT=$app
. "$app\YoutubeAudioDownloader.ps1"
function Start-YtDlpVersionWork {}
function Assert-Notification($ok,$label){if(!$ok){throw $label};Write-Output "PASS $label"}
function Start-TestWatcher {
    $psi=[Diagnostics.ProcessStartInfo]::new("$app\test-host.exe","chrome-extension://$extensionId/")
    $psi.UseShellExecute=$false
    $psi.CreateNoWindow=$true
    $psi.RedirectStandardInput=$true
    $psi.RedirectStandardOutput=$true
    $psi.RedirectStandardError=$true
    # StandardInput must not prefix Chrome's binary length with a UTF-8 BOM.
    $original=[Console]::InputEncoding
    try {
        [Console]::InputEncoding=[Text.UTF8Encoding]::new($false)
        $proc=[Diagnostics.Process]::Start($psi)
    } finally { [Console]::InputEncoding=$original }
    $script:children.Add($proc)
    $wire=[Text.Encoding]::UTF8.GetBytes('{"type":"watch","version":1}')
    $writer=[IO.BinaryWriter]::new($proc.StandardInput.BaseStream)
    $writer.Write([int]$wire.Length)
    $writer.Write($wire)
    $writer.Flush()
    return $proc
}
function Wait-Watching($proc,$expected='watching'){
    $stream=$proc.StandardOutput.BaseStream
    $buffer=[byte[]]::new(128)
    $offset=0
    while($offset -lt 4 -or $offset -lt 4+[BitConverter]::ToInt32($buffer,0)){
        $read=$stream.ReadAsync($buffer,$offset,$buffer.Length-$offset)
        if(!$read.Wait(5000) -or !$read.Result){throw 'watch handshake'}
        $offset+=$read.Result
    }
    $reply=[Text.Encoding]::UTF8.GetString($buffer,4,$offset-4)|ConvertFrom-Json
    if($reply.type -ne $expected -or @($reply.PSObject.Properties).Count -ne 1){throw 'watch protocol'}
}
$script:children=[Collections.Generic.List[Diagnostics.Process]]::new()
Copy-Item "$repo\tools\cookie-bridge\dist\cookie-bridge.exe" "$app\test-host.exe"
$extensionId='a'*32
[void][IO.Directory]::CreateDirectory("$app\data\auth")
[IO.File]::WriteAllText("$app\data\auth\cookie-bridge-config.json",(@{extensionId=$extensionId}|ConvertTo-Json))
try {
    $idle=Start-TestWatcher
    if (!$idle.WaitForExit(15000)) { throw 'initial Host did not exit' }
    if ($idle.ExitCode -ne 0) { throw "unexpected idle exit $($idle.ExitCode) $($idle.StandardError.ReadToEnd())" }
    Assert-Notification ($idle.ExitCode -eq 0) 'no listener without GUI demand'
    $form.Show()
    [Windows.Forms.Application]::DoEvents()
    Assert-Notification ($Script:BridgeWarmup -and $Script:BridgeWarmupTimer.Interval -eq 90000) 'shown arms bounded hint'
    $watch=Start-TestWatcher
    Wait-Watching $watch
    $duplicate=Start-TestWatcher
    Assert-Notification ($duplicate.WaitForExit(5000) -and !$watch.HasExited) 'one watcher for competing ports'
    $before=$watch.TotalProcessorTime
    Start-Sleep -Milliseconds 2000
    $watch.Refresh()
    "Idle sample 2s CPU ms=$(($watch.TotalProcessorTime-$before).TotalMilliseconds) workingSet=$($watch.WorkingSet64)"
    Assert-Notification (!(Test-Path $CookieBridgeCookieFile) -and !(Test-Path "$app\data\auth\cookie-export-request.json")) 'no pre-export'
    $cli=[Diagnostics.ProcessStartInfo]::new("$app\test-host.exe",'export --timeout 10')
    $cli.UseShellExecute=$false
    $cli.CreateNoWindow=$true
    $cli.RedirectStandardOutput=$true
    $cli.RedirectStandardError=$true
    $controller=[Diagnostics.Process]::Start($cli)
    $children.Add($controller)
    Wait-Watching $watch 'wake'
    Assert-Notification ($watch.WaitForExit(5000) -and !(Test-Path $CookieBridgeCookieFile)) 'wake never exports on its own'
    Assert-Notification ($controller.WaitForExit(15000) -and $controller.ExitCode -eq 2 -and
        !(Test-Path "$app\data\auth\cookie-export-request.json")) 'unclaimed export expires without credentials'
    $watch=Start-TestWatcher
    Wait-Watching $watch
    $authModeBox.SelectedIndex=0
    Assert-Notification ($watch.WaitForExit(5000) -and !$Script:BridgeWarmup) 'mode change releases watcher'
    $authModeBox.SelectedIndex=2
    $watch=Start-TestWatcher
    Wait-Watching $watch
    $Script:BridgeWarmupTimer.Interval=50
    Start-Sleep -Milliseconds 100
    [Windows.Forms.Application]::DoEvents()
    Assert-Notification ($watch.WaitForExit(5000) -and !$Script:BridgeWarmup) 'accelerated prewarm timeout'
    $interest=Open-BridgeNotification $AppRoot
    $watch=Start-TestWatcher
    Wait-Watching $watch
    $Script:GuiDownloadCoordinator.Work=@{Stop=[Threading.ManualResetEventSlim]::new($false);Notification=$interest}
    Request-GuiDownloadStop
    Assert-Notification ($watch.WaitForExit(5000) -and $Script:GuiDownloadCoordinator.Work.Stop.IsSet) 'cancel closes hint'
    $Script:GuiDownloadCoordinator.Work.Stop.Dispose()
    $Script:GuiDownloadCoordinator.Work=$null
    # A cancelled controller must not leave an Alarm-claimable request for its full timeout.
    $CookieBridgeExe="$app\test-host.exe"
    $bridgeLease=Enter-CookieBridgeDownloadLease
    Initialize-DrainReceipt
    $owner=[YtAudioDownloader.DrainReceipt]::NewCredential($app)
    $bridgeLease|Add-Member NoteProperty Credential $owner
    $owner.Arm($bridgeLease)
    $Script:GuiDownloadWorker=@{Stop=[Threading.ManualResetEventSlim]::new($false);ExportControl=[hashtable]::Synchronized(@{})}
    $Script:GuiDownloadCoordinator.Work=$Script:GuiDownloadWorker
    $requestPath="$app\data\auth\cookie-export-request.json"
    $cancelClock=[Diagnostics.Stopwatch]::new()
    function Invoke-UiEvents {
        if (!$cancelClock.IsRunning -and (Test-Path $requestPath)) {
            $cancelClock.Start()
            Request-GuiDownloadStop
        }
    }
    try {
        try { $null=Invoke-CapturedProcess $CookieBridgeExe @('export','--timeout','10'); throw 'cancel ignored' }
        catch [OperationCanceledException] {}
        Assert-Notification ($cancelClock.IsRunning -and $cancelClock.ElapsedMilliseconds -lt 5000 -and
            !(Test-Path $requestPath) -and !$Script:GuiDownloadWorker.ExportControl.Signal) 'cancel revokes queued export'
    } finally {
        Close-BridgeDownloadLease $bridgeLease -RequireClean
        Assert-Notification (!(Test-Path $owner.CredentialPath)) 'cancel removes session credential'
        $Script:GuiDownloadWorker.Stop.Dispose()
        $Script:GuiDownloadWorker=$null
        $Script:GuiDownloadCoordinator.Work=$null
    }
    Start-BridgeWarmup
    $watch=Start-TestWatcher
    Wait-Watching $watch
    $form.Close()
    Assert-Notification ($watch.WaitForExit(5000) -and !$Script:BridgeWarmup) 'close releases watcher'
} finally {
    Stop-BridgeWarmup
    foreach($proc in $children){if(!$proc.HasExited){$proc.Kill();$proc.WaitForExit()};$proc.Dispose()}
    $form.Dispose()
}
