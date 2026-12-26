param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$repo = Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'LogPrivacy.ps1')
. (Join-Path $repo 'CookieBridgeManagement.ps1')
. (Join-Path $repo 'CookieBridgeGui.ps1')
[void](New-Item -ItemType Directory -Path $EvidenceRoot)
$root = Join-Path $EvidenceRoot 'current'
$other = Join-Path $EvidenceRoot 'other'
foreach ($directory in $root,$other) {
    $exe = Join-Path $directory 'tools/cookie-bridge/dist/cookie-bridge.exe'
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($exe))
    [IO.File]::WriteAllText($exe,'fixture never executable')
    $auth = Join-Path $directory 'data/auth'
    [void][IO.Directory]::CreateDirectory($auth)
    @{
        name=$script:CookieBridgeHostName; type='stdio'; path=$exe; allowed_origins=@($script:CookieBridgeOrigin)
    } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $auth "$script:CookieBridgeHostName.json") -Encoding UTF8
}
$expected = Join-Path $root "data\auth\$script:CookieBridgeHostName.json"
$otherManifest = Join-Path $other "data\auth\$script:CookieBridgeHostName.json"
$script:registry = @{}
$script:calls = [Collections.Generic.List[string]]::new()
$script:fault = ''
$script:checks = 0
function Assert-Bridge($Condition,[string]$Message) {
    if (-not $Condition) { throw "FAIL $Message" }
    $script:checks++
    Write-Output "PASS $Message"
}
function Read-CookieBridgeRegistry($Hive,$View,$Key,$Name) {
    if ($Name) { return $script:registry["$Hive/$View/$Name"] }
    return $script:registry["$Hive/$View"]
}
function Assert-CookieBridgeNoLegacyActivity { if ($script:fault -eq 'Busy') { throw 'Fixture other process active' } }
function New-CookieBridgeMonitorGuard { return [Threading.Mutex]::new($false) }
function Invoke-CookieBridgeManagementCommand($Root,$Command) {
    $script:calls.Add($Command)
    switch ($Command) {
        'management-probe' {
            if ($script:fault -eq 'Legacy') { return @{ExitCode=1;Output="YouTube Cookie Bridge prototype`n  cookie-bridge self-test"} }
            if ($script:fault -eq 'ProbeFailed') { return @{ExitCode=1;Output=''} }
            if ($script:fault -eq 'CannotStart') { throw 'Fixture process start failed' }
            return @{ExitCode=0;Output='cookie-bridge-management-v1'}
        }
        'diagnose' { return @{ExitCode=0;Output='diagnostic-connected'} }
        'install' {
            if ($script:fault -eq 'Command') { return @{ExitCode=1;Output=''} }
            if ($script:fault -ne 'NoPublish') { $script:registry['CurrentUser/Registry32'] = @{Kind='String';Value=$expected} }
            return @{ExitCode=0;Output=''}
        }
    }
}
Assert-Bridge ((Get-CookieBridgeRegistration $root).State -eq 'Unregistered') 'not registered'
$script:registry['LocalMachine/Registry32']=@{Kind='String';Value=$otherManifest}
Assert-Bridge ((Get-CookieBridgeRegistration $root).State -eq 'Other') 'machine registration points to another install'
if ([Environment]::Is64BitOperatingSystem) {
    $script:registry['CurrentUser/Registry64']=@{Kind='String';Value=$expected}
    Assert-Bridge ((Get-CookieBridgeRegistration $root).State -eq 'Current') 'user 64-bit view precedes machine 32-bit'
}
$script:registry['CurrentUser/Registry32']=@{Kind='String';Value=(Join-Path $root 'absent.json')}
Assert-Bridge ((Get-CookieBridgeRegistration $root).State -eq 'Invalid') 'broken higher-priority path is not replaced by lower view'
$script:registry['CurrentUser/Registry32']=@{Kind='String';Value=$expected}
$script:registry['LocalMachine/Registry32/NativeMessagingUserLevelHosts']=@{Kind='DWord';Value=0}
Assert-Bridge ((Get-CookieBridgeRegistration $root).State -eq 'Unknown') 'restrictive policy is not reported as available'
$script:registry.Remove('LocalMachine/Registry32/NativeMessagingUserLevelHosts')
$before = Get-CookieBridgeManagementStatus $root
Assert-Bridge ($before.Registration.State -eq 'Current' -and $before.ExeState -eq 'Ready') 'current registration with executable probe'
$outcome = Invoke-CookieBridgeManagementWork $root 'Diagnose' $before.Identity
Assert-Bridge ($outcome.Connection -eq 'Connected') 'GUI accepts explicit handshake result'
$script:registry['CurrentUser/Registry32']=@{Kind='String';Value=$otherManifest}
$script:calls.Clear()
$outcome = Invoke-CookieBridgeManagementWork $root 'Install' $before.Identity
Assert-Bridge ('install' -notin $script:calls -and $outcome.Status.Registration.State -eq 'Other') 'registration changed after confirmation'
$before = Get-CookieBridgeManagementStatus $root
foreach ($case in 'Busy','Command','NoPublish','') {
    $script:fault=$case
    $script:calls.Clear()
    $outcome=Invoke-CookieBridgeManagementWork $root 'Install' $before.Identity
    if ($case -eq 'Busy') { Assert-Bridge ('install' -notin $script:calls) 'legacy activity refuses install' }
    elseif ($case -eq 'Command') { Assert-Bridge ($outcome.Message.Contains('失敗') -and $outcome.Status.Registration.State -eq 'Other') 'install failure rereads registration' }
    elseif ($case -eq 'NoPublish') { Assert-Bridge ($outcome.Status.Registration.State -eq 'Other' -and $outcome.Message.Contains('仍未確認')) 'successful exit alone is insufficient' }
    else { Assert-Bridge ($outcome.Status.Registration.State -eq 'Current') 'post-install registration is reread' }
}
$Script:CookieBridgeView = @{ Install=@{Enabled=$true}; Status=$before; Dialog=$null }
$Script:GuiDownloadCoordinator=@{Work=$null; Auxiliary=$false}
$Script:TrackerBatchActive=$false
$Script:DownloadState='Idle'
$AppRoot=$root
$Script:CookieBridgeView=@{ Work=$null; Details=@{Text=''}; Message=@{Text=''}; Refresh=@{}; Install=@{}; Diagnose=@{} }
$exe=(Get-CookieBridgeRegistration $root).ExpectedExe
[IO.File]::Move($exe,"$exe.fixture")
$script:calls.Clear()
Assert-Bridge ((Get-CookieBridgeManagementStatus $root).ExeState -eq 'Missing' -and -not $script:calls.Count) 'missing host is skipped'
[IO.File]::Move("$exe.fixture",$exe)
foreach ($script:fault in 'Legacy','ProbeFailed','CannotStart','') {
    $Script:CookieBridgeView.Status=Get-CookieBridgeManagementStatus $root
    Update-CookieBridgeView
    $expectedState=switch ($script:fault) { Legacy {'Legacy'} '' {'Ready'} default {'Failed'} }
    Assert-Bridge ($Script:CookieBridgeView.Status.ExeState -eq $expectedState) "host probe result: $expectedState ($script:fault)"
    Assert-Bridge ($Script:CookieBridgeView.Install.Enabled -eq ($expectedState -eq 'Ready') -and
        $Script:CookieBridgeView.Diagnose.Enabled -eq ($expectedState -eq 'Ready')) "management controls follow $expectedState result"
}
$script:fault='Legacy'
$Script:CookieBridgeView.Status=Get-CookieBridgeManagementStatus $root
Update-CookieBridgeView
Assert-Bridge ($Script:CookieBridgeView.Details.Text.Contains('Portable')) 'portable recovery guidance'
[IO.File]::WriteAllText((Join-Path $AppRoot '.git'),'fixture')
Update-CookieBridgeView
Assert-Bridge ($Script:CookieBridgeView.Details.Text.Contains('build.ps1')) 'source recovery guidance'
$script:fault=''
$Script:CookieBridgeView = @{ Install=@{Enabled=$true}; Status=$before; Dialog=$null }
$Script:starts = 0
function Start-CookieBridgeGuiWork($Kind) { $Script:starts++ }
function Show-DownloaderConfirmation($Owner,$Title,$Message,$Action,$Kind,[switch]$LongMessage) {
    Assert-Bridge ($Message.Contains($otherManifest) -and $Message.Contains($expected) -and $LongMessage) 'confirmation presents both paths and impact' | Out-Host
    return $Script:accepted
}
$Script:accepted=$false
Confirm-CookieBridgeRegistration
Assert-Bridge ($Script:starts -eq 0) 'confirmation cancellation performs no work'
$Script:accepted=$true
$Script:DownloadState='Running'
Confirm-CookieBridgeRegistration
Assert-Bridge ($Script:starts -eq 0) 'running work blocks switching'
$Script:DownloadState='Idle'
Confirm-CookieBridgeRegistration
Assert-Bridge ($Script:starts -eq 1) 'explicit confirmation schedules one operation'
"Cookie Bridge management PASS: $Script:checks checks"
