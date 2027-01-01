# Version management for the Windows yt-dlp executable. No GUI dependencies.

function Get-YtDlpManagementRoot([string]$Path) {
    return [IO.Path]::GetFullPath($Path) + '.management'
}

function Enter-YtDlpGate([string]$Path, [switch]$Exclusive) {
    $root = Get-YtDlpManagementRoot $Path
    [void][IO.Directory]::CreateDirectory($root)
    $gate = Join-Path $root 'gate.lock'
    try {
        if ($Exclusive) { return [IO.File]::Open($gate, 'OpenOrCreate', 'ReadWrite', 'None') }
        return [IO.File]::Open($gate, 'OpenOrCreate', 'Read', 'Read')
    } catch [IO.IOException] {
        throw [IO.IOException]::new('yt-dlp is busy or its runtime lock is unavailable. Retry after the active operation ends.', $_.Exception)
    }
}

function Enter-YtDlpUse([string]$Path) {
    $gate = Enter-YtDlpGate $Path
    $pin = $null
    try {
        $root = Get-YtDlpManagementRoot $Path
        $pending = Join-Path $root 'mutation.pending'
        if ([IO.File]::Exists($pending)) { throw "Interrupted yt-dlp replacement requires inspection: $pending" }
        $pin = [IO.File]::Open($Path, 'Open', 'Read', 'Read')
        $marker = New-YtDlpUseMarker $root
        return [pscustomobject]@{ Gate = $gate; Pin = $pin; Marker = $marker }
    } catch {
        if ($pin) { $pin.Dispose() }
        $gate.Dispose()
        throw
    }
}

function New-YtDlpUseMarker([string]$Root) {
    $marker = Join-Path $Root ('use-' + [guid]::NewGuid().ToString('N') + '.pending')
    [IO.File]::Open($marker, 'CreateNew', 'Write', 'None').Dispose()
    return $marker
}

function Exit-YtDlpUse($Lease, [switch]$Uncertain) {
    if (-not $Lease) { return }
    try {
        if (-not $Uncertain) {
            try { [IO.File]::Delete($Lease.Marker) }
            catch { Write-Warning "yt-dlp use marker was retained: $($Lease.Marker)" }
        }
    } finally {
        $Lease.Pin.Dispose()
        $Lease.Gate.Dispose()
    }
}

function Assert-YtDlpMutationAllowed([string]$Root) {
    $pending = Join-Path $Root 'mutation.pending'
    if ([IO.File]::Exists($pending)) { throw "Interrupted yt-dlp replacement requires inspection: $pending" }
    $uses = [IO.Directory]::GetFiles($Root, 'use-*.pending')
    if ($uses.Count) { throw "Interrupted yt-dlp execution requires inspection before replacement: $($uses -join ', ')" }
}

function ConvertTo-YtDlpChannel([string]$Channel) {
    switch ($Channel) {
        'Stable' { 'Stable' }
        'Nightly' { 'Nightly' }
        default { throw 'Only official Stable and Nightly channels are supported.' }
    }
}

function Get-YtDlpReleaseKey([string]$Channel, [string]$Tag) {
    $channel = ConvertTo-YtDlpChannel $Channel
    $pattern = if ($channel -eq 'Stable') { '^\d{4}\.\d{2}\.\d{2}(?:\.\d{1,9})?$' } else { '^\d{4}\.\d{2}\.\d{2}\.\d{6}$' }
    if ($Tag -notmatch $pattern) { throw "Invalid official $channel yt-dlp version: $Tag" }
    if ($channel -eq 'Stable') {
        $null = [datetime]::ParseExact($Tag.Substring(0, 10), 'yyyy.MM.dd', [Globalization.CultureInfo]::InvariantCulture)
    } else {
        $null = [datetime]::ParseExact($Tag, 'yyyy.MM.dd.HHmmss', [Globalization.CultureInfo]::InvariantCulture)
    }
    return [version]$Tag
}

function New-YtDlpReleaseTarget([string]$Channel, [string]$Tag) {
    $channel = ConvertTo-YtDlpChannel $Channel
    $repository = if ($channel -eq 'Stable') { 'yt-dlp/yt-dlp' } else { 'yt-dlp/yt-dlp-nightly-builds' }
    $key = Get-YtDlpReleaseKey $channel $Tag
    $base = "https://github.com/$repository/releases/download/$Tag"
    return [pscustomobject]@{ Channel=$channel; Version=$Tag; Key=$key; ExecutableUri="$base/yt-dlp.exe"; ChecksumsUri="$base/SHA2-256SUMS" }
}

