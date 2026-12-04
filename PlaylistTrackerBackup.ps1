# Data-layer entry points. Load PlaylistTracker.ps1 in the same script scope.
# Validation and preview do not require initialized storage.
function Initialize-TrackerBackupZipTypes {
    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
}

function Assert-TrackerBackupId([string]$Id) {
    if ($Id -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$' -or
        $Id.EndsWith('.') -or $Id -match '^(?:CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(?:\.|$)|\.(?:tmp|bak|backup|partial|new)$') {
        throw 'Invalid or unsupported Tracker backup item ID.'
    }
}

function Assert-TrackerBackupFields($Object, [string[]]$Fields) {
    if ($Object -isnot [pscustomobject]) { throw 'Expected a Tracker backup JSON object.' }
    $actual = @($Object.PSObject.Properties.Name)
    if ($actual.Count -ne $Fields.Count -or @($actual | Where-Object { $_ -cnotin $Fields }).Count) {
        throw 'Unexpected or missing Tracker backup JSON fields.'
    }
}

function ConvertFrom-TrackerBackupJson([byte[]]$Bytes) {
    $json = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes).TrimStart([char]0xFEFF)
    if ($json -notmatch '^\s*\{') { throw 'Expected a Tracker backup JSON object.' }
    $argsForJson = @{ InputObject = $json; ErrorAction = 'Stop' }
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { $argsForJson.DateKind = 'String' }
    return ConvertFrom-Json @argsForJson
}

function ConvertTo-TrackerBackupJson($Value) {
    return ,([Text.UTF8Encoding]::new($false).GetBytes(($Value | ConvertTo-Json -Depth 8 -Compress)))
}

function Get-TrackerBackupHash([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Assert-TrackerBackupConfiguration($Config, [string]$Id) {
    Assert-TrackerBackupFields $Config @('playlist_id','playlist_title','quality_mode','audio_format','transcode_quality','created_at','last_checked_at','last_success_at')
    if ($Config.playlist_id -isnot [string] -or $Config.playlist_id -cne $Id -or $Id -cnotmatch '^[A-Za-z0-9_-]+$' -or
        $Config.playlist_title -isnot [string] -or [string]::IsNullOrWhiteSpace($Config.playlist_title) -or
        $Config.quality_mode -isnot [string] -or $Config.quality_mode -cnotin @('保留來源最佳品質','重新編碼') -or
        $Config.audio_format -isnot [string] -or $Config.audio_format -cnotin @('opus','mp3','m4a','flac','wav') -or
        $Config.transcode_quality -isnot [string] -or $Config.transcode_quality -cnotin @('0（最佳）','64K','96K','128K','160K','192K','256K','320K')) {
        throw 'Invalid Tracker backup configuration identity or quality settings.'
    }
    foreach ($key in @('created_at','last_checked_at','last_success_at')) {
        $date = $Config.$key
        if ($null -eq $date -and $key -ne 'created_at') { continue }
        $parsed = [DateTimeOffset]::MinValue
        if ($date -isnot [string] -or $date -notmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,7})?(?:Z|[+-]\d\d:\d\d)$' -or
            -not [DateTimeOffset]::TryParse($date, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
            throw 'Invalid Tracker backup timestamp.'
        }
    }
}

function Assert-TrackerBackupArchive([byte[]]$Bytes) {
    # Bytes are preserved. Validate the text shape to reject misplaced media,
    # credentials and other arbitrary attachments under an archive filename.
    $content = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes).TrimStart([char]0xFEFF)
    foreach ($line in ($content -split '\r\n|\n|\r')) {
        if ($line -match '[\x00-\x08\x0B\x0C\x0E-\x1F]|\b(?:Netscape|HTTP) Cookie File\b|^\s*#HttpOnly_' -or
            $line -cnotmatch '^(?:\s*|#[^\r\n]*|[A-Za-z0-9_.:+-]+ [^\s]+)$') {
            throw 'Unsupported content in Tracker archive.'
        }
    }
}

