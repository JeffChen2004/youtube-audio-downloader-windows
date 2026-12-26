<#
  Persistent state helpers for tracked YouTube playlists.

  This file deliberately contains no downloader implementation.  The GUI and
  a future scheduler can share the same JSON/archive contract while the main
  script continues to own authentication and the yt-dlp pipeline.
#>

function Initialize-PlaylistTrackerStorage([string]$ApplicationRoot) {
    $Script:TrackedPlaylistsRoot = Join-Path $ApplicationRoot 'data\tracked-playlists'
    New-Item -ItemType Directory -Force -Path $Script:TrackedPlaylistsRoot | Out-Null
}

function Enter-TrackedPlaylistStorage([string]$Root = $Script:TrackedPlaylistsRoot) {
    # A persistent file, never deleted or replaced. The OS arbitrates sharing
    # across GUI, workers and sessions that open the same state directory.
    $path = Join-Path $Root '.tracker-state.lock'
    try {
        return [IO.File]::Open($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch [IO.IOException] {
        $failure = [IO.IOException]::new('Tracker storage is busy or its lock is unavailable. Retry after the active operation ends.', $_.Exception)
        $failure.Data['TrackerBackupFailure'] = 'StorageUnavailable'
        throw $failure
    }
}

function Get-TrackedPlaylistStatePaths([string]$PlaylistId) {
    if ([string]::IsNullOrWhiteSpace($PlaylistId)) { throw '播放清單 ID 不可為空白。' }
    $safeId = [regex]::Replace($PlaylistId, '[^A-Za-z0-9_.-]', '_')
    if ([string]::IsNullOrWhiteSpace($safeId)) { throw '播放清單 ID 無法作為狀態檔名。' }
    return [pscustomobject]@{
        ConfigPath = Join-Path $Script:TrackedPlaylistsRoot ($safeId + '.json')
        ArchivePath = Join-Path $Script:TrackedPlaylistsRoot ($safeId + '.archive.txt')
    }
}

function Save-TrackedPlaylistConfiguration($Configuration, [string]$Path, [IO.FileStream]$Lease) {
    $ownedLease = if (-not $Lease) { Enter-TrackedPlaylistStorage }
    $temporaryPath = $null
    try {
        $directory = Split-Path -Parent $Path
        New-Item -ItemType Directory -Force -Path $directory -ErrorAction Stop | Out-Null
        $temporaryPath = Join-Path $directory (([System.IO.Path]::GetFileName($Path)) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
        $json = $Configuration | ConvertTo-Json -Depth 8
        [System.IO.File]::WriteAllText($temporaryPath, $json + "`r`n", [System.Text.UTF8Encoding]::new($false))
        try {
            if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporaryPath, $Path, [NullString]::Value) }
            else { [IO.File]::Move($temporaryPath, $Path) }
        } catch {
            if (-not [IO.File]::Exists($temporaryPath)) { $_.Exception.Data['TrackerPublishUnknown'] = $true }
            throw
        }
        # Move/Replace consumed the source. Never clean up a reused name after commit.
        $temporaryPath = $null
    } finally {
        try { if ($temporaryPath) { [IO.File]::Delete($temporaryPath) } }
        catch { Write-Warning "無法清理設定暫存檔：$temporaryPath" }
        finally { if ($ownedLease) { $ownedLease.Dispose() } }
    }
}

function Get-TrackerConfigFingerprint([string]$Path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($Path))) }
    finally { $sha.Dispose() }
}

function Complete-TrackerArchiveLine([string]$Path) {
    $stream = [IO.File]::Open($Path, 'Open', 'ReadWrite', 'None')
    try {
        if ($stream.Length) {
            $stream.Position = $stream.Length - 1
            if ($stream.ReadByte() -ne 10) { $stream.WriteByte(10) }
        }
    } finally { $stream.Dispose() }
}

function Publish-TrackerArchive($Stage, $Path, $Backup) {
    if ($Backup) { [IO.File]::Replace($Stage, $Path, $Backup) }
    else { [IO.File]::Move($Stage, $Path) }
}

function Restore-TrackerArchive($Path, $Backup) {
    if ($Backup) { [IO.File]::Replace($Backup, $Path, [NullString]::Value) }
    else { [IO.File]::Delete($Path) }
}