function Get-YtDlpOfficialRelease([string]$Channel) {
    $channel = ConvertTo-YtDlpChannel $Channel
    $repository = if ($channel -eq 'Stable') { 'yt-dlp/yt-dlp' } else { 'yt-dlp/yt-dlp-nightly-builds' }
    $release = Invoke-RestMethod -UseBasicParsing -Uri "https://api.github.com/repos/$repository/releases/latest" -TimeoutSec 30 -ErrorAction Stop
    if ($release.draft -or $release.prerelease -or $release.tag_name -isnot [string]) { throw 'Unexpected official yt-dlp release metadata.' }
    return New-YtDlpReleaseTarget $channel $release.tag_name
}

function Get-YtDlpVersion([string]$Path) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Path
    $info.Arguments = '--ignore-config --version'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $process = [Diagnostics.Process]::Start($info)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(15000)) {
            $process.Kill()
            [void]$process.WaitForExit(5000)
            throw 'yt-dlp version probe timed out.'
        }
        if (-not $output.Wait(5000)) { throw 'yt-dlp version output did not close.' }
        $version = $output.GetAwaiter().GetResult().Trim()
        if ($process.ExitCode -ne 0 -or $version -notmatch '^\d{4}\.\d{2}\.\d{2}(?:\.\d{1,9})?$') {
            throw 'Unable to read the yt-dlp executable version.'
        }
        return $version
    } catch {
        if (-not $process.HasExited) { $_.Exception.Data['YtDlpUseUncertain'] = $true }
        throw
    } finally { $process.Dispose() }
}

function Get-YtDlpHash([string]$Path) {
    $stream = [IO.File]::OpenRead($Path)
    try {
        $algorithm = [Security.Cryptography.SHA256]::Create()
        try { return [BitConverter]::ToString($algorithm.ComputeHash($stream)).Replace('-', '') }
        finally { $algorithm.Dispose() }
    } finally { $stream.Dispose() }
}

function Write-YtDlpJson([string]$Path, $Value) {
    $candidate = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($candidate, (ConvertTo-Json -InputObject $Value -Depth 5 -Compress), [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($candidate, $Path, [NullString]::Value) }
        else { [IO.File]::Move($candidate, $Path) }
    } finally {
        try { [IO.File]::Delete($candidate) } catch { Write-Warning "yt-dlp temporary metadata retained: $candidate" }
    }
}

function Read-YtDlpJson([string]$Path) {
    if (-not [IO.File]::Exists($Path)) { return $null }
    $json = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop
    if ($json -notmatch '^\s*\{') { throw "Expected a yt-dlp metadata object: $Path" }
    return (ConvertFrom-Json -InputObject $json -ErrorAction Stop)
}

function Test-YtDlpMetadataSchema($Value) {
    return (($Value.Schema -is [int] -or $Value.Schema -is [long]) -and $Value.Schema -eq 1)
}

function Get-YtDlpPreference([string]$Root) {
    $path = Join-Path $Root 'preference.json'
    if (-not [IO.File]::Exists($path)) { return $null }
    $pref = Read-YtDlpJson $path
    if (-not (Test-YtDlpMetadataSchema $pref) -or $pref.Channel -isnot [string]) { throw 'Invalid yt-dlp preference.' }
    return ConvertTo-YtDlpChannel $pref.Channel
}

function Set-YtDlpPreferredChannel([string]$Path, [string]$Channel) {
    $channel = ConvertTo-YtDlpChannel $Channel
    $gate = Enter-YtDlpGate $Path -Exclusive
    try {
        Write-YtDlpJson (Join-Path (Get-YtDlpManagementRoot $Path) 'preference.json') @{ Schema=1; Channel=$channel }
    } finally { $gate.Dispose() }
}

function Assert-YtDlpRecord($Record, [switch]$AllowLegacy) {
    if ($Record.Hash -isnot [string] -or $Record.Hash -notmatch '^[a-f0-9]{64}$' -or $Record.Version -isnot [string]) {
        throw 'Invalid yt-dlp version record.'
    }
    if ($AllowLegacy -and $Record.Channel -ceq 'Unknown') {
        if ($Record.Version -notmatch '^\d{4}\.\d{2}\.\d{2}(?:\.\d{1,9})?$') { throw 'Invalid legacy yt-dlp version.' }
    } else { $null = Get-YtDlpReleaseKey $Record.Channel $Record.Version }
}

function Read-YtDlpState([string]$Path) {
    $file = Join-Path (Get-YtDlpManagementRoot $Path) 'state.json'
    if (-not [IO.File]::Exists($file)) { return $null }
    $state = Read-YtDlpJson $file
    if (-not (Test-YtDlpMetadataSchema $state) -or -not $state.Installed) { throw "Invalid yt-dlp installation state: $file" }
    Assert-YtDlpRecord $state.Installed -AllowLegacy
    if ($state.Previous) {
        Assert-YtDlpRecord $state.Previous -AllowLegacy
        if ($state.Previous.Backup -isnot [string] -or $state.Previous.Backup -cnotmatch '^[a-f0-9]{32}\.bak$') {
            throw "Invalid yt-dlp rollback reference: $file"
        }
    }
    if (-not [IO.File]::Exists($Path) -or (Get-YtDlpHash $Path) -ne $state.Installed.Hash) {
        throw "Installed yt-dlp does not match its recorded state: $file"
    }
    return $state
}