function Assert-TrackerBackupPlainPath([string]$Path) {
    # Never follow a reparse point when admitting a backup or restore target.
    for ($cursor = $Path; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        try { $attributes = [IO.File]::GetAttributes($cursor) }
        catch [IO.FileNotFoundException] { continue }
        catch [IO.DirectoryNotFoundException] { continue }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Reparse points are unsupported for Tracker backup or restore.' }
    }
}

function Read-TrackerBackupFile([string]$Path, [long]$Limit) {
    Assert-TrackerBackupPlainPath $Path
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'Read')
    try {
        if ($stream.Length -gt $Limit) { throw 'Tracker backup item exceeds size limit.' }
        $buffer = [byte[]]::new([int]$stream.Length)
        $offset = 0
        while ($offset -lt $buffer.Length) {
            $count = $stream.Read($buffer, $offset, $buffer.Length - $offset)
            if (-not $count) { throw 'Tracker state changed while reading.' }
            $offset += $count
        }
        return ,$buffer
    } finally { $stream.Dispose() }
}

function Read-TrackerBackupZipEntry($Entry, [long]$Limit) {
    if ($Entry.Length -lt 0 -or $Entry.Length -gt $Limit) { throw 'Tracker backup item exceeds size limit.' }
    $stream = $Entry.Open()
    try {
        $buffer = [byte[]]::new([int]$Entry.Length)
        $offset = 0
        while ($offset -lt $buffer.Length) {
            $count = $stream.Read($buffer, $offset, $buffer.Length - $offset)
            if (-not $count) { throw 'Truncated Tracker backup entry.' }
            $offset += $count
        }
        if ($stream.ReadByte() -ne -1) { throw 'Tracker backup entry length mismatch.' }
        return ,$buffer
    } finally { $stream.Dispose() }
}

