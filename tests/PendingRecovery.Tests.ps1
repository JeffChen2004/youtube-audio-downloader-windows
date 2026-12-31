param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$base=Split-Path $PSScriptRoot
if(Test-Path $EvidenceRoot){throw 'Use a fresh synthetic test directory'}
$previous=$env:LOCALAPPDATA
try {
    function Check-State($expected,$case,[string]$ticket=''){
        $result=Invoke-DrainInspection $ticket
        if($result.State -cne $expected){throw "$case expected $expected got $($result.State)"}
        if($result.Message -match 'PRIVATE|[a-zA-Z]:\\'){throw 'diagnostic disclosure'}
        Write-Host "PASS $case $expected"
        return $result.Ticket
    }
    foreach($case in 'reserve','collision','bindFailure','paired','unsealed','changed','extra','damaged','legacy','foreign','parallel','invalid'){
        $env:LOCALAPPDATA=Join-Path $EvidenceRoot $case
        $folder=Join-Path $env:LOCALAPPDATA 'YouTube Audio Downloader'
        $exe=Join-Path $env:LOCALAPPDATA 'tools\yt-dlp.exe'
        $root=$exe+'.management'
        New-Item -ItemType Directory -Path $folder,$root|Out-Null
        Copy-Item "$base\YtDlpVersionManager.ps1" $env:LOCALAPPDATA
        . "$env:LOCALAPPDATA\YtDlpVersionManager.ps1"
        [IO.File]::WriteAllText($exe,'synthetic')
        $file=Join-Path $folder 'cookie-bridge-download.lock.pending'
        $null=Check-State None L01
        if($case -eq 'legacy'){
            [IO.File]::WriteAllText($file,'download exit unknown')
            $null=Check-State Unknown L07
            continue
        }
        if($case -in 'reserve','collision','bindFailure'){
            if($case -eq 'collision'){[void][IO.Directory]::CreateDirectory($file)}
            $guard=$null
            try {
                try { $guard=[YtAudioDownloader.DrainReceipt]::Reserve() }
                catch { if($case -ne 'collision'){throw} }
                if($case -eq 'collision'){
                    if($guard -or ![IO.Directory]::Exists($file)){throw 'marker collision'}
                    Write-Host 'PASS reserve collision'
                    continue
                }
                if(!$guard -or ![IO.File]::Exists($file)){throw 'missing reservation'}
                $blocked=$false
                try { [YtAudioDownloader.DrainReceipt]::Reserve().Dispose() } catch { $blocked=$true }
                if(!$blocked){throw 'second reservation accepted'}
                if($case -eq 'reserve'){ $guard.CompleteClean() }
                else {
                    $failed=$false
                    try { $guard.BindTool($exe+'.missing') } catch { $failed=$true }
                    if(!$failed){throw 'unexpected binding'}
                }
            } finally { if($guard){$guard.Dispose()} }
            if($case -eq 'reserve'){ $null=Check-State None CleanDrain }
            elseif(![IO.File]::Exists($file)){throw 'lost pending after failure'}
            else { Write-Host 'PASS retained pending' }
            continue
        }
        $pair=[YtAudioDownloader.DrainReceipt]::Begin($exe)
        try {
            if($case -ne 'unsealed'){$pair.Seal()}
            $null=Check-State Active L02
        } finally { $pair.Dispose() }
        if($case -eq 'unsealed'){$null=Check-State Invalid L15;continue}
        $ticket=Check-State Recoverable L03
        switch($case){
            paired {
                $null=Check-State Conflict L11 ('f'*32)
                $null=Check-State Recovered L03 $ticket
                $null=Check-State None L14 $ticket
                if([IO.File]::ReadAllText($exe) -ne 'synthetic'){throw 'exe mutation'}
                Write-Host 'PASS L27 L28 L29'
                continue
            }
            changed {
                $copy=[IO.File]::ReadAllBytes($file)
                [IO.File]::Move($file,$file+'.held')
                [IO.File]::WriteAllBytes($file,$copy)
                $null=Check-State Invalid L16 $ticket
            }
            extra {
                [void](New-YtDlpUseMarker $root)
                $null=Check-State Conflict L10 $ticket
            }
            damaged {
                [IO.File]::WriteAllText($file,'PRIVATE')
                $null=Check-State Invalid L08 $ticket
            }
            foreign {
                [IO.File]::Move($exe,$exe+'.held')
                [IO.File]::WriteAllText($exe,'synthetic')
                $null=Check-State Invalid L24 $ticket
            }
            parallel {
                $gate=Enter-YtDlpGate $exe
                try { $null=Check-State Conflict L12 $ticket } finally { $gate.Dispose() }
            }
            invalid {
                [IO.File]::WriteAllText($file,('X'*2050))
                $null=Check-State Invalid L09 $ticket
            }
        }
        if($case -ne 'paired' -and ![IO.File]::Exists($file)){throw 'unsafe removal'}
    }
} finally { $env:LOCALAPPDATA=$previous }
