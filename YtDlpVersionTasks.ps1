# Worker operations for the version window. No WinForms objects enter this runspace.

function Read-YtDlpStartupSettings([string]$Path) {
    $file = Join-Path (Get-YtDlpManagementRoot $Path) 'startup-check.json'
    if (-not [IO.File]::Exists($file)) { return [pscustomobject]@{ Schema=1; Enabled=$true; LastAttemptUtc=$null } }
    $settings = Read-YtDlpJson $file
    if (-not (Test-YtDlpMetadataSchema $settings) -or $settings.Enabled -isnot [bool] -or
        -not $settings.PSObject.Properties['LastAttemptUtc']) { throw 'Invalid yt-dlp startup-check settings.' }
    if ($null -ne $settings.LastAttemptUtc -and $settings.LastAttemptUtc -isnot [long] -and $settings.LastAttemptUtc -isnot [int]) {
        throw 'Invalid yt-dlp startup-check timestamp.'
    }
    return $settings
}

function Enter-YtDlpStartupGate([string]$Path) {
    $root = Get-YtDlpManagementRoot $Path
    [void][IO.Directory]::CreateDirectory($root)
    return [IO.File]::Open((Join-Path $root 'startup-check.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
}

function Set-YtDlpStartupCheck([string]$Path, [bool]$Enabled) {
    $gate = Enter-YtDlpStartupGate $Path
    try {
        $settings = Read-YtDlpStartupSettings $Path
        $settings.Enabled = $Enabled
        Write-YtDlpJson (Join-Path (Get-YtDlpManagementRoot $Path) 'startup-check.json') $settings
    } finally { $gate.Dispose() }
}

function Reserve-YtDlpStartupCheck([string]$Path, [datetime]$Now = [datetime]::UtcNow) {
    try { $gate = Enter-YtDlpStartupGate $Path } catch [IO.IOException] { return 'Busy' }
    try {
        $settings = Read-YtDlpStartupSettings $Path
        if (-not $settings.Enabled) { return 'Disabled' }
        $ticks = $Now.ToUniversalTime().Ticks
        if ($null -ne $settings.LastAttemptUtc -and ($ticks - [long]$settings.LastAttemptUtc) -lt [TimeSpan]::TicksPerDay) { return 'Throttled' }
        # Claim before the network request. A failed request also consumes the attempt.
        $settings.LastAttemptUtc = $ticks
        Write-YtDlpJson (Join-Path (Get-YtDlpManagementRoot $Path) 'startup-check.json') $settings
        return 'Reserved'
    } finally { $gate.Dispose() }
}

function Get-YtDlpDisplayTarget($Status) {
    if ($Status.PreferredChannel) { return $Status.PreferredChannel }
    if ($Status.Installed.Channel -in @('Stable','Nightly')) { return $Status.Installed.Channel }
    if (Test-YtDlpLegacyStableVersion $Status.Installed.Version) { return 'Stable' }
    return 'Nightly'
}

function Invoke-VersionDependencyProbe([string]$Path, [string]$Arguments, [switch]$ManagedYtDlp) {
    $lease = $null
    $child = $null
    $uncertain = $false
    try {
        if ($ManagedYtDlp) { $lease = Enter-YtDlpUse $Path }
        $info = [Diagnostics.ProcessStartInfo]::new($Path, $Arguments)
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $child = [Diagnostics.Process]::Start($info)
        $stdout = $child.StandardOutput.ReadToEndAsync()
        $stderr = $child.StandardError.ReadToEndAsync()
        if (-not $child.WaitForExit(6000)) { throw '版本探測逾時。' }
        if (-not $stdout.Wait(500) -or -not $stderr.Wait(500)) { throw '版本探測輸出未關閉。' }
        return [pscustomobject]@{ ExitCode=$child.ExitCode; Stdout=$stdout.Result; Stderr=$stderr.Result }
    } finally {
        try {
            if ($child -and -not $child.HasExited) {
                $uncertain = $true
                try { $child.Kill(); $uncertain = -not $child.WaitForExit(1000) } catch { }
            }
        } finally {
            if ($child) { $child.Dispose() }
            if ($lease) { Exit-YtDlpUse $lease -Uncertain:$uncertain }
        }
    }
}

function Get-VersionDependencyExecutable([string]$Name, [string]$Path, [string]$Arguments, [string]$Pattern) {
    if (-not [IO.File]::Exists($Path)) { return "$Name：未安裝" }
    try {
        $probe = Invoke-VersionDependencyProbe $Path $Arguments
        if ($probe.ExitCode -ne 0) { return "$Name：檔案存在，版本指令失敗（exit $($probe.ExitCode)）" }
        if ($probe.Stdout -match $Pattern) { return "$Name：可執行，版本 $($Matches[1])" }
        return "$Name：可執行，版本未確認"
    } catch { return "$Name：檔案存在，未驗證（$($_.Exception.Message)）" }
}

function Get-YtDlpDependencyStatus([string]$Path) {
    $tools = [IO.Path]::GetDirectoryName($Path)
    $app = [IO.Path]::GetDirectoryName($tools)
    Get-VersionDependencyExecutable 'FFmpeg' (Join-Path $tools 'ffmpeg.exe') '-version' '(?m)^ffmpeg version ([^\s]+)'
    Get-VersionDependencyExecutable 'FFprobe' (Join-Path $tools 'ffprobe.exe') '-version' '(?m)^ffprobe version ([^\s]+)'
    Get-VersionDependencyExecutable 'Deno' (Join-Path $tools 'deno.exe') '--version' '(?m)^deno ([^\s]+)'
    $ejs = '未驗證（未取得 yt-dlp 本機回報）'
    if ([IO.File]::Exists($Path)) {
        try {
            $probe = Invoke-VersionDependencyProbe $Path '--ignore-config --no-update --no-plugin-dirs --no-remote-components --verbose --list-extractors' -ManagedYtDlp
            if ($probe.ExitCode -eq 0 -and $probe.Stderr -match '(?im)^\[debug\].*Optional libraries:.*\byt[_-]dlp[_-]ejs[-=]([0-9][\w.+-]*)') {
                $ejs = "yt-dlp 回報版本 $($Matches[1])（求解未驗證）"
            }
        } catch { $ejs = '未驗證（本機探測未完成）' }
    }
    "EJS：$ejs"

    $provider = Join-Path $tools 'po-token-provider\bgutil-ytdlp-pot-provider\server'
    $providerState = if ([IO.File]::Exists((Join-Path $provider 'src\main.ts'))) {
        if ([IO.Directory]::Exists((Join-Path $provider 'node_modules'))) { '來源與依賴目錄存在，執行未驗證' }
        else { '來源存在，依賴目錄未找到' }
    } else { '本機來源未找到' }
    "PO Token Provider：$providerState"
    $ping = '本機 /ping 未確認'
    try {
        $request = [Net.HttpWebRequest]::Create('http://127.0.0.1:4416/ping')
        $request.Timeout = 1500
        $request.Proxy = $null
        $request.AllowAutoRedirect = $false
        $response = $request.GetResponse()
        try { if ([int]$response.StatusCode -eq 200) { $ping = '本機 /ping 健康（HTTP 200，服務身分未驗證）' } }
        finally { $response.Dispose() }
    } catch { }
    "服務健康：$ping"
    foreach ($item in @(
        @('PO Token plugin ZIP', (Join-Path $tools 'yt-dlp-plugins\bgutil-ytdlp-pot-provider.zip')),
        @('PO Token plugin runtime', (Join-Path $tools 'po-token-provider\plugin-runtime\bgutil\yt_dlp_plugins\extractor\getpot_bgutil_http.py')),
        @('來源 Metadata plugin', (Join-Path $app 'plugins\source-metadata\yt_dlp_plugins\postprocessor\source_metadata.py'))
    )) {
        $present = if ([IO.File]::Exists($item[1])) { '檔案存在，載入未驗證' } else { '未找到' }
        "$($item[0])：$present"
    }
}

function Invoke-YtDlpVersionTask([string]$Kind, [string]$Path, [string]$Channel, $Selection) {
    $answer = [pscustomobject]@{ Status=$null; Plan=$null; Dependencies=$null; Skip=$null; Outcome=$null; Problem=$null }
    try {
        switch ($Kind) {
            'Auto' {
                $answer.Skip = Reserve-YtDlpStartupCheck $Path
                if ($answer.Skip -eq 'Reserved') {
                    $answer.Skip = $null
                    $answer.Status = Get-YtDlpInstallation $Path
                    $answer.Plan = Get-YtDlpUpdateForInstallation $answer.Status (Get-YtDlpDisplayTarget $answer.Status)
                }
            }
            'Local' {
                $answer.Status = Get-YtDlpInstallation $Path
                $answer.Dependencies = @(Get-YtDlpDependencyStatus $Path)
            }
            'Check' {
                $answer.Status = Get-YtDlpInstallation $Path
                $answer.Plan = Get-YtDlpUpdateForInstallation $answer.Status $Channel
            }
            'Apply' {
                $answer.Outcome = Install-YtDlpUpdate -Path $Path -Channel $Selection.Release.Channel -ExpectedVersion $Selection.Release.Version -ExpectedInstallation $Selection.Installation
            }
            'Rollback' { $answer.Outcome = Restore-YtDlpPreviousVersion $Path $Selection }
        }
    } catch { $answer.Problem = $_.Exception.Message }
    if ($Kind -in @('Apply','Rollback')) {
        try { $answer.Status = Get-YtDlpInstallation $Path }
        catch { if (-not $answer.Problem) { $answer.Problem = "操作已結束，重新讀取狀態失敗：$($_.Exception.Message)" } }
    }
    return $answer
}