# Caller owns the store lease from conflict confirmation through rollback.
# Publish the config last so a new tracker never precedes its initial archive.
function Save-TrackerInitialization($Configuration, $Paths, [IO.FileStream]$Lease, [string]$Stage) {
    if (-not $Lease -or -not $Lease.CanWrite) { throw 'Tracker storage lease required.' }
    $path = $Paths.ArchivePath
    $backup = if ($Stage -and [IO.File]::Exists($path)) { "$Stage.bak" }
    $published = $false
    try {
        if ($Stage) {
            Publish-TrackerArchive $Stage $path $backup
            $published = $true
        }
        Save-TrackedPlaylistConfiguration $Configuration $Paths.ConfigPath $Lease
    } catch {
        $failure = $_
        if ($failure.Exception.Data['TrackerPublishUnknown']) {
            throw "設定發布結果無法確認：$($failure.Exception.Message)。未自動回復，請檢查設定 $($Paths.ConfigPath)、封存 $path、備份 $backup"
        }
        if ($published) {
            try { Restore-TrackerArchive $path $backup }
            catch {
                throw "原始錯誤：$($failure.Exception.Message)；Archive 回復不完整：$($_.Exception.Message)。請檢查設定 $($Paths.ConfigPath)、封存 $path、備份 $backup"
            }
        } elseif ($backup -and [IO.File]::Exists($backup)) {
            throw "Archive 發布失敗：$($failure.Exception.Message)。請檢查 $path 與殘留備份 $backup"
        }
        throw
    }
    if ($backup) {
        try { [IO.File]::Delete($backup) }
        catch { Write-Warning "設定已保存，無法清理 Archive 備份：$backup" }
    }
}

function Read-TrackedPlaylistConfiguration([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "找不到追蹤設定：$Path" }
    $configuration = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
    foreach ($required in @('playlist_id', 'playlist_url', 'playlist_title', 'enabled', 'output_folder', 'auth_mode', 'created_at', 'last_checked_at', 'last_success_at')) {
        if ($configuration.PSObject.Properties.Name -notcontains $required) { throw "追蹤設定缺少欄位：$required" }
    }
    if ([string]::IsNullOrWhiteSpace([string]$configuration.playlist_id)) { throw '追蹤設定的 playlist_id 無效。' }
    return $configuration
}

function Get-TrackedPlaylistConfigurations {
    if (-not (Test-Path -LiteralPath $Script:TrackedPlaylistsRoot -PathType Container)) { return @() }
    $items = [System.Collections.Generic.List[object]]::new()
    foreach ($file in @(Get-ChildItem -LiteralPath $Script:TrackedPlaylistsRoot -Filter '*.json' -File | Sort-Object Name)) {
        # Dotfiles and conventional temporary/backup JSON names are support
        # artifacts, not tracker configurations. Save-TrackedPlaylistConfiguration
        # also writes <name>.json.<guid>.tmp, which never matches *.json.
        if ($file.Name.StartsWith('.', [System.StringComparison]::Ordinal) -or
            $file.Name -match '(?i)\.(?:tmp|bak|backup|partial|new)\.json$') {
            continue
        }
        try {
            $items.Add([pscustomobject]@{ Path = $file.FullName; Configuration = (Read-TrackedPlaylistConfiguration $file.FullName); Error = '' })
        } catch {
            $items.Add([pscustomobject]@{ Path = $file.FullName; Configuration = $null; Error = $_.Exception.Message })
        }
    }
    return @($items)
}

function New-TrackedPlaylistConfiguration {
    param(
        [string]$PlaylistId,
        [string]$PlaylistUrl,
        [string]$PlaylistTitle,
        [string]$OutputFolder,
        $Authentication,
        [string]$QualityMode,
        [string]$AudioFormat,
        [string]$TranscodeQuality
    )
    $now = (Get-Date).ToUniversalTime().ToString('o')
    return [ordered]@{
        schema_version = 1
        playlist_id = $PlaylistId
        playlist_url = $PlaylistUrl
        playlist_title = $PlaylistTitle
        enabled = $true
        output_folder = $OutputFolder
        auth_mode = [string]$Authentication.Mode
        cookie_file_path = if ($Authentication.Mode -eq 'CookieFile') { [string]$Authentication.CookiePath } else { '' }
        browser = if ($Authentication.Mode -eq 'Browser') { [string]$Authentication.Browser } else { '' }
        quality_mode = $QualityMode
        audio_format = $AudioFormat
        transcode_quality = $TranscodeQuality
        created_at = $now
        last_checked_at = $null
        last_success_at = $null
    }
}

function Update-TrackedPlaylistTimestamps([string]$ConfigPath, [bool]$Successful, [IO.FileStream]$Lease) {
    $ownedLease = if (-not $Lease) { Enter-TrackedPlaylistStorage }
    if ($ownedLease) { $Lease = $ownedLease }
    try {
        $configuration = Read-TrackedPlaylistConfiguration $ConfigPath
        $now = (Get-Date).ToUniversalTime().ToString('o')
        $configuration.last_checked_at = $now
        if ($Successful) { $configuration.last_success_at = $now }
        Save-TrackedPlaylistConfiguration $configuration $ConfigPath $Lease
    } finally { if ($ownedLease) { $ownedLease.Dispose() } }
}
