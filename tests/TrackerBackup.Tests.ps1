param([Parameter(Mandatory=$true)][string]$EvidenceRoot)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
[void](New-Item -ItemType Directory -Path $EvidenceRoot)
$EvidenceRoot = (Resolve-Path -LiteralPath $EvidenceRoot).Path
foreach ($name in @('TEMP','TMP','APPDATA','LOCALAPPDATA')) {
    $dir = Join-Path $EvidenceRoot $name
    [void][IO.Directory]::CreateDirectory($dir)
    [Environment]::SetEnvironmentVariable($name, $dir, 'Process')
}
. (Join-Path $repo 'PlaylistTracker.ps1')
. (Join-Path $repo 'YtDlpVersionManager.ps1')
. (Join-Path $repo 'PlaylistTrackerBackup.ps1')
$script:checks = 0
function Assert($Condition, [string]$Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
    $script:checks++
    "PASS: $Message"
}
function Reject([scriptblock]$Action, [string]$Pattern, [string]$Message) {
    $failure = $null
    try { $null = & $Action } catch { $failure = $_.Exception.Message }
    Assert ($failure -and $failure -like $Pattern) "$Message ($failure)"
}
function Use-Storage([string]$Name) {
    $app = Join-Path $EvidenceRoot $Name
    Initialize-PlaylistTrackerStorage $app
    return $app
}
function Read-FixtureTracker([string]$Id) {
    Read-TrackedPlaylistConfiguration (Get-TrackedPlaylistStatePaths $Id).ConfigPath
}

$source = Use-Storage 'source'
$folder = Join-Path $EvidenceRoot 'confirmed downloads'
[void][IO.Directory]::CreateDirectory($folder)
$cookie = Join-Path $EvidenceRoot 'synthetic.cookies.txt'
[IO.File]::WriteAllText($cookie, 'SYNTHETIC_COOKIE_VALUE')
foreach ($id in @('PL_A','PL_B','PL_NO_ARCHIVE')) {
    $c = New-TrackedPlaylistConfiguration $id "https://www.youtube.com/playlist?list=$id&example=SYNTHETIC_QUERY" "清單 $id" 'C:\PRIVATE_OLD_FOLDER' @{Mode='CookieFile';CookiePath=$cookie} '重新編碼' 'm4a' '192K'
    $c.created_at = '2024-06-01T00:00:00.1234567Z'
    $c.last_checked_at = '2024-06-02T01:02:03.0000000Z'
    $c.last_success_at = '2024-06-02T00:00:00.0000000Z'
    $c['ignored_extra'] = 'SYNTHETIC_PRIVATE_EXTRA'
    if ($id -eq 'PL_NO_ARCHIVE') {
        foreach ($field in @('schema_version','quality_mode','audio_format','transcode_quality')) { $c.Remove($field) }
    }
    Save-TrackedPlaylistConfiguration $c (Get-TrackedPlaylistStatePaths $id).ConfigPath
}
$original = @{}
foreach ($id in @('PL_A','PL_B','ORPHAN')) {
    $path = (Get-TrackedPlaylistStatePaths $id).ArchivePath
    $bytes = if ($id -eq 'PL_B') { ,[byte[]]@() } else { ,[Text.Encoding]::UTF8.GetBytes("youtube exampleAAA" + [char]13 + [char]10 + "# fixture " + $id + [char]10) }
    [IO.File]::WriteAllBytes($path, $bytes)
    $original[$id] = (Get-FileHash -LiteralPath $path).Hash
}
[IO.File]::WriteAllText((Join-Path $Script:TrackedPlaylistsRoot '.support.json'), 'ignored artifact')
foreach ($relative in @('data/auth','logs','downloads','tools')) {
    $dir = Join-Path $source $relative
    [void][IO.Directory]::CreateDirectory($dir)
    [IO.File]::WriteAllText((Join-Path $dir 'excluded.fixture'), 'EXCLUDED_ARTIFACT')
}
$backupPath = Join-Path $EvidenceRoot 'portable.zip'
$misplaced = (Get-TrackedPlaylistStatePaths 'MISPLACED').ArchivePath
[IO.File]::WriteAllText($misplaced, "#HttpOnly_.example.invalid`tTRUE`t/`tTRUE`t0`tfixture`tsynthetic")
Reject { Export-TrackerBackup $backupPath } '*Unsupported content*' 'headerless HttpOnly Cookie row excluded'
[IO.File]::Delete($misplaced)
$preview = Export-TrackerBackup $backupPath
Assert ($preview.Version -eq 1 -and $preview.Items.Count -eq 4) 'multiple items and version'
Assert (@($preview.Items | Where-Object IsOrphanArchive).Id -ceq 'ORPHAN') 'orphan preview'
Assert (@($preview.Items | Where-Object Id -eq 'PL_B').HasArchive -and @($preview.Items | Where-Object Id -eq 'PL_B').ArchiveBytes -eq 0) 'empty archive distinct from absent'
Assert (-not @($preview.Items | Where-Object Id -eq 'PL_NO_ARCHIVE').HasArchive) 'Tracker with no archive'
$zip = [IO.Compression.ZipArchive]::new([IO.File]::OpenRead($backupPath), 'Read')
try {
    $manifestText = [Text.Encoding]::UTF8.GetString((Read-TrackerBackupZipEntry $zip.GetEntry('manifest.json') 1048576))
    $portableText = [Text.Encoding]::UTF8.GetString((Read-TrackerBackupZipEntry $zip.GetEntry('items/PL_A.json') 1048576))
    Assert ($zip.Entries.Count -eq 7 -and $portableText -notmatch 'SYNTHETIC|PRIVATE|cookie|browser|auth_mode|output_folder|playlist_url') 'only whitelisted fields and declared entries'
} finally { $zip.Dispose() }

