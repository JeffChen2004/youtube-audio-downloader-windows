param([Parameter(Mandatory)][string]$EvidenceRoot)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$EvidenceRoot = (New-Item -ItemType Directory -Path $EvidenceRoot).FullName
$env:LOCALAPPDATA = $EvidenceRoot
$env:APPDATA = $EvidenceRoot
$env:YAD_BATCH_TRACE = Join-Path $EvidenceRoot 'children.txt'
$env:YAD_BATCH_COOKIE = Join-Path $EvidenceRoot 'data/auth/youtube.cookies.txt'
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($env:YAD_BATCH_COOKIE))

function Assert($Condition,[string]$Message) {
    if (-not $Condition) { throw $Message }
    "PASS: $Message"
}

. (Join-Path $repo 'DownloaderGuiWork.ps1')
. (Join-Path $repo 'YtDlpVersionManager.ps1')
$tokens=$null; $errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'YoutubeAudioDownloader.ps1'),[ref]$tokens,[ref]$errors)
Assert (-not $errors) 'production parser'
foreach ($definition in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)) {
    . ([scriptblock]::Create($definition.Extent.Text))
}
foreach ($type in 'public sealed class LoggedProcess','public static class DownloadProcessController') {
    $code=$ast.Find({param($n) $n -is [Management.Automation.Language.StringConstantExpressionAst] -and $n.Value.Contains($type)},$true)
    Add-Type -TypeDefinition $code.Value
}

$inputState = Get-GuiDownloadInput "https://youtu.be/SUCCESS0001?list=ignored`nhttps://www.youtube.com/watch?v=SUCCESS0001`n`nhttps://youtu.be/FAILURE0001`nhttps://www.youtube.com/playlist?list=PLTEST" $false
Assert ($inputState.Urls.Count -eq 2 -and $inputState.Urls[0].EndsWith('v=SUCCESS0001') -and
    $inputState.Urls[1].EndsWith('v=FAILURE0001') -and $inputState.DuplicateCount -eq 1 -and
    $inputState.InvalidCount -eq 1 -and $inputState.Problem -match '5') 'normalize, deduplicate, retain order and identify invalid line'
Assert ((Get-GuiDownloadInput "https://youtu.be/SUCCESS0001`nhttps://youtu.be/SUCCESS0002" $true).Problem -match '一次只接受') 'playlist rejects multiple URLs'
Assert (-not (Get-GuiDownloadInput 'https://www.youtube.com/playlist?list=PLTEST' $true).Problem) 'single playlist URL accepted'
Assert ((Get-GuiDownloadInput "https://youtu.be/success0001`nhttps://youtu.be/SUCCESS0001" $false).Urls.Count -eq 2) 'video IDs are case-sensitive'

$repeat = 'https://youtu.be/SUCCESS0001'
$rows = "$repeat`r`n $repeat `r`n`r`n$repeat"
$counts = Get-GuiDownloadInput $rows $true
Assert ($counts.ValidCount -eq 1 -and $counts.DuplicateCount -eq 2 -and $counts.InvalidCount -eq 0 -and
    $counts.Urls.Count -eq 3 -and $counts.Problem -match '一次只接受') 'playlist counts repeated lines without admitting multiple inputs'
$counts = Get-GuiDownloadInput "$rows`nhttps://www.youtube.com/watch?v=SUCCESS0001`nbad" $false
Assert ($counts.ValidCount -eq 1 -and $counts.DuplicateCount -eq 3 -and $counts.InvalidCount -eq 1 -and
    $counts.Urls.Count -eq 1) 'video counts repeated IDs separately from invalid lines'
$counts = Get-GuiDownloadInput "${repeat}?list=PLONE`n${repeat}?list=PLTWO" $true
Assert ($counts.ValidCount -eq 2 -and $counts.DuplicateCount -eq 0) 'different playlist contexts remain distinct'

