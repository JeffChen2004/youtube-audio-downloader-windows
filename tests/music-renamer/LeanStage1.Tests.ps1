param([Parameter(Mandatory=$true)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
New-Item -ItemType Directory -Path $EvidenceRoot -ErrorAction Stop | Out-Null
foreach($key in @('APPDATA','LOCALAPPDATA','TEMP','TMP')) {
    $path=Join-Path $EvidenceRoot $key
    [void][IO.Directory]::CreateDirectory($path)
    [Environment]::SetEnvironmentVariable($key,$path,'Process')
}
$script:checks=0
function Assert($Condition,[string]$Message) {
    if(-not $Condition){throw "FAIL: $Message"}
    $script:checks++;Write-Output "PASS: $Message"
}
$source=Join-Path $repo 'YoutubeAudioDownloader.ps1'
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
Assert ($errors.Count -eq 0) 'production parser'
foreach($definition in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)) {
    . ([scriptblock]::Create($definition.Extent.Text))
}
foreach($type in @('public sealed class LoggedProcess','public static class DownloadProcessController')) {
    $code=$ast.Find({param($n) $n -is [Management.Automation.Language.StringConstantExpressionAst] -and $n.Value.Contains($type)},$true)
    Add-Type -TypeDefinition $code.Value
}
$text=[IO.File]::ReadAllText($source)
Assert ($text -notmatch 'MusicRenamerSettings.psm1|MusicRenamerIntegration.psm1|MusicRenamerGui.ps1|Get-DownloadRenamerSnapshot|Get-MusicRenamerPostprocessorArguments|RenamerJobGate') 'no production automatic-naming connections'
$app=Join-Path $EvidenceRoot 'checkout'
[void][IO.Directory]::CreateDirectory((Join-Path $app 'data'))
foreach($name in @('YoutubeAudioDownloader.ps1','LogPrivacy.ps1','PlaylistTracker.ps1','YtDlpVersionManager.ps1')) {Copy-Item -LiteralPath (Join-Path $repo $name) -Destination $app}
$legacy=Join-Path $app 'data/music-renamer.json'
$shell=Join-Path ([Environment]::GetFolderPath('System')) 'WindowsPowerShell\v1.0\powershell.exe'
# Both deprecated options fail before startup/persistence, including explicit false.
foreach($option in @('-EnableMusicRenamer','-EnableMusicRenamer:$false','-MusicRenamerConfigPath unused.json')) {
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=$shell;$info.UseShellExecute=$false;$info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
    $info.Arguments='-NoProfile -File '+(ConvertTo-ProcessArgument (Join-Path $app 'YoutubeAudioDownloader.ps1'))+' '+$option
    if($option -eq '-EnableMusicRenamer:$false') {
        # PS 5.1 native -File cannot bind a literal Boolean to a switch. Exercise
        # the actual explicit-false script invocation through PowerShell instead.
        $info.EnvironmentVariables['LEAN_CLI_MAIN']=Join-Path $app 'YoutubeAudioDownloader.ps1'
        $info.Arguments='-NoProfile -EncodedCommand '+[Convert]::ToBase64String(
            [Text.Encoding]::Unicode.GetBytes('& $env:LEAN_CLI_MAIN -EnableMusicRenamer:$false; exit $LASTEXITCODE'))
    }
    $child=[Diagnostics.Process]::Start($info)
    try {
        $output=$child.StandardOutput.ReadToEndAsync();$diagnostic=$child.StandardError.ReadToEndAsync()
        Assert ($child.WaitForExit(10000)) 'deprecated CLI exits within bound'
        Assert ($child.ExitCode -eq 2 -and $diagnostic.Result.Contains('integration has been removed')) "explicit rejection $option"
    } finally {$child.Dispose()}
}
Assert (-not (Test-Path -LiteralPath (Join-Path $app 'data/tracked-playlists'))) 'deprecated CLI does not initialize storage'

# A fake executable captures real Start-Download arguments/environment and emits
# only accounting markers. No HTTP, media, provider, or authentication is used.
$fake=Join-Path $EvidenceRoot 'fake-downloader.exe'
Add-Type -OutputAssembly $fake -OutputType ConsoleApplication -ReferencedAssemblies 'System.Web.Extensions.dll' -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
using System.Web.Script.Serialization;
public static class LeanDownloadFixture {
    public static void Main(string[] args) {
        var capture = new { arguments=args,
            config=Environment.GetEnvironmentVariable("YAD_MUSIC_RENAMER_CONFIG"),
            gate=Environment.GetEnvironmentVariable("YAD_RENAMER_GATE"),
            cancel=Environment.GetEnvironmentVariable("YAD_RENAMER_CANCEL") };
        File.WriteAllText(Environment.GetEnvironmentVariable("LEAN_CAPTURE"),new JavaScriptSerializer().Serialize(capture));
        Console.WriteLine("__YAD_ITEM_START__{\"id\":\"lean\",\"playlist_index\":1,\"playlist_count\":1}");
        Console.Out.Flush();
        Thread.Sleep(Int32.Parse(Environment.GetEnvironmentVariable("LEAN_DELAY") ?? "500"));
        Console.WriteLine("__YAD_FINALIZED__{\"id\":\"lean\",\"playlist_index\":1}");
        Console.WriteLine("__YAD_ITEM_SUCCESS__{\"id\":\"lean\",\"playlist_index\":1,\"playlist_count\":1}");
    }
}
'@
. (Join-Path $repo 'PlaylistTracker.ps1')
. (Join-Path $repo 'YtDlpVersionManager.ps1')
function Ensure-Tools { }
function Get-TrackedPlaylistAuthenticationContext {return [pscustomobject]@{Mode='None'}}
function Resolve-AuthenticationContextValue {return [pscustomobject]@{Mode='None'}}
function Add-YtDlpAccessArguments { }
function Write-Log([string]$Message) { }
function Start-NextTrackedPlaylistCheck { }
function Update-TrackedPlaylistTimestamps($Path,$Success) {$script:timestampSuccess=$Success}
$AppRoot=$app;$OutputRoot=Join-Path $app 'downloads';$YtDlp=$fake
$MetadataPluginRoot=Join-Path $repo 'plugins';$Deno='unused-test-deno'
$Script:DownloadState='Idle';$Script:ActiveProcess=$null;$Script:DownloadJobHandle=[IntPtr]::Zero
$Script:TrackerBatchActive=$false;$Script:TrackedPlaylistQueue=[Collections.Generic.Queue[object]]::new()
$startButton=[pscustomobject]@{Enabled=$true};$cancelButton=[pscustomobject]@{Enabled=$false;Text='停止'}
$trackCheckButton=[pscustomobject]@{Enabled=$true}
$downloadTimer=[pscustomobject]@{}
$downloadTimer | Add-Member ScriptMethod Start { }
$downloadTimer | Add-Member ScriptMethod Stop { }
$configuration=[pscustomobject]@{playlist_url='fixture:no-network';audio_format='opus';quality_mode='重新編碼';transcode_quality='0';output_folder=$OutputRoot;playlist_title='fixture'}
$archive=Join-Path $app 'archive.txt'
$env:LEAN_CAPTURE=Join-Path $EvidenceRoot 'arguments.json';$env:LEAN_DELAY='500'
$env:YAD_MUSIC_RENAMER_CONFIG='stale-enabled';$env:YAD_RENAMER_GATE='stale-gate';$env:YAD_RENAMER_CANCEL='stale-cancel'
foreach($old in @('{"schema_version":1,"enabled":true}','{malformed')) {
    [IO.File]::WriteAllText($legacy,$old)
    $Script:HeadlessMode=$true
    Start-Download -TrackerConfiguration $configuration -TrackerConfigPath 'fixture-only' -TrackerArchivePath $archive
    Assert ($Script:DownloadState -eq 'Idle' -and $Script:HeadlessLastResult.success -and $script:timestampSuccess) 'headless download finishes without Core runtime'
    Assert (-not $Script:HeadlessLastResult.rename_requested -and $Script:HeadlessLastResult.rename_results.Count -eq 0 -and -not $Script:HeadlessLastResult.requires_attention) 'headless compatibility fields remain inert'
    Assert ([IO.File]::ReadAllText($legacy) -ceq $old) 'legacy enabled/malformed settings ignored and unchanged'
    $capture=[IO.File]::ReadAllText($env:LEAN_CAPTURE) | ConvertFrom-Json
    Assert (-not $capture.config -and -not $capture.gate -and -not $capture.cancel) 'obsolete ambient state not forwarded'
    Assert (($capture.arguments -join ' ') -notmatch 'MusicRenamer|adapter.py|music-renamer-runtime') 'no automatic hook or adapter arguments'
    Assert (($capture.arguments -contains '--embed-metadata') -and ($capture.arguments -contains '--embed-thumbnail') -and
        ($capture.arguments -join ' ').Contains('SourceMetadata:when=after_move') -and
        ($capture.arguments -join ' ').Contains('SourceMetadataPrepare:when=video')) 'metadata and cover production arguments retained'
    Assert (($capture.arguments -contains '--download-archive') -and ($capture.arguments -join ' ').Contains('[%(id)s]')) 'archive and stable download identity retained'
}
Assert (-not ([AppDomain]::CurrentDomain.GetAssemblies().GetName().Name -contains 'System.Windows.Forms')) 'headless pipeline loads no WinForms'
Assert (-not (Test-Path -LiteralPath (Join-Path $app 'tools/music-renamer-runtime'))) 'isolated checkout has no Core runtime'
Assert ($env:YAD_MUSIC_RENAMER_CONFIG -eq 'stale-enabled') 'download child sanitization leaves parent environment unchanged'

# Exercise the actual native controller and real production Pause/Resume/Stop.
. (Join-Path $repo 'integrations/music-renamer/MusicRenamerLauncher.ps1')
$Script:RenamerGuiSession=New-MusicRenamerGuiSession
$Script:HeadlessMode=$false;$env:LEAN_DELAY='10000'
Initialize-PlaylistTrackerStorage $app
$trackerFixture = New-TrackedPlaylistConfiguration LEAN_GUI 'fixture:no-network' 'fixture' $OutputRoot @{Mode='None'} '重新編碼' 'opus' '192K'
$trackerPaths = Get-TrackedPlaylistStatePaths LEAN_GUI
Save-TrackedPlaylistConfiguration $trackerFixture $trackerPaths.ConfigPath
Invoke-TrackedPlaylistCheck $trackerPaths.ConfigPath
$owned=$Script:ActiveProcess
Assert ($Script:DownloadState -eq 'Running' -and $null -ne $owned) 'controlled child started under download Job Object'
$blockedLease=$false
try { $extraLease=Enter-TrackedPlaylistStorage; $extraLease.Dispose() }
catch { $blockedLease=$_.Exception.Message -like '*storage is busy*' }
Assert $blockedLease 'GUI tracker entry retains storage lease while native child runs'
$blockedUpdate=$false
try { $null=Install-YtDlpUpdate $YtDlp Stable }
catch { $blockedUpdate=$_.Exception.Message -like '*yt-dlp is busy*' }
Assert $blockedUpdate 'GUI native child excludes updater before network'
Assert (Suspend-DownloadProcess) 'production pause succeeds'
Assert ($Script:DownloadState -eq 'Paused') 'pause state retained'
Assert (Resume-DownloadProcess) 'production resume succeeds'
Stop-DownloadProcessTree
Assert ($owned.WaitForExit(10000)) 'production stop terminates controlled child'
$deadline=[DateTime]::UtcNow.AddSeconds(10)
while($Script:DownloadState -ne 'Idle' -and [DateTime]::UtcNow -lt $deadline) {
    Update-DownloadSession;Start-Sleep -Milliseconds 20
}
Assert ($Script:DownloadState -eq 'Idle' -and $Script:DownloadCancelled -and $Script:DownloadJobHandle -eq [IntPtr]::Zero) 'cancel cleanup closes Job Object and returns idle'
Assert (-not $script:timestampSuccess) 'cancelled tracker is not recorded successful'
$extraLease=Enter-TrackedPlaylistStorage
$extraLease.Dispose()
Assert $true 'GUI tracker cancellation releases storage lease'
$updateGate=Enter-YtDlpGate $YtDlp -Exclusive
try {
    Assert (@([IO.Directory]::GetFiles((Get-YtDlpManagementRoot $YtDlp), 'use-*.pending')).Count -eq 0) 'GUI cancellation releases version lease and use marker'
} finally { $updateGate.Dispose() }
foreach($failure in @('provider','authentication')) {
    Start-Download -TrackerConfiguration $configuration -TrackerConfigPath 'fixture-only' -TrackerArchivePath $archive
    $owned=$Script:ActiveProcess;$context=$Script:DownloadContext
    if($failure -eq 'provider') {Stop-DownloadForProviderFailure $context 'fixture provider failure'}
    else {
        $context.Statistics.JobFailureCategory='BrowserCookieDatabaseLocked'
        Stop-DownloadForAuthenticationFailure $context
    }
    Assert ($owned.WaitForExit(10000)) "fatal $failure terminates controlled child"
    $deadline=[DateTime]::UtcNow.AddSeconds(10)
    while($Script:DownloadState -ne 'Idle' -and [DateTime]::UtcNow -lt $deadline) {
        Update-DownloadSession;Start-Sleep -Milliseconds 20
    }
    Assert ($Script:DownloadState -eq 'Idle' -and -not $Script:DownloadCancelled -and
        -not $script:timestampSuccess -and $Script:DownloadJobHandle -eq [IntPtr]::Zero) "fatal $failure cleanup remains failure, not user cancellation"
}
Write-Output "Lean Stage 1 PASS: $checks assertions"
[IO.File]::WriteAllText((Join-Path $EvidenceRoot 'summary.json'),(@{status='PASS';assertions=$checks} | ConvertTo-Json))
