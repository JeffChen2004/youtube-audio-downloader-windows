param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$env:LOCALAPPDATA=[IO.Directory]::CreateDirectory($EvidenceRoot).FullName
$AppRoot=$env:LOCALAPPDATA
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '../YoutubeAudioDownloader.ps1'),[ref]$null,[ref]$null)
foreach($def in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){
    . ([scriptblock]::Create($def.Extent.Text))
}
$failures=0
function Check($ok,$label){if(!$ok){$script:failures++;"RED $label"|Out-Host}else{"PASS $label"|Out-Host}}
function Test-Busy {
    $b=$null
    try {$b=Enter-CookieBridgeDownloadLease;return $false} catch {return $true} finally {if($b){$b.Dispose()}}
}
function Ensure-Tools {}
function Enter-YtDlpUse { 'fixture' }
function Exit-YtDlpUse {}
function Get-SelectedAuthenticationContext { @{Mode='CookieBridge'} }
function Resolve-AuthenticationContextValue {Check (Test-Busy) 'auth under lease'; @{Mode='CookieBridge'} }
function Compare-ClientAudioFormats {
    Check (Test-Busy) 'probe consumption under lease'
    if($script:abort){throw 'fixture exception'}
    [pscustomobject]@{Client='offline'}
}
$urlBox=@{Text='fixture'}
$qualityModeBox=@{SelectedItem='fixture'}
foreach($abort in $false,$true){
    $Script:FormatProbeCache=$null
    try { $null=Get-AudioFormatProbe 'fixture' } catch {if($_.Exception.Message -ne 'fixture exception'){throw}}
    Check (!(Test-Busy)) 'probe releases after success or exception'
}
function Invoke-CapturedProcess { $script:response }
$success=@('Authentication validation successful','Premium validation successful')
$v2=@('cookie-bridge-validation-v2')+$success
$response=@{ExitCode=0;Stdout=$v2;Stderr=@()}
Check (Test-CookieBridgeAuthentication 'fixture' $true).Success 'accept exact v2'
foreach($response in @(
    @{ExitCode=0;Stdout=$v2;Stderr=@('error')},
    @{ExitCode=4;Stdout=$v2;Stderr=@()},
    @{ExitCode=0;Stdout=$v2+@('unexpected');Stderr=@()},
    @{ExitCode=0;Stdout=$success;Stderr=@()}
)){
    $r=Test-CookieBridgeAuthentication 'fixture' $true
    Check (!$r.LoginConfirmed -and !$r.PremiumConfirmed -and !$r.Success) 'reject stderr, nonzero, unexpected or legacy'
}
Check $r.LegacyValidation 'legacy response identified for guidance'
if($failures){throw "$failures failed"}