$AppRoot=$EvidenceRoot
$YtDlp=Join-Path $EvidenceRoot 'yt-dlp.exe'
$CookieBridgeExe=Join-Path $EvidenceRoot 'cookie-bridge.exe'
$CookieBridgeCookieFile=$env:YAD_BATCH_COOKIE
$CookieBridgeValidationUrl='https://www.youtube.com/watch?v=FIXEDPROBE1'
$ToolsRoot=$EvidenceRoot
$OutputRoot=Join-Path $EvidenceRoot 'output'
$MetadataPluginRoot=Join-Path $repo 'plugins'
$Deno='fixture-only'
Add-Type -OutputAssembly $YtDlp -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
public static class VideoBatchFixture {
    public static int Main(string[] args) {
        var target = args[args.Length - 1];
        var trace = Environment.GetEnvironmentVariable("YAD_BATCH_TRACE");
        var gate = Path.Combine(Environment.GetEnvironmentVariable("LOCALAPPDATA"),"YouTube Audio Downloader","cookie-bridge-download.lock");
        try { using (File.Open(gate,FileMode.OpenOrCreate,FileAccess.ReadWrite,FileShare.None)) { return 92; } }
        catch (IOException) {}
        if (args[0] == "export-session") {
            File.AppendAllText(trace, "export\n");
            var tag=Environment.GetEnvironmentVariable("YAD_BRIDGE_FILE").Split('|')[0];
            File.WriteAllText(Path.Combine(Path.GetDirectoryName(Environment.GetEnvironmentVariable("YAD_BATCH_COOKIE")),"bridge-"+tag+".txt"),
                ".example.invalid\tTRUE\t/\tFALSE\t0\tfixture\tfake\n");
            return 0;
        }
        if (args[0] == "validate-session") {
            File.AppendAllText(trace, "validate" + (Array.IndexOf(args, "--require-premium") >= 0 ? ":premium" : "") + "\n");
            if (Environment.GetEnvironmentVariable("YAD_BATCH_EXPECT_FILTER") == "1" &&
                args[2] != "https://www.youtube.com/watch?v=FIXEDPROBE1") return 4;
            if (Environment.GetEnvironmentVariable("YAD_BATCH_REJECT") == "1") return 4;
            Console.WriteLine("cookie-bridge-validation-v2\nAuthentication validation successful\nPremium validation successful");
            return 0;
        }
        var id = target.Substring(target.LastIndexOf('=') + 1);
        File.AppendAllText(trace, "child:" + id + "\n");
        if (id == "PLTEST" && Array.IndexOf(args, "--yes-playlist") < 0) return 92;
        if (Environment.GetEnvironmentVariable("YAD_BATCH_EXPECT_FILTER") == "1" &&
            (Array.IndexOf(args, "!playlist_id & id = " + id) < 0 || Array.IndexOf(args, "--no-playlist") < 0 ||
             Array.IndexOf(args, "--abort-on-error") < 0 || Array.IndexOf(args, "(774/141/251/bestaudio)[vcodec=none][acodec!=none][ext~='^(webm|opus|m4a|mp4|flac|wav|mp3)$'][acodec~='^(opus|aac|mp4a.*|flac|pcm_.*|mp3)$']") < 0 ||
             Array.IndexOf(args, "SourceAudioFilter:when=pre_process") < 0 ||
             Array.IndexOf(args, "--no-overwrites") < 0 || !args[Array.IndexOf(args, "-o")+1].Contains("[%(yad_format|unknown)s] [%(id)s]") ||
             Array.IndexOf(args, "webm>opus") < 0 || Array.IndexOf(args, "--embed-thumbnail") < 0 ||
             Array.IndexOf(args, "youtube:player_client=web_music") < 0)) return 91;
        if (id == "CONFLICT001") { Console.Error.WriteLine("ERROR: YAD destination already exists {\"id\":\"CONFLICT001\",\"playlist_index\":null}"); return 1; }
        if (id.StartsWith("DENIED")) {
            for(int repeat=0; repeat<3; repeat++) Console.Error.WriteLine("ERROR: unable to download video data: HTTP Error 403: Forbidden");
            return 1;
        }
        if (id == "FAILURE0001") { Console.Error.WriteLine("ERROR: Video unavailable"); return 1; }
        if (Environment.GetEnvironmentVariable("YAD_EXPIRE_CHILD") == "1") {
            Console.Error.WriteLine("WARNING: The provided YouTube account cookies are no longer valid.");
            Console.Error.Flush();
            Thread.Sleep(1800);
            File.AppendAllText(trace, "unexpected-next\n");
        }
        if (id == "AUTHERR0001") { Console.Error.WriteLine("WARNING: The provided YouTube account cookies are no longer valid."); return 1; }
        if (id == "PROVERR0001") { Console.Error.WriteLine("ERROR: bgutil PO Token Provider unavailable"); return 1; }
        if (id == "SKIPPED0001") { Console.WriteLine("[download] File has already been downloaded"); return 0; }
        if (id == "CANCEL00001") {
            Console.WriteLine("[download] fixture active");
            Console.Out.Flush();
            Thread.Sleep(15000);
            return 1;
        }
        if (id == "MISMATC0001") id = "OTHERID0001";
        var item = "{\"id\":\"" + id + "\",\"format_id\":\"" + (id=="SUCCESS0002" ? "141" : "774") + "\"}";
        var delay = Environment.GetEnvironmentVariable("YAD_BATCH_GUI_DELAY");
        if (!String.IsNullOrEmpty(delay)) {
            Console.WriteLine("__YAD_ITEM_START__" + item);
            Console.Out.Flush();
            Thread.Sleep(Int32.Parse(delay));
        }
        Console.WriteLine("__YAD_PREFERRED_FORMAT__" + item);
        Console.WriteLine("__YAD_FINALIZED__{\"id\":\"" + id + "\"}");
        Console.WriteLine("__YAD_ITEM_SUCCESS__" + item);
        return 0;
    }
}
'@
Copy-Item -LiteralPath $YtDlp -Destination $CookieBridgeExe

