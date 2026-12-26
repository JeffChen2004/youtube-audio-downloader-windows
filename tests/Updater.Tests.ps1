param([Parameter(Mandatory=$true)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$null=New-Item -ItemType Directory -Path $EvidenceRoot
$EvidenceRoot=(Resolve-Path -LiteralPath $EvidenceRoot).Path
foreach($name in 'APPDATA','LOCALAPPDATA','TEMP','TMP'){
    $dir=Join-Path $EvidenceRoot $name
    $null=New-Item -ItemType Directory -Path $dir
    [Environment]::SetEnvironmentVariable($name,$dir,'Process')
}
$script:checks=0
function Assert($Condition,[string]$Message){
    if(-not $Condition){throw "FAIL: $Message"}
    $script:checks++
    "PASS: $Message"
}
function Reject([scriptblock]$Action,[string]$Pattern,[string]$Message){
    $failure=$null
    try { $null=& $Action } catch { $failure=$_.Exception.Message }
    Assert ($failure -and $failure -like $Pattern) "$Message ($failure)"
}
$app=Join-Path $EvidenceRoot 'app'
$null=New-Item -ItemType Directory -Path (Join-Path $app 'integrations/music-renamer') -Force
foreach($name in 'YoutubeAudioDownloader.ps1','DownloaderGuiStyle.ps1','DownloaderGuiLayout.ps1','LogPrivacy.ps1','PlaylistTracker.ps1','YtDlpVersionManager.ps1','YtDlpVersionTasks.ps1','YtDlpVersionGui.ps1','integrations/music-renamer/MusicRenamerLauncher.ps1'){
    Copy-Item -LiteralPath (Join-Path $repo $name) -Destination (Join-Path $app $name)
}
$env:YAD_TEST_NO_SHOW='1'
foreach($name in 'DownloaderGuiWork.ps1','CookieBridgeGui.ps1','CookieBridgeManagement.ps1'){
    Copy-Item (Join-Path $repo $name) $app
}
[IO.File]::WriteAllText((Join-Path $app 'PlaylistMonitorTask.ps1'),'param([switch]$Status) if (!$Status) {exit 2}; "Task Exists: False"')
. (Join-Path $app 'YoutubeAudioDownloader.ps1')
Assert ($Script:DownloaderTheme -ceq 'Dark' -and (Get-SelectedAuthenticationContext).Mode -ceq 'CookieBridge' -and
    -not (Test-Path -LiteralPath $CookieBridgeCookieFile)) 'fresh GUI defaults to dark and selects Cookie Bridge without creating cookies'
Save-DownloaderTheme 'Light'
Assert ((Read-DownloaderTheme) -ceq 'Light') 'saved light preference overrides the new default'
$null=New-Item -ItemType Directory -Path $ToolsRoot -Force
Add-Type -OutputAssembly $YtDlp -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
public static class VersionFixture {
    public static int Main(string[] args) {
        if (args.Length == 2 && args[0] == "--ignore-config" && args[1] == "--version") {
            Console.WriteLine("2026.10.26");
            return 0;
        }
        if (Array.IndexOf(args, "--no-update") < 0 || Array.IndexOf(args, "--") < 0) return 7;
        if (Array.IndexOf(args, "--cookies") >= 0) {
            string signal = Environment.GetEnvironmentVariable("YAD_BRIDGE_FIXTURE_SIGNAL");
            File.WriteAllText(signal, "started");
            for (int i = 0; i < 100 && !File.Exists(signal + ".done"); i++) Thread.Sleep(50);
            Console.WriteLine("FIXTURE0001");
            Console.Error.WriteLine("[debug] [youtube] Found YouTube account cookies");
            Console.Error.WriteLine("[debug] [youtube] Detected YouTube Premium subscription");
            return 0;
        }
        Thread.Sleep(600);
        Console.WriteLine("{\"formats\":[{\"format_id\":\"251\",\"vcodec\":\"none\",\"acodec\":\"opus\"}]}");
        return 0;
    }
}
'@
$script:stable='2026.10.26'
$script:nightly='2026.11.02.010203'
$script:mode=''
$script:requests=[Collections.Generic.List[string]]::new()
function Invoke-RestMethod {
    [CmdletBinding()]param([switch]$UseBasicParsing,[string]$Uri,[int]$TimeoutSec)
    $script:requests.Add($Uri)
    if ($script:mode -eq 'offline') { throw 'fixture network unavailable' }
    switch ($Uri) {
        'https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest' { [pscustomobject]@{tag_name=$script:stable} }
        'https://api.github.com/repos/yt-dlp/yt-dlp-nightly-builds/releases/latest' { [pscustomobject]@{tag_name=$script:nightly} }
        default { throw "Unexpected API: $Uri" }
    }
}
function Invoke-WebRequest {
    [CmdletBinding()]param([switch]$UseBasicParsing,[string]$Uri,[string]$OutFile,[int]$TimeoutSec)
    $script:requests.Add($Uri)
    $release=if($Uri -match '/yt-dlp-nightly-builds/'){ $script:nightly }else{ $script:stable }
    $repository=if($Uri -match '/yt-dlp-nightly-builds/'){ 'yt-dlp-nightly-builds' }else{ 'yt-dlp' }
    $base="https://github.com/yt-dlp/$repository/releases/download/$release"
    $bytes=[Text.Encoding]::ASCII.GetBytes($(if($script:mode -eq 'candidateVersion'){'2026.01.01'}else{$release}))
    if($Uri -ceq "$base/SHA2-256SUMS"){
        $sha=[Security.Cryptography.SHA256]::Create()
        try { $hash=if($script:mode -eq 'checksum'){'0'*64}else{[BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','')} }
        finally { $sha.Dispose() }
        $line="$hash  yt-dlp.exe"
        if($script:mode -eq 'duplicate'){$line+=[Environment]::NewLine+$line}
        return [pscustomobject]@{Content=$line}
    }
    if($Uri -cne "$base/yt-dlp.exe"){throw "Unexpected asset: $Uri"}
    [IO.File]::WriteAllBytes($OutFile,$bytes)
    if($script:mode -eq 'download'){throw 'fixture connection dropped after writing'}
}

$legacy=Get-YtDlpInstallation $YtDlp
Assert ($legacy.Installed.Version -ceq '2026.10.26' -and $legacy.Installed.Channel -eq 'Unknown' -and -not $legacy.PreferredChannel) 'actual synthetic exe and unknown legacy provenance'
Initialize-YtDlpInstallation $YtDlp
Assert ($script:requests.Count -eq 0 -and -not (Test-Path (Join-Path (Get-YtDlpManagementRoot $YtDlp) 'state.json'))) 'existing bootstrap leaves legacy binary unadopted'
$initialPlan = Get-YtDlpUpdate $YtDlp
Assert ($initialPlan.Action -eq 'Current' -and $initialPlan.Release.Channel -eq 'Stable' -and $script:requests.Count -eq 1) 'legacy Stable-shaped installation retains the Stable no-op path'
$startupFixture = Join-Path $EvidenceRoot 'startup/tools/yt-dlp.exe'
$now = [datetime]'2026-11-10T00:00:00Z'
Assert ((Read-YtDlpStartupSettings $startupFixture).Enabled) 'startup check enabled by default'
Assert ((Reserve-YtDlpStartupCheck $startupFixture $now) -eq 'Reserved' -and (Reserve-YtDlpStartupCheck $startupFixture $now.AddHours(23)) -eq 'Throttled') 'startup attempts are persisted and throttled across launches'
Assert ((Reserve-YtDlpStartupCheck $startupFixture $now.AddHours(24)) -eq 'Reserved') 'next startup attempt allowed after 24 hours'
Set-YtDlpStartupCheck $startupFixture $false
Assert ((Reserve-YtDlpStartupCheck $startupFixture $now.AddDays(2)) -eq 'Disabled') 'startup opt-out persists'

function Ensure-Tools { }
$script:probeRejected=$false
function Invoke-UiEvents {
    if ($script:probeRejected) { return }
    try { $null=Install-YtDlpUpdate $YtDlp Stable }
    catch { $script:probeRejected=$_.Exception.Message -like '*yt-dlp is busy*' }
}
$null=Probe-AudioFormats 'fixture:no-network' Auto @{Mode='None'} $Deno
Assert ($script:probeRejected -and $script:requests.Count -eq 1) 'actual format probe excludes a reentrant updater'

$bridge=Join-Path $EvidenceRoot 'cookie-bridge.exe'
Add-Type -Path (Join-Path $repo 'tools/cookie-bridge/CookieBridge.cs') -ReferencedAssemblies @(
    'System.dll','System.Core.dll',(Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/System.Web.Extensions.dll')
) -OutputAssembly $bridge -OutputType ConsoleApplication
& $bridge self-test
Assert ($LASTEXITCODE -eq 0) 'compiled Cookie Bridge self-test'
$env:COOKIE_BRIDGE_ROOT=$app
$dir=Join-Path $app 'data/auth'
[void][IO.Directory]::CreateDirectory($dir)
[IO.File]::WriteAllLines((Join-Path $dir 'youtube.cookies.txt'), [string[]]@('# Netscape HTTP Cookie File','fixture-only'))
$env:YAD_BRIDGE_FIXTURE_SIGNAL=Join-Path $EvidenceRoot 'bridge-child'
$bridgeInfo=[Diagnostics.ProcessStartInfo]::new($bridge, 'validate --url https://www.youtube.com/watch?v=FIXTURE0001')
$bridgeInfo.UseShellExecute=$false
$bridgeInfo.CreateNoWindow=$true
$bridgeProcess=[Diagnostics.Process]::Start($bridgeInfo)
try {
    $deadline=[datetime]::UtcNow.AddSeconds(5)
    while (-not $bridgeProcess.HasExited -and -not (Test-Path $env:YAD_BRIDGE_FIXTURE_SIGNAL) -and [datetime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 30
    }
    Assert (Test-Path $env:YAD_BRIDGE_FIXTURE_SIGNAL) 'standalone Cookie Bridge launches isolated fixture child'
    Reject { Install-YtDlpUpdate $YtDlp Stable } '*yt-dlp is busy*' 'standalone Cookie Bridge blocks updater'
} finally {
    [IO.File]::WriteAllText($env:YAD_BRIDGE_FIXTURE_SIGNAL + '.done','')
    if (-not $bridgeProcess.WaitForExit(7000)) { throw 'Fixture Cookie Bridge timeout.' }
    Remove-Item Env:COOKIE_BRIDGE_ROOT,Env:YAD_BRIDGE_FIXTURE_SIGNAL
}
Assert ($bridgeProcess.ExitCode -eq 0 -and [IO.Directory]::GetFiles((Get-YtDlpManagementRoot $YtDlp),'use-*.pending').Count -eq 0) 'standalone bridge verifies child exit before releasing marker'
$bridgeProcess.Dispose()

# Use real filesystem and hash checks; substitute version probing of text bytes.
$script:live=Join-Path $EvidenceRoot 'version-fixtures/yt-dlp.exe'
function Get-YtDlpVersion([string]$Path){
    $value=[IO.File]::ReadAllText($Path)
    if($script:mode -eq 'postVersion' -and $Path -ceq $script:live -and $value -ceq $script:stable){throw 'fixture post-install probe failure'}
    return $value
}
function Get-LiveText { [IO.File]::ReadAllText($script:live) }
$check=Get-YtDlpUpdate $script:live
Assert ($check.Action -eq 'Install' -and $check.Release.Channel -eq 'Nightly' -and $check.Release.Version -ceq $script:nightly) 'first-install check recommends Nightly'
Assert (-not (Test-Path (Split-Path $script:live))) 'first-install check leaves absent store untouched'
Reject { Get-YtDlpOfficialRelease Master } '*Stable and Nightly*' 'reject Master'
Reject { Get-YtDlpOfficialRelease 'some/fork' } '*Stable and Nightly*' 'reject arbitrary repositories'
$script:nightly='2026.11.02.246100'
Reject { Get-YtDlpOfficialRelease Nightly } '*' 'reject invalid Nightly time'
$script:nightly='2026.11.02.010203'

$script:mode='checksum'
Reject { Initialize-YtDlpInstallation $script:live } '*SHA-256 mismatch*' 'brand-new install verifies checksum'
Assert (-not (Test-Path $script:live)) 'checksum failure leaves first install absent'
$script:mode=''
$script:requests.Clear()
Initialize-YtDlpInstallation $script:live
Assert ((Get-LiveText) -ceq $script:nightly -and (Get-YtDlpInstallation $script:live).Installed.Channel -eq 'Nightly') 'verified Nightly first install'
Assert (($script:requests -join '|') -ceq 'https://api.github.com/repos/yt-dlp/yt-dlp-nightly-builds/releases/latest|https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/2026.11.02.010203/SHA2-256SUMS|https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/2026.11.02.010203/yt-dlp.exe') 'both assets pinned to one official tag'
$script:nightly='2026.11.02.000000'
Assert ((Get-YtDlpUpdate $script:live).Action -eq 'Current') 'same-day older Nightly stays installed'
$script:nightly='2026.11.02.110000'
Assert ((Get-YtDlpUpdate $script:live).Action -eq 'Update') 'same-day newer Nightly is offered'
$o=Install-YtDlpUpdate $script:live
Assert ($o.Action -eq 'Update' -and (Get-LiveText) -ceq $script:nightly -and [IO.File]::ReadAllText($o.BackupPath) -ceq '2026.11.02.010203') 'Nightly update retains prior verified bytes'

Set-YtDlpPreferredChannel $script:live Stable
$status=Get-YtDlpInstallation $script:live
Assert ($status.PreferredChannel -eq 'Stable' -and $status.Installed.Channel -eq 'Nightly') 'preference persists independently of installed channel'
Assert ((Get-YtDlpUpdate $script:live).Action -eq 'Switch') 'cross-channel plan ignores chronological ordering'
foreach($fixture in @(
    @('download','*fixture connection dropped*'),
    @('duplicate','*exactly one*'),
    @('checksum','*SHA-256 mismatch*'),
    @('candidateVersion','*candidate version mismatch*'),
    @('postVersion','*Prior state preserved or restored*')
)){
    $script:mode=$fixture[0]
    Reject { Install-YtDlpUpdate $script:live } $fixture[1] "$($fixture[0]) reports failure"
    $s=Get-YtDlpInstallation $script:live
    Assert ((Get-LiveText) -ceq $script:nightly -and $s.Installed.Channel -eq 'Nightly' -and $s.RollbackAvailable) "$($fixture[0]) preserves installed and rollback state"
}
$script:mode=''
$o=Install-YtDlpUpdate $script:live
Assert ($o.Action -eq 'Switch' -and (Get-LiveText) -ceq $script:stable) 'explicit preference switches to an older-date Stable'
$script:stable='2026.11.03'
$o=Install-YtDlpUpdate $script:live Stable
Assert ($o.Action -eq 'Update' -and (Get-LiveText) -ceq $script:stable) 'same-channel Stable update'
$script:stable='2026.11.03.1'
Assert ((Get-YtDlpUpdate $script:live Stable).Action -eq 'Update') 'same-day Stable numeric revision is later than the base date release'
$revA=Get-YtDlpReleaseKey Stable '2026.11.03.2'
$revB=Get-YtDlpReleaseKey Stable '2026.11.03.10'
Assert ($revB -gt $revA) 'Stable revision compares numerically, not as Nightly time or text'
$script:stable='2026.10.26'
Assert ((Get-YtDlpUpdate $script:live Stable).Action -eq 'Current') 'same-channel Stable refuses downgrade'
$o=Restore-YtDlpPreviousVersion $script:live
Assert ($o.Installed.Channel -eq 'Stable' -and (Get-LiveText) -ceq '2026.10.26' -and [IO.File]::ReadAllText($o.BackupPath) -ceq '2026.11.03') 'manual rollback re-verifies and swaps prior version'
Assert ((Get-YtDlpInstallation $script:live).PreferredChannel -eq 'Stable') 'rollback leaves preference unchanged'
$script:stable='2026.11.03'
$confirmed = Get-YtDlpUpdate $script:live Stable
$script:requests.Clear()
$confirmedResult = Install-YtDlpUpdate -Path $script:live -Channel Stable -ExpectedVersion $confirmed.Release.Version -ExpectedInstallation $confirmed.Installation
Assert ($confirmedResult.Installed.Version -eq $confirmed.Release.Version -and $script:requests.Count -eq 2 -and $script:requests[0] -like "*/$($confirmed.Release.Version)/SHA2-256SUMS") 'confirmed install pins tag with no latest re-query'
Reject { Install-YtDlpUpdate -Path $script:live -Channel Stable -ExpectedVersion $confirmed.Release.Version -ExpectedInstallation $confirmed.Installation } '*changed*' 'confirmed install refuses changed executable'
$confirmedRollback = Get-YtDlpInstallation $script:live
$null = Restore-YtDlpPreviousVersion $script:live $confirmedRollback
Reject { Restore-YtDlpPreviousVersion $script:live $confirmedRollback } '*changed*' 'confirmed rollback refuses stale installed or backup identity'

$root=Get-YtDlpManagementRoot $script:live
$metadata=Join-Path $root 'state.json'
$writeVersionState=(Get-Item Function:Write-YtDlpJson).ScriptBlock
function Write-YtDlpJson([string]$Path,$Value){
    if ($Path -ceq $metadata) { throw 'fixture state write failure' }
    & $writeVersionState $Path $Value
}
try {
    Reject { Install-YtDlpUpdate $script:live Nightly } '*fixture state write failure*' 'state write failure causes update failure'
    $s=Get-YtDlpInstallation $script:live
    Assert ((Get-LiveText) -ceq '2026.10.26' -and $s.RollbackAvailable -and -not $s.StateProblem) 'state write failure restores the executable and prior rollback record'
} finally { Set-Item Function:Write-YtDlpJson $writeVersionState }

$priorMetadata=[IO.File]::ReadAllBytes($metadata)
[IO.File]::WriteAllText($metadata,'{broken')
Assert ((Get-YtDlpInstallation $script:live).StateProblem -and (Get-LiveText) -ceq '2026.10.26') 'invalid metadata reported without changing binary'
Reject { Install-YtDlpUpdate $script:live Nightly } '*' 'mutation refuses corrupt metadata'
[IO.File]::WriteAllBytes($metadata,$priorMetadata)
$lease=Enter-YtDlpUse $script:live
try {
    Reject { Install-YtDlpUpdate $script:live Nightly } '*yt-dlp is busy*' 'live use blocks channel change'
    Reject { Restore-YtDlpPreviousVersion $script:live } '*yt-dlp is busy*' 'live use blocks rollback'
    $second=Enter-YtDlpUse $script:live
    Exit-YtDlpUse $second
    Assert $true 'cooperating readers share installed binary'
} finally { Exit-YtDlpUse $lease -Uncertain }
Reject { Install-YtDlpUpdate $script:live Nightly } '*Interrupted yt-dlp execution*' 'abandoned use marker blocks mutation after handle closes'
[IO.File]::Delete($lease.Marker)

function Replace-YtDlpExecutable($Candidate,$Path,$Backup){
    [IO.File]::Move($Path,$Backup)
    $script:injectedBackup=$Backup
    if($script:mode -eq 'replace-locked'){
        $script:backupLock=[IO.File]::Open($Backup,'Open','Read','Read')
    }elseif($script:mode -eq 'replace-occupied'){
        [IO.File]::WriteAllText($Path,'unrelated target')
    }
    throw 'fixture partial replacement failure'
}
foreach($mode in 'replace-recover','replace-locked','replace-occupied'){
    $script:mode=$mode
    $fault=Join-Path $EvidenceRoot "$mode/yt-dlp.exe"
    [void][IO.Directory]::CreateDirectory((Split-Path $fault))
    [IO.File]::WriteAllText($fault,'2026.10.26')
    $failure=$null
    try { $null=Install-YtDlpUpdate $fault Nightly } catch { $failure=$_.Exception.Message }
    $marker=Join-Path (Get-YtDlpManagementRoot $fault) 'mutation.pending'
    try {
        switch($mode){
            'replace-recover' {
                Assert ($failure -like '*Prior state preserved or restored*' -and [IO.File]::ReadAllText($fault) -ceq '2026.10.26' -and -not (Test-Path $marker)) 'partial replace restores missing destination'
            }
            'replace-locked' {
                Assert ($failure -like '*recovery is incomplete*' -and $failure.Contains($script:injectedBackup) -and -not (Test-Path $fault) -and (Test-Path $marker) -and [IO.File]::ReadAllText($script:injectedBackup) -ceq '2026.10.26') 'failed recovery preserves original and reports backup and marker'
            }
            'replace-occupied' {
                Assert ($failure -like '*Unexpected executable*' -and [IO.File]::ReadAllText($fault) -ceq 'unrelated target' -and [IO.File]::ReadAllText($script:injectedBackup) -ceq '2026.10.26') 'recovery preserves unrelated destination and prior file'
                Reject { Initialize-YtDlpInstallation $fault; Enter-YtDlpUse $fault } '*Interrupted yt-dlp replacement*' 'interrupted replacement prevents job admission'
            }
        }
    }finally{if($script:backupLock){$script:backupLock.Dispose();$script:backupLock=$null}}
}
$script:mode='offline'
$offlineFixture=Join-Path $EvidenceRoot 'offline/tools/yt-dlp.exe'
$script:requests.Clear()
$firstAttempt=Invoke-YtDlpVersionTask Auto $offlineFixture
$secondAttempt=Invoke-YtDlpVersionTask Auto $offlineFixture
Assert ($firstAttempt.Problem -eq 'fixture network unavailable' -and $secondAttempt.Skip -eq 'Throttled' -and $script:requests.Count -eq 1 -and -not (Test-Path $offlineFixture)) 'offline startup consumes one readonly attempt and never installs'
"Updater PASS: $checks assertions"