function Read-TrackerBackup([string]$Path) {
    Initialize-TrackerBackupZipTypes
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'Read')
    try {
        if ($stream.Length -gt 134217728) { throw 'Tracker backup ZIP exceeds 128 MiB.' }
        $zip = [IO.Compression.ZipArchive]::new($stream, 'Read', $true)
        try {
            $entries = @{}
            $total = 0L
            if ($zip.Entries.Count -gt 2001) { throw 'Too many ZIP entries.' }
            foreach ($entry in $zip.Entries) {
                $name = $entry.FullName
                $attributes = $entry.ExternalAttributes
                $unixFileType = ($attributes -shr 16) -band 0xF000
                if (($name -cne 'manifest.json' -and $name -cnotmatch '^items/[A-Za-z0-9_.-]+\.(?:json|archive\.txt)$') -or
                    $entries.ContainsKey($name) -or ($attributes -band 0x410) -or $unixFileType -notin @(0, 0x8000)) {
                    throw 'Unsupported, unsafe or duplicate Tracker backup ZIP entry.'
                }
                $entries.Add($name, $entry)
                if ($entry.Length -lt 0 -or $entry.Length -gt 67108864) { throw 'Tracker backup item exceeds size limit.' }
                $total += $entry.Length
                if ($total -gt 125829120) { throw 'Tracker backup decompressed size exceeds 120 MiB.' }
            }
            if (-not $entries.ContainsKey('manifest.json') -or $entries['manifest.json'].FullName -cne 'manifest.json') { throw 'Missing Tracker backup manifest.' }
            $manifestBytes = Read-TrackerBackupZipEntry $entries['manifest.json'] 1048576
            $manifest = ConvertFrom-TrackerBackupJson $manifestBytes
            Assert-TrackerBackupFields $manifest @('format','version','items')
            if ($manifest.format -isnot [string] -or $manifest.format -cne 'youtube-audio-downloader-tracker-backup' -or
                ($manifest.version -isnot [int] -and $manifest.version -isnot [long]) -or $manifest.version -ne 1) {
                throw 'Unsupported Tracker backup format or version.'
            }
            if ($manifest.items -isnot [array] -or $manifest.items.Count -gt 1000) { throw 'Invalid Tracker backup item list.' }
            $used = @{ 'manifest.json' = $true }
            $seen = @{}
            $items = foreach ($row in $manifest.items) {
                Assert-TrackerBackupFields $row @('id','tracker_sha256','archive_sha256')
                if ($row.id -isnot [string]) { throw 'Invalid Tracker backup item ID.' }
                $id = $row.id
                Assert-TrackerBackupId $id
                if ($seen.ContainsKey($id) -or ($null -eq $row.tracker_sha256 -and $null -eq $row.archive_sha256)) { throw 'Duplicate or empty Tracker backup item.' }
                $seen.Add($id, $true)
                $config = $null
                $archive = $null
                foreach ($kind in @('tracker','archive')) {
                    $hash = $row.($kind + '_sha256')
                    if ($null -eq $hash) { continue }
                    $name = if ($kind -eq 'tracker') { "items/$id.json" } else { "items/$id.archive.txt" }
                    if ($hash -isnot [string] -or $hash -cnotmatch '^[a-f0-9]{64}$' -or -not $entries.ContainsKey($name) -or $entries[$name].FullName -cne $name) {
                        throw 'Tracker backup item mapping or hash is invalid.'
                    }
                    $limit = if ($kind -eq 'tracker') { 1048576 } else { 67108864 }
                    $bytes = Read-TrackerBackupZipEntry $entries[$name] $limit
                    if ((Get-TrackerBackupHash $bytes) -cne $hash) { throw 'Tracker backup SHA-256 mismatch.' }
                    $used.Add($name, $true)
                    if ($kind -eq 'tracker') {
                        $config = ConvertFrom-TrackerBackupJson $bytes
                        Assert-TrackerBackupConfiguration $config $id
                    } else {
                        Assert-TrackerBackupArchive $bytes
                        $archive = $bytes
                    }
                }
                [pscustomobject]@{ Id = $id; Configuration = $config; Archive = $archive }
            }
            if ($used.Count -ne $entries.Count) { throw 'ZIP contains undeclared content.' }
            return [pscustomobject]@{ Version = 1; Fingerprint = (Get-TrackerBackupHash $manifestBytes); Items = @($items | Where-Object { $null -ne $_ }) }
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
}

function Get-TrackerBackupPreview([string]$Path) {
    $backup = Read-TrackerBackup $Path
    $items = foreach ($item in $backup.Items) {
        [pscustomobject]@{
            Id = $item.Id
            Configuration = $item.Configuration
            HasArchive = $null -ne $item.Archive
            ArchiveBytes = if ($null -ne $item.Archive) { $item.Archive.Length } else { $null }
            IsOrphanArchive = $null -eq $item.Configuration
            RequiresDestinationAndAuthentication = $null -ne $item.Configuration
        }
    }
    return [pscustomobject]@{ Version = $backup.Version; Fingerprint = $backup.Fingerprint; Items = @($items | Where-Object { $null -ne $_ }) }
}

function Add-TrackerBackupZipEntry($Zip, [string]$Name, [byte[]]$Bytes) {
    $entry = $Zip.CreateEntry($Name)
    $stream = $entry.Open()
    try { $stream.Write($Bytes, 0, $Bytes.Length) } finally { $stream.Dispose() }
}

function Export-TrackerBackup([string]$Path) {
    Initialize-TrackerBackupZipTypes
    $target = [IO.Path]::GetFullPath($Path)
    if ([IO.Path]::GetExtension($target) -ine '.zip') { throw 'Tracker backup destination must be a ZIP file.' }
    $root = [IO.Path]::GetFullPath($Script:TrackedPlaylistsRoot)
    if ($target.StartsWith($root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Choose a ZIP destination outside Tracker storage.' }
    Assert-TrackerBackupPlainPath $target
    Assert-TrackerBackupPlainPath $root
    $lease = Enter-TrackedPlaylistStorage
    $temporary = $null
    try {
        if (Test-Path -LiteralPath $target) { throw 'Tracker backup destination already exists.' }
        $items = @{}
        foreach ($file in @(Get-ChildItem -LiteralPath $root -File -Force -ErrorAction Stop)) {
            if ($file.Name.StartsWith('.') -or $file.Attributes -band [IO.FileAttributes]::Hidden -or
                $file.Name -match '(?i)\.(?:tmp|bak|backup|partial|new)\.json$') { continue }
            $isArchive = $file.Name -match '(?i)\.archive\.txt$'
            if (-not $isArchive -and $file.Extension -ine '.json') { continue }
            $id = if ($isArchive) { $file.Name.Substring(0, $file.Name.Length - 12) } else { $file.BaseName }
            Assert-TrackerBackupId $id
            if (-not $items.ContainsKey($id)) { $items[$id] = @{ Id = $id; ConfigPath = $null; ArchivePath = $null } }
            $field = if ($isArchive) { 'ArchivePath' } else { 'ConfigPath' }
            if ($items[$id][$field]) { throw 'Duplicate Tracker backup source item.' }
            if (-not $isArchive) { $items[$id].Id = $id }
            $items[$id][$field] = $file.FullName
        }
        if ($items.Count -gt 1000) { throw 'Too many Tracker backup items.' }
        $candidate = Join-Path ([IO.Path]::GetDirectoryName($target)) ('.tracker-backup-' + [guid]::NewGuid().ToString('N') + '.tmp')
        $stream = [IO.File]::Open($candidate, 'CreateNew', 'Write', 'None')
        $temporary = $candidate
        try {
            $zip = [IO.Compression.ZipArchive]::new($stream, 'Create', $true)
            try {
                $total = 0L
                $rows = foreach ($item in ($items.Values | Sort-Object { $_.Id })) {
                    $id = $item.Id
                    $row = [ordered]@{ id = $id; tracker_sha256 = $null; archive_sha256 = $null }
                    if ($item.ConfigPath) {
                        $sourceBytes = Read-TrackerBackupFile $item.ConfigPath 1048576
                        $config = ConvertFrom-TrackerBackupJson $sourceBytes
                        if ($config.playlist_id -cne $id -or
                            ($null -ne $config.schema_version -and
                                (($config.schema_version -isnot [int] -and $config.schema_version -isnot [long]) -or $config.schema_version -ne 1)) -or
                            $config.enabled -isnot [bool] -or $config.playlist_url -isnot [string] -or
                            [string]::IsNullOrWhiteSpace($config.playlist_url) -or $config.output_folder -isnot [string] -or
                            $config.auth_mode -notin @('None','CookieFile','CookieBridge','Browser') -or
                            -not $config.PSObject.Properties['last_checked_at'] -or -not $config.PSObject.Properties['last_success_at']) {
                            throw "Invalid or unsupported source Tracker configuration: $id"
                        }
                        $portable = [pscustomobject][ordered]@{
                            playlist_id = $id
                            playlist_title = $config.playlist_title
                            quality_mode = if ($config.quality_mode) { $config.quality_mode } else { '保留來源最佳品質' }
                            audio_format = if ($config.audio_format) { $config.audio_format } else { 'opus' }
                            transcode_quality = if ($config.transcode_quality) { $config.transcode_quality } else { '0（最佳）' }
                            created_at = $config.created_at
                            last_checked_at = $config.last_checked_at
                            last_success_at = $config.last_success_at
                        }
                        Assert-TrackerBackupConfiguration $portable $id
                        $bytes = ConvertTo-TrackerBackupJson $portable
                        $total += $bytes.Length
                        if ($total -gt 124780544) { throw 'Tracker backup payload exceeds size limit.' }
                        $row.tracker_sha256 = Get-TrackerBackupHash $bytes
                        Add-TrackerBackupZipEntry $zip "items/$id.json" $bytes
                    }
                    if ($item.ArchivePath) {
                        $bytes = Read-TrackerBackupFile $item.ArchivePath 67108864
                        Assert-TrackerBackupArchive $bytes
                        $total += $bytes.Length
                        if ($total -gt 124780544) { throw 'Tracker backup payload exceeds size limit.' }
                        $row.archive_sha256 = Get-TrackerBackupHash $bytes
                        Add-TrackerBackupZipEntry $zip "items/$id.archive.txt" $bytes
                    }
                    $row
                }
                $manifest = [ordered]@{ format = 'youtube-audio-downloader-tracker-backup'; version = 1; items = @($rows | Where-Object { $null -ne $_ }) }
                Add-TrackerBackupZipEntry $zip 'manifest.json' (ConvertTo-TrackerBackupJson $manifest)
            } finally { $zip.Dispose() }
        } finally { $stream.Dispose() }
        $preview = Get-TrackerBackupPreview $temporary
        [IO.File]::Move($temporary, $target)
        $temporary = $null
        return $preview
    } finally {
        try { if ($temporary) { [IO.File]::Delete($temporary) } }
        finally { $lease.Dispose() }
    }
}

function Assert-TrackerRestoreAbsolutePath([string]$Path) {
    if ($Path -notmatch '^(?:[A-Za-z]:[\\/]|\\\\[^\\/?.]+[^\\/]*\\[^\\/]+(?:[\\/]|$))' -or
        $Path -match '[\x00-\x1F"<>|?*]|(?<!^[A-Za-z]):') { throw 'An explicit absolute Windows path is required.' }
    return [IO.Path]::GetFullPath($Path)
}

function New-RestoredTrackerConfiguration($Portable, $Settings) {
    if ($Settings -isnot [Collections.IDictionary] -or $Settings.OutputFolder -isnot [string] -or
        $Settings.AuthMode -isnot [string] -or $Settings.AuthMode -cnotin @('None','CookieFile','CookieBridge','Browser')) {
        throw 'Explicit output folder and authentication mode are required for each Tracker.'
    }
    foreach ($key in $Settings.Keys) {
        if ($key -cnotin @('OutputFolder','AuthMode','CookieFilePath','Browser')) { throw 'Unsupported restore setting.' }
    }
    $folder = Assert-TrackerRestoreAbsolutePath $Settings.OutputFolder
    if (-not [IO.Directory]::Exists($folder)) { throw 'Confirmed download folder must exist.' }
    $cookie = ''
    $browser = ''
    if ($Settings.AuthMode -eq 'CookieFile') {
        $cookie = Assert-TrackerRestoreAbsolutePath $Settings.CookieFilePath
        if (-not [IO.File]::Exists($cookie)) { throw 'Confirmed Cookie file must exist.' }
    } elseif ($Settings.CookieFilePath) { throw 'Cookie file is incompatible with the selected authentication mode.' }
    if ($Settings.AuthMode -eq 'Browser') {
        if ($Settings.Browser -notin @('chrome','edge','firefox','brave')) { throw 'Select a supported browser.' }
        $browser = ([string]$Settings.Browser).ToLowerInvariant()
    } elseif ($Settings.Browser) { throw 'Browser is incompatible with the selected authentication mode.' }

    return [ordered]@{
        schema_version = 1
        playlist_id = $Portable.playlist_id
        playlist_url = 'https://www.youtube.com/playlist?list=' + $Portable.playlist_id
        playlist_title = $Portable.playlist_title
        enabled = $false
        output_folder = $folder
        auth_mode = $Settings.AuthMode
        cookie_file_path = $cookie
        browser = $browser
        quality_mode = $Portable.quality_mode
        audio_format = $Portable.audio_format
        transcode_quality = $Portable.transcode_quality
        created_at = $Portable.created_at
        last_checked_at = $Portable.last_checked_at
        last_success_at = $Portable.last_success_at
    }
}

function Move-TrackerRestoreFile([string]$Source, [string]$Destination) {
    [IO.File]::Move($Source, $Destination)
}

function New-TrackerBackupFailure([string]$Kind, [string]$Message, [Exception]$InnerException) {
    $failure = [InvalidOperationException]::new($Message, $InnerException)
    $failure.Data['TrackerBackupFailure'] = $Kind
    return $failure
}

function Import-TrackerBackup {
    param([string]$Path, [string]$ExpectedFingerprint, [hashtable]$TrackerSettings = @{}, [switch]$Confirmed)

    if (-not $Confirmed) { throw 'Explicit restore confirmation is required.' }
    try { $backup = Read-TrackerBackup $Path }
    catch { throw (New-TrackerBackupFailure InvalidBackup $_.Exception.Message $_.Exception) }
    if ($ExpectedFingerprint -cne $backup.Fingerprint) {
        throw (New-TrackerBackupFailure InvalidBackup 'Tracker backup differs from the confirmed preview.')
    }
    $root = [IO.Path]::GetFullPath($Script:TrackedPlaylistsRoot)
    Assert-TrackerBackupPlainPath $root
    $plan = foreach ($item in $backup.Items) {
        $paths = Get-TrackedPlaylistStatePaths $item.Id
        $configBytes = $null
        if ($item.Configuration) {
            $config = New-RestoredTrackerConfiguration $item.Configuration $TrackerSettings[$item.Id]
            $configBytes = ConvertTo-TrackerBackupJson $config
        } elseif ($TrackerSettings.ContainsKey($item.Id)) { throw 'An orphan Archive cannot receive Tracker settings.' }
        [pscustomobject]@{ Item = $item; Paths = $paths; ConfigBytes = $configBytes }
    }
    if ($TrackerSettings.Count -ne @($plan | Where-Object { $null -ne $_.ConfigBytes }).Count) { throw 'Unexpected Tracker restore settings.' }

    $lease = Enter-TrackedPlaylistStorage
    try {
        $existingNames = @{}
        foreach ($entry in Get-ChildItem -LiteralPath $root -Force -ErrorAction Stop) { $existingNames[$entry.Name] = $true }
        $existingIds = @{}
        foreach ($existing in @(Get-TrackedPlaylistConfigurations)) {
            if ($existing.Configuration) {
                $paths = Get-TrackedPlaylistStatePaths ([string]$existing.Configuration.playlist_id)
                $existingIds[[IO.Path]::GetFileNameWithoutExtension($paths.ConfigPath)] = $true
            }
        }
        foreach ($row in $plan) {
            foreach ($destination in @($row.Paths.ConfigPath, $row.Paths.ArchivePath)) {
                Assert-TrackerBackupPlainPath $destination
                if ($existingNames.ContainsKey([IO.Path]::GetFileName($destination))) {
                    throw (New-TrackerBackupFailure Conflict "Tracker or Archive destination conflict: $($row.Item.Id)")
                }
            }
            if ($existingIds.ContainsKey($row.Item.Id)) {
                throw (New-TrackerBackupFailure Conflict "Existing Tracker identity conflict: $($row.Item.Id)")
            }
        }

        $files = [Collections.Generic.List[object]]::new()
        $published = [Collections.Generic.List[object]]::new()
        $problems = [Collections.Generic.List[string]]::new()
        $status = 'Restored'
        $reason = ''
        try {
            # Stage everything before publishing. Publish every archive before
            # any (disabled) Tracker, and undo publication in reverse order.
            foreach ($kind in @('Archive','Config')) {
                foreach ($row in $plan) {
                    $bytes = if ($kind -eq 'Archive') { ,$row.Item.Archive } else { ,$row.ConfigBytes }
                    if ($null -eq $bytes) { continue }
                    $staged = Join-Path $root ('.restore-' + [guid]::NewGuid().ToString('N') + '.tmp')
                    $destination = $row.Paths.($kind + 'Path')
                    $stagedStream = [IO.File]::Open($staged, 'CreateNew', 'Write', 'None')
                    $file = [pscustomobject]@{ Staged = $staged; Destination = $destination; Kind = $kind; ConfigPath = $row.Paths.ConfigPath }
                    $files.Add($file)
                    try { $stagedStream.Write($bytes, 0, $bytes.Length) } finally { $stagedStream.Dispose() }
                }
            }
            foreach ($file in $files) {
                Move-TrackerRestoreFile $file.Staged $file.Destination
                $published.Add($file)
            }
        } catch {
            $status = 'RolledBack'
            $reason = $_.Exception.Message
            for ($i = $published.Count - 1; $i -ge 0; $i--) {
                $file = $published[$i]
                try {
                    if ($file.Kind -eq 'Archive' -and [IO.File]::Exists($file.ConfigPath)) {
                        throw 'Retaining archive for residual Tracker.'
                    }
                    [IO.File]::Delete($file.Destination)
                } catch { $problems.Add($file.Destination) }
            }
        } finally {
            foreach ($file in $files) {
                try { [IO.File]::Delete($file.Staged) }
                catch { $problems.Add($file.Staged) }
            }
        }
        if ($problems.Count) { $status = 'RecoveryIncomplete' }
        return [pscustomobject]@{ Status = $status; Reason = $reason; ResidualPaths = $problems.ToArray() }
    } finally { $lease.Dispose() }
}