function Write-Log([string]$Message) {
    $script:logs.Add($Message)
    if ($script:cancelFixture -and $Message -eq '[download] fixture active') {
        $Script:GuiDownloadWorker.Stop.Set()
    }
}
function Ensure-Tools { $script:dependencies++ }
function Ensure-PoTokenProvider { $script:providerStarts++; @{BaseUrl='http://fixture.invalid';PluginRoot=$EvidenceRoot} }
function Test-PoTokenProviderPing { $true }
function Stop-PoTokenProvider { $script:providerStops++ }
function Invoke-UiEvents {}

$Script:HeadlessMode=$true
$startButton=[pscustomobject]@{Enabled=$true}
$cancelButton=[pscustomobject]@{Enabled=$false;Text=''}
$downloadTimer=[pscustomobject]@{}
$downloadTimer | Add-Member ScriptMethod Start {}
$downloadTimer | Add-Member ScriptMethod Stop {}

function Invoke-TestBatch([string[]]$Ids,[switch]$Cancel,[switch]$Reject,[switch]$Playlist) {
    [IO.File]::WriteAllText($env:YAD_BATCH_TRACE,'')
    $env:YAD_BATCH_REJECT=[string][int]$Reject.IsPresent
    $env:YAD_BATCH_EXPECT_FILTER=[string][int]($Ids.Count -gt 1)
    $script:dependencies=0; $script:providerStarts=0; $script:providerStops=0
    $script:cancelFixture=$Cancel.IsPresent
    $script:logs=[Collections.Generic.List[string]]::new()
    $Script:DownloadState='Idle'; $Script:DownloadContext=$null
    $Script:DownloadJobHandle=[IntPtr]::Zero; $Script:ActiveProcess=$null
    $Script:GuiDownloadWorker=@{
        Stop=[Threading.ManualResetEventSlim]::new($false)
        Commands=[Collections.Concurrent.ConcurrentQueue[string]]::new()
        Events=[Collections.Concurrent.ConcurrentQueue[object]]::new()
    }
    $request=@{
        Url="https://www.youtube.com/watch?v=$($Ids[0])"
        Urls=@($Ids | ForEach-Object {"https://www.youtube.com/watch?v=$_"})
        Authentication=@{Mode='CookieBridge'}; Playlist=$Playlist.IsPresent; Destination=$OutputRoot
        Format='opus'; QualityMode='保留來源最佳品質'; Quality='0'
    }
    if ($Playlist) { $request.Url = 'https://www.youtube.com/playlist?list=PLTEST' }
    try {
        Start-Download -Request $request
        $events=$Script:GuiDownloadWorker.Events.ToArray()
        $result=@($events | Where-Object Result)[-1]
        $trace=@(Get-Content -LiteralPath $env:YAD_BATCH_TRACE)
        if ([IO.Directory]::GetFiles("$AppRoot\data\auth",'bridge-*.txt').Length) { throw 'session credential retained' }
        $lease=Enter-CookieBridgeDownloadLease
        $lease.Dispose()
        if ($Script:DownloadContext -or $Script:ActiveProcess -or $Script:DownloadJobHandle -ne [IntPtr]::Zero -or
            ([IO.Directory]::GetFiles("$YtDlp.management",'use-*.pending')).Count) { throw 'Process or use marker retained' }
        [pscustomobject]@{ Result=$result; Trace=$trace; Logs=$script:logs.ToArray() }
    } finally {
        $Script:GuiDownloadWorker.Stop.Dispose()
    }
}

