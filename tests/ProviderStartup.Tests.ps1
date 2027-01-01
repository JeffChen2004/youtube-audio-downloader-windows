param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'YoutubeAudioDownloader.ps1'),[ref]$null,[ref]$errors)
if ($errors) { throw 'parse' }
foreach ($name in 'Ensure-PoTokenProviderRetryPatch','Test-PoTokenProviderPing') {
    $fn = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Check($ok,$label) { if (!$ok) {throw $label}; "PASS $label" }
$PoTokenRoot = Join-Path $EvidenceRoot 'provider'
$fixture = Join-Path $EvidenceRoot 'src'
$sub = 'yt_dlp_plugins\extractor'
$http = "$sub\getpot_bgutil_http.py"
[void](New-Item -ItemType Directory "$fixture\$sub")
$zip = "$EvidenceRoot\plugin.zip"
Set-Content "$fixture\$http" '    def is_available(self):' -Encoding ASCII
Set-Content "$fixture\$sub\other.py" 'v1' -Encoding ASCII
Compress-Archive "$fixture\*" $zip
# A fresh GUI worker can inherit PSModulePath without the Utility script commands.
$first = & {
    function Get-FileHash { throw 'Get-FileHash unavailable in worker' }
    function Expand-Archive { throw 'Incompatible Archive module in worker' }
    $cold = Ensure-PoTokenProviderRetryPatch $zip
    if ((Ensure-PoTokenProviderRetryPatch $zip) -ne $cold) { throw 'worker cache miss' }
    $cold
}
Check ((Get-Content "$first\bgutil\$http" -Raw).Contains('def _request_webpage_with_retry(')) 'patch installed'
$hash = (Get-FileHash "$first\bgutil\$http").Hash
$script:expands = 0
function Expand-Archive($LiteralPath,$DestinationPath,[switch]$Force) {
    $script:expands++
    Microsoft.PowerShell.Archive\Expand-Archive -LiteralPath $LiteralPath -DestinationPath $DestinationPath -Force
}
$stamp = [IO.File]::GetLastWriteTimeUtc("$first\bgutil\$http")
Check ((Ensure-PoTokenProviderRetryPatch $zip) -eq $first -and !$script:expands -and
    [IO.File]::GetLastWriteTimeUtc("$first\bgutil\$http") -eq $stamp) 'cache hit without extraction'
[void](New-Item -ItemType Directory "$first\extra\yt_dlp_plugins")
$prior = $first
$first = Ensure-PoTokenProviderRetryPatch $zip
Check ($first -ne $prior) 'empty plugin namespace invalidates receipt'
Set-Content "$first\bgutil\$http" 'corrupt'
$second = Ensure-PoTokenProviderRetryPatch $zip
Check ($first -ne $second -and (Get-FileHash "$second\bgutil\$http").Hash -eq $hash) 'modified module repaired in isolation'
Set-Content "$second\bgutil\$sub\unexpected.py" 'unexpected'
$third = Ensure-PoTokenProviderRetryPatch $zip
Check (!(Test-Path "$third\bgutil\$sub\unexpected.py")) 'extra file excluded'
Move-Item "$third\bgutil\$sub\other.py" "$EvidenceRoot\missing.py"
$fourth = Ensure-PoTokenProviderRetryPatch $zip
Check ((Get-Content "$fourth\bgutil\$sub\other.py") -eq 'v1') 'missing file repaired'
Set-Content "$fixture\$sub\other.py" 'v2' -Encoding ASCII
Compress-Archive "$fixture\*" $zip -Force
$fifth = Ensure-PoTokenProviderRetryPatch $zip
Check ((Get-Content "$fifth\bgutil\$sub\other.py") -eq 'v2' -and (Get-Content "$fourth\bgutil\$sub\other.py") -eq 'v1') 'upgrade preserves prior generation'
Set-Content "$PoTokenRoot\plugin-cache-v2.txt" 'incomplete'
$sixth = Ensure-PoTokenProviderRetryPatch $zip
Check ($sixth -ne $fifth) 'partial receipt ignored'
$before = (Get-FileHash "$PoTokenRoot\plugin-cache-v2.txt").Hash
Set-Content "$fixture\$http" 'incompatible'
Compress-Archive "$fixture\*" $zip -Force
$failed = $false
try { [void](Ensure-PoTokenProviderRetryPatch $zip) } catch { $failed = $true }
Check ($failed -and $before -eq (Get-FileHash "$PoTokenRoot\plugin-cache-v2.txt").Hash) 'failed patch cannot publish or fall back'
$script:attempts = 0
function Invoke-WebRequest { $script:attempts++; @{StatusCode=503} }
$native = $ast.Find({ param($n) $n -is [Management.Automation.Language.IfStatementAst] -and
    $n.Extent.Text.StartsWith("if (-not ('YtAudioDownloader.DownloadProcessController'") },$true)
. ([scriptblock]::Create($native.Extent.Text))
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$listener.Start()
try {
    $port = $listener.LocalEndpoint.Port
    Check ([YtAudioDownloader.DownloadProcessController]::LoopbackOwner($port) -eq $PID) 'IPv4 listener ownership'
    $ping = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-PoTokenProviderPing'},$true).Extent.Text.Replace('4416',"$port").Replace('Test-PoTokenProviderPing','Test-FixtureEndpoint')
    . ([scriptblock]::Create($ping))
    $resumeJob = @{Attempt=1}
    $Script:PoTokenProviderProcess = $null
    $blocked = $false
    try { [void](Test-FixtureEndpoint) } catch { $blocked = $_.Exception.Message -like '*所有權*' }
    Check ($blocked -and !$script:attempts) 'foreign listener rejected before HTTP'
    $resumeJob = $null
} finally { $listener.Stop() }
Check ([YtAudioDownloader.DownloadProcessController]::LoopbackOwner($port) -eq 0) 'closed port observed'
if ([Net.Sockets.Socket]::OSSupportsIPv6) {
    $six = [Net.Sockets.TcpListener]::new([Net.IPAddress]::IPv6Loopback,0)
    try {
        $six.Start()
        Check ([YtAudioDownloader.DownloadProcessController]::LoopbackOwner($six.LocalEndpoint.Port) -ne $PID) 'IPv6 loopback does not identify IPv4 owner'
    } finally { $six.Stop() }
}
if ([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners().Port -notcontains 4416) {
    Check (!(Test-PoTokenProviderPing) -and !$script:attempts) 'closed local port avoids HTTP'
}
Check (!(Test-PoTokenProviderPing 'http://127.0.0.1:12345') -and $script:attempts -eq 1) 'non-default probe requires HTTP success'

# Production provisioning decisions with synthetic clone/download/install only.
foreach ($name in 'Ensure-PoTokenProvider','Write-DownloadTiming') {
    $fn = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}
$PoTokenRoot = "$EvidenceRoot\setup"
$PoTokenProviderRoot = "$PoTokenRoot\provider"
$PoTokenPluginRoot = "$PoTokenRoot\plugins"
$PoTokenPluginZip = "$PoTokenPluginRoot\stock.zip"
$Deno = 'synthetic'
$Script:GuiDownloadWorker = @{'active'=$true}
$script:events = [Collections.Generic.List[string]]::new()
$script:timings = [Collections.Generic.List[string]]::new()
function Write-Log($Message) { if ($Message.StartsWith('[Timing]')) { $script:timings.Add($Message) } }
function Assert-DownloadNotCancelled { if ($script:cancel) {throw 'cancelled'} }
function Test-PoTokenProviderPing { $true }
function Invoke-WebRequest([switch]$UseBasicParsing,$Uri,$OutFile,$TimeoutSec) {
    $script:events.Add('fetch')
    Compress-Archive "$fixture\*" $OutFile
}
function Invoke-CapturedProcess($FileName,$Arguments,$WorkingDirectory) {
    $script:events.Add($Arguments[0])
    if ($Arguments[0] -eq 'clone') {
        [void][IO.Directory]::CreateDirectory("$PoTokenProviderRoot\server\src")
        Set-Content "$PoTokenProviderRoot\server\src\main.ts" 'synthetic'
    } elseif (($Arguments -join ' ') -eq 'install --allow-scripts=npm:canvas --frozen') {
        if ($script:failInstall) { return @{ExitCode=1} }
        [void][IO.Directory]::CreateDirectory("$WorkingDirectory\node_modules")
    } else { throw 'unexpected command' }
    @{ExitCode=0}
}
Set-Content "$fixture\$http" '    def is_available(self):' -Encoding ASCII
[void](Ensure-PoTokenProvider)
[void](Ensure-PoTokenProvider)
Check (($events -join ',') -eq 'clone,fetch,install') 'initial provisioning once only'
Check ($timings.Count -eq 10 -and !($timings -notmatch '^\[Timing\] Provider(Assets|Plugin|Dependencies|Preflight|ReadyCheck) ms=\d+$')) 'bounded timing names and integers only'
Move-Item "$PoTokenProviderRoot\server\node_modules" "$EvidenceRoot\original-modules"
$script:failInstall = $true
$failed = $false
try { [void](Ensure-PoTokenProvider) } catch { $failed = $true }
Check ($failed -and $events.Count -eq 4) 'failed dependency setup stops'
$script:failInstall = $false
[void](Ensure-PoTokenProvider)
Check (($events -join ',') -eq 'clone,fetch,install,install,install') 'missing dependencies repaired without refetch'
$script:cancel = $true
$failed = $false
try { [void](Ensure-PoTokenProvider) } catch { $failed = $_.Exception.Message -eq 'cancelled' }
Check ($failed -and $events.Count -eq 5) 'cancellation retained'
$script:cancel = $false
$resumeJob = @{Attempt=1}
$failed = $false
try { [void](Ensure-PoTokenProvider) } catch { $failed = $_.Exception.Message -like '*無法確認隔離*' }
Check $failed 'resume rejects an already responding server'