$target = Use-Storage 'target'
$settings = @{
    PL_A = @{ OutputFolder=$folder; AuthMode='Browser'; Browser='edge' }
    PL_B = @{ OutputFolder=$folder; AuthMode='CookieFile'; CookieFilePath=$cookie }
    PL_NO_ARCHIVE = @{ OutputFolder=$folder; AuthMode='None' }
}
function Restore-Fixture {
    Import-TrackerBackup -Path $backupPath -ExpectedFingerprint $preview.Fingerprint -TrackerSettings $settings -Confirmed
}
Assert ((Get-TrackerBackupPreview $backupPath).Fingerprint -ceq $preview.Fingerprint -and @(Get-ChildItem -Force $Script:TrackedPlaylistsRoot).Count -eq 0) 'read-only preview'
Reject { Import-TrackerBackup -Path $backupPath -TrackerSettings $settings } '*confirmation*' 'explicit restore confirmation'
Reject { Import-TrackerBackup -Path $backupPath -ExpectedFingerprint ('0' * 64) -TrackerSettings $settings -Confirmed } '*confirmed preview*' 'preview fingerprint mismatch'
$settings.PL_B.OutputFolder = 'C:relative'
Reject { Restore-Fixture } '*absolute Windows path*' 'reject drive-relative output'
$settings.PL_B.OutputFolder = $folder
Assert ((Restore-Fixture).Status -eq 'Restored') 'successful restore'
$c = Read-FixtureTracker PL_A
Assert ($c.enabled -eq $false -and $c.output_folder -ceq $folder -and $c.auth_mode -ceq 'Browser' -and $c.browser -ceq 'edge' -and $c.cookie_file_path -ceq '') 'disabled with selected folder and browser'
Assert ($c.playlist_url -ceq 'https://www.youtube.com/playlist?list=PL_A' -and $c.audio_format -ceq 'm4a' -and $c.quality_mode -ceq '重新編碼' -and $c.transcode_quality -ceq '192K') 'canonical URL and quality'
Assert ($c.playlist_title -ceq '清單 PL_A') 'existing Windows PowerShell reader preserves the restored UTF-8 title'
Assert ($c.created_at -ceq '2024-06-01T00:00:00.1234567Z' -and $c.last_checked_at -ceq '2024-06-02T01:02:03.0000000Z' -and $c.last_success_at -ceq '2024-06-02T00:00:00.0000000Z') 'timestamps preserved'
Assert ((Read-FixtureTracker PL_B).cookie_file_path -ceq $cookie) 'confirmed CookieFile path'
Assert ((Read-FixtureTracker PL_NO_ARCHIVE).quality_mode -ceq '保留來源最佳品質') 'legacy config without quality fields uses existing GUI defaults'
foreach ($id in $original.Keys) {
    Assert ((Get-FileHash -LiteralPath (Get-TrackedPlaylistStatePaths $id).ArchivePath).Hash -ceq $original[$id]) "archive byte round trip $id"
}
Assert (@(Get-TrackedPlaylistConfigurations).Count -eq 3 -and -not (Test-Path -LiteralPath (Get-TrackedPlaylistStatePaths ORPHAN).ConfigPath) -and -not (Test-Path -LiteralPath (Get-TrackedPlaylistStatePaths PL_NO_ARCHIVE).ArchivePath)) 'existing reader and missing-side semantics'
Reject { Restore-Fixture } '*destination conflict*' 'Tracker/Archive conflicts'
$target = Use-Storage 'orphan-conflict'
$before = (Get-TrackedPlaylistStatePaths PL_B).ArchivePath
[IO.File]::WriteAllText($before, 'youtube preexisting')
Reject { Restore-Fixture } '*destination conflict: PL_B*' 'isolated archive conflict'
Assert (@(Get-TrackedPlaylistConfigurations).Count -eq 0 -and [IO.File]::ReadAllText($before) -ceq 'youtube preexisting') 'conflict leaves existing archive and no new configuration'

