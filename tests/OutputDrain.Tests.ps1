# Run in an isolated Windows PowerShell process with an unused test root.
param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference='Stop'
if(Test-Path $EvidenceRoot){throw 'Use an unused root'}
New-Item -ItemType Directory $EvidenceRoot|Out-Null
$source=Join-Path (Split-Path $PSScriptRoot) 'YoutubeAudioDownloader.ps1'
$ast=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$null,[ref]$null)
foreach($class in 'LoggedProcess','DownloadProcessController'){
    $code=$ast.Find({param($n)$n -is [Management.Automation.Language.StringConstantExpressionAst] -and $n.Value.Contains("class $class ")},$true).Value
    if($class -eq 'LoggedProcess'){
        # Keep one genuine writer open past child exit. Closing the child's
        # standard handle alone does not control copies owned by the CLR.
        $code=$code.Replace('public bool TagDiagnostics;', 'public bool TagDiagnostics; public AnonymousPipeServerStream Held;')
        $code=$code.Replace('output.DisposeLocalCopyOfClientHandle();','if(info.Arguments=="D04") Held=output; else output.DisposeLocalCopyOfClientHandle();')
        $code=$code.Replace('error.DisposeLocalCopyOfClientHandle();','if(info.Arguments=="D03") Held=error; else error.DisposeLocalCopyOfClientHandle();')
    }
    Add-Type -TypeDefinition $code
}
$ctrl=[YtAudioDownloader.DownloadProcessController]
$exe=Join-Path $EvidenceRoot 'emit.exe'
Add-Type -OutputAssembly $exe -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.Threading;
class Emit {
    static void Main(string[] args) {
        switch(args[0]){
            case "D02": return;
            case "D03": case "D04": return;
            case "D14": case "child":
                var info=new System.Diagnostics.ProcessStartInfo(
                    System.Diagnostics.Process.GetCurrentProcess().MainModule.FileName,
                    args[0]=="D14"?"child":"grandchild");
                info.UseShellExecute=false; info.CreateNoWindow=true;
                info.RedirectStandardInput=true;
                var child=System.Diagnostics.Process.Start(info);
                for(int i=0;i<500 && !System.IO.File.Exists(System.IO.Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"ready"));i++) Thread.Sleep(10);
                GC.KeepAlive(child);
                return;
            case "grandchild":
                Console.WriteLine("grandchild"); Console.Out.Flush();
                System.IO.File.WriteAllText(System.IO.Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"ready"),"entered");
                Thread.Sleep(8000); return;
            case "D05": Thread.Sleep(100); Console.WriteLine("final"); return;
            case "D06": Console.Write("final"); return;
            case "D29": Console.OpenStandardError().WriteByte(0xe4); return;
            case "D20": Thread.Sleep(5000); return;
            default:
                for(int i=0;i<2000;i++) {
                    if(args[0]!="D08") Console.WriteLine(i);
                    if(args[0]!="D07") Console.Error.WriteLine(i);
                }
                return;
        }
    }
}
'@
$old=[Console]::OutputEncoding
try {
    [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
    foreach($case in 'D02','D03','D04','D14','D05','D06','D07','D08','D09','D20','D29'){
        $lp=[YtAudioDownloader.LoggedProcess]::new()
        $lp.CaptureSplitStreams=$false
        $job=$ctrl::CreateKillOnCloseJob()
        try {
            $lp.StartInJob([Diagnostics.ProcessStartInfo]::new($exe,$case),$job)
            if($case -in 'D03','D04'){
                if(!$lp.Process.WaitForExit(5000)){throw 'child timeout'}
                try{
                    $timer=[Diagnostics.Stopwatch]::StartNew()
                    while(!$lp.OutputEOF -and !$lp.ErrorEOF -and $timer.ElapsedMilliseconds -lt 2500){Start-Sleep -Milliseconds 10}
                    if(($lp.OutputEOF -eq $lp.ErrorEOF) -or ($lp.OutputEOF -ne ($case -eq 'D03'))){throw "unexpected EOF order $case"}
                } finally { $lp.Held.DisposeLocalCopyOfClientHandle() }
            }
            if($case -eq 'D20'){$ctrl::TerminateJob($job);$ctrl::TerminateJob($job)}
            if(!$lp.Process.WaitForExit(10000) -or !$ctrl::DrainJob($job) -or !$lp.JoinStreams(3000)){throw $case}
            if($case -eq 'D14' -and !(Test-Path (Join-Path $EvidenceRoot "ready"))){throw "grandchild not started"}
            if($case -eq 'D29'){
                if(!$lp.StreamFailure -or $lp.ErrorFault -ne 'Encoding' -or $lp.ErrorEOF -or !$lp.OutputEOF){throw 'bad encoding accepted'}
            }elseif(!$lp.OutputEOF -or !$lp.ErrorEOF -or $lp.StreamFailure){throw 'not drained'}
            $expected=switch($case){D09 {4000} D08 {2000} D07 {2000} D05 {1} D06 {1} D14 {1} default {0}}
            if($lp.Lines.Count -ne $expected -or $lp.UnfinishedLine -ne ($case -eq 'D06')){throw "$case queue $($lp.Lines.Count)"}
            $line=$null
            while($lp.Lines.TryDequeue([ref]$line)){}
            if(!$lp.Lines.IsEmpty){throw 'D17'}
            "PASS $case count=$expected error=$($lp.ErrorFault)"
        }finally{
            $ctrl::CloseJob($job)
            if($lp.Started){$lp.Process.Dispose()}
        }
    }
} finally { [Console]::OutputEncoding=$old }
