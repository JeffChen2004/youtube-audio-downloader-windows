[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Destination,
    [switch]$RequireCleanCommit
)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or $PSVersionTable.PSVersion -lt [version]'5.1' -or -not [Environment]::Is64BitProcess) {
    throw 'Use 64-bit Windows PowerShell 5.1 to build this candidate.'
}

$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).ProviderPath
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$parent = (Resolve-Path -LiteralPath ([IO.Path]::GetDirectoryName($output))).ProviderPath
for ($ancestor = [IO.DirectoryInfo]::new($parent); $null -ne $ancestor; $ancestor = $ancestor.Parent) {
    if ($ancestor.FullName -eq $root -or
        ($ancestor.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Test-Path -LiteralPath (Join-Path $ancestor.FullName '.git'))) {
        throw 'Choose an existing parent outside Git checkouts and directory links.'
    }
}
if (Test-Path -LiteralPath $output) { throw 'Destination must be a new directory.' }

$baseline = & git -C $root rev-parse --verify HEAD
if ($LASTEXITCODE -ne 0 -or -not $baseline) { throw 'Cannot identify the source checkout HEAD.' }
$status = @(& git --no-optional-locks -C $root status --porcelain=v1 --untracked-files=all)
if ($LASTEXITCODE -ne 0) { throw 'Cannot record source status.' }
if ($RequireCleanCommit -and $status.Count) { throw 'Final packaging requires a clean source checkout.' }

$payload = @(
    'YoutubeAudioDownloader.ps1'
    'DownloaderGuiLayout.ps1'
    'DownloaderGuiWork.ps1'
    'CookieBridgeManagement.ps1'
    'CookieBridgeGui.ps1'
    'DownloaderGuiStyle.ps1'
    'LogPrivacy.ps1'
    'PlaylistTracker.ps1'
    'PlaylistTrackerBackup.ps1'
    'PlaylistTrackerBackupGui.ps1'
    'PlaylistMonitor.ps1'
    'PlaylistMonitorTask.ps1'
    'YtDlpVersionManager.ps1'
    'YtDlpVersionTasks.ps1'
    'YtDlpVersionGui.ps1'
    '啟動下載器.cmd'
    'plugins/source-metadata/yt_dlp_plugins/postprocessor/source_metadata.py'
    'integrations/music-renamer/MusicRenamerLauncher.ps1'
    'integrations/music-renamer/README.md'
    'tools/cookie-bridge/extension/manifest.json'
    'tools/cookie-bridge/extension/popup.html'
    'tools/cookie-bridge/extension/popup.js'
    'tools/cookie-bridge/extension/service_worker.js'
    'tools/cookie-bridge/CookieBridge.cs'
    'tools/cookie-bridge/build.ps1'
    'tools/cookie-bridge/cookie-bridge.cmd'
    'tools/cookie-bridge/README.md'
    'README.md'
    'LICENSE'
    'docs/private-portable.md'
    'docs/tracker-backup.md'
    'docs/yt-dlp-version-management.md'
)
$phase6A = @(
    'AGENTS.md'
    'DownloaderGuiLayout.ps1'
    'README.md'
    'YoutubeAudioDownloader.ps1'
    'docs/current-state.md'
    'integrations/music-renamer/MusicRenamerLauncher.ps1'
    'integrations/music-renamer/README.md'
    'tests/music-renamer/B2.Tests.ps1'
)
$packaging = @('packaging/DownloaderLauncher.cs', 'packaging/Build-PrivatePortable.ps1', 'docs/private-portable.md')