function Get-YtDlpTargetChannel([string]$Requested, [string]$Preference, $Installed, [bool]$Exists) {
    if ($Requested) { return ConvertTo-YtDlpChannel $Requested }
    if ($Preference) { return $Preference }
    if (-not $Exists) { return 'Nightly' }
    if ($Installed.Channel -in @('Stable','Nightly')) { return $Installed.Channel }
    if (Test-YtDlpLegacyStableVersion $Installed.Version) { return 'Stable' }
    throw 'An explicit Stable or Nightly channel is required for this unclassified installation.'
}

function Test-YtDlpLegacyStableVersion([string]$Version) {
    # A six-digit suffix could be an official time-based build or a fork.
    return $Version -match '^\d{4}\.\d{2}\.\d{2}(?:\.\d{1,5})?$'
}

function Get-YtDlpUpdateAction($Installed, [bool]$Exists, $Release) {
    if (-not $Exists) { return 'Install' }
    if ($Installed.Channel -eq $Release.Channel -or
        ($Installed.Channel -eq 'Unknown' -and $Release.Channel -eq 'Stable' -and (Test-YtDlpLegacyStableVersion $Installed.Version))) {
        try { $current = Get-YtDlpReleaseKey $Release.Channel $Installed.Version } catch { return 'Replace' }
        if ($current -ge $Release.Key) { return 'Current' }
        return 'Update'
    }
    if ($Installed.Channel -in @('Stable','Nightly')) { return 'Switch' }
    return 'Replace'
}

function Get-YtDlpInstallation([string]$Path) {
    $root = Get-YtDlpManagementRoot $Path
    $gate = $null
    $use = $null
    $uncertain = $false
    try {
        if ([IO.Directory]::Exists([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path)))) { $gate = Enter-YtDlpGate $Path }
        $exists = [IO.File]::Exists($Path)
        $stateProblem = $null
        $preferenceProblem = $null
        $preference = $null
        $previous = $null
        $installed = $null
        try { $preference = Get-YtDlpPreference $root } catch { $preferenceProblem = $_.Exception.Message }
        $pending = Join-Path $root 'mutation.pending'
        if ([IO.File]::Exists($pending)) {
            $stateProblem = "Interrupted yt-dlp replacement requires inspection: $pending"
        } else {
            try {
                $state = Read-YtDlpState $Path
                if ($state) { $installed = $state.Installed; $previous = $state.Previous }
            } catch { $stateProblem = $_.Exception.Message }
        }
        if ($exists -and -not $installed) {
            $version = $null
            $hash = $null
            if (-not $stateProblem) {
                $use = Enter-YtDlpUse $Path
                try { $version = Get-YtDlpVersion $Path; $hash = Get-YtDlpHash $Path } catch {
                    $uncertain = [bool]$_.Exception.Data['YtDlpUseUncertain']
                    $stateProblem = $_.Exception.Message
                }
            }
            $installed = [pscustomobject]@{ Channel='Unknown'; Version=$version; Hash=$hash }
        }
        $rollback = $false
        if ($previous) {
            $backup = Join-Path $root $previous.Backup
            try { $rollback = [IO.File]::Exists($backup) -and (Get-YtDlpHash $backup) -eq $previous.Hash } catch { }
        }
        return [pscustomobject]@{
            Exists=$exists; Installed=$installed; PreferredChannel=$preference; Previous=$previous; RollbackAvailable=$rollback
            StateProblem=$stateProblem; PreferenceProblem=$preferenceProblem
            OtherUseMarkersPresent=([IO.Directory]::Exists($root) -and [IO.Directory]::GetFiles($root, 'use-*.pending').Count -gt [int][bool]$use)
        }
    } finally {
        if ($use) { Exit-YtDlpUse $use -Uncertain:$uncertain }
        if ($gate) { $gate.Dispose() }
    }
}

function Get-YtDlpUpdate([string]$Path, [string]$Channel) {
    $status = Get-YtDlpInstallation $Path
    return Get-YtDlpUpdateForInstallation $status $Channel
}

function Get-YtDlpUpdateForInstallation($status, [string]$Channel) {
    if ($status.StateProblem -or $status.PreferenceProblem) {
        throw ("yt-dlp state needs inspection. " + ($status.StateProblem, $status.PreferenceProblem -join ' '))
    }
    $target = Get-YtDlpTargetChannel $Channel $status.PreferredChannel $status.Installed $status.Exists
    $release = Get-YtDlpOfficialRelease $target
    return [pscustomobject]@{ Installation=$status; Release=$release; Action=(Get-YtDlpUpdateAction $status.Installed $status.Exists $release) }
}

