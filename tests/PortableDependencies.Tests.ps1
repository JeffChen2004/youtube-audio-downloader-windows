param(
    [Parameter(Mandatory)][string]$EvidenceRoot,
    [Parameter(Mandatory)][string]$FfmpegZip,
    [Parameter(Mandatory)][string]$BgutilZip,
    [Parameter(Mandatory)][string]$YtDlpExe
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$sourcePath = Join-Path $root 'YoutubeAudioDownloader.ps1'
$parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($sourcePath,[ref]$null,[ref]$parseErrors)
if ($parseErrors.Count) { throw 'Downloader syntax error' }
foreach ($name in 'Ensure-Tools','Ensure-PoTokenProviderRetryPatch','ConvertTo-ProcessArgument','Assert-DownloadNotCancelled') {
    $definition = $ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
    . ([scriptblock]::Create($definition.Extent.Text))
}
function Assert-True([bool]$Value,[string]$Message) {
    if (-not $Value) { throw $Message }
    Write-Output "PASS $Message"
}
function Write-Log([string]$Message) {}
function Initialize-YtDlpInstallation([string]$Path) {}
function Invoke-WebRequest([switch]$UseBasicParsing,[string]$Uri,[string]$OutFile,[int]$TimeoutSec) {
    if ($Uri -ne 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip') { throw "Unexpected fetch: $Uri" }
    $script:ArchiveReads++
    Copy-Item -LiteralPath $FfmpegZip -Destination $OutFile
}

[void](New-Item -ItemType Directory -Path $EvidenceRoot)
$env:TEMP = Join-Path $EvidenceRoot 'temp'
$env:APPDATA = Join-Path $EvidenceRoot 'appdata'
$env:LOCALAPPDATA = Join-Path $EvidenceRoot 'localappdata'
foreach ($directory in $env:TEMP,$env:APPDATA,$env:LOCALAPPDATA) {
    [void][IO.Directory]::CreateDirectory($directory)
}
$ToolsRoot = Join-Path $EvidenceRoot 'tools'
$OutputRoot = Join-Path $EvidenceRoot 'output'
$Ffmpeg = Join-Path $ToolsRoot 'ffmpeg.exe'
$Ffprobe = Join-Path $ToolsRoot 'ffprobe.exe'
$Deno = Join-Path $ToolsRoot 'deno.exe'
$YtDlp = Join-Path $ToolsRoot 'yt-dlp.exe'
$SourceMetadataPlugin = Join-Path $root 'plugins/source-metadata/yt_dlp_plugins/postprocessor/source_metadata.py'
[void][IO.Directory]::CreateDirectory($ToolsRoot)
[IO.File]::WriteAllText($Deno,'unused test fixture')
$script:ArchiveReads = 0
Ensure-Tools
Assert-True ((Test-Path -LiteralPath $Ffmpeg -PathType Leaf) -and (Test-Path -LiteralPath $Ffprobe -PathType Leaf) -and $script:ArchiveReads -eq 1) 'fresh install provisions FFmpeg and FFprobe from one archive'
foreach ($binary in $Ffmpeg,$Ffprobe) {
    $versionLines = @(& $binary -version)
    $versionLine = $versionLines[0]
    Assert-True ($LASTEXITCODE -eq 0 -and $versionLine -match '^ff(mpeg|probe) version ') "archive binary runs: $versionLine"
}
Ensure-Tools
Assert-True ($script:ArchiveReads -eq 1) 'complete install makes no new fetch'
$existing = (Get-FileHash -LiteralPath $Ffmpeg).Hash
Move-Item -LiteralPath $Ffprobe -Destination (Join-Path $EvidenceRoot 'first-ffprobe.exe')
Ensure-Tools
Assert-True ((Get-FileHash -LiteralPath $Ffmpeg).Hash -eq $existing -and [IO.File]::Exists($Ffprobe) -and $script:ArchiveReads -eq 2) 'FFprobe-only repair preserves existing FFmpeg'
Assert-True (@(Get-ChildItem -LiteralPath $env:TEMP -Force).Count -eq 0) 'FFmpeg scratch directories cleaned'

# Make the original ZIP discoverable by yt-dlp's default lookup, as on a fresh runtime.
Copy-Item -LiteralPath $YtDlpExe -Destination $YtDlp
$stockRoot = Join-Path $ToolsRoot 'yt-dlp-plugins'
[void][IO.Directory]::CreateDirectory($stockRoot)
$stock = Join-Path $stockRoot 'bgutil-ytdlp-pot-provider.zip'
Copy-Item -LiteralPath $BgutilZip -Destination $stock
$PoTokenRoot = Join-Path $ToolsRoot 'po-token-provider'
$pluginRoot = Ensure-PoTokenProviderRetryPatch $stock
$patched = Join-Path $pluginRoot 'bgutil/yt_dlp_plugins/extractor/getpot_bgutil_http.py'
$patchedText = Get-Content -LiteralPath $patched -Raw
Assert-True ([regex]::Matches($patchedText,'self\._request_webpage_with_retry\(').Count -eq 2 -and
    $patchedText -match 'except HTTPError:' -and $patchedText -match 'except TransportError' -and
    $patchedText -match 'for attempt in range\(2\):') 'current upstream two HTTP call sites use the bounded retry wrapper'
$expectedHash = (Get-FileHash -LiteralPath $patched).Hash
[void](Ensure-PoTokenProviderRetryPatch $stock)
Assert-True ((Get-FileHash -LiteralPath $patched).Hash -eq $expectedHash) 'repeat preparation yields identical patched module'

$start = $ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Start-Download'},$true)
$startText = $start.Extent.Text
$disableDefaults = $startText.IndexOf('$args.Add(''--no-plugin-dirs'')')
$explicitProvider = $startText.IndexOf('$args.Add($providerSession.PluginRoot)')
$explicitMetadata = $startText.IndexOf('$args.Add($MetadataPluginRoot)')
Assert-True ($disableDefaults -ge 0 -and $disableDefaults -lt $explicitProvider -and $explicitProvider -lt $explicitMetadata) 'production preserve-source arguments replace the default search with the two explicit bundle roots'

$metadataRoot = Join-Path $root 'plugins'
$cli = @('--ignore-config','--no-update','--no-remote-components','--verbose','--no-plugin-dirs',
    '--plugin-dirs',$pluginRoot,'--plugin-dirs',$metadataRoot)
$info = [Diagnostics.ProcessStartInfo]::new($YtDlp)
$info.Arguments = ($cli | ForEach-Object { ConvertTo-ProcessArgument $_ }) -join ' '
$info.UseShellExecute = $false
$info.RedirectStandardError = $true
$info.CreateNoWindow = $true
$child = [Diagnostics.Process]::Start($info)
try {
    $stderr = $child.StandardError.ReadToEnd()
    $child.WaitForExit()
    $dirs = ($stderr -split '\r?\n' | Where-Object { $_ -like '[[]debug[]] Plugin directories:*' })
    Assert-True ($child.ExitCode -eq 2 -and $stderr -match 'You must provide at least one URL') 'yt-dlp offline probe performed no download'
    Assert-True ($dirs -like '*plugin-runtime\bgutil\yt_dlp_plugins*' -and $dirs -notlike '*bgutil-ytdlp-pot-provider.zip*' -and
        $stderr -match 'Post-Processor Plugins: .*SourceMetadataPP') 'real yt-dlp sees patched provider namespace and loads metadata postprocessor'
    Assert-True ($stderr -notmatch 'Error while importing module') 'no yt-dlp plugin import errors'
    Write-Output $dirs
} finally { $child.Dispose() }
