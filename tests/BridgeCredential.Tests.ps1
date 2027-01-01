# Windows PowerShell 5.1, dedicated new synthetic directory only.
param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
$repo=Split-Path $PSScriptRoot
$AppRoot=(New-Item -ItemType Directory -Path $EvidenceRoot).FullName
$env:LOCALAPPDATA=$env:TEMP=$env:TMP=$AppRoot
$YtDlp=Join-Path $AppRoot 'tools\yt-dlp.exe'
[void][IO.Directory]::CreateDirectory("$YtDlp.management")
[IO.File]::WriteAllText($YtDlp,'fixture')
. "$repo\YtDlpVersionManager.ps1"
Initialize-DrainReceipt
$ast=[Management.Automation.Language.Parser]::ParseFile("$repo\YoutubeAudioDownloader.ps1",[ref]$null,[ref]$null)
foreach($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and
    $n.Name -in 'Enter-CookieBridgeDownloadLease','Close-BridgeDownloadLease'},$true)){
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Write-Log($line) { [Console]::WriteLine($line) }
function Check($pass,$label){if(!$pass){throw $label};[Console]::WriteLine("PASS $label")}
function New-Fixture {
    $lease=Enter-CookieBridgeDownloadLease
    $owner=[YtAudioDownloader.DrainReceipt]::NewCredential($AppRoot)
    $lease|Add-Member NoteProperty Credential $owner
    $owner.Arm($lease)
    [IO.File]::WriteAllText($owner.CredentialPath,'synthetic')
    return $lease
}
$lease=New-Fixture
$path=$lease.Credential.CredentialPath
$legacy=Join-Path $AppRoot 'data\auth\youtube.cookies.txt'
[IO.File]::WriteAllText($legacy,'unowned')
$refused=$false
try {$second=Enter-CookieBridgeDownloadLease;$second.Dispose()}catch{$refused=$true}
Check $refused 'another lease refused'
$refused=$false
try {[IO.File]::Move($path,$path+'.moved')}catch{$refused=$true}
Check $refused 'live owner blocks replacement'
Close-BridgeDownloadLease $lease
Check (!(Test-Path $path) -and [IO.File]::ReadAllText($legacy) -ceq 'unowned') 'exact removal preserves legacy input'
$clock=[Diagnostics.Stopwatch]::StartNew()
foreach($i in 1..20){
    $lease=New-Fixture
    $next=$lease.Credential.CredentialPath
    if($next -eq $path){throw 'reused path'}
    Close-BridgeDownloadLease $lease
    if(Test-Path $next){throw 'file retained'}
    $path=$next
}
"20 cycles ms=$($clock.ElapsedMilliseconds)"
foreach($fault in 'busy','readonly','denied','drain','swap'){
    $lease=New-Fixture
    $path=$lease.Credential.CredentialPath
    $reader=$null
    if($fault -eq 'readonly'){[IO.File]::SetAttributes($path,'ReadOnly')}
    if($fault -eq 'denied'){
        $acl=[IO.File]::GetAccessControl($path,'Access')
        $deny=[Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.WindowsIdentity]::GetCurrent().User,'ReadData','Deny')
        $acl.AddAccessRule($deny)
        [IO.File]::SetAccessControl($path,$acl)
    }
    if($fault -eq 'busy'){$reader=[IO.File]::Open($path,'Open','Read','ReadWrite')}
    if($fault -in 'drain','swap'){
        $receipt=$lease.Credential.Reservation
        $receipt.BindTool($YtDlp)
        $receipt.DeferCredential($lease.Credential,$YtDlp)
        $lease.Credential.Reservation=$null
        $lease.Credential.MediaActive=$true
        Close-BridgeDownloadLease $lease
        $receipt.Seal()
        $receipt.Dispose()
    } else {
        $blocked=$false
        try {Close-BridgeDownloadLease $lease -RequireClean} catch {$blocked=$true}
        Check $blocked "cleanup refused $fault"
    }
    Check (Test-Path $path) "preserved $fault"
    $ticket=''
    if($reader){
        Check ([YtAudioDownloader.DrainReceipt]::Inspect($YtDlp,'',[ref]$ticket) -ne 'Recoverable') 'reader blocks recovery'
        $reader.Dispose()
    }
    if($fault -eq 'readonly'){[IO.File]::SetAttributes($path,'Normal')}
    if($fault -eq 'denied'){
        Check ([YtAudioDownloader.DrainReceipt]::Inspect($YtDlp,'',[ref]$ticket) -ne 'Recoverable') 'access denied blocks recovery'
        $acl.RemoveAccessRuleSpecific($deny)
        [IO.File]::SetAccessControl($path,$acl)
    }
    Check ([YtAudioDownloader.DrainReceipt]::Inspect($YtDlp,'',[ref]$ticket) -eq 'Recoverable') "sealed $fault"
    if($fault -eq 'swap'){
        [IO.File]::Move($path,$path+'.original')
        [IO.File]::WriteAllText($path,'replacement')
        Check ([YtAudioDownloader.DrainReceipt]::Inspect($YtDlp,$ticket,[ref]$ticket) -ne 'Recovered' -and
            [IO.File]::ReadAllText($path) -ceq 'replacement' -and (Test-Path ($path+'.original'))) 'replacement and original preserved'
        break
    }
    Check ([YtAudioDownloader.DrainReceipt]::Inspect($YtDlp,$ticket,[ref]$ticket) -eq 'Recovered' -and !(Test-Path $path)) "recovered $fault"
}
Check ([IO.File]::ReadAllText($legacy) -ceq 'unowned') 'unowned input unchanged'
