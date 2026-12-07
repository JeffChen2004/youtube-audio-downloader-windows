$script:CookieBridgeHostName = 'com.youtube_audio_downloader.cookie_bridge'
$script:CookieBridgeOrigin = 'chrome-extension://fijankghajiibgecbhcplneaebaijgma/'

function Read-CookieBridgeRegistry([string]$Hive, [string]$View, [string]$Key, [string]$Name) {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($Hive,$View)
    try {
        $subkey = $base.OpenSubKey($Key,$false)
        if (-not $subkey) { return $null }
        try {
            if ($Name -notin $subkey.GetValueNames()) { return $null }
            return @{ Kind=[string]$subkey.GetValueKind($Name); Value=$subkey.GetValue($Name,$null,'DoNotExpandEnvironmentNames') }
        } finally { $subkey.Dispose() }
    } finally { $base.Dispose() }
}

function Test-CookieBridgeLocalPath([string]$Path) {
    if ($Path -notmatch '^[a-zA-Z]:[\\/]' -or $Path.Substring(2).Contains(':')) { return $false }
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Path))
    return $drive.DriveType -notin @('Network','Unknown','NoRootDirectory')
}

function Get-CookieBridgeFileHash([string]$Path) {
    $stream = [IO.File]::OpenRead($Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') }
    finally { $sha.Dispose(); $stream.Dispose() }
}

function Get-CookieBridgeRegistration([string]$Root) {
    $expectedExe = Join-Path $Root 'tools\cookie-bridge\dist\cookie-bridge.exe'
    $expectedManifest = Join-Path $Root "data\auth\$script:CookieBridgeHostName.json"
    $state = [pscustomobject]@{
        State='Unregistered'; Source=''; Manifest=''; Host=''; ManifestHash=''; Detail=''
        ExpectedExe=$expectedExe; ExpectedManifest=$expectedManifest
    }
    $views = if ([Environment]::Is64BitOperatingSystem) { @('Registry32','Registry64') } else { @('Registry32') }
    try {
        $policy = 'Software\Policies\Google\Chrome'
        foreach ($hive in 'CurrentUser','LocalMachine') {
            foreach ($view in $views) {
                $setting = Read-CookieBridgeRegistry $hive $view $policy 'NativeMessagingUserLevelHosts'
                if ($setting -and ($setting.Kind -ne 'DWord' -or $setting.Value -eq 0)) {
                    $state.State='Unknown'
                    $state.Detail='Chrome 政策可能限制使用者層級 Host，請由使用者核對 chrome://policy。'
                    return $state
                }
            }
        }
        $key = "Software\Google\Chrome\NativeMessagingHosts\$script:CookieBridgeHostName"
        $record = $null
        foreach ($hive in 'CurrentUser','LocalMachine') {
            foreach ($view in $views) {
                $record = Read-CookieBridgeRegistry $hive $view $key ''
                if ($record) {
                    $state.Source = "$hive / $view"
                    break
                }
            }
            if ($record) { break }
        }
        if (-not $record) { return $state }
        $state.Manifest = [string]$record.Value
        if ($record.Kind -ne 'String') {
            $state.State='Unknown'; $state.Detail='登錄值使用未支援的類型。'; return $state
        }
        if (-not (Test-CookieBridgeLocalPath $state.Manifest)) {
            $state.State='Invalid'; $state.Detail='Manifest 不是可核對的本機絕對路徑。'; return $state
        }
        $state.Manifest = [IO.Path]::GetFullPath($state.Manifest)
        try { $entry = Get-Item -LiteralPath $state.Manifest -ErrorAction Stop }
        catch [Management.Automation.ItemNotFoundException] {
            $state.State='Invalid'; $state.Detail='登錄的 Manifest 不存在。'; return $state
        }
        if ($entry.PSIsContainer -or $entry.Length -gt 65536 -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $state.State='Invalid'; $state.Detail='Manifest 格式或檔案類型無效。'; return $state
        }
        $state.ManifestHash = Get-CookieBridgeFileHash $state.Manifest
        try { $manifest = [IO.File]::ReadAllText($state.Manifest,[Text.Encoding]::UTF8) | ConvertFrom-Json }
        catch [ArgumentException] {
            $state.State='Invalid'; $state.Detail='Manifest JSON 無效。'; return $state
        }
        if (-not $manifest -or $manifest.path -isnot [string] -or -not $manifest.path) {
            $state.State='Invalid'; $state.Detail='Manifest 缺少 Host EXE 路徑。'; return $state
        }
        $state.Host = $manifest.path
        if (-not [IO.Path]::IsPathRooted($state.Host)) {
            $state.Host = Join-Path ([IO.Path]::GetDirectoryName($state.Manifest)) $state.Host
        }
        if ($manifest.name -cne $script:CookieBridgeHostName -or $manifest.type -cne 'stdio' -or
            $manifest.allowed_origins -isnot [array] -or $manifest.allowed_origins.Count -ne 1 -or
            $manifest.allowed_origins[0] -cne $script:CookieBridgeOrigin -or
            -not (Test-CookieBridgeLocalPath $state.Host) -or [IO.Path]::GetExtension($state.Host) -ine '.exe') {
            $state.State='Invalid'; $state.Detail='Manifest 的名稱、通訊類型、來源或 Host 路徑無效。'; return $state
        }
        $state.Host = [IO.Path]::GetFullPath($state.Host)
        try { $hostEntry = Get-Item -LiteralPath $state.Host -ErrorAction Stop }
        catch [Management.Automation.ItemNotFoundException] {
            $state.State='Invalid'; $state.Detail='登錄的 Host EXE 不存在。'; return $state
        }
        if ($hostEntry.PSIsContainer -or ($hostEntry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            $state.State='Invalid'; $state.Detail='登錄的 Host 路徑不是一般 EXE 檔案。'; return $state
        }
        $state.State = if ($state.Host -ieq $expectedExe -and $state.Manifest -ieq $expectedManifest) { 'Current' } else { 'Other' }
    } catch {
        $state.State='Unknown'; $state.Detail='無法可靠讀取登錄或 Manifest。'
    }
    return $state
}

function Invoke-CookieBridgeManagementCommand([string]$Root,[ValidateSet('management-probe','install','diagnose')][string]$Command) {
    $psi = [Diagnostics.ProcessStartInfo]::new((Join-Path $Root 'tools\cookie-bridge\dist\cookie-bridge.exe'),$Command)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $Root
    $psi.EnvironmentVariables['COOKIE_BRIDGE_ROOT'] = $Root
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $child = [Diagnostics.Process]::Start($psi)
    try {
        $out = $child.StandardOutput.ReadToEndAsync()
        $err = $child.StandardError.ReadToEndAsync()
        $deadline = if ($Command -eq 'diagnose') { 52000 } else { 15000 }
        if (-not $child.WaitForExit($deadline)) {
            $child.Kill()
            [void]$child.WaitForExit(3000)
            throw 'Cookie Bridge 程序逾時。'
        }
        if (-not $out.Wait(1000) -or -not $err.Wait(1000)) { throw '無法收集 Cookie Bridge 結果。' }
        return @{ ExitCode=$child.ExitCode; Output=$out.Result.Trim() }
    } finally { $child.Dispose() }
}

function Get-CookieBridgeManagementStatus([string]$Root) {
    $state = Get-CookieBridgeRegistration $Root
    $exeState = 'Failed'
    $hash = ''
    try {
        $path = $Root
        foreach ($part in 'tools','cookie-bridge','dist','cookie-bridge.exe') {
            $path = Join-Path $path $part
            $entry = Get-Item -LiteralPath $path -Force -ErrorAction Stop
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw 'Linked Host component'
            }
        }
        $hash = Get-CookieBridgeFileHash $state.ExpectedExe
        $probe = Invoke-CookieBridgeManagementCommand $Root 'management-probe'
        if ($probe.ExitCode -eq 0 -and $probe.Output -ceq 'cookie-bridge-management-v1') { $exeState = 'Ready' }
        elseif ($probe.ExitCode -eq 1 -and $probe.Output -cmatch '\AYouTube Cookie Bridge prototype\r?\n' -and
            $probe.Output -cnotmatch '(?m)^  cookie-bridge diagnose ') { $exeState = 'Legacy' }
    } catch [Management.Automation.ItemNotFoundException] { $exeState = 'Missing' }
    catch { }
    return [pscustomobject]@{
        Registration=$state; ExeState=$exeState
        Identity=(@($state.State,$state.Source,$state.Manifest,$state.Host,$state.ManifestHash,$hash) | ConvertTo-Json -Compress)
    }
}

function Assert-CookieBridgeNoLegacyActivity {
    # A snapshot only, used in addition to the leases. No command lines leave this function.
    $processes = @(Get-CimInstance Win32_Process -OperationTimeoutSec 5 -Filter "Name='powershell.exe' OR Name='pwsh.exe' OR Name='YouTubeAudioDownloader.exe' OR Name='cookie-bridge.exe'")
    $self = @($processes | Where-Object ProcessId -eq $PID)
    if ($self.Count -ne 1) { throw '無法確認其他 Downloader 或 Bridge 的執行狀態。' }
    foreach ($process in $processes) {
        if ($process.ProcessId -eq $PID) { continue }
        if ($process.Name -ieq 'YouTubeAudioDownloader.exe' -and $process.ProcessId -eq $self[0].ParentProcessId) { continue }
        if ($process.Name -in @('YouTubeAudioDownloader.exe','cookie-bridge.exe') -or
            $process.CommandLine -match '(?i)(YoutubeAudioDownloader|PlaylistMonitor)\.ps1' -or
            (-not $process.CommandLine -and $process.SessionId -eq $self[0].SessionId)) {
            throw '偵測到其他 Downloader、Monitor 或 Bridge，或無法排除其執行。請先關閉其他版本並停止相關工作。'
        }
    }
}

function New-CookieBridgeMonitorGuard {
    return [Threading.Mutex]::new($false,'Global\YoutubeAudioDownloader_PlaylistMonitor')
}

function Invoke-CookieBridgeManagementWork([string]$Root,[string]$Kind,[string]$ExpectedIdentity) {
    $before = Get-CookieBridgeManagementStatus $Root
    if ($Kind -eq 'Refresh') { return @{ Status=$before; Connection='Unconfirmed'; Message='' } }
    if ($before.ExeState -ne 'Ready' -or $before.Registration.State -eq 'Unknown' -or
        $before.Identity -cne $ExpectedIdentity) {
        return @{ Status=$before; Connection='Unconfirmed'; Message='狀態已變更或無法確認，請重新核對。' }
    }
    if ($Kind -eq 'Diagnose') {
        if ($before.Registration.State -ne 'Current') { return @{ Status=$before; Connection='Unconfirmed'; Message='請先核對並註冊目前安裝的 Host。' } }
        $result = Invoke-CookieBridgeManagementCommand $Root 'diagnose'
        $after = Get-CookieBridgeManagementStatus $Root
        $connection = if ($after.Identity -cne $before.Identity) { 'Unconfirmed' }
            elseif ($result.ExitCode -eq 0 -and $result.Output -ceq 'diagnostic-connected') { 'Connected' }
            elseif ($result.ExitCode -eq 9 -and $result.Output -ceq 'diagnostic-extension-too-old') { 'Legacy' }
            elseif ($result.ExitCode -eq 8 -and $result.Output -ceq 'diagnostic-timeout') { 'Timeout' }
            else { 'Unconfirmed' }
        return @{ Status=$after; Connection=$connection; Message='' }
    }
    if ($Kind -ne 'Install') { throw 'Unexpected Cookie Bridge operation.' }
    $monitor = New-CookieBridgeMonitorGuard
    $owned = $false
    $message = ''
    try {
        try { $owned = $monitor.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $owned=$true; throw '先前的 Monitor 非正常結束，請先確認其工作已收尾。' }
        if (-not $owned) { throw 'Monitor 正在執行，請等候作業結束。' }
        Assert-CookieBridgeNoLegacyActivity
        $result = Invoke-CookieBridgeManagementCommand $Root 'install'
        if ($result.ExitCode -ne 0) { $message = '註冊指令失敗，請確認 Bridge 閒置且此目錄可寫入。' }
    } catch { $message = $_.Exception.Message }
    finally {
        if ($owned) { $monitor.ReleaseMutex() }
        $monitor.Dispose()
    }
    $after = Get-CookieBridgeManagementStatus $Root
    if (-not $message) {
        $message = if ($after.Registration.State -eq 'Current' -and $after.ExeState -eq 'Ready') {
            '已重新讀取登錄，確認指向目前安裝。'
        } else { '安裝程式已結束，但登錄仍未確認指向目前安裝。' }
    }
    return @{ Status=$after; Connection='Unconfirmed'; Message=$message }
}