function Replace-YtDlpExecutable([string]$Candidate, [string]$Path, [string]$Backup) {
    [IO.File]::Replace($Candidate, $Path, $Backup)
}

function Publish-YtDlpVersion([string]$Path, [string]$Candidate, $Next, $Current) {
    $root = Get-YtDlpManagementRoot $Path
    $statePath = Join-Path $root 'state.json'
    $oldStateHash = if ([IO.File]::Exists($statePath)) { Get-YtDlpHash $statePath }
    $backupName = [guid]::NewGuid().ToString('N') + '.bak'
    $backup = Join-Path $root $backupName
    $had = [IO.File]::Exists($Path)
    $oldHash = if ($had) { Get-YtDlpHash $Path }
    if ($Current -and $oldHash -ne $Current.Hash) { throw 'Installed yt-dlp changed before publication.' }
    $pending = Join-Path $root 'mutation.pending'
    $marker = [IO.File]::Open($pending, 'CreateNew', 'Write', 'None')
    try {
        $description = [Text.Encoding]::UTF8.GetBytes("Target: $Path" + [Environment]::NewLine + "Backup: $backup")
        $marker.Write($description, 0, $description.Length)
        $marker.Flush($true)
    } finally { $marker.Dispose() }
    $published = $false
    $previous = $null
    try {
        if ($had) { Replace-YtDlpExecutable $Candidate $Path $backup }
        else { [IO.File]::Move($Candidate, $Path) }
        $published = $true
        if ((Get-YtDlpHash $Path) -ne $Next.Hash -or (Get-YtDlpVersion $Path) -cne $Next.Version) {
            throw 'Installed yt-dlp failed post-install hash or version verification.'
        }
        if ($had -and (Get-YtDlpHash $backup) -ne $oldHash) { throw 'Prior executable backup hash does not match.' }
        if ($Current) {
            $previous = @{ Channel=$Current.Channel; Version=$Current.Version; Hash=$Current.Hash; Backup=$backupName }
        }
        Write-YtDlpJson $statePath @{ Schema=1; Installed=$Next; Previous=$previous }
    } catch {
        $failure = $_.Exception.Message
        if ($_.Exception.Data['YtDlpUseUncertain']) {
            throw "yt-dlp replacement failed and the version probe may still be running. Backup (if present): $backup. Evidence: $pending. $failure"
        }
        try {
            if ([IO.File]::Exists($backup)) {
                if ((Get-YtDlpHash $backup) -ne $oldHash) { throw 'Prior executable backup hash does not match.' }
                if ([IO.File]::Exists($Path)) {
                    if (-not $published -or (Get-YtDlpHash $Path) -ne $Next.Hash) { throw 'Unexpected executable at destination was preserved.' }
                    [IO.File]::Replace($backup, $Path, [NullString]::Value)
                } else { [IO.File]::Move($backup, $Path) }
            } elseif ($published -and -not $had) {
                if ((Get-YtDlpHash $Path) -ne $Next.Hash) { throw 'Unexpected executable at destination was preserved.' }
                [IO.File]::Delete($Path)
            }
            if ($had -and (-not [IO.File]::Exists($Path) -or (Get-YtDlpHash $Path) -ne $oldHash)) { throw 'Prior executable could not be confirmed.' }
            if (-not $had -and [IO.File]::Exists($Path)) { throw 'Unexpected executable at destination was preserved.' }
            $stateHash = if ([IO.File]::Exists($statePath)) { Get-YtDlpHash $statePath }
            if ($stateHash -ne $oldStateHash) { throw 'Prior version metadata could not be confirmed.' }
            [IO.File]::Delete($pending)
        } catch {
            throw "yt-dlp replacement failed and recovery is incomplete. Backup (if present): $backup. Evidence: $pending. $failure $($_.Exception.Message)"
        }
        throw "yt-dlp replacement failed. Prior state preserved or restored. $failure"
    }
    try { [IO.File]::Delete($pending) } catch { throw "yt-dlp was verified, but the recovery marker could not be removed: $pending. Backup: $backup." }
    return [pscustomobject]@{ Installed=$Next; Previous=$previous; BackupPath=if($had){$backup} }
}