function Add-BadZip([string]$Name, [scriptblock]$Mutation) {
    $path = Join-Path $EvidenceRoot $Name
    Copy-Item -LiteralPath $backupPath -Destination $path
    $zip = [IO.Compression.ZipArchive]::new([IO.File]::Open($path, 'Open', 'ReadWrite', 'None'), 'Update')
    try { & $Mutation $zip } finally { $zip.Dispose() }
    return $path
}
$bad = Add-BadZip 'traversal.zip' { param($z) Add-TrackerBackupZipEntry $z '../escaped.json' ([byte[]]@(1)) }
Reject { Get-TrackerBackupPreview $bad } '*unsafe*' 'traversal ZIP entry'
$bad = Add-BadZip 'duplicate.zip' { param($z) Add-TrackerBackupZipEntry $z 'items/pl_a.json' ([byte[]]@(1)) }
Reject { Get-TrackerBackupPreview $bad } '*duplicate*' 'case-insensitive duplicate ZIP entry'
$bad = Add-BadZip 'undeclared.zip' { param($z) Add-TrackerBackupZipEntry $z 'items/extra.json' ([byte[]]@(1)) }
Reject { Get-TrackerBackupPreview $bad } '*undeclared*' 'undeclared payload'
$bad = Add-BadZip 'symlink.zip' { param($z) $z.GetEntry('items/PL_A.json').ExternalAttributes = -1610612736 }
Reject { Get-TrackerBackupPreview $bad } '*unsafe*' 'ZIP symlink attributes'
$bad = Add-BadZip 'version.zip' {
    param($z)
    $z.GetEntry('manifest.json').Delete()
    $m = $manifestText | ConvertFrom-Json
    $m.version = 2
    Add-TrackerBackupZipEntry $z 'manifest.json' (ConvertTo-TrackerBackupJson $m)
}
Reject { Get-TrackerBackupPreview $bad } '*format or version*' 'unsupported version'
$bad = Add-BadZip 'fractional-version.zip' {
    param($z)
    $z.GetEntry('manifest.json').Delete()
    $nonInteger = $manifestText.Replace('"version":1', '"version":1.0')
    Add-TrackerBackupZipEntry $z 'manifest.json' ([Text.Encoding]::UTF8.GetBytes($nonInteger))
}
Reject { Get-TrackerBackupPreview $bad } '*format or version*' 'numeric but non-integer version rejected'
$bad = Add-BadZip 'duplicate-items.zip' {
    param($z)
    $z.GetEntry('manifest.json').Delete()
    $m = $manifestText | ConvertFrom-Json
    $m.items += $m.items[0]
    Add-TrackerBackupZipEntry $z 'manifest.json' (ConvertTo-TrackerBackupJson $m)
}
Reject { Get-TrackerBackupPreview $bad } '*Duplicate or empty*' 'duplicate manifest item'
$bad = Add-BadZip 'hash.zip' {
    param($z)
    $z.GetEntry('items/PL_A.archive.txt').Delete()
    Add-TrackerBackupZipEntry $z 'items/PL_A.archive.txt' ([Text.Encoding]::UTF8.GetBytes('youtube substituted'))
}
Reject { Get-TrackerBackupPreview $bad } '*SHA-256 mismatch*' 'Archive SHA-256 mismatch'
$bad = Join-Path $EvidenceRoot 'truncated.zip'
[IO.File]::WriteAllBytes($bad, [byte[]]@(80,75,3,4))
Reject { Get-TrackerBackupPreview $bad } '*' 'truncated ZIP'

