param([Parameter(Mandatory=$true)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$null=New-Item -ItemType Directory -Path $EvidenceRoot
foreach($name in 'APPDATA','LOCALAPPDATA','TEMP','TMP'){
    $dir=Join-Path $EvidenceRoot $name
    $null=New-Item -ItemType Directory -Path $dir
    [Environment]::SetEnvironmentVariable($name,$dir,'Process')
}
function Assert($condition,[string]$message){
    if(-not $condition){throw "FAIL: $message"}
    Write-Output "PASS: $message"
}
$app=Join-Path $EvidenceRoot 'app'
$null=New-Item -ItemType Directory -Path (Join-Path $app 'integrations/music-renamer') -Force
foreach($name in 'YoutubeAudioDownloader.ps1','PlaylistTracker.ps1','integrations/music-renamer/MusicRenamerLauncher.ps1'){
    Copy-Item -LiteralPath (Join-Path $repo $name) -Destination (Join-Path $app $name)
}
$env:YAD_TEST_NO_SHOW='1'
. (Join-Path $app 'YoutubeAudioDownloader.ps1')
$ErrorActionPreference='Stop'
$null=New-Item -ItemType Directory -Path $ToolsRoot -Force
Copy-Item -LiteralPath (Join-Path $repo 'tools/yt-dlp.exe') -Destination $YtDlp
$installed=Get-YtDlpVersion $YtDlp
Assert ($installed -match '^\d{4}\.\d{2}\.\d{2}') 'real version function resolves in GUI scope'
$script:target=$installed
$script:mode='no-update'
$script:requests=0
function Invoke-RestMethod {
    param([switch]$UseBasicParsing,[string]$Uri)
    if($Uri -ne 'https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest'){throw "Unexpected API: $Uri"}
    [pscustomobject]@{tag_name=$script:target}
}
function Invoke-WebRequest {
    param([switch]$UseBasicParsing,[string]$Uri,[string]$OutFile)
    $script:requests++
    $release="https://github.com/yt-dlp/yt-dlp/releases/download/$script:target"
    if($Uri -eq "$release/SHA2-256SUMS"){
        $hash=if($script:mode -eq 'checksum'){ '0'*64 }else{(Get-FileHash $candidate).Hash}
        return [pscustomobject]@{Content="$hash  yt-dlp.exe"}
    }
    if($Uri -ne "$release/yt-dlp.exe"){throw "Unexpected asset: $Uri"}
    Copy-Item -LiteralPath $candidate -Destination $OutFile
    if($script:mode -eq 'download'){throw 'fixture connection dropped after writing'}
}
$script:updateLog=@()
function Write-Log {param([string]$Message) $script:updateLog+= $Message}
try {
    $form.Show()
    $updateButton.PerformClick()
    Assert ($script:updateLog[-1] -like "*不需更新*$installed*" -and $updateButton.Enabled -and $script:requests -eq 0) 'official GUI click reports current version and skips assets'
    $candidate=Join-Path $EvidenceRoot 'candidate.exe'
    [IO.File]::WriteAllText($candidate,'2026.11.02')
    $ToolsRoot=Join-Path $EvidenceRoot 'synthetic-tools'
    $null=New-Item -ItemType Directory -Path $ToolsRoot
    $YtDlp=Join-Path $ToolsRoot 'yt-dlp.exe'
    [IO.File]::WriteAllText($YtDlp,'2026.10.26')
    $script:target='2026.11.02'
    $script:installedReads=0
    # Substitute only version execution for synthetic executable bytes.
    function Get-YtDlpVersion([string]$Path){
        if($Path -eq $YtDlp){
            $script:installedReads++
            if($script:mode -eq 'unknown' -and $script:installedReads -eq 1){throw 'fixture unreadable version'}
            if($script:mode -eq 'rollback' -and $script:installedReads -eq 2){throw 'fixture installed probe failure'}
            if($script:mode -eq 'cleanup' -and $script:installedReads -eq 2){
                $backup=Get-ChildItem -LiteralPath $ToolsRoot -Filter '*.bak' | Select-Object -First 1
                $script:backupLock=[IO.File]::Open($backup.FullName,'Open','Read','Read')
            }
        } elseif($script:mode -eq 'version'){return '2026.11.01'}
        [IO.File]::ReadAllText($Path)
    }
    foreach($case in @(
        @('download','下載失敗'),
        @('checksum','驗證失敗'),
        @('version','驗證失敗'),
        @('rollback','已復原')
    )){
        $script:mode=$case[0]
        $script:installedReads=0
        $errorMessage=$null
        try { $null=Install-YtDlpUpdate $YtDlp } catch { $errorMessage=$_.Exception.Message }
        Assert ($errorMessage -like "*$($case[1])*" -and [IO.File]::ReadAllText($YtDlp) -eq '2026.10.26') "failure preserves original: $($case[0]) ($errorMessage)"
    }
    $script:mode='success'
    $script:installedReads=0
    $updateButton.PerformClick()
    Assert ($script:updateLog[-1] -like '*更新成功*2026.10.26 -> 2026.11.02*' -and $updateButton.Enabled -and $script:installedReads -eq 2) 'official GUI click reports before and verified installed version'
    Assert ([IO.File]::ReadAllText($YtDlp) -eq '2026.11.02' -and @(Get-ChildItem $ToolsRoot -File).Count -eq 1) 'replacement installed and temporary files cleaned'
    foreach($mode in 'cleanup','unknown'){
        $script:mode=$mode
        $script:installedReads=0
        $script:updateLog=@()
        [IO.File]::WriteAllText($YtDlp,'2026.10.26')
        try {
            $updateButton.PerformClick()
            Assert ([IO.File]::ReadAllText($YtDlp) -eq '2026.11.02' -and $updateButton.Enabled) "verified installation remains active: $mode"
            if($mode -eq 'cleanup'){
                $backup=Get-ChildItem -LiteralPath $ToolsRoot -Filter '*.bak' | Select-Object -First 1
                Assert ($script:updateLog.Count -eq 2 -and $script:updateLog[0] -like '*更新成功*' -and $script:updateLog[1].Contains($backup.FullName) -and [IO.File]::ReadAllText($backup.FullName) -eq '2026.10.26') 'cleanup warning is separate and names retained original'
            } else {
                Assert ($script:updateLog[-1] -like '*更新成功*Unknown -> 2026.11.02*' -and @(Get-ChildItem -LiteralPath $ToolsRoot -Filter '*.bak').Count -eq 0) 'unreadable existing version reports Unknown and completes replacement'
            }
        } finally {
            if($script:backupLock){
                $script:backupLock.Dispose()
                $script:backupLock=$null
                Remove-Item -LiteralPath $backup.FullName
            }
        }
    }

    function Replace-YtDlpExecutable($Candidate,$Path,$Backup){
        [IO.File]::Move($Path,$Backup)
        $script:injectedBackup=$Backup
        if($script:mode -eq 'replace-locked'){
            $script:backupLock=[IO.File]::Open($Backup,'Open','Read','Read')
        } elseif($script:mode -eq 'replace-occupied'){
            [IO.File]::WriteAllText($Path,'unrelated target')
        }
        throw 'fixture partial replacement failure'
    }
    foreach($mode in 'replace-recover','replace-locked','replace-occupied'){
        $script:mode=$mode
        $script:installedReads=0
        [IO.File]::WriteAllText($YtDlp,'2026.10.26')
        $failure=$null
        try {
            try { $null=Install-YtDlpUpdate $YtDlp } catch { $failure=$_.Exception.Message }
            switch($mode){
                'replace-recover' {
                    Assert ($failure -like '*替換失敗*已復原*' -and [IO.File]::ReadAllText($YtDlp) -eq '2026.10.26' -and -not (Test-Path $script:injectedBackup)) 'partial replace restores missing target and reports failure'
                }
                'replace-locked' {
                    Assert ($failure -like '*復原也失敗*' -and $failure.Contains($script:injectedBackup) -and -not (Test-Path $YtDlp) -and [IO.File]::ReadAllText($script:injectedBackup) -eq '2026.10.26') 'failed recovery preserves original backup and reports its path'
                }
                'replace-occupied' {
                    Assert ($failure -like '*現有目標未覆寫*' -and $failure.Contains($script:injectedBackup) -and [IO.File]::ReadAllText($YtDlp) -eq 'unrelated target' -and [IO.File]::ReadAllText($script:injectedBackup) -eq '2026.10.26') 'recovery preserves unexpected destination and original backup'
                }
            }
        } finally {
            if($script:backupLock){$script:backupLock.Dispose();$script:backupLock=$null}
        }
    }
} finally {
    $form.Close()
    $form.Dispose()
}