function Install-YtDlpUpdate([string]$Path, [string]$Channel, [switch]$OnlyIfMissing, [string]$ExpectedVersion, $ExpectedInstallation) {
    $path = [IO.Path]::GetFullPath($Path)
    $gate = Enter-YtDlpGate $path -Exclusive
    $candidate = $null
    try {
        $root = Get-YtDlpManagementRoot $path
        $exists = [IO.File]::Exists($path)
        if ($OnlyIfMissing -and $exists) { return [pscustomobject]@{ Action='Existing' } }
        Assert-YtDlpMutationAllowed $root
        $state = Read-YtDlpState $path
        $current = if ($state) { $state.Installed } elseif ($exists) {
            $marker = New-YtDlpUseMarker $root
            $uncertain = $false
            try {
                $pin = [IO.File]::Open($path, 'Open', 'Read', 'Read')
                try { @{ Channel='Unknown'; Version=(Get-YtDlpVersion $path); Hash=(Get-YtDlpHash $path) } }
                finally { $pin.Dispose() }
            } catch {
                $uncertain = [bool]$_.Exception.Data['YtDlpUseUncertain']
                if ($uncertain) { throw }
                $null
            } finally { if (-not $uncertain) { [IO.File]::Delete($marker) } }
        }
        if ($ExpectedInstallation -and ($exists -ne $ExpectedInstallation.Exists -or
            ($exists -and (-not $current -or $current.Hash -ne $ExpectedInstallation.Installed.Hash -or
                $current.Channel -ne $ExpectedInstallation.Installed.Channel)))) {
            throw 'Installed yt-dlp changed after confirmation. Check again.'
        }
        $before = if ($current) { $current.Version }
        $target = Get-YtDlpTargetChannel $Channel (Get-YtDlpPreference $root) $current $exists
        $release = if ($ExpectedVersion) { New-YtDlpReleaseTarget $target $ExpectedVersion } else { Get-YtDlpOfficialRelease $target }
        $action = Get-YtDlpUpdateAction $current $exists $release
        if ($action -eq 'Current') { return [pscustomobject]@{ Action=$action; Installed=$current; Release=$release } }

        $candidate = Join-Path $root ([guid]::NewGuid().ToString('N') + '.exe')
        $checksum = (Invoke-WebRequest -UseBasicParsing -Uri $release.ChecksumsUri -TimeoutSec 30 -ErrorAction Stop).Content
        if ($checksum -is [byte[]]) { $checksum = [Text.Encoding]::UTF8.GetString($checksum) }
        $entries = [regex]::Matches([string]$checksum, '(?m)^([a-fA-F0-9]{64})[ \t]+\*?yt-dlp\.exe\r?$')
        if ($entries.Count -ne 1) { throw 'Expected exactly one official SHA-256 entry for yt-dlp.exe.' }
        $hash = $entries[0].Groups[1].Value
        Invoke-WebRequest -UseBasicParsing -Uri $release.ExecutableUri -OutFile $candidate -TimeoutSec 120 -ErrorAction Stop
        if ((Get-YtDlpHash $candidate) -ne $hash) { throw 'yt-dlp candidate SHA-256 mismatch.' }
        if ((Get-YtDlpVersion $candidate) -cne $release.Version) { throw 'yt-dlp candidate version mismatch.' }
        $result = Publish-YtDlpVersion $path $candidate @{ Channel=$target; Version=$release.Version; Hash=$hash } $current
        $result | Add-Member -NotePropertyName Action -NotePropertyValue $action
        $result | Add-Member -NotePropertyName BeforeVersion -NotePropertyValue $before
        return $result
    } finally {
        try { if ($candidate) { [IO.File]::Delete($candidate) } } catch { Write-Warning "yt-dlp candidate retained: $candidate" }
        finally { $gate.Dispose() }
    }
}

function Initialize-YtDlpInstallation([string]$Path) {
    if ([IO.File]::Exists($Path)) { return }
    $null = Install-YtDlpUpdate -Path $Path -OnlyIfMissing
}

function Restore-YtDlpPreviousVersion([string]$Path, $ExpectedInstallation) {
    $path = [IO.Path]::GetFullPath($Path)
    $gate = Enter-YtDlpGate $path -Exclusive
    $candidate = $null
    try {
        $root = Get-YtDlpManagementRoot $path
        Assert-YtDlpMutationAllowed $root
        $state = Read-YtDlpState $path
        if (-not $state.Previous) { throw 'No verified prior yt-dlp version is recorded.' }
        if ($ExpectedInstallation -and ($state.Installed.Hash -ne $ExpectedInstallation.Installed.Hash -or
            $state.Previous.Backup -cne $ExpectedInstallation.Previous.Backup -or $state.Previous.Hash -ne $ExpectedInstallation.Previous.Hash)) {
            throw 'yt-dlp rollback target changed after confirmation. Refresh status.'
        }
        $backup = Join-Path $root $state.Previous.Backup
        if (-not [IO.File]::Exists($backup) -or (Get-YtDlpHash $backup) -ne $state.Previous.Hash) { throw "yt-dlp rollback backup is missing or changed: $backup" }
        $candidate = Join-Path $root ([guid]::NewGuid().ToString('N') + '.exe')
        [IO.File]::Copy($backup, $candidate)
        if ((Get-YtDlpHash $candidate) -ne $state.Previous.Hash -or (Get-YtDlpVersion $candidate) -cne $state.Previous.Version) {
            throw 'yt-dlp rollback candidate failed verification.'
        }
        $next = @{ Channel=$state.Previous.Channel; Version=$state.Previous.Version; Hash=$state.Previous.Hash }
        return Publish-YtDlpVersion $path $candidate $next $state.Installed
    } finally {
        try { if ($candidate) { [IO.File]::Delete($candidate) } } catch { Write-Warning "yt-dlp rollback candidate retained: $candidate" }
        finally { $gate.Dispose() }
    }
}