$originalMove = (Get-Item Function:Move-TrackerRestoreFile).ScriptBlock
$script:lockedResidual = $null
foreach ($scenario in @('rollback','incomplete')) {
    $target = Use-Storage $scenario
    function Move-TrackerRestoreFile($From,$To) {
        if ($To.EndsWith('PL_B.json')) { throw 'synthetic promotion error' }
        [IO.File]::Move($From, $To)
        if ($scenario -eq 'incomplete' -and $To.EndsWith('PL_A.json')) {
            $script:lockedResidual = [IO.File]::Open($To,'Open','Read','Read')
        }
    }
    try {
        $result = Restore-Fixture
        if ($scenario -eq 'rollback') {
            Assert ($result.Status -eq 'RolledBack' -and @(Get-ChildItem -Force $Script:TrackedPlaylistsRoot | Where-Object Name -ne '.tracker-state.lock').Count -eq 0) 'rollback removes published and staged paths'
        } else {
            Assert ($result.Status -eq 'RecoveryIncomplete' -and $result.ResidualPaths.Count -eq 2) 'incomplete rollback reports residual paths'
            Assert (-not (Read-FixtureTracker PL_A).enabled -and [IO.File]::Exists((Get-TrackedPlaylistStatePaths PL_A).ArchivePath) -and @(Get-TrackedPlaylistConfigurations).Count -eq 1) 'residual Tracker remains disabled and paired'
        }
    } finally { if ($script:lockedResidual) { $script:lockedResidual.Dispose() } }
}
Set-Item Function:Move-TrackerRestoreFile $originalMove