$result=Invoke-TestBatch @('SUCCESS0001')
Assert ($result.Result.Result -eq 'completed' -and $result.Result.Statistics.Success.Count -eq 1) 'single URL uses existing completion path'
$result=Invoke-TestBatch @('SUCCESS0001','SUCCESS0002')
Assert (($result.Logs -match '^開始下載：保留來源音訊（優先高音質）') -and !($result.Logs -match '開始下載：格式|保留來源最佳品質')) 'preserve start does not predict output format'
Assert ($result.Result.Statistics.Success.Count -eq 2 -and ($result.Logs -match '774：1；141：1；251：0')) 'each batch child retains its selected format'
$result=Invoke-TestBatch @('PLTEST') -Playlist
Assert ($result.Result.Result -eq 'completed' -and $result.Result.Statistics.Success.Count -eq 1 -and
    $result.Trace -contains 'child:PLTEST') 'entire playlist uses its existing yes-playlist child path'
$result=Invoke-TestBatch @('CONFLICT001','SUCCESS0001')
Assert ($result.Result.Statistics.Failed.Count -eq 1 -and $result.Result.Statistics.Success.Count -eq 1 -and !$result.Result.Statistics.Skipped.Count) 'conflict fails only its own batch item'
$result=Invoke-TestBatch @('FAILURE0001','SUCCESS0001','MISMATC0001','SKIPPED0001')
$statistics=$result.Result.Statistics
Assert (($result.Trace -join ',') -eq 'export,validate:premium,child:FAILURE0001,child:SUCCESS0001,child:MISMATC0001,child:SKIPPED0001') 'preparation once, same ordered requests with independent filters'
Assert ($script:dependencies -eq 1 -and $script:providerStarts -eq 1 -and $script:providerStops -eq 1) 'dependencies and provider prepared and stopped once'
Assert ($result.Result.Result -eq 'failed' -and $statistics.Success.Count -eq 1 -and $statistics.Failed.Count -eq 2 -and
    $statistics.Skipped.Count -eq 1 -and $statistics.Items.Count -eq 4) 'ordinary failure continues, mismatched output cannot become success, skip and success counted'
Assert (@($result.Logs -match '^\[Timing\] CookieExport ms=\d+$').Count -eq 1 -and
    @($result.Logs -match '^\[Timing\] LoginValidation ms=\d+$').Count -eq 1) 'phase timings contain only name and elapsed milliseconds'
foreach ($id in 'AUTHERR0001','PROVERR0001') {
    $result=Invoke-TestBatch @($id,'SUCCESS0002')
    Assert ($result.Result.Result -eq 'failed' -and $result.Result.Statistics.Items.Count -eq 1 -and
        $result.Result.Statistics.Failed.Count -eq 1 -and $result.Trace -notcontains 'child:SUCCESS0002') "$id stops the batch"
}
$result=Invoke-TestBatch @('SUCCESS0001','SUCCESS0002') -Reject
Assert ($result.Result.Result -eq 'failed' -and $result.Result.Statistics.Items.Count -eq 0 -and
    $result.Result.Statistics.Failed.Count -eq 0 -and $script:providerStarts -eq 0) 'rejected bridge validation stops before provider and children'
$result=Invoke-TestBatch @('CANCEL00001','SUCCESS0002') -Cancel
Assert ($result.Result.Result -eq 'cancelled' -and $result.Result.Statistics.Items.Count -eq 1 -and
    $result.Result.Statistics.Success.Count -eq 0 -and $result.Result.Statistics.Failed.Count -eq 0 -and
    $result.Trace -notcontains 'child:SUCCESS0002' -and $script:providerStops -eq 1) 'cancelling active item preserves unstarted counts and releases resources'
$result=Invoke-TestBatch @('DENIED00001','SUCCESS0001','DENIED00002','DENIED00003','DENIED00004','SUCCESS0002')
Assert ($result.Result.Result -eq 'failed' -and $result.Result.Statistics.Success.Count -eq 1 -and
    $result.Result.Statistics.Failed.Count -eq 4 -and $result.Trace -notcontains 'child:SUCCESS0002' -and
    $result.Result.Statistics.StopCategory -eq 'Consecutive403') 'count terminal 403 once per child and reset after success'
$env:YAD_EXPIRE_CHILD='1'
try {
    foreach($playlist in $true,$false){
        $result=Invoke-TestBatch @('SUCCESS0001') -Playlist:$playlist
        Assert ($result.Result.Result -eq 'failed' -and $result.Trace -notcontains 'unexpected-next' -and
            $script:providerStops -eq 1) "expired credentials interrupt child playlist=$playlist"
    }
} finally { $env:YAD_EXPIRE_CHILD=$null }
'Video batch PASS'