function Get-SourceRecord([string]$RelativePath) {
    $path = $root
    foreach ($part in ($RelativePath -split '/')) {
        $path = Join-Path $path $part
        $item = Get-Item -LiteralPath $path -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked source is not allowed: $RelativePath" }
    }
    if ($item.PSIsContainer) { throw "Expected a source file: $RelativePath" }
    [ordered]@{ path = $RelativePath; sha256 = (Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant() }
}

$payloadInputs = @($payload | ForEach-Object { Get-SourceRecord $_ })
$phase6AInputs = @($phase6A | ForEach-Object { Get-SourceRecord $_ })
$packageInputs = @($packaging | ForEach-Object { Get-SourceRecord $_ })
$framework = Join-Path ([Environment]::GetFolderPath('Windows')) 'Microsoft.NET\Framework64\v4.0.30319'
$compiler = Join-Path $framework 'csc.exe'
if (-not [IO.File]::Exists($compiler)) { throw 'The .NET Framework C# compiler is missing.' }

# An incomplete build has no Manifest. Always retry into a new directory.
[void](New-Item -ItemType Directory -Path $output)
foreach ($inputFile in $payloadInputs) {
    $target = Join-Path $output $inputFile.path
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    Copy-Item -LiteralPath (Join-Path $root $inputFile.path) -Destination $target
    if ((Get-FileHash -LiteralPath $target).Hash -ne $inputFile.sha256) {
        throw "Source changed while copying: $($inputFile.path)"
    }
}

$launcher = Join-Path $output 'YouTubeAudioDownloader.exe'
& $compiler /nologo /target:winexe /platform:anycpu /optimize+ /codepage:65001 /reference:System.Windows.Forms.dll "/out:$launcher" (Join-Path $root $packaging[0])
if ($LASTEXITCODE -ne 0 -or -not [IO.File]::Exists($launcher)) { throw 'Launcher compilation failed.' }
$shell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
& $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $output 'tools/cookie-bridge/build.ps1')
if ($LASTEXITCODE -ne 0) { throw 'Cookie Bridge compilation failed.' }
& (Join-Path $output 'tools/cookie-bridge/dist/cookie-bridge.exe') self-test
if ($LASTEXITCODE -ne 0) { throw 'Cookie Bridge self-test failed.' }

foreach ($record in ($payloadInputs + $phase6AInputs + $packageInputs)) {
    if ((Get-SourceRecord $record.path).sha256 -ne $record.sha256) {
        throw "Source changed during build: $($record.path)"
    }
}
$finalHead = & git -C $root rev-parse --verify HEAD
if ($LASTEXITCODE -ne 0 -or $finalHead -cne $baseline) { throw 'Source HEAD changed during build.' }
$finalStatus = @(& git --no-optional-locks -C $root status --porcelain=v1 --untracked-files=all)
if ($LASTEXITCODE -ne 0) { throw 'Cannot recheck source status.' }
if ($RequireCleanCommit -and $finalStatus.Count) { throw 'Source checkout became dirty during build.' }
$dirty = $status.Count -gt 0 -or $finalStatus.Count -gt 0
$buildInfo = [ordered]@{
    schema = 1
    kind = if ($dirty) { 'private-portable-working-tree-snapshot' } else { 'private-portable-clean-commit' }
    sourceHead = $baseline
    dirty = $dirty
    snapshotBasis = if ($dirty) { 'Working-tree file bytes, including any uncommitted changes' } else { 'Clean checkout of sourceHead; hashes describe checkout bytes' }
    phase6AHandoffFilesAtBuild = $phase6AInputs
    packagingSources = $packageInputs
    distributedSources = $payloadInputs
    buildUtc = [datetime]::UtcNow.ToString('o')
    windowsPowerShell = $PSVersionTable.PSVersion.ToString()
    frameworkCompilerVersion = (Get-Item -LiteralPath $compiler).VersionInfo.FileVersion
    frameworkCompilerSha256 = (Get-FileHash -LiteralPath $compiler).Hash.ToLowerInvariant()
    cookieBridgeSelfTest = 'PASS'
}
$utf8 = [Text.UTF8Encoding]::new($false)
[IO.File]::WriteAllText((Join-Path $output 'build-info.json'), ($buildInfo | ConvertTo-Json -Depth 6), $utf8)
$paths = $payload + @('YouTubeAudioDownloader.exe', 'tools/cookie-bridge/dist/cookie-bridge.exe', 'build-info.json')
$manifest = foreach ($relative in ($paths | Sort-Object)) {
    $file = Get-Item -LiteralPath (Join-Path $output $relative)
    [ordered]@{ path = $relative; bytes = $file.Length; sha256 = (Get-FileHash -LiteralPath $file.FullName).Hash.ToLowerInvariant() }
}
[IO.File]::WriteAllText((Join-Path $output 'Manifest.json'), (@($manifest) | ConvertTo-Json -Depth 4), $utf8)
Write-Output "Candidate: $output"