$app = Use-Storage 'worker'
$worker = Join-Path $app 'YoutubeAudioDownloader.ps1'
foreach ($name in @('YoutubeAudioDownloader.ps1','LogPrivacy.ps1','PlaylistTracker.ps1','YtDlpVersionManager.ps1')) { Copy-Item (Join-Path $repo $name) $app }
$tools = Join-Path $app 'tools'
[void][IO.Directory]::CreateDirectory($tools)
$plugin = Join-Path $app 'plugins/source-metadata/yt_dlp_plugins/postprocessor'
[void][IO.Directory]::CreateDirectory($plugin)
[IO.File]::WriteAllText((Join-Path $plugin 'source_metadata.py'), '')
foreach ($tool in @('ffmpeg.exe','ffprobe.exe','deno.exe')) { [IO.File]::WriteAllText((Join-Path $tools $tool), '') }
Add-Type -OutputAssembly (Join-Path $tools 'yt-dlp.exe') -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
public static class TrackerWriterFixture {
    public static void Main(string[] args) {
        string archive = args[Array.IndexOf(args, "--download-archive") + 1];
        string signal = Environment.GetEnvironmentVariable("TRACKER_FIXTURE_SIGNAL");
        if (Environment.GetEnvironmentVariable("YAD_TEST_EXPIRY") == "1") {
            File.AppendAllText(signal + ".runs", "run\n");
            for (int n=1; n<=105; n++) {
                string identity = "{\"id\":\"v" + n + "\",\"playlist_index\":" + n + "}";
                Console.WriteLine("[download] Downloading item " + n + " of 175");
                Console.WriteLine("__YAD_ITEM_START__" + identity.Replace("}",",\"format_id\":\"" + (n == 105 ? "251" : "774") + "\"}"));
                Console.WriteLine("__YAD_FINALIZED__" + identity);
                Console.WriteLine("__YAD_ITEM_SUCCESS__" + identity);
            }
            Console.Out.Flush();
            Thread.Sleep(400);
            for (int n=0; n<4; n++) Console.Error.WriteLine("WARNING: The provided YouTube account cookies are no longer valid.");
            Console.Error.Flush();
            Thread.Sleep(5000);
            File.AppendAllText(signal + ".runs", "unexpected-next\n");
            return;
        }
        File.AppendAllText(archive, "youtube first\n");
        File.WriteAllText(signal, "writing");
        for (int i = 0; i < 300 && !File.Exists(signal + ".done"); i++) Thread.Sleep(50);
        File.AppendAllText(archive, "youtube last\n");
        Console.WriteLine("__YAD_ITEM_START__{\"id\":\"first\",\"format_id\":\"251\"}");
        Console.WriteLine("__YAD_FINALIZED__{\"id\":\"first\"}");
        Console.WriteLine("__YAD_ITEM_SUCCESS__{\"id\":\"first\"}");
    }
}
'@
$env:TRACKER_FIXTURE_SIGNAL = Join-Path $EvidenceRoot 'live-writer'
$workerConfig = New-TrackedPlaylistConfiguration PL_WORKER 'https://www.youtube.com/playlist?list=PL_WORKER' 'worker fixture' $folder @{ Mode='None' } '重新編碼' 'opus' '192K'
$workerPaths = Get-TrackedPlaylistStatePaths PL_WORKER
Save-TrackedPlaylistConfiguration $workerConfig $workerPaths.ConfigPath
function Start-FixtureWorker([string]$ResultFile) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $info.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -HeadlessTrackedConfig "{1}" -HeadlessResultPath "{2}"' -f $worker,$workerPaths.ConfigPath,$ResultFile
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    return [Diagnostics.Process]::Start($info)
}
$lease = Enter-TrackedPlaylistStorage
try {
    Reject { Save-TrackedPlaylistConfiguration $workerConfig $workerPaths.ConfigPath } '*storage is busy*' 'formal config writer refuses held lease'
    Reject { Update-TrackedPlaylistTimestamps $workerPaths.ConfigPath $true } '*storage is busy*' 'timestamp writer refuses held lease'
    $resultFile = Join-Path $EvidenceRoot 'blocked-result.json'
    $child = Start-FixtureWorker $resultFile
    if (-not $child.WaitForExit(15000)) { $child.Kill(); throw 'Blocked worker timed out.' }
    if (-not (Test-Path $resultFile)) { $child.StandardOutput.ReadToEnd(); $child.StandardError.ReadToEnd() }
    $result = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json
    Assert ($child.ExitCode -eq 1 -and $result.reason -like '*storage is busy*' -and -not $result.winforms_loaded -and -not (Test-Path $workerPaths.ArchivePath)) 'direct worker refuses before launch'
    $child.Dispose()
    # Exercise the real Monitor orchestration while leaving the installed
    # Monitor mutex untouched. Only the fixture copy's mutex name differs.
    $monitorPath = Join-Path $app 'PlaylistMonitor.ps1'
    $monitorSource = [IO.File]::ReadAllText((Join-Path $repo 'PlaylistMonitor.ps1'))
    $monitorSource = $monitorSource.Replace('Global\YoutubeAudioDownloader_PlaylistMonitor', ('Local\TrackerBackupFixture_' + [guid]::NewGuid().ToString('N')))
    [IO.File]::WriteAllText($monitorPath, $monitorSource, [Text.UTF8Encoding]::new($true))
    $monitorOutput = & (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $monitorPath -CheckAll
    Assert ($LASTEXITCODE -eq 1 -and ($monitorOutput -join "`n") -like '*storage is busy*' -and -not (Test-Path $workerPaths.ArchivePath)) 'Monitor-launched worker also refuses a held storage lease'
} finally { $lease.Dispose() }

$resultFile = Join-Path $EvidenceRoot 'active-result.json'
$child = Start-FixtureWorker $resultFile
try {
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while (-not $child.HasExited -and -not (Test-Path $env:TRACKER_FIXTURE_SIGNAL) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 50 }
    if ($child.HasExited) { $child.StandardOutput.ReadToEnd(); $child.StandardError.ReadToEnd() }
    Assert (Test-Path $env:TRACKER_FIXTURE_SIGNAL) 'actual Headless worker starts Archive-writing fixture child'
    $managedExe = Join-Path $tools 'yt-dlp.exe'
    Reject { Install-YtDlpUpdate $managedExe Nightly } '*yt-dlp is busy*' 'version update refuses actual Headless writer before network'
    Reject { Restore-YtDlpPreviousVersion $managedExe } '*yt-dlp is busy*' 'version rollback refuses actual Headless writer'
    Reject { Export-TrackerBackup (Join-Path $EvidenceRoot 'busy.zip') } '*storage is busy*' 'export refuses actual Archive writer'
    Reject { Restore-Fixture } '*storage is busy*' 'import refuses actual Archive writer'
} finally {
    [IO.File]::WriteAllText(($env:TRACKER_FIXTURE_SIGNAL + '.done'), '')
    if (-not $child.WaitForExit(15000)) { $child.Kill(); throw 'Fixture worker timed out.' }
}
$result = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json
Assert ($child.ExitCode -eq 0 -and $result.success -and -not $result.winforms_loaded) 'headless envelope and exit behavior retained'
$child.Dispose()
$c = Read-FixtureTracker PL_WORKER
Assert ($c.last_checked_at -and $c.last_success_at) 'worker commits timestamps before lease release'
$final = Export-TrackerBackup (Join-Path $EvidenceRoot 'after-worker.zip')
Assert ($final.Items[0].ArchiveBytes -eq [IO.File]::ReadAllBytes($workerPaths.ArchivePath).Length -and [IO.File]::ReadAllText($workerPaths.ArchivePath).Contains('youtube last')) 'post-worker backup includes both Archive writes'
$heldVersionGate = Enter-YtDlpGate (Join-Path $tools 'yt-dlp.exe') -Exclusive
try {
    $archiveHash = (Get-FileHash -LiteralPath $workerPaths.ArchivePath).Hash
    $monitorOutput = & (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $monitorPath -CheckAll
    Assert ($LASTEXITCODE -eq 1 -and ($monitorOutput -join "`n") -like '*yt-dlp is busy*' -and
        (Get-FileHash -LiteralPath $workerPaths.ArchivePath).Hash -ceq $archiveHash) 'Monitor worker cannot start yt-dlp under a version writer lease'
} finally { $heldVersionGate.Dispose() }
$env:YAD_TEST_EXPIRY='1'
try {
    $c.auth_mode='CookieFile'
    $c.cookie_file_path=$cookie
    $c.last_success_at='2021-01-01T00:00:00Z'
    $c.last_checked_at=$null
    Save-TrackedPlaylistConfiguration $c $workerPaths.ConfigPath
    $resultFile=Join-Path $EvidenceRoot 'expired-result.json'
    $child=Start-FixtureWorker $resultFile
    $stdout=$child.StandardOutput.ReadToEndAsync()
    $stderr=$child.StandardError.ReadToEndAsync()
    if(!$child.WaitForExit(30000)){ $child.Kill();throw 'expired worker timeout' }
    $result=Get-Content $resultFile -Raw -Encoding UTF8|ConvertFrom-Json
    Assert ($child.ExitCode -eq 1 -and !$result.success -and !$result.winforms_loaded -and
        $result.new_videos_downloaded -eq 105 -and $result.reason -match 'Cookie 已失效') 'expiry fails actual headless worker without losing completed items'
    $child.Dispose()
    $saved=Read-FixtureTracker PL_WORKER
    Assert ($saved.last_checked_at -and $saved.last_success_at -eq $c.last_success_at) 'expiry preserves tracker success time'
    $other=New-TrackedPlaylistConfiguration PL_WORKER2 'https://www.youtube.com/playlist?list=PL_WORKER2' 'second' $folder @{Mode='CookieFile';CookiePath=$cookie} '重新編碼' 'opus' '192K'
    Save-TrackedPlaylistConfiguration $other (Get-TrackedPlaylistStatePaths PL_WORKER2).ConfigPath
    $monitorOutput = & (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $monitorPath -CheckAll
    $exit=$LASTEXITCODE
    $runs=@(Get-Content ($env:TRACKER_FIXTURE_SIGNAL+'.runs'))
    Assert ($exit -eq 1 -and $runs.Count -eq 2 -and $runs -notcontains 'unexpected-next' -and
        ($monitorOutput -join ' ') -match 'Checked: 1' -and
        ($monitorOutput -join ' ') -match 'New videos downloaded: 105') 'Monitor stops dispatch after expired worker'
    Assert ((Get-FileHash -LiteralPath $workerPaths.ArchivePath).Hash -eq $archiveHash) 'expiry does not rewrite Archive'
} finally { $env:YAD_TEST_EXPIRY=$null }
"Tracker backup PASS: $checks assertions"