# Only sealed, paired download receipts are eligible. Never interpret a path
# from a marker. All names come from the fixed local resource roots.
function Initialize-DrainReceipt {
    if ('YtAudioDownloader.DrainReceipt' -as [type]) { return }
    Add-Type -ReferencedAssemblies System.Security.dll -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using Microsoft.Win32.SafeHandles;
namespace YtAudioDownloader {
 public sealed class DrainReceipt : IDisposable {
    [StructLayout(LayoutKind.Sequential)]
    struct Info {
        public uint attributes, createdLow, createdHigh, accessLow, accessHigh,
          writtenLow, writtenHigh, serial, sizeHigh, sizeLow, links, high, low;
    }
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern SafeFileHandle CreateFileW(string name,uint access,uint share,IntPtr sec,uint mode,uint flags,IntPtr template);
    [DllImport("kernel32.dll",SetLastError=true)]
    static extern bool GetFileInformationByHandle(SafeFileHandle handle,out Info info);
    [DllImport("kernel32.dll",SetLastError=true)]
    static extern bool SetFileInformationByHandle(SafeFileHandle handle,int kind,ref int flag,int size);
    readonly List<IDisposable> owned=new List<IDisposable>();
    FileStream bridge, tool;
    string key;
    static string Identity(SafeFileHandle h,bool directory) {
        Info i;
        if(!GetFileInformationByHandle(h,out i) || (i.attributes&1024)!=0 ||
           ((i.attributes&16)!=0)!=directory || (!directory && i.links!=1) ||
           (i.low==0 && i.high==0)) throw new InvalidDataException();
        return String.Join(".",i.serial,i.high,i.low,i.createdHigh,i.createdLow);
    }
    SafeFileHandle Pin(string name,uint access,uint sharing,uint mode,bool directory) {
        var h=CreateFileW(name,access,sharing,IntPtr.Zero,mode,0x02200000,IntPtr.Zero);
        if(h.IsInvalid) {
            int error=Marshal.GetLastWin32Error();
            h.Dispose();
            if(directory && (error==2 || error==3)) throw new DirectoryNotFoundException();
            if(error==32 || error==33) throw new IOException();
            throw new InvalidDataException();
        }
        owned.Add(h);
        Identity(h,directory);
        return h;
    }
    void PinDirectory(string path) {
        var dir=new DirectoryInfo(path);
        if(dir.Parent==null) {
            if(new DriveInfo(dir.FullName).DriveType!=DriveType.Fixed) throw new InvalidDataException();
            return;
        }
        PinDirectory(dir.Parent.FullName);
        Pin(dir.FullName,128,3,3,true);
    }
    FileStream Marker(string path,bool create) {
        var h=Pin(path,create?0xc0010000u:0x80010000u,0,create?1u:3u,false);
        var f=new FileStream(h,create?FileAccess.ReadWrite:FileAccess.Read);
        owned.Add(f);
        return f;
    }
    // A credential pin is independent of a pending receipt. No cookie bytes enter a receipt.
    FileStream credential;
    public string CredentialPath { get; private set; }
    public string CredentialTag { get; private set; }
    public bool MediaActive;
    public DrainReceipt Reservation;
    public void Arm(FileStream lease) {
        Reservation=Reserve();
        byte[] proof=Encoding.ASCII.GetBytes(Identity(Reservation.bridge.SafeFileHandle,false));
        lease.Position=16;
        lease.Write(proof,0,proof.Length);
        lease.SetLength(lease.Position);
        lease.Flush(true);
    }
    static string AuthFolder(string exe) {
        return Path.Combine(Path.GetDirectoryName(Path.GetDirectoryName(exe)),"data","auth");
    }
    public static DrainReceipt NewCredential(string root) {
        var r=new DrainReceipt();
        try {
            r.PinDirectory(root);
            string dir=root;
            foreach(string part in new[]{"data","auth"}) {
                dir=Path.Combine(dir,part);
                Directory.CreateDirectory(dir);
                r.Pin(dir,128,3,3,true);
            }
            string id=Guid.NewGuid().ToString("N");
            r.CredentialPath=Path.Combine(dir,"bridge-"+id+".txt");
            var acl=new System.Security.AccessControl.FileSecurity();
            acl.SetAccessRuleProtection(true,false);
            using(var me=System.Security.Principal.WindowsIdentity.GetCurrent())
                acl.AddAccessRule(new System.Security.AccessControl.FileSystemAccessRule(me.User,
                    System.Security.AccessControl.FileSystemRights.FullControl,System.Security.AccessControl.AccessControlType.Allow));
            using(var created=new FileStream(r.CredentialPath,FileMode.CreateNew,
                System.Security.AccessControl.FileSystemRights.Read | System.Security.AccessControl.FileSystemRights.Write,FileShare.ReadWrite,4096,FileOptions.None,acl))
                r.credential=File.Open(r.CredentialPath,FileMode.Open,FileAccess.Read,FileShare.ReadWrite);
            r.owned.Add(r.credential);
            r.CredentialTag=id+"|"+Identity(r.credential.SafeFileHandle,false);
            return r;
        } catch { r.Dispose(); throw; }
    }
    FileStream ClaimCredential(string dir,string tag) {
        string[] a=tag.Split('|');
        Guid id;
        if(a.Length!=2 || !Guid.TryParseExact(a[0],"N",out id)) throw new InvalidDataException();
        CredentialPath=Path.Combine(dir,"bridge-"+id.ToString("N")+".txt");
        var f=Marker(CredentialPath,false);
        if(Identity(f.SafeFileHandle,false)!=a[1]) throw new InvalidDataException();
        return f;
    }
    public void RemoveCredential() {
        if(MediaActive || credential==null) throw new IOException();
        credential.Dispose();
        var file=ClaimCredential(Path.GetDirectoryName(CredentialPath),CredentialTag);
        if(!Remove(file,CredentialPath)) throw new IOException();
    }
    public void DeferCredential(DrainReceipt owner,string exe) {
        if(owner.MediaActive || key==null || !String.Equals(Path.GetDirectoryName(owner.CredentialPath),
            AuthFolder(exe),StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException();
        key+="|Credential|"+owner.CredentialTag;
    }
    static string BridgeFolder() {
        string local=Environment.GetEnvironmentVariable("LOCALAPPDATA");
        if(String.IsNullOrEmpty(local) || local.Length<3 || local[1]!=':' || local[2]!='\\')
            throw new InvalidDataException();
        return Path.Combine(local,"YouTube Audio Downloader");
    }
    const string Lock="cookie-bridge-download.lock";
    void Pair(string folder,string root,string exe,string marker,bool create) {
        if(!create) bridge=Marker(Path.Combine(folder,Lock+".pending"),false);
        tool=Marker(marker,create);
        var binary=Pin(exe,128,1,3,false);
        key="YAD.Exit.1|"+Identity(binary,false)+"|"+Identity(bridge.SafeFileHandle,false)
            +"|"+Identity(tool.SafeFileHandle,false)+"|"+Path.GetFileName(marker);
    }
    public static DrainReceipt Reserve() {
        var r=new DrainReceipt();
        try {
            string folder=BridgeFolder();
            r.PinDirectory(folder);
            r.bridge=r.Marker(Path.Combine(folder,Lock+".pending"),true);
            r.bridge.WriteByte(0);
            r.bridge.Flush(true);
            r.bridge.Position=0;
            return r;
        } catch { r.Dispose(); throw; }
    }
    public void CompleteClean() {
        if(tool!=null || bridge.Length!=1 || !Remove(bridge,Path.Combine(BridgeFolder(),Lock+".pending")))
            throw new IOException();
    }
    public void BindTool(string exe) {
        string root=exe+".management";
        PinDirectory(root);
        Pair(BridgeFolder(),root,exe,Path.Combine(root,"use-"+Guid.NewGuid().ToString("N")+".pending"),true);
    }
    public static DrainReceipt Begin(string exe) {
        var r=Reserve();
        try {
            r.BindTool(exe);
            return r;
        } catch { r.Dispose(); throw; }
    }
    public void Seal() {
        // Called only after tree exit, settlement and resource release.
        byte[] b=ProtectedData.Protect(Encoding.ASCII.GetBytes(key),null,DataProtectionScope.CurrentUser);
        bridge.Write(b,0,b.Length);
        bridge.Flush(true);
    }
    string Check(string exe,string expected,out string ticket) {
        ticket="";
        string folder=BridgeFolder(), root=exe+".management";
        string pending=Path.Combine(folder,Lock+".pending");
        // Inspect ancestors from the drive down, without traversing a link.
        bool haveBridge=true,haveTools=true;
        try { PinDirectory(folder); } catch(DirectoryNotFoundException) { haveBridge=false; }
        try { PinDirectory(root); } catch(DirectoryNotFoundException) { haveTools=false; }
        if(!haveBridge || !haveTools) {
            if(haveBridge && Directory.GetFileSystemEntries(folder,Lock+".pending").Length!=0) return "Unknown";
            if(haveTools && Directory.GetFileSystemEntries(root,"*.pending").Length!=0) return "Unknown";
            return String.IsNullOrEmpty(expected)?"None":"Conflict";
        }
        // Match the existing Bridge then yt-dlp ordering. No waits.
        Pin(Path.Combine(folder,Lock),0xc0000000,0,4,false);
        Pin(Path.Combine(root,"gate.lock"),0xc0000000,0,4,false);
        var others=Directory.GetFileSystemEntries(root,"*.pending");
        var present=Directory.GetFileSystemEntries(folder,Lock+".pending");
        if(present.Length==0) return others.Length==0?"None":"Unknown";
        if(others.Length!=1) return others.Length==0?"Unknown":"Conflict";
        string name=Path.GetFileName(others[0]);
        Guid id;
        if(name.Length!=44 || !name.StartsWith("use-",StringComparison.Ordinal) ||
           !name.EndsWith(".pending",StringComparison.Ordinal) ||
           !Guid.TryParseExact(name.Substring(4,32),"N",out id)) return "Invalid";
        Pair(folder,root,exe,others[0],false);
        if(tool.Length!=0 || bridge.Length==0 || bridge.Length>2048) return "Invalid";
        byte[] bytes=new byte[(int)bridge.Length];
        if(bridge.Read(bytes,0,bytes.Length)!=bytes.Length) return "Invalid";
        FileStream deferred=null;
        try {
            string proof=Encoding.ASCII.GetString(ProtectedData.Unprotect(bytes,null,DataProtectionScope.CurrentUser));
            if(proof!=key) {
                string prefix=key+"|Credential|";
                if(!proof.StartsWith(prefix,StringComparison.Ordinal)) return "Invalid";
                string dir=AuthFolder(exe);
                PinDirectory(dir);
                deferred=ClaimCredential(dir,proof.Substring(prefix.Length));
            }
        } catch(CryptographicException) { return "Invalid"; }
        ticket=id.ToString("N");
        if(String.IsNullOrEmpty(expected)) return "Recoverable";
        if(ticket!=expected) return "Conflict";
        if(deferred!=null && !Remove(deferred,CredentialPath)) return "RecoveryFailed";
        // Remove the tool marker first. A partial failure retains the
        // Bridge interlock. Existing gate and Bridge handles stay exclusive.
        if(!Remove(tool,others[0])) return "RecoveryFailed";
        if(Directory.GetFileSystemEntries(root,"*.pending").Length!=0) return "RecoveryFailed";
        if(!Remove(bridge,pending)) return "RecoveryFailed";
        return Directory.GetFileSystemEntries(folder,Lock+".pending").Length==0?"Recovered":"RecoveryFailed";
    }
    static bool Remove(FileStream f,string path) {
        int flag=1;
        if(!SetFileInformationByHandle(f.SafeFileHandle,4,ref flag,4)) return false;
        f.Dispose();
        return Directory.GetFileSystemEntries(Path.GetDirectoryName(path),Path.GetFileName(path)).Length==0;
    }
    public static string Inspect(string exe,string expected,out string ticket) {
        ticket="";
        try { using(var r=new DrainReceipt()) return r.Check(exe,expected,out ticket); }
        catch(InvalidDataException) { return "Invalid"; }
        catch(IOException) { return String.IsNullOrEmpty(expected)?"Active":"Conflict"; }
        catch { return String.IsNullOrEmpty(expected)?"Unknown":"RecoveryFailed"; }
    }
    public void Dispose() {
        for(int i=owned.Count-1;i>=0;i--) owned[i].Dispose();
        owned.Clear();
    }
 }
}
'@
}

function Invoke-DrainInspection([string]$Expected) {
    Initialize-DrainReceipt
    $ticket=''
    $exe=Join-Path $PSScriptRoot 'tools\yt-dlp.exe'
    $state=[YtAudioDownloader.DrainReceipt]::Inspect($exe,$Expected,[ref]$ticket)
    $message=switch($state){
        None {'沒有待復原的下載保護。'}
        Active {'仍有工作或讀取程序使用中，請稍後再檢查。'}
        Recoverable {'已確認上次程序樹退出並完成收尾。可安全復原，不會自動下載。'}
        Recovered {'已復原並重新核對。請自行開始新工作，仍須完整驗證。'}
        Conflict {'其他工作、保護記錄或工具狀態有變，請重新檢查。'}
        RecoveryFailed {'未能完成復原。請保留現況並重新檢查。'}
        default {'缺少可信的收尾證據或記錄異常。請保留保護檔案並聯絡維護者。'}
    }
    [pscustomobject]@{State=$state;Ticket=$ticket;Message=$message}
}
