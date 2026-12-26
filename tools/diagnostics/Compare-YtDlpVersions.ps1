param(
    [Parameter(Mandatory=$true)][string]$Url,
    [Parameter(Mandatory=$true)][string]$CookiePath
)
$ErrorActionPreference = 'Stop'
$diagnosticStep = '載入診斷元件'
trap {
    # Unhandled PowerShell errors otherwise print the command and supplied paths.
    [Console]::Error.WriteLine("版本比較未完成（$diagnosticStep）。請檢查輸入檔、依賴及目錄權限。")
    exit 1
}
$root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
# Load existing process/provider helpers without constructing the GUI.
$source = Get-Content -LiteralPath (Join-Path $root 'YoutubeAudioDownloader.ps1') -Raw
$helpers = $source.Substring(0, $source.IndexOf('$form = [System.Windows.Forms.Form]'))
$helpers = $helpers.Replace('$AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path', '$AppRoot = $root')
Invoke-Expression $helpers
$AppRoot=$root
function Write-Log([string]$Message) { Write-Output (Protect-DownloaderLog $Message) | Out-Host }
$report = [System.Collections.Generic.List[string]]::new()
$results = @()
$nightly = Join-Path $ToolsRoot 'yt-dlp-nightly.exe'
$reportPath = Join-Path $root ('logs\version-comparison-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
$cookieCopy = Join-Path $env:TEMP ('ytdlp-version-cookie-' + [guid]::NewGuid().ToString('N') + '.txt')
$diagnosticStep = '讀取指定的認證檔案'
$cookieBytes = [System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $CookiePath))
$diagnosticStep = '檢查 yt-dlp 版本與使用鎖'
$installedLease = Enter-YtDlpUse $YtDlp
try {
    $installedHash = Get-YtDlpHash $YtDlp
    if (-not (Test-Path $nightly)) { throw 'Download official nightly to tools\yt-dlp-nightly.exe first.' }
    $diagnosticStep = '準備下載服務'
    $provider = Ensure-PoTokenProvider
    $report.Add("Client: mweb; identical cookie snapshot for each run; Deno: $Deno")
    foreach ($line in $provider.SetupLines) { $report.Add($line) }
    foreach ($build in @('installed','nightly-reference')) {
        $exe = if ($build -eq 'installed') { $YtDlp } else { $nightly }
        [System.IO.File]::WriteAllBytes($cookieCopy, $cookieBytes)
        $version = Invoke-CapturedProcess $exe @('--ignore-config','--version') -YtDlpUsePath $exe
        $arguments = @('--no-update','-v','-J','--no-playlist','--skip-download','--cookies',$cookieCopy,'--js-runtimes',"deno:$Deno",'--ffmpeg-location',$ToolsRoot,'--plugin-dirs',$provider.PluginRoot,'--extractor-args','youtube:player_client=mweb','--extractor-args',"youtubepot-bgutilhttp:base_url=$($provider.BaseUrl)",'--',$Url)
        $diagnosticStep = "檢查 $build"
        Write-Log "Testing $build..."
        $run = Invoke-CapturedProcess $exe $arguments -YtDlpUsePath $exe
        $info=$null
        try { $info=($run.Stdout -join "`n") | ConvertFrom-Json } catch { }
        $diagnostic=[pscustomobject]@{Client='mweb';Info=$info;ExitCode=$run.ExitCode;CookiesArgumentPresent=$true;Lines=@($run.Stderr)}
        $formats=Get-PremiumClientDiffResult $diagnostic
        $row=[pscustomobject]@{
            Build=$build; Version=($version.Stdout -join ' '); ExitCode=$run.ExitCode; JsonAvailable=($null -ne $info)
            Premium=$formats.PremiumConfirmed
            GvsToken=(@($run.Stderr | Where-Object {$_ -match 'Retrieved a gvs PO Token for mweb client'}).Count -gt 0)
            AudioCount=$formats.AudioFormats.Count; Has141=$formats.Has141; Has774=$formats.Has774
            BestOpus=$formats.BestOpus; BestAac=$formats.BestAac
            Warnings=@($run.Stderr | Where-Object {$_ -match '^(WARNING|ERROR):'} | ForEach-Object { Get-DownloadLogMessage $_ } | Select-Object -Unique)
        }
        $results += $row
        $summary=$row | ConvertTo-Json -Depth 6
        $report.Add("===== $build ====="); $report.Add($summary)
        Write-Log $summary
        foreach ($audio in $formats.AudioFormats) { $report.Add((Format-PremiumClientDiffAudio $audio)) }

    }
    if ($results[0].JsonAvailable -and $results[1].JsonAvailable -and $results[0].ExitCode -eq 0 -and $results[1].ExitCode -eq 0) {
        if (($results[1].Has774 -and -not $results[0].Has774) -or ($results[1].Has141 -and -not $results[0].Has141)) {
            $conclusion='The installed build exposed fewer Premium formats than the Nightly reference for this URL.'
        } elseif ($results[0].Has774 -eq $results[1].Has774 -and $results[0].Has141 -eq $results[1].Has141) {
            $conclusion='No Premium high-bitrate format difference between the installed and Nightly reference builds for this URL.'
        } else { $conclusion='Premium format exposure differs; review the two summaries.' }
    } else { $conclusion='Comparison incomplete: at least one probe failed.' }
    $report.Add($conclusion); Write-Log $conclusion
} finally {
    try { $report.Add("Installed executable unchanged: $((Get-YtDlpHash $YtDlp) -eq $installedHash)") }
    finally { Exit-YtDlpUse $installedLease }
    try {
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($reportPath))
        [System.IO.File]::WriteAllText($reportPath, (@($report | ForEach-Object { Protect-DownloaderLog $_ }) -join "`r`n"), [System.Text.Encoding]::UTF8)
    } finally {
        if (Test-Path -LiteralPath $cookieCopy) { Remove-Item -LiteralPath $cookieCopy }
        if ($Script:PoTokenProviderProcess -and -not $Script:PoTokenProviderProcess.Process.HasExited) { $Script:PoTokenProviderProcess.Process.Kill() }
    }
    Write-Log "Report: $reportPath"
}
