<#
  YouTube Audio Downloader (Windows)
  Downloads publicly accessible / account-authorized audio using yt-dlp and FFmpeg.
#>

param(
    [string]$HeadlessTrackedConfig = '',
    [string]$HeadlessResultPath = '',
    [switch]$EnableMusicRenamer,
    [string]$MusicRenamerConfigPath = '',
    [hashtable]$GuiDownloadWorker
)

# Compatibility admission only: automatic post-download naming has been removed.
if ($PSBoundParameters.ContainsKey('EnableMusicRenamer') -or $PSBoundParameters.ContainsKey('MusicRenamerConfigPath')) {
    [Console]::Error.WriteLine('Post-download Music Renamer integration has been removed. Use the GUI folder handoff and organize files in Music Renamer.')
    exit 2
}

$Script:GuiDownloadWorker = $GuiDownloadWorker
$Script:HeadlessMode = $null -ne $GuiDownloadWorker -or -not [string]::IsNullOrWhiteSpace($HeadlessTrackedConfig)

if (-not $Script:HeadlessMode) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
}
if (-not ('YtAudioDownloader.LoggedProcess' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Collections.Generic;

namespace YtAudioDownloader {
    public sealed class LoggedProcess {
        public ConcurrentQueue<string> Lines { get; private set; }
        public ConcurrentQueue<string> OutputLines { get; private set; }
        public ConcurrentQueue<string> ErrorLines { get; private set; }
        public Process Process { get; private set; }
        public bool Started { get; private set; }
        public bool TagDiagnostics;
        private volatile bool outputDone, errorDone;
        public volatile bool OutputEOF, ErrorEOF;
        public volatile string OutputFault="None", ErrorFault="None";
        private readonly object finishLock=new object();
        private IDisposable heldReceipt;
        // A reader can still own its pipe after the bounded wait. Keep the
        // receipt exclusive until both readers leave, without blocking the UI.
        public void ReleaseAfterReaders(IDisposable receipt) {
            lock(finishLock) {
                if(outputDone && errorDone) receipt.Dispose();
                else heldReceipt=receipt;
            }
        }
        void Finished(bool err) {
            lock(finishLock) {
                if (err) errorDone=true; else outputDone=true;
                if(outputDone && errorDone && heldReceipt!=null) {
                    try { heldReceipt.Dispose(); } catch { StreamFailure=true; }
                    heldReceipt=null;
                }
            }
        }
        public bool JoinStreams(int timeout) {
            var timer = Stopwatch.StartNew();
            while (!(outputDone && errorDone)) {
                if (timer.ElapsedMilliseconds >= timeout) return false;
                System.Threading.Thread.Sleep(10);
            }
            return true;
        }
        public int Limit;
        public volatile bool Overflow;
        private int length;
        private bool Accept(string line) {
            if (Limit == 0) return true;
            if (System.Threading.Interlocked.Add(ref length, line.Length+1) <= Limit) return true;
            Overflow = true;
            return false;
        }
        public bool CaptureSplitStreams { get; set; }

        public LoggedProcess() {
            CaptureSplitStreams = true;
            Lines = new ConcurrentQueue<string>();
            OutputLines = new ConcurrentQueue<string>();
            ErrorLines = new ConcurrentQueue<string>();
        }

        // A normal Process.Start may spawn an unowned grandchild before assignment.
        // Only recoverable jobs use this path. Bind the suspended process first.
        [StructLayout(LayoutKind.Sequential)]
        struct Startup {
            public int size;
            public IntPtr reserved, desktop, title;
            public int x,y,w,h,cols,rows,fill,flags;
            public short show,padding;
            public IntPtr data,input,output,error,attributes;
        }
        [StructLayout(LayoutKind.Sequential)]
        struct Created { public IntPtr process, thread; public int pid, tid; }
        [DllImport("kernel32.dll",SetLastError=true)]
        static extern bool InitializeProcThreadAttributeList(IntPtr list,int count,int flags,ref IntPtr size);
        [DllImport("kernel32.dll",SetLastError=true)]
        static extern bool UpdateProcThreadAttribute(IntPtr list,int flags,IntPtr key,IntPtr value,IntPtr size,IntPtr previous,IntPtr result);
        [DllImport("kernel32.dll")]
        static extern void DeleteProcThreadAttributeList(IntPtr list);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool CreateProcessW(string file, StringBuilder command, IntPtr ps, IntPtr ts,
            bool inherit, int flags, string environment, string cwd, ref Startup startup, out Created handles);
        [DllImport("kernel32.dll")] static extern uint ResumeThread(IntPtr thread);
        [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr p, uint code);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
        public volatile bool StreamFailure;
        public volatile bool UnfinishedLine;
        public bool OutputDone { get { return outputDone; } }
        public bool ErrorDone { get { return errorDone; } }
        void Pump(AnonymousPipeServerStream pipe, bool err) {
            var thread = new System.Threading.Thread(delegate() {
                try {
                    var encoding=(Encoding)Console.OutputEncoding.Clone();
                    encoding.DecoderFallback=DecoderFallback.ExceptionFallback;
                    using (pipe) {
                        var decoder=encoding.GetDecoder();
                        var bytes=new byte[4096];
                        var buffer=new char[encoding.GetMaxCharCount(bytes.Length)];
                        var line = new StringBuilder();
                        int n;
                        while (true) {
                            int count=pipe.Read(bytes,0,bytes.Length);
                            // Framework StreamReader may silently drop a partial
                            // multibyte sequence at EOF. Flush explicitly.
                            n=decoder.GetChars(bytes,0,count,buffer,0,count==0);
                            if(count==0 && n==0) break;
                            for (int i=0;i<n;i++) {
                                if (buffer[i]=='\n') { Emit(line.ToString().TrimEnd('\r'),err); line.Length=0; }
                                else if (Limit==0 || line.Length<Limit) line.Append(buffer[i]);
                                else Overflow=true;
                            }
                        }
                        if(err) ErrorEOF=true; else OutputEOF=true;
                        if (line.Length>0) { UnfinishedLine=true; Emit(line.ToString(),err); }
                    }
                } catch(Exception ex) {
                    StreamFailure=true;
                    string kind=ex is DecoderFallbackException ? "Encoding" : ex is IOException ? "IO" : "Reader";
                    if(err) ErrorFault=kind; else OutputFault=kind;
                } finally { Finished(err); }
            });
            thread.IsBackground=true;
            thread.Start();
        }
        void Emit(string line,bool err) {
            if (!Accept(line)) return;
            Lines.Enqueue(TagDiagnostics ? (err ? "E" : "O")+line : line);
            if (CaptureSplitStreams) (err ? ErrorLines : OutputLines).Enqueue(line);
        }
        public void StartInJob(ProcessStartInfo info, IntPtr job) {
            var env = new StringBuilder();
            var keys = new List<string>();
            foreach (string key in info.EnvironmentVariables.Keys) keys.Add(key);
            keys.Sort(StringComparer.OrdinalIgnoreCase);
            foreach (string key in keys) env.Append(key).Append('=').Append(info.EnvironmentVariables[key]).Append('\0');
            env.Append('\0');
            var output = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
            var error = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
            var si = new Startup { size=Marshal.SizeOf(typeof(Startup)), flags=256,
                output=output.ClientSafePipeHandle.DangerousGetHandle(), error=error.ClientSafePipeHandle.DangerousGetHandle() };
            Created h = new Created();
            IntPtr bytes=IntPtr.Zero, handles=IntPtr.Zero;
            bool initialized=false;
            try {
                // STARTUPINFOEX: never import another launch's pipe writers.
                InitializeProcThreadAttributeList(IntPtr.Zero,1,0,ref bytes);
                if(bytes==IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
                si.attributes=Marshal.AllocHGlobal(bytes);
                initialized=InitializeProcThreadAttributeList(si.attributes,1,0,ref bytes);
                if(!initialized) throw new System.ComponentModel.Win32Exception();
                handles=Marshal.AllocHGlobal(2*IntPtr.Size);
                Marshal.WriteIntPtr(handles,si.output);
                Marshal.WriteIntPtr(handles,IntPtr.Size,si.error);
                if(!UpdateProcThreadAttribute(si.attributes,0,new IntPtr(0x20002),handles,
                    new IntPtr(2*IntPtr.Size),IntPtr.Zero,IntPtr.Zero))
                    throw new System.ComponentModel.Win32Exception();
                if (!CreateProcessW(info.FileName,new StringBuilder("\""+info.FileName+"\" "+info.Arguments),
                    IntPtr.Zero,IntPtr.Zero,true,0x08080404,env.ToString(),null,ref si,out h))
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                output.DisposeLocalCopyOfClientHandle();
                error.DisposeLocalCopyOfClientHandle();
                Process=Process.GetProcessById(h.pid);
                var owned=Process.Handle;
                if (!AssignProcessToJobObject(job,h.process)) throw new InvalidOperationException("無法建立程序所有權。");
                Pump(output,false); Pump(error,true);
                if (ResumeThread(h.thread)==0xffffffff) throw new InvalidOperationException("無法啟動受控程序。");
                Started=true;
            } catch {
                if (h.process!=IntPtr.Zero) TerminateProcess(h.process,1);
                output.Dispose(); error.Dispose();
                throw;
            } finally {
                if(initialized) DeleteProcThreadAttributeList(si.attributes);
                if(si.attributes!=IntPtr.Zero) Marshal.FreeHGlobal(si.attributes);
                if(handles!=IntPtr.Zero) Marshal.FreeHGlobal(handles);
                if (h.thread!=IntPtr.Zero) CloseHandle(h.thread);
                if (h.process!=IntPtr.Zero) CloseHandle(h.process);
            }
        }
        [DllImport("kernel32.dll")]
        static extern bool AssignProcessToJobObject(IntPtr job,IntPtr process);
        public void Start(ProcessStartInfo startInfo) {
            Process = new Process();
            Process.StartInfo = startInfo;
            Process.OutputDataReceived += delegate(object sender, DataReceivedEventArgs e) {
                if (e.Data == null) { outputDone=true; return; }
                if (e.Data != null && Accept(e.Data)) { Lines.Enqueue(TagDiagnostics ? "O"+e.Data : e.Data); if (CaptureSplitStreams) OutputLines.Enqueue(e.Data); }
            };
            Process.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e) {
                if (e.Data == null) { errorDone=true; return; }
                if (e.Data != null && Accept(e.Data)) { Lines.Enqueue(TagDiagnostics ? "E"+e.Data : e.Data); if (CaptureSplitStreams) ErrorLines.Enqueue(e.Data); }
            };
            Started = Process.Start();
            Process.BeginOutputReadLine();
            Process.BeginErrorReadLine();
        }
    }
}
'@
}
if (-not ('YtAudioDownloader.DownloadProcessController' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace YtAudioDownloader {
    public static class DownloadProcessController {
        [DllImport("iphlpapi.dll")]
        static extern uint GetExtendedTcpTable([Out] byte[] table, ref int size,
            bool sort, int family, int tableClass, uint reserved);

        // AF_INET, TCP_TABLE_OWNER_PID_LISTENER. Only a unique loopback bind
        // is eligible. A wildcard, ambiguity or unavailable table fails closed.
        public static int LoopbackOwner(int port) {
            int size = 4096;
            for (int attempt = 0; attempt < 3; attempt++) {
                byte[] table = new byte[size];
                uint error = GetExtendedTcpTable(table, ref size, false, 2, 3, 0);
                if (error == 122) continue; // ERROR_INSUFFICIENT_BUFFER
                if (error != 0 || size < 4) return -1;
                int count = BitConverter.ToInt32(table, 0), owner = 0;
                // MIB_TCPROW_OWNER_PID contains six DWORDs; port is network order.
                if (count < 0 || count > (size - 4) / 24) return -1;
                for (int i = 0; i < count; i++) {
                    int row = 4 + 24 * i;
                    if (table[row + 8] * 256 + table[row + 9] != port) continue;
                    uint addr = BitConverter.ToUInt32(table, row + 4);
                    if (addr == 0) return -1;
                    if (addr != 0x0100007f) continue;
                    if (owner != 0) return -1;
                    owner = BitConverter.ToInt32(table, row + 20);
                    if (owner <= 0) return -1;
                }
                return owner;
            }
            return -1;
        }

        const uint TH32CS_SNAPPROCESS = 0x00000002;
        const uint PROCESS_TERMINATE = 0x0001;
        const uint PROCESS_SUSPEND_RESUME = 0x0800;
        const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x00002000;
        const int JobObjectExtendedLimitInformation = 9;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct PROCESSENTRY32 {
            public uint dwSize;
            public uint cntUsage;
            public uint th32ProcessID;
            public IntPtr th32DefaultHeapID;
            public uint th32ModuleID;
            public uint cntThreads;
            public uint th32ParentProcessID;
            public int pcPriClassBase;
            public uint dwFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string szExeFile;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct JOBOBJECT_BASIC_LIMIT_INFORMATION {
            public long PerProcessUserTimeLimit;
            public long PerJobUserTimeLimit;
            public uint LimitFlags;
            public UIntPtr MinimumWorkingSetSize;
            public UIntPtr MaximumWorkingSetSize;
            public uint ActiveProcessLimit;
            public UIntPtr Affinity;
            public uint PriorityClass;
            public uint SchedulingClass;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct IO_COUNTERS {
            public ulong ReadOperationCount;
            public ulong WriteOperationCount;
            public ulong OtherOperationCount;
            public ulong ReadTransferCount;
            public ulong WriteTransferCount;
            public ulong OtherTransferCount;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION {
            public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
            public IO_COUNTERS IoInfo;
            public UIntPtr ProcessMemoryLimit;
            public UIntPtr JobMemoryLimit;
            public UIntPtr PeakProcessMemoryUsed;
            public UIntPtr PeakJobMemoryUsed;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint processId);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool Process32First(IntPtr snapshot, ref PROCESSENTRY32 entry);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool Process32Next(IntPtr snapshot, ref PROCESSENTRY32 entry);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern IntPtr OpenProcess(uint access, bool inheritHandle, uint processId);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool TerminateProcess(IntPtr process, uint exitCode);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool CloseHandle(IntPtr handle);
        [DllImport("ntdll.dll")]
        static extern int NtSuspendProcess(IntPtr process);
        [DllImport("ntdll.dll")]
        static extern int NtResumeProcess(IntPtr process);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern IntPtr CreateJobObject(IntPtr attributes, string name);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool SetInformationJobObject(IntPtr job, int infoClass, IntPtr info, uint length);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool TerminateJobObject(IntPtr job, uint exitCode);

        static List<int> Descendants(int rootPid) {
            var parents = new Dictionary<int, List<int>>();
            IntPtr snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
            if (snapshot == new IntPtr(-1))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Unable to enumerate process tree");
            try {
                var entry = new PROCESSENTRY32 { dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32)) };
                if (Process32First(snapshot, ref entry)) {
                    do {
                        int parent = unchecked((int)entry.th32ParentProcessID);
                        int child = unchecked((int)entry.th32ProcessID);
                        if (!parents.ContainsKey(parent)) parents[parent] = new List<int>();
                        parents[parent].Add(child);
                        entry.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32));
                    } while (Process32Next(snapshot, ref entry));
                }
            } finally { CloseHandle(snapshot); }
            var result = new List<int>();
            var queue = new Queue<int>();
            var seen = new HashSet<int>();
            queue.Enqueue(rootPid);
            seen.Add(rootPid);
            while (queue.Count > 0) {
                int parent = queue.Dequeue();
                List<int> children;
                if (!parents.TryGetValue(parent, out children)) continue;
                foreach (int child in children) {
                    if (!seen.Add(child)) continue;
                    result.Add(child);
                    queue.Enqueue(child);
                }
            }
            return result;
        }

        static bool SuspendOne(int pid) {
            IntPtr process = OpenProcess(PROCESS_SUSPEND_RESUME, false, unchecked((uint)pid));
            if (process == IntPtr.Zero) return false;
            try { return NtSuspendProcess(process) == 0; }
            finally { CloseHandle(process); }
        }

        static bool ResumeOne(int pid) {
            IntPtr process = OpenProcess(PROCESS_SUSPEND_RESUME, false, unchecked((uint)pid));
            if (process == IntPtr.Zero) return false;
            try { return NtResumeProcess(process) == 0; }
            finally { CloseHandle(process); }
        }

        public static int[] SuspendTree(int rootPid) {
            var suspended = new List<int>();
            if (!SuspendOne(rootPid))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Unable to suspend yt-dlp");
            suspended.Add(rootPid);
            try {
                foreach (int pid in Descendants(rootPid))
                    if (SuspendOne(pid)) suspended.Add(pid);
                return suspended.ToArray();
            } catch {
                ResumeProcesses(suspended.ToArray());
                throw;
            }
        }

        public static void ResumeProcesses(int[] processIds) {
            if (processIds == null) return;
            for (int index = processIds.Length - 1; index >= 1; index--)
                ResumeOne(processIds[index]);
            if (processIds.Length > 0 && !ResumeOne(processIds[0]))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Unable to resume yt-dlp");
        }

        public static IntPtr CreateKillOnCloseJob() {
            IntPtr job = CreateJobObject(IntPtr.Zero, null);
            if (job == IntPtr.Zero)
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Unable to create download Job Object");
            var limits = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
            limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            int size = Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));
            IntPtr buffer = Marshal.AllocHGlobal(size);
            try {
                Marshal.StructureToPtr(limits, buffer, false);
                if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, buffer, (uint)size))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Unable to configure download Job Object");
                return job;
            } catch {
                CloseHandle(job);
                throw;
            } finally { Marshal.FreeHGlobal(buffer); }
        }

        public static void AssignToJob(IntPtr job, IntPtr processHandle) {
            if (!AssignProcessToJobObject(job, processHandle))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Unable to assign yt-dlp to download Job Object");
        }

        public static void TerminateJob(IntPtr job) {
            if (job == IntPtr.Zero || !TerminateJobObject(job, 1))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Unable to terminate download Job Object");
        }

        [DllImport("kernel32.dll")]
        static extern bool QueryInformationJobObject(IntPtr job, int c, [Out] byte[] data, int size, IntPtr returned);
        public static bool DrainJob(IntPtr job) {
            if (job == IntPtr.Zero) return false;
            var data = new byte[48];
            for (int i=0;i<100;i++) {
                if (!QueryInformationJobObject(job, 1, data, data.Length, IntPtr.Zero)) return false;
                if (BitConverter.ToUInt32(data,40)==0) return true;
                if (i==0) TerminateJobObject(job,1);
                System.Threading.Thread.Sleep(50);
            }
            return false;
        }
        public static void TerminateJobAndTree(IntPtr job, int rootPid) {
            // Capture descendants first in case one was created in the very
            // small interval between Process.Start and assignment to the job.
            var descendants = Descendants(rootPid);
            TerminateJob(job);
            descendants.Reverse();
            foreach (int pid in descendants) {
                IntPtr process = OpenProcess(PROCESS_TERMINATE, false, unchecked((uint)pid));
                if (process == IntPtr.Zero) continue;
                try { TerminateProcess(process, 1); }
                finally { CloseHandle(process); }
            }
        }

        public static void TerminateTree(int rootPid) {
            var processes = Descendants(rootPid);
            processes.Reverse();
            processes.Add(rootPid);
            foreach (int pid in processes) {
                IntPtr process = OpenProcess(PROCESS_TERMINATE, false, unchecked((uint)pid));
                if (process == IntPtr.Zero) continue;
                try { TerminateProcess(process, 1); }
                finally { CloseHandle(process); }
            }
        }

        public static void CloseJob(IntPtr job) {
            if (job != IntPtr.Zero) CloseHandle(job);
        }
    }
}
'@
}
if (-not $Script:HeadlessMode) { [System.Windows.Forms.Application]::EnableVisualStyles() }

$ErrorActionPreference = 'Stop'
$AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$ToolsRoot = Join-Path $AppRoot 'tools'
$OutputRoot = Join-Path $AppRoot 'downloads'
$YtDlp = Join-Path $ToolsRoot 'yt-dlp.exe'
. (Join-Path $AppRoot 'YtDlpVersionManager.ps1')
$Ffmpeg = Join-Path $ToolsRoot 'ffmpeg.exe'
$Ffprobe = Join-Path $ToolsRoot 'ffprobe.exe'
$Deno = Join-Path $ToolsRoot 'deno.exe'
$PoTokenRoot = Join-Path $ToolsRoot 'po-token-provider'
$PoTokenProviderRoot = Join-Path $PoTokenRoot 'bgutil-ytdlp-pot-provider'
$PoTokenPluginRoot = Join-Path $ToolsRoot 'yt-dlp-plugins'
$PoTokenPluginZip = Join-Path $PoTokenPluginRoot 'bgutil-ytdlp-pot-provider.zip'
$MetadataPluginRoot = Join-Path $AppRoot 'plugins'
$SourceMetadataPlugin = Join-Path $MetadataPluginRoot 'source-metadata\yt_dlp_plugins\postprocessor\source_metadata.py'
$CookieBridgeExe = Join-Path $ToolsRoot 'cookie-bridge\dist\cookie-bridge.exe'
$CookieBridgeCookieFile = Join-Path $AppRoot 'data\auth\youtube.cookies.txt'
$CookieBridgeValidationUrl = 'https://www.youtube.com/watch?v=wWs-sl0zXqw'
$PlaylistTrackerScript = Join-Path $AppRoot 'PlaylistTracker.ps1'
if (-not (Test-Path -LiteralPath $PlaylistTrackerScript -PathType Leaf)) { throw "找不到播放清單追蹤模組：$PlaylistTrackerScript" }
. (Join-Path $AppRoot 'LogPrivacy.ps1')
. $PlaylistTrackerScript
Initialize-PlaylistTrackerStorage $AppRoot
$Script:ActiveProcess = $null
$Script:DownloadJobHandle = [IntPtr]::Zero
$Script:SuspendedDownloadPids = @()
$Script:DownloadState = 'Idle'
$Script:DownloadCancelled = $false
$Script:DownloadContext = $null
$Script:DownloadTimerBusy = $false
$Script:LastPoTokenSetupLines = @()
$Script:PoTokenProviderProcess = $null
$Script:TrackedPlaylistQueue = [System.Collections.Generic.Queue[object]]::new()
$Script:TrackerBatchActive = $false
$Script:HeadlessLastResult = $null
$Script:GuiLogChannel = 'Download'

function Invoke-UiEvents {
    if (-not $Script:HeadlessMode) { [System.Windows.Forms.Application]::DoEvents() }
}

function Set-DownloadPhase([string]$Label, [switch]$NewItem) {
    if (!$Script:GuiDownloadWorker -or (!$NewItem -and $Script:LastDownloadPhase -eq $Label)) { return }
    $Script:LastDownloadPhase = $Label
    $Script:GuiDownloadWorker.Events.Enqueue(@{ Kind='Phase'; Label=$Label })
}

function Write-Log([string]$Message, [switch]$ProcessOutput) {
    if ($ProcessOutput) {
        $Message = Get-DownloadLogMessage $Message
        if (!$Message) { return }
    }
    $Message = Protect-DownloaderLog $Message
    if ($Script:GuiDownloadWorker) {
        $Script:GuiDownloadWorker.Events.Enqueue(@{ Kind='Log'; Text="[$(Get-Date -Format 'HH:mm:ss')] $Message" })
        return
    }
    if ($Script:HeadlessMode) {
        [Console]::Out.WriteLine("[$(Get-Date -Format 'HH:mm:ss')] $Message")
        return
    }
    $targetLog = if ($Script:GuiLogChannel -eq 'Tracker' -and $trackerLog) { $trackerLog } else { $log }
    $targetLog.AppendText("[$(Get-Date -Format 'HH:mm:ss')] $Message`r`n")
    $targetLog.SelectionStart = $targetLog.TextLength
    $targetLog.ScrollToCaret()
}

function Assert-DownloadNotCancelled {
    if ($Script:GuiDownloadWorker -and $Script:GuiDownloadWorker.Stop.IsSet) {
        throw [OperationCanceledException]::new('已取消下載準備。')
    }
}

function Write-DownloadTiming([string]$Phase, [Diagnostics.Stopwatch]$Clock) {
    if ($Clock) { Write-Log "[Timing] $Phase ms=$($Clock.ElapsedMilliseconds)" }
}

function Publish-DownloadWorkerStatus([string]$State, $Statistics, [string]$Result = '') {
    if (-not $Script:GuiDownloadWorker) { return }
    if ($Statistics) {
        $prefix=if ($resumeJob.Attempt -and $State -ne 'Idle') { $resumeJob.Prefix }
        $Statistics = @{
            ExpectedTotal=$Statistics.ExpectedTotal
            RangeProgress=$(if ($prefix -and !$resumeJob.Started) { "已保留 $($prefix.Success.Count) 項成功結果" } else { $Statistics.RangeProgress })
            IsVideoBatch=[bool]$Statistics.IsVideoBatch
            Items=@{Count=$Statistics.Items.Count}
            Success=@{Count=$Statistics.Success.Count+$prefix.Success.Count}
            Skipped=@{Count=$Statistics.Skipped.Count+$prefix.Skipped.Count}
            Failed=@{Count=$Statistics.Failed.Count+$prefix.Failed.Count}
            Unknown=@{Count=$Statistics.Unknown.Count+$(if ($prefix -and $resumeJob.Isolated) {$resumeJob.Isolated} else {0})}
            Cancelled=@{Count=$Statistics.Cancelled.Count}
            WarningSeen=$Statistics.WarningSeen
            StopCategory=$Statistics.JobFailureCategory
            RecoveryValidated=[bool]$resumeJob.Validated
            PartialCompleted=[bool]$resumeJob.PartialCompleted
            RecoveryStarted=[bool]$resumeJob.Started
            RecoveryAttempted=[bool]$resumeJob.Attempt
        }
    }
    $Script:GuiDownloadWorker.Events.Enqueue(@{ Kind='Status'; State=$State; Statistics=$Statistics; Result=$Result })
}

function Enter-CookieBridgeDownloadLease {
    if ($env:LOCALAPPDATA -notmatch '^[a-zA-Z]:[\\/]') { throw '無法確認 Cookie Bridge 使用鎖位置。' }
    $directory = Join-Path $env:LOCALAPPDATA 'YouTube Audio Downloader'
    [void][IO.Directory]::CreateDirectory($directory)
    try {
        $path = Join-Path $directory 'cookie-bridge-download.lock'
        $handle = [IO.FileStream]::new($path,'OpenOrCreate','ReadWrite','Read',4096,'DeleteOnClose')
        try {
            if ([IO.Directory]::GetFileSystemEntries($directory,"cookie-bridge-download.lock.pending").Length) { throw '先前 Bridge 子程序結束狀態不明，請先確認程序與鎖定狀態。' }
            $owner = [guid]::NewGuid()
            $handle.Write($owner.ToByteArray(),0,16)
            $handle.Flush()
            $handle | Add-Member NoteProperty BridgeOwner $owner.ToString('N')
            return $handle
        } catch { $handle.Dispose(); throw }
    } catch [IO.IOException] {
        throw 'Cookie Bridge 正在使用或切換，請在其他作業完成後重試。'
    }
}

# ProcessStartInfo.ArgumentList only exists in PowerShell 7/.NET Core.  This
# quotes an argument according to the Windows command-line parsing rules so the
# tool also runs on the Windows-built-in PowerShell 5.1.
function ConvertTo-ProcessArgument([string]$Value) {
    if ($Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $escaped = [regex]::Replace($Value, '(\\*)"', '$1$1\\"')
    $escaped = [regex]::Replace($escaped, '(\\*)$', '$1$1')
    return '"' + $escaped + '"'
}

function Invoke-CapturedProcess([string]$FileName, [string[]]$Arguments, [string]$WorkingDirectory = $AppRoot, [string]$YtDlpUsePath) {
    Assert-DownloadNotCancelled
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FileName; $psi.WorkingDirectory = $WorkingDirectory
    $managedBridge = $FileName -ieq $CookieBridgeExe -and $Arguments[0] -in 'export','validate'
    if ($managedBridge) {
        if (!$bridgeLease.CanWrite -or !$bridgeLease.BridgeOwner) { throw 'Cookie Bridge 缺少使用鎖。' }
        $psi.EnvironmentVariables['YAD_BRIDGE_OWNER'] = $bridgeLease.BridgeOwner
        if ($bridgeLease.Credential) { $psi.EnvironmentVariables['YAD_BRIDGE_FILE'] = $bridgeLease.Credential.CredentialTag }
    }
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $commandArgs = $Arguments.Clone()
    if ($managedBridge -and $bridgeLease.Credential) { $commandArgs[0] += '-session' }
    $psi.Arguments = (($commandArgs | ForEach-Object { ConvertTo-ProcessArgument $_ }) -join ' ')
    $process = [YtAudioDownloader.LoggedProcess]::new()
    # Bridge callers own the outer use pin. Retain an independent abandoned-use
    # marker if a captured child cannot be accounted for.
    $pinnedBridge = $bridgeLease -and ($managedBridge -or $FileName -ieq $YtDlp)
    $lease = if ($YtDlpUsePath -and !$pinnedBridge) { Enter-YtDlpUse $YtDlpUsePath }
    $finished = $false
    $exportSignal = $null
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    try {
        if ($managedBridge -and $Arguments[0] -eq 'export' -and ($Script:GuiDownloadWorker -or $bridgeLease.Credential)) {
            $id = [guid]::NewGuid().ToString('N')
            $exportSignal = [Threading.EventWaitHandle]::new($false,'ManualReset',"Local\YAD.Export.$id")
            $psi.EnvironmentVariables['YAD_EXPORT_CONTROL'] = $id
            if ($Script:GuiDownloadWorker.ExportControl) { $Script:GuiDownloadWorker.ExportControl.Signal = $exportSignal }
            Assert-DownloadNotCancelled
        }
        $process.Start($psi)
        while (-not $process.Process.HasExited) {
            if ($pinnedBridge -and $deadline.Elapsed.TotalSeconds -gt 150) {
                if (!$managedBridge) {
                    [YtAudioDownloader.DownloadProcessController]::TerminateTree($process.Process.Id)
                    $finished = $process.Process.WaitForExit(5000)
                }
                throw 'Bridge 工作逾時。'
            }
            if ($exportSignal -and $Script:GuiDownloadWorker.Stop.IsSet) { [void]$exportSignal.Set() }
            # Bridge export/validation owns its own deadlines and validation child/lease.
            if ($Script:GuiDownloadWorker -and $Script:GuiDownloadWorker.Stop.IsSet -and $FileName -ine $CookieBridgeExe) {
                [YtAudioDownloader.DownloadProcessController]::TerminateTree($process.Process.Id)
            }
            Invoke-UiEvents
            Start-Sleep -Milliseconds 80
        }
        $process.Process.WaitForExit()
        $finished = $true
        $stdout = [System.Collections.Generic.List[string]]::new(); $stderr = [System.Collections.Generic.List[string]]::new(); $line = $null
        while ($process.OutputLines.TryDequeue([ref]$line)) { $stdout.Add($line) }
        $line = $null; while ($process.ErrorLines.TryDequeue([ref]$line)) { $stderr.Add($line) }
        Assert-DownloadNotCancelled
        return [pscustomobject]@{ ExitCode = $process.Process.ExitCode; CommandLine = $psi.Arguments; Stdout = @($stdout); Stderr = @($stderr) }
    } finally {
        if ($exportSignal) {
            if ($Script:GuiDownloadWorker.ExportControl) { $Script:GuiDownloadWorker.ExportControl.Signal = $null }
            $exportSignal.Dispose()
        }
        if ($pinnedBridge -and $process.Started -and (!$finished -or
            ($managedBridge -and $Arguments[0] -eq 'validate' -and $process.Process.ExitCode -notin 0,3,4 -and
                !($process.Process.ExitCode -eq 6 -and $stdout -ccontains 'yt-dlp process exit confirmed')))) {
            if ($bridgeLease.Credential) { $bridgeLease.Credential.MediaActive=$true }
            else { [IO.File]::WriteAllText($bridgeLease.Name+'.pending','child exit unknown') }
            if ($YtDlpUsePath) { [void](New-YtDlpUseMarker (Get-YtDlpManagementRoot $YtDlpUsePath)) }
            throw 'Bridge 子程序結束狀態不明，已保留保護標記。'
        }
        if ($lease) {
            Exit-YtDlpUse $lease -Uncertain:($process.Started -and !$finished)
        }
    }
}

function Protect-PoTokenLogLine([string]$Line) {
    if ($null -eq $Line) { return '' }
    # Continuation lines may contain unlabelled tokens.
    if ($Line -match '\b(error|failed|fatal)\b') { return '服務回報錯誤，請檢查本機相依元件及連線。' }
    if ($Line -match '\bwarn(ing)?\b') { return '服務回報警告，請核對後續健康檢查。' }
    return ''
}

function Test-PoTokenProviderPing([string]$BaseUrl = 'http://127.0.0.1:4416') {
    $local = $BaseUrl -ceq 'http://127.0.0.1:4416'
    if ($local) {
        $owner = [YtAudioDownloader.DownloadProcessController]::LoopbackOwner(4416)
        if ($owner -eq 0) { return $false }
        $child = $Script:PoTokenProviderProcess.Process
        if (!$child -or $child.HasExited -or $child.Id -ne $owner) {
            throw '下載服務連接埠已有其他程序使用或無法確認所有權，已停止。'
        }
    }
    try {
        $response = Invoke-WebRequest -UseBasicParsing -Method Get -Uri ($BaseUrl.TrimEnd('/') + '/ping') -TimeoutSec 3 -MaximumRedirection 0 -ErrorAction Stop
        if ($response.StatusCode -lt 200 -or $response.StatusCode -ge 300) { return $false }
    } catch { return $false }
    if ($local -and ($child.HasExited -or [YtAudioDownloader.DownloadProcessController]::LoopbackOwner(4416) -ne $owner)) {
        throw '下載服務程序已變更，已停止。'
    }
    return $true
}

function Drain-PoTokenProviderOutput {
    if (-not $Script:PoTokenProviderProcess) { return }
    $line = $null
    while ($Script:PoTokenProviderProcess.Lines.TryDequeue([ref]$line)) {
        $notice = Protect-PoTokenLogLine $line
        if ($notice -and $notice -ne $Script:LastProviderNotice) {
            $Script:LastProviderNotice = $notice
            Write-Log "[PO Token] $notice"
        }
    }
    # LoggedProcess also keeps per-stream queues. Drain these duplicates so a
    # long playlist does not retain provider output for the entire session.
    foreach ($stream in @('OutputLines', 'ErrorLines')) {
        $line = $null
        while ($Script:PoTokenProviderProcess.$stream.TryDequeue([ref]$line)) { }
    }
}

function Stop-PoTokenProvider {
    if (-not $Script:PoTokenProviderProcess) { return }
    try {
        Drain-PoTokenProviderOutput
        if (-not $Script:PoTokenProviderProcess.Process.HasExited) {
            if ($Script:GuiDownloadWorker) {
                [YtAudioDownloader.DownloadProcessController]::TerminateTree($Script:PoTokenProviderProcess.Process.Id)
            } else { $Script:PoTokenProviderProcess.Process.Kill() }
        }
        if ($resumeJob) {
            if (!$Script:PoTokenProviderProcess.Process.WaitForExit(5000)) { throw '無法確認下載服務已停止。' }
        } elseif ($Script:GuiDownloadWorker) { $Script:PoTokenProviderProcess.Process.WaitForExit() }
        Drain-PoTokenProviderOutput
        Write-Log '[PO Token] Provider stopped'
    } catch {
        if ($resumeJob) { $resumeJob.ProviderStopFailed=$true }
        Write-Log "[PO Token] Provider stop warning: $($_.Exception.Message)"
    } finally { $Script:PoTokenProviderProcess = $null }
}

function Ensure-PoTokenProviderRetryPatch([string]$PluginZip) {
    # Each generation is private until its receipt is published. Do not replace
    # a tree that another yt-dlp process may still be importing.
    [void][IO.Directory]::CreateDirectory($PoTokenRoot)
    $receipt = Join-Path $PoTokenRoot 'plugin-cache-v2.txt'
    foreach ($path in $PoTokenRoot,$PluginZip) {
        if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Provider 外掛快取或來源不可使用連結。'
        }
    }
    # Keep the managed ZIP stable through lookup, extraction and publication.
    $archiveLock = [IO.File]::OpenRead($PluginZip)
    try {
        # The GUI worker may not have the Utility module's Get-FileHash command.
        # Keep the receipt format identical for existing installations.
        $hashStream = {
            param([IO.Stream]$Stream)
            $sha = [Security.Cryptography.SHA256]::Create()
            try { [BitConverter]::ToString($sha.ComputeHash($Stream)).Replace('-','') }
            finally { $sha.Dispose() }
        }
        $zipHash = & $hashStream $archiveLock
        $treeHash = {
            param($Root)
            $pending = [Collections.Generic.Stack[string]]::new()
            $pending.Push($Root)
            $rows = [Collections.Generic.List[string]]::new()
            while ($pending.Count) {
                $dir = $pending.Pop()
                if ([IO.File]::GetAttributes($dir) -band [IO.FileAttributes]::ReparsePoint) { throw 'Invalid plugin directory' }
                foreach ($item in Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop) {
                    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Invalid plugin link' }
                    if ($item.PSIsContainer) {
                        $rows.Add($item.FullName.Substring($Root.Length) + ':dir')
                        $pending.Push($item.FullName)
                        continue
                    }
                    $inputFile = [IO.File]::OpenRead($item.FullName)
                    try { $rows.Add($item.FullName.Substring($Root.Length) + ':' + (& $hashStream $inputFile)) }
                    finally { $inputFile.Dispose() }
                }
            }
            $rows.Sort([StringComparer]::Ordinal)
            $digest = [Security.Cryptography.SHA256]::Create()
            try { [BitConverter]::ToString($digest.ComputeHash([Text.Encoding]::UTF8.GetBytes(($rows -join "|")))).Replace('-','') }
            finally { $digest.Dispose() }
        }
        if ([IO.File]::Exists($receipt)) {
            if ([IO.File]::GetAttributes($receipt) -band [IO.FileAttributes]::ReparsePoint) { throw 'Provider 外掛快取紀錄不可使用連結。' }
            try {
                $record = [IO.File]::ReadAllText($receipt)
                if ($record -cmatch '^([a-f0-9]{32}) ([A-F0-9]{64}) ([A-F0-9]{64})\z' -and $Matches[2] -ceq $zipHash) {
                    $generation = Join-Path $PoTokenRoot $Matches[1]
                    $expected = $Matches[3]
                    if ((& $treeHash $generation) -ceq $expected) {
                        return (Join-Path $generation 'plugin-runtime')
                    }
                }
            } catch { # Unreadable/incomplete cache: rebuild from the managed ZIP.
            }
        }
        # Reject broken downloads before allocating a generation directory.
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($PluginZip)
        try {
            if (@($archive.Entries | Where-Object { $_.FullName.Replace('\','/') -ceq 'yt_dlp_plugins/extractor/getpot_bgutil_http.py' }).Count -ne 1) {
                throw 'Provider 外掛封裝缺少 HTTP 模組。'
            }
        } finally { $archive.Dispose() }
        $id = [Guid]::NewGuid().ToString('N')
        $generation = Join-Path $PoTokenRoot $id
        $runtimeRoot = Join-Path $generation 'plugin-runtime'
        # yt-dlp treats --plugin-dirs as a collection of plugin bundles.
        $bundle = Join-Path $runtimeRoot 'bgutil'
        New-Item -ItemType Directory -Force -Path $bundle | Out-Null
        # Use the same framework ZIP implementation as the check above. A PS7
        # Archive module inherited by Windows PowerShell may require newer overloads.
        [IO.Compression.ZipFile]::ExtractToDirectory($PluginZip, $bundle)
        $sourcePath = Join-Path $bundle 'yt_dlp_plugins\extractor\getpot_bgutil_http.py'
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
            throw '解壓後找不到 bgutil HTTP provider plugin。'
        }
        $source = Get-Content -LiteralPath $sourcePath -Raw
        if (-not $source.Contains('def _request_webpage_with_retry(')) {
            $anchor = '    def is_available(self):'
            if (-not $source.Contains($anchor)) { throw 'bgutil HTTP plugin 版本無法套用有限次數 retry patch。' }
            # Both calls in this provider target its configured localhost HTTP
            # server. HTTP responses and parsing errors keep their original
            # handling; only networking TransportError receives one delayed retry.
            $source = $source.Replace('self._request_webpage(', 'self._request_webpage_with_retry(')
            $retryMethod = @'
    def _request_webpage_with_retry(self, request, **kwargs):
        for attempt in range(2):
            try:
                response = self._request_webpage(request=request, **kwargs)
                if attempt:
                    self.logger.warning('[PO Token] Retry successful')
                return response
            except HTTPError:
                raise
            except TransportError as e:
                if attempt:
                    self.logger.warning('[PO Token] Retry failed')
                    raise
                self.logger.warning(f'[PO Token] Temporary provider error: {e!r}')
                self.logger.warning('[PO Token] Retrying in 2 seconds...')
                time.sleep(2)

'@
            $source = $source.Replace($anchor, $retryMethod + $anchor)
            [System.IO.File]::WriteAllText($sourcePath, $source, [System.Text.UTF8Encoding]::new($false))
        }
        $signature = & $treeHash $generation
        $temp = "$receipt.$id"
        [IO.File]::WriteAllText($temp, "$id $zipHash $signature")
        try { [IO.File]::Move($temp, $receipt) }
        catch [IO.IOException] {
            if (![IO.File]::Exists($receipt)) { throw }
            [IO.File]::Replace($temp, $receipt, [NullString]::Value)
        }
        return $runtimeRoot
    } finally { $archiveLock.Dispose() }
}


function Ensure-PoTokenProvider {
    $setupLines = [System.Collections.Generic.List[string]]::new()
    $Script:LastPoTokenSetupLines = @()
    $Script:LastProviderNotice = $null
    $stageClock = if ($Script:GuiDownloadWorker) { [Diagnostics.Stopwatch]::StartNew() }
    try {
        New-Item -ItemType Directory -Force -Path $PoTokenRoot, $PoTokenPluginRoot | Out-Null
        foreach ($dir in $PoTokenRoot,$PoTokenPluginRoot) {
            if ([IO.File]::GetAttributes($dir) -band [IO.FileAttributes]::ReparsePoint) { throw 'Provider 目錄不可使用連結。' }
        }
        $serverRoot = Join-Path $PoTokenProviderRoot 'server'
        if (-not (Test-Path -LiteralPath (Join-Path $serverRoot 'src\main.ts') -PathType Leaf)) {
            $git = Get-Command git -ErrorAction SilentlyContinue
            if (-not $git) { throw '找不到 Git，無法安裝 bgutil-ytdlp-pot-provider。' }
            Write-Log '[PO Token] 正在取得官方 featured bgutil provider…'
            $clone = Invoke-CapturedProcess $git.Source @('clone', '--depth', '1', 'https://github.com/Brainicism/bgutil-ytdlp-pot-provider.git', $PoTokenProviderRoot) $PoTokenRoot
            $setupLines.Add("Provider clone exit code: $($clone.ExitCode)")
            foreach ($line in $clone.Stdout) { $setupLines.Add("[clone stdout] $(Protect-PoTokenLogLine $line)") }
            foreach ($line in $clone.Stderr) { $setupLines.Add("[clone stderr] $(Protect-PoTokenLogLine $line)") }
            if ($clone.ExitCode -ne 0) { throw "bgutil provider clone 失敗（exit code $($clone.ExitCode)）。" }
        }
        if (-not (Test-Path -LiteralPath $PoTokenPluginZip -PathType Leaf)) {
            Write-Log '[PO Token] 正在下載 bgutil yt-dlp plugin…'
            Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/Brainicism/bgutil-ytdlp-pot-provider/releases/latest/download/bgutil-ytdlp-pot-provider.zip' -OutFile $PoTokenPluginZip -TimeoutSec 120
            $setupLines.Add('Plugin ZIP downloaded from the provider latest release.')
        }
        Assert-DownloadNotCancelled
        if ($stageClock) { Write-DownloadTiming 'ProviderAssets' $stageClock; $stageClock.Restart() }
        $runtimePluginRoot = Ensure-PoTokenProviderRetryPatch $PoTokenPluginZip
        if ($stageClock) { Write-DownloadTiming 'ProviderPlugin' $stageClock; $stageClock.Restart() }
        Assert-DownloadNotCancelled
        $nodeModules = Join-Path $serverRoot 'node_modules'
        if (-not (Test-Path -LiteralPath $nodeModules -PathType Container)) {
            Write-Log '[PO Token] 正在準備 bgutil Deno provider 依賴…'
            $denoInstall = Invoke-CapturedProcess $Deno @('install', '--allow-scripts=npm:canvas', '--frozen') $serverRoot
            $setupLines.Add("Deno install exit code: $($denoInstall.ExitCode)")
            foreach ($line in $denoInstall.Stdout) { $setupLines.Add("[deno stdout] $(Protect-PoTokenLogLine $line)") }
            foreach ($line in $denoInstall.Stderr) { $setupLines.Add("[deno stderr] $(Protect-PoTokenLogLine $line)") }
            if ($denoInstall.ExitCode -ne 0) { throw "bgutil Deno provider 安裝失敗（exit code $($denoInstall.ExitCode)）。" }
        }
        if ($stageClock) { Write-DownloadTiming 'ProviderDependencies' $stageClock; $stageClock.Restart() }
        if ($Script:PoTokenProviderProcess -and $Script:PoTokenProviderProcess.Process.HasExited) {
            $Script:PoTokenProviderProcess = $null
        }
        $providerBaseUrl = 'http://127.0.0.1:4416'
        $serverReady = Test-PoTokenProviderPing $providerBaseUrl
        if ($stageClock) { Write-DownloadTiming 'ProviderPreflight' $stageClock; $stageClock.Restart() }
        if ($serverReady -and $resumeJob.Attempt) {
            throw '重新認證後偵測到既有下載服務，無法確認隔離，已停止接續。'
        }
        if (-not $serverReady) {
            Set-DownloadPhase '啟動下載服務'
            Write-Log '[PO Token] 正在啟動 localhost bgutil HTTP provider…'
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $Deno; $psi.WorkingDirectory = $nodeModules; $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
            $providerArgs = @('run', '--no-prompt', '--allow-env', '--allow-net', '--allow-ffi=.', '--allow-read=.', '../src/main.ts')
            $psi.Arguments = (($providerArgs | ForEach-Object { ConvertTo-ProcessArgument $_ }) -join ' ')
            $setupLines.Add("Provider executable: $Deno")
            $setupLines.Add("Provider working directory: $nodeModules")
            $setupLines.Add("Provider arguments: $($psi.Arguments)")
            $providerProcess = [YtAudioDownloader.LoggedProcess]::new(); $providerProcess.Start($psi); $Script:PoTokenProviderProcess = $providerProcess
            if ($stageClock) { Write-DownloadTiming 'ProviderSpawn' $stageClock; $stageClock.Restart() }
            $startupWatch = [System.Diagnostics.Stopwatch]::StartNew()
            $nextUpdate = 10
            $deadline = (Get-Date).AddSeconds(120)
            while ((Get-Date) -lt $deadline -and -not $serverReady -and -not $providerProcess.Process.HasExited) {
                Assert-DownloadNotCancelled
                Start-Sleep -Milliseconds 250; Invoke-UiEvents
                $serverReady = Test-PoTokenProviderPing $providerBaseUrl
                $line = $null
                while ($providerProcess.Lines.TryDequeue([ref]$line)) { $setupLines.Add("[provider] $(Protect-PoTokenLogLine $line)") }
                if ($startupWatch.Elapsed.TotalSeconds -ge $nextUpdate -and -not $serverReady) {
                    Write-Log "[PO Token] Provider 啟動中，已等待 $([int]$startupWatch.Elapsed.TotalSeconds) 秒（上限 120 秒）…"
                    $nextUpdate += 10
                }
            }
            if ($stageClock) { Write-DownloadTiming 'ProviderReadyWait' $stageClock; $stageClock.Restart() }
            $line = $null
            while ($providerProcess.Lines.TryDequeue([ref]$line)) { $setupLines.Add("[provider] $(Protect-PoTokenLogLine $line)") }
            if (-not $serverReady) {
                $exitDetail = if ($providerProcess.Process.HasExited) { "exit code $($providerProcess.Process.ExitCode)" } else { 'startup timed out' }
                if (-not $providerProcess.Process.HasExited) { $providerProcess.Process.Kill() }
                $providerProcess.Process.WaitForExit()
                $setupLines.Add("Provider status: $exitDetail; ProcessExitCode: $($providerProcess.Process.ExitCode); elapsed: $([int]$startupWatch.Elapsed.TotalSeconds)s")
                foreach ($stream in @('OutputLines', 'ErrorLines')) {
                    $line = $null
                    while ($providerProcess.$stream.TryDequeue([ref]$line)) { $setupLines.Add("[provider $stream] $(Protect-PoTokenLogLine $line)") }
                }
                $Script:PoTokenProviderProcess = $null
                throw "bgutil HTTP provider 未能在 localhost:4416 啟動（$exitDetail）。"
            }
        }
        if (-not (Test-PoTokenProviderPing $providerBaseUrl)) {
            throw 'bgutil HTTP provider 的 /ping 健康檢查失敗。'
        }
        if ($stageClock) { Write-DownloadTiming 'ProviderReadyCheck' $stageClock; $stageClock.Restart() }
        if ($Script:PoTokenProviderProcess) {
            $Script:PoTokenProviderProcess.CaptureSplitStreams = $false
            $discard = $null
            while ($Script:PoTokenProviderProcess.OutputLines.TryDequeue([ref]$discard)) {}
            while ($Script:PoTokenProviderProcess.ErrorLines.TryDequeue([ref]$discard)) {}
        }
        $setupLines.Add('bgutil HTTP provider ready at http://127.0.0.1:4416 (localhost only).')
        return [pscustomobject]@{ PluginRoot = $runtimePluginRoot; BaseUrl = $providerBaseUrl; SetupLines = @($setupLines) }
    } catch {
        $Script:LastPoTokenSetupLines = @($setupLines)
        if ($Script:PoTokenProviderProcess) { Stop-PoTokenProvider }
        throw
    }
}

function Ensure-Tools {
    New-Item -ItemType Directory -Force -Path $ToolsRoot | Out-Null
    New-Item -ItemType Directory -Force -Path $OutputRoot | Out-Null

    if (![IO.File]::Exists($YtDlp)) { Set-DownloadPhase '安裝 yt-dlp' }
    Initialize-YtDlpInstallation $YtDlp
    Assert-DownloadNotCancelled
    if (-not [IO.File]::Exists($Ffmpeg) -or -not [IO.File]::Exists($Ffprobe)) {
        Set-DownloadPhase '安裝 FFmpeg'
        Write-Log '正在取得 FFmpeg／FFprobe…'
        $extract = Join-Path $env:TEMP ('ffmpeg-' + [guid]::NewGuid())
        $zip = Join-Path $extract 'ffmpeg-release-essentials.zip'
        $expanded = Join-Path $extract 'expanded'
        try {
            [void][IO.Directory]::CreateDirectory($extract)
            Invoke-WebRequest -UseBasicParsing -Uri 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip' -OutFile $zip -TimeoutSec 120
            Assert-DownloadNotCancelled
            Expand-Archive -LiteralPath $zip -DestinationPath $expanded
            $ffmpegSource = Get-ChildItem -LiteralPath $expanded -Filter 'ffmpeg.exe' -File -Recurse | Select-Object -First 1
            if (-not $ffmpegSource) { throw '下載的 FFmpeg 壓縮檔中找不到 ffmpeg.exe。' }
            $ffprobeSource = Join-Path $ffmpegSource.DirectoryName 'ffprobe.exe'
            if (-not [IO.File]::Exists($ffprobeSource)) { throw '下載的 FFmpeg 壓縮檔中找不到同組 ffprobe.exe。' }
            if (-not [IO.File]::Exists($Ffprobe)) { Copy-Item -LiteralPath $ffprobeSource -Destination $Ffprobe }
            if (-not [IO.File]::Exists($Ffmpeg)) { Copy-Item -LiteralPath $ffmpegSource.FullName -Destination $Ffmpeg }
        } finally {
            if (Test-Path -LiteralPath $extract) { Remove-Item -LiteralPath $extract -Recurse -Force }
        }
    }
    Assert-DownloadNotCancelled
    if (-not (Test-Path $Deno)) {
        Set-DownloadPhase '安裝 Deno'
        Write-Log '正在下載 Deno（YouTube JavaScript challenge 支援）…'
        $zip = Join-Path $env:TEMP 'deno-x86_64-pc-windows-msvc.zip'
        try {
            Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/denoland/deno/releases/latest/download/deno-x86_64-pc-windows-msvc.zip' -OutFile $zip -TimeoutSec 120
            Assert-DownloadNotCancelled
            $extract = Join-Path $env:TEMP ('deno-' + [guid]::NewGuid())
            Expand-Archive -Path $zip -DestinationPath $extract -Force
            $denoSource = Get-ChildItem -Path $extract -Filter 'deno.exe' -Recurse | Select-Object -First 1
            if (-not $denoSource) { throw '下載的 Deno 壓縮檔中找不到 deno.exe。' }
            Copy-Item -LiteralPath $denoSource.FullName -Destination $Deno -Force
        } finally {
            if (Test-Path $zip) { Remove-Item -LiteralPath $zip -Force }
            if ($extract -and (Test-Path $extract)) { Remove-Item -LiteralPath $extract -Recurse -Force }
        }
    }
    if (-not (Test-Path -LiteralPath $SourceMetadataPlugin -PathType Leaf)) {
        throw "找不到來源 metadata plugin：$SourceMetadataPlugin"
    }
}

function Get-SelectedAuthenticationContext {
    $mode = switch ($authModeBox.SelectedItem.ToString()) {
        'Cookie 檔案' { 'CookieFile' }
        'Chrome Cookie Bridge' { 'CookieBridge' }
        '瀏覽器直接讀取' { 'Browser' }
        default { 'None' }
    }
    if ($mode -eq 'CookieFile') {
        $cookieFile = $cookieFileBox.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($cookieFile)) { throw '請先選擇 cookies.txt。' }
        if (-not (Test-Path -LiteralPath $cookieFile -PathType Leaf)) { throw "找不到 cookie 檔案：$cookieFile" }
        return [pscustomobject]@{ Mode = 'CookieFile'; CookiePath = (Resolve-Path -LiteralPath $cookieFile).Path; Browser = ''; CookieCount = 0 }
    }
    if ($mode -eq 'Browser') {
        if ($browserBox.SelectedIndex -lt 0) { throw '請選擇要直接讀取的瀏覽器。' }
        return [pscustomobject]@{ Mode = 'Browser'; CookiePath = ''; Browser = $browserBox.SelectedItem.ToString().ToLowerInvariant(); CookieCount = 0 }
    }
    if ($mode -eq 'CookieBridge') {
        return [pscustomobject]@{ Mode = 'CookieBridge'; CookiePath = $CookieBridgeCookieFile; Browser = ''; CookieCount = 0 }
    }
    return [pscustomobject]@{ Mode = 'None'; CookiePath = ''; Browser = ''; CookieCount = 0 }
}

function Get-NetscapeCookieCount([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 0 }
    $count = 0
    foreach ($line in [System.IO.File]::ReadLines($Path)) {
        if (-not [string]::IsNullOrWhiteSpace($line) -and -not $line.StartsWith('#') -and ($line -split "`t").Count -ge 7) { $count++ }
    }
    return $count
}

function Close-BridgeDownloadLease($Lease,[switch]$RequireClean) {
    if (!$Lease) { return }
    $owner = $Lease.Credential
    try {
        if (!$owner) { return }
        $reservation=$owner.Reservation
        if (!$reservation) {
            # The drain reader has taken over the reservation, or arming failed before export.
            if (!$owner.MediaActive) { $owner.RemoveCredential() }
            return
        }
        if (!$owner.MediaActive) {
            try {
                $owner.RemoveCredential()
                $reservation.CompleteClean()
                return
            } catch {
                Write-Log '[Bridge] Credential=CleanupBlocked'
                $reservation.BindTool($YtDlp)
                $reservation.DeferCredential($owner,$YtDlp)
                $reservation.Seal()
            }
        }
        throw 'CredentialPending'
    } catch {
        Write-Log '[Bridge] 無法確認暫存認證檔已安全移除，請至 Cookie Bridge 管理檢查。'
        if ($RequireClean) { throw 'CredentialPending' }
    } finally {
        if ($owner) {
            if ($owner.Reservation) { $owner.Reservation.Dispose() }
            $owner.Dispose()
            $Lease.Credential=$null
        }
        $Lease.Dispose()
    }
}

function Invoke-CookieBridgeExport {
    if (!$bridgeLease.CanWrite) { throw 'Cookie Bridge 缺少使用鎖。' }
    # This function deliberately has no GUI dependency so a future scheduled
    # PlaylistMonitor can call the same export contract.
    if ($bridgeLease.Credential) { throw '本次使用鎖已取得認證檔。' }
    Initialize-DrainReceipt
    try {
        $owner=[YtAudioDownloader.DrainReceipt]::NewCredential($AppRoot)
        $bridgeLease | Add-Member NoteProperty Credential $owner
        $owner.Arm($bridgeLease)
        $CookieBridgeCookieFile=$owner.CredentialPath
    } catch { throw '無法建立受保護的暫存認證檔。' }
    if (-not (Test-Path -LiteralPath $CookieBridgeExe -PathType Leaf)) {
        return [pscustomobject]@{ Success = $false; CookiePath = $CookieBridgeCookieFile; CookieCount = 0; Error = "Cookie Bridge 尚未建置：$CookieBridgeExe" }
    }
    try {
        $result = Invoke-CapturedProcess $CookieBridgeExe @('export', '--timeout', '120')
        if ($Script:GuiDownloadWorker) {
            foreach ($line in $result.Stdout) {
                if ($line -cmatch '^BridgeWait(Signalled|Polling) ms=([0-9]{1,6})\z') {
                    Write-Log "[Timing] BridgeWait$($Matches[1]) ms=$($Matches[2])"
                    break
                }
            }
        }
        if ($result.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $CookieBridgeCookieFile -PathType Leaf)) {
            # The outer download lease owns cleanup on every failure path.
            $message = if ($result.Stderr -ccontains 'Cookie export failed: timed out waiting for Chrome extension') {
                if ($resumeJob.Attempt) { $resumeJob.Reason='ReauthenticationTimeout' }
                '等候擴充功能回應逾時。請確認 Chrome 已開啟，並到工具與維護檢查 Bridge 連線與註冊位置。'
            } elseif ($result.Stderr -ccontains 'Cookie Bridge command failed: Cookie Bridge is busy or its coordination lock is unavailable.') {
                'Bridge 正忙碌或無法取得使用鎖，請等候其他工作完成。'
            } else { "請到工具與維護檢查 Bridge 連線與註冊位置（結束代碼 $($result.ExitCode)）。" }
            return [pscustomobject]@{ Success = $false; CookiePath = $CookieBridgeCookieFile; CookieCount = 0; Error = $message }
        }
        $count = Get-NetscapeCookieCount $CookieBridgeCookieFile
        if ($count -le 0) {
            return [pscustomobject]@{ Success = $false; CookiePath = $CookieBridgeCookieFile; CookieCount = 0; Error = '匯出檔沒有可用 Cookie。' }
        }
        return [pscustomobject]@{ Success = $true; CookiePath = (Resolve-Path -LiteralPath $CookieBridgeCookieFile).Path; CookieCount = $count; Error = '' }
    } catch [OperationCanceledException] { throw }
    catch { throw 'Cookie Bridge 匯出未完成，請檢查本機連線及安全收尾狀態。' }
}

function Test-CookieBridgeAuthentication([string]$Url, [bool]$RequirePremium) {
    $arguments = [System.Collections.Generic.List[string]]::new()
    $arguments.Add('validate'); $arguments.Add('--url'); $arguments.Add($Url)
    $arguments.Add('--yt-dlp'); $arguments.Add($YtDlp)
    if ($RequirePremium) { $arguments.Add('--require-premium') }
    $result = Invoke-CapturedProcess $CookieBridgeExe $arguments.ToArray() -YtDlpUsePath $YtDlp
    $lines = @($result.Stdout)
    $valid = $result.ExitCode -eq 0 -and !$result.Stderr.Count -and $lines.Count -eq 3 -and
        $lines[0] -ceq 'cookie-bridge-validation-v2' -and $lines[1] -ceq 'Authentication validation successful' -and
        $lines[2] -ceq 'Premium validation successful'
    return [pscustomobject]@{
        Success = $valid
        LoginConfirmed = $valid
        PremiumConfirmed = $valid
        InvalidCookies = $result.ExitCode -eq 4 -and $result.Stderr -ccontains 'cookie-bridge-account-cookies-invalid'
        LegacyValidation = $lines.Count -eq 2 -and $lines[0] -cmatch '^Authentication validation (successful|failed)$' -and
            $lines[1] -cmatch '^Premium validation (successful|failed)$'
        ExitCode = $result.ExitCode
    }
}

function Get-CookieBridgeValidationUrl([string]$RequestedUrl) {
    # A pure playlist URL would make yt-dlp enumerate playlist entries during
    # auth validation.  Use the requested video when one is present; otherwise
    # use the small, already verified metadata-only probe target.
    if ($RequestedUrl -match '(?i)(youtu\.be/|[?&]v=|youtube\.com/(?:shorts|live)/)') { return $RequestedUrl }
    return $CookieBridgeValidationUrl
}

function Resolve-AuthenticationContextValue($context, [string]$ValidationUrl, [bool]$RequirePremium, [bool]$PrepareCookieBridge) {
    if ($context.Mode -ne 'CookieBridge' -or -not $PrepareCookieBridge) { return $context }

    Set-DownloadPhase $(if ($resumeJob.Attempt) {'重新取得 Chrome Cookie'} else {'等待 Chrome 回應'})
    Write-Log '正在等待 Chrome Cookie Bridge 回應。'
    if ($resumeJob.Attempt) { $resumeJob.Reason='CookieExportFailed' }
    $exportClock = if ($Script:GuiDownloadWorker) { [Diagnostics.Stopwatch]::StartNew() }
    try { $export = Invoke-CookieBridgeExport }
    finally { Write-DownloadTiming $(if ($resumeJob.Attempt) {'ReauthenticationCookieExport'} else {'CookieExport'}) $exportClock }
    if (-not $export.Success) {
        throw "Cookie Bridge 匯出失敗：$($export.Error)"
    }
    if ($resumeJob) {
        $resumeJob.SinceExport=[Diagnostics.Stopwatch]::StartNew()
        Assert-DownloadNotCancelled
        if ($resumeJob.Attempt) {
            $resumeJob.Reason='LoginValidationFailed'
            Write-Log '正在重新確認 YouTube 登入及 Premium 資格。'
        }
    }
    Set-DownloadPhase $(if ($resumeJob.Attempt) {'重新驗證登入與資格'} else {'驗證登入與資格'})
    Write-Log '已取得本次認證資料，正在驗證 YouTube 登入與 Premium 資格。'
    $validationClock = if ($Script:GuiDownloadWorker) { [Diagnostics.Stopwatch]::StartNew() }
    try {
        $validation = Test-CookieBridgeAuthentication (Get-CookieBridgeValidationUrl $ValidationUrl) $RequirePremium
    } finally { Write-DownloadTiming $(if ($resumeJob.Attempt) {'ReauthenticationValidation'} else {'LoginValidation'}) $validationClock }
    if ($resumeJob.Attempt -and $validation.ExitCode -eq 6) { $resumeJob.Reason='ReauthenticationTimeout' }
    if (!$validation.LoginConfirmed) {
        if ($validation.InvalidCookies) { throw 'yt-dlp 回報本次帳號 Cookie 已失效，請在 Chrome 重新登入後再試。' }
        if ($validation.ExitCode -eq 6) { throw '登入驗證逾時，請檢查網路後重試。' }
        if ($validation.LegacyValidation) {
            throw 'Cookie Bridge 驗證器版本過舊。管理連線成功不能確認驗證協定。請重建本機 Host 或使用配套的新版程式。'
        }
        throw 'Cookie Bridge 匯出成功，但未取得可靠登入證據。目前缺少 Premium 訊號時也無法確認一般登入。'
    }
    if ($validation.PremiumConfirmed) { Write-Log '本次登入與 Premium 資格已確認。' }
    elseif ($RequirePremium) {
        if ($resumeJob.Attempt) { $resumeJob.Reason='PremiumValidationFailed' }
        Write-Log '[Auth] Premium not confirmed'
        throw '目前的保留來源品質模式需要 Premium 驗證，但本次未能確認 Premium。'
    }
    if (-not $validation.Success) {
        Write-Log '[Auth] Authentication validation failed'
        throw "Cookie Bridge authentication validation failed (exit code $($validation.ExitCode))。"
    }
    if ($resumeJob) { $resumeJob.SinceValidation=[Diagnostics.Stopwatch]::StartNew() }
    return [pscustomobject]@{ Mode = 'CookieBridge'; CookiePath = $export.CookiePath; Browser = ''; CookieCount = $export.CookieCount }
}

function Resolve-AuthenticationContext([string]$ValidationUrl, [bool]$RequirePremium, [bool]$PrepareCookieBridge) {
    return Resolve-AuthenticationContextValue (Get-SelectedAuthenticationContext) $ValidationUrl $RequirePremium $PrepareCookieBridge
}

function Get-TrackedPlaylistAuthenticationContext($Configuration) {
    $mode = [string]$Configuration.auth_mode
    if ($mode -notin @('None', 'CookieFile', 'CookieBridge', 'Browser')) { throw "不支援的追蹤認證模式：$mode" }
    if ($mode -eq 'CookieFile') {
        $path = [string]$Configuration.cookie_file_path
        if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "追蹤播放清單的 Cookie 檔案不存在：$path"
        }
        return [pscustomobject]@{ Mode = $mode; CookiePath = (Resolve-Path -LiteralPath $path).Path; Browser = ''; CookieCount = 0 }
    }
    if ($mode -eq 'CookieBridge') {
        return [pscustomobject]@{ Mode = $mode; CookiePath = $CookieBridgeCookieFile; Browser = ''; CookieCount = 0 }
    }
    if ($mode -eq 'Browser') {
        $browser = [string]$Configuration.browser
        if ([string]::IsNullOrWhiteSpace($browser)) { throw '追蹤播放清單未記錄 browser。' }
        return [pscustomobject]@{ Mode = $mode; CookiePath = ''; Browser = $browser.ToLowerInvariant(); CookieCount = 0 }
    }
    return [pscustomobject]@{ Mode = 'None'; CookiePath = ''; Browser = ''; CookieCount = 0 }
}

function Add-AuthenticationArguments([System.Collections.Generic.List[string]]$ArgumentList, $Authentication) {
    if ($Authentication.Mode -in @('CookieFile', 'CookieBridge')) {
        $ArgumentList.Add('--cookies'); $ArgumentList.Add($Authentication.CookiePath)
    } elseif ($Authentication.Mode -eq 'Browser') {
        $ArgumentList.Add('--cookies-from-browser'); $ArgumentList.Add($Authentication.Browser)
    }
}

function Add-YtDlpAccessArguments([System.Collections.Generic.List[string]]$ArgumentList, $Authentication) {
    $ArgumentList.Add('--ffmpeg-location'); $ArgumentList.Add($ToolsRoot)
    $ArgumentList.Add('--js-runtimes'); $ArgumentList.Add("deno:$Deno")
    Add-AuthenticationArguments $ArgumentList $Authentication
}

function Add-ProbeAccessArguments([System.Collections.Generic.List[string]]$ArgumentList, $Authentication, [string]$DenoPath) {
    $ArgumentList.Add('--ffmpeg-location'); $ArgumentList.Add($ToolsRoot)
    $ArgumentList.Add('--js-runtimes'); $ArgumentList.Add("deno:$DenoPath")
    Add-AuthenticationArguments $ArgumentList $Authentication
}

function Probe-AudioFormats([string]$Url, [string]$Client, $Cookies, [string]$DenoPath) {
    Ensure-Tools
    $args = [System.Collections.Generic.List[string]]::new()
    $args.Add('--no-update')
    $args.Add('--no-warnings')
    $args.Add('--no-playlist')
    $args.Add('--skip-download')
    $args.Add('-J')
    Add-ProbeAccessArguments $args $Cookies $DenoPath
    if ($Client -ne 'Auto') {
        $args.Add('--extractor-args'); $args.Add("youtube:player_client=$Client")
    }
    $args.Add('--'); $args.Add($Url)

    $run = Invoke-CapturedProcess $YtDlp $args.ToArray() -YtDlpUsePath $YtDlp
    $outputLines = $run.Stdout
    $errorLines = $run.Stderr
    if ($run.ExitCode -ne 0) {
        if (Test-BrowserCookieDatabaseLocked ($errorLines -join ' ')) { throw '無法存取 Chrome Cookie database，請關閉占用程序後重試。' }
        throw "格式探測失敗，結束代碼 $($run.ExitCode)。請檢查網址、登入及網路。"
    }
    try { $info = (($outputLines -join "`n") | ConvertFrom-Json) }
    catch { throw '無法解析 yt-dlp 格式資訊。' }
    $audioFormats = @($info.formats | Where-Object {
        $_.vcodec -eq 'none' -and $_.acodec -and $_.acodec -ne 'none'
    } | ForEach-Object {
        [pscustomobject]@{
            format_id = [string]$_.format_id
            abr = if ($null -eq $_.abr) { 0 } else { [double]$_.abr }
            ext = [string]$_.ext
            acodec = [string]$_.acodec
            protocol = [string]$_.protocol
        }
    })
    return [pscustomobject]@{ Client = $Client; Title = [string]$info.title; AudioFormats = $audioFormats; BestOpus = Get-BestOpusFormat $info.formats }
}

function Get-BestOpusFormat($Formats) {
    $opusFormats = @($Formats | Where-Object {
        $_.vcodec -eq 'none' -and $_.acodec -and $_.acodec -ne 'none' -and $_.acodec -match '(?i)opus'
    } | Sort-Object @{ Expression = { if ($null -eq $_.abr) { 0 } else { [double]$_.abr } }; Descending = $true })
    if (-not $opusFormats.Count) { return $null }
    $best = $opusFormats[0]
    return [pscustomobject]@{
        format_id = [string]$best.format_id
        abr = if ($null -eq $best.abr) { 0 } else { [double]$best.abr }
        ext = [string]$best.ext
        acodec = [string]$best.acodec
        protocol = [string]$best.protocol
    }
}

function Compare-ClientAudioFormats([string]$Url, $Cookies, [string]$DenoPath) {
    $clients = @('Auto', 'web_music', 'web', 'mweb')
    $results = [System.Collections.Generic.List[object]]::new()
    $failures = [System.Collections.Generic.List[string]]::new()
    $position = 0
    foreach ($client in $clients) {
        Write-Log "[Probe] Testing $client..."
        try {
            $result = Probe-AudioFormats $Url $client $Cookies $DenoPath
            $result | Add-Member -NotePropertyName Position -NotePropertyValue $position
            $results.Add($result)
            Write-Log "[Probe] ${client}: Found $($result.AudioFormats.Count) audio-only formats"
            foreach ($audio in ($result.AudioFormats | Sort-Object @{ Expression = 'abr'; Descending = $true })) {
                $mark = if ($result.BestOpus -and $audio.format_id -eq $result.BestOpus.format_id) { '  <-- Best Opus' } else { '' }
                Write-Log ("[Probe] {0}: {1} / {2} / {3:N1} kbps / {4} / {5}{6}" -f $client, $audio.format_id, $audio.acodec, $audio.abr, $audio.ext, $audio.protocol, $mark)
            }
            if ($result.BestOpus) {
                Write-Log ("[Probe] {0}: Best Opus {1:N0} kbps (format {2})" -f $client, $result.BestOpus.abr, $result.BestOpus.format_id)
                if ($client -eq 'Auto' -and $result.BestOpus.abr -ge 250) {
                    Write-Log ("[Probe] Auto already provides {0:N0} kbps Opus. Skipping alternate clients." -f $result.BestOpus.abr)
                    break
                }
            } else { Write-Log "[Probe] ${client}: No original Opus format found." }
        } catch {
            $message = $_.Exception.Message
            $failures.Add("${client}: $message")
            Write-Log "[Probe] $client failed: $message"
        }
        $position++
    }
    if (-not $results.Count) { throw "所有 client probe 都失敗：$($failures -join ' | ')" }
    $candidates = @($results | Where-Object { $_.BestOpus } | Sort-Object @{ Expression = { $_.BestOpus.abr }; Descending = $true }, Position)
    $selected = if ($candidates.Count) { $candidates[0] } else { $null }
    if ($selected) {
        Write-Log ("[Probe] Selected: {0} / format {1} / Opus {2:N0} kbps" -f $selected.Client, $selected.BestOpus.format_id, $selected.BestOpus.abr)
    } else { Write-Log '[Probe] 沒有任何 client 回傳原始 Opus 格式。' }
    return [pscustomobject]@{ Url = $Url; Results = @($results); Selected = $selected; Failures = @($failures) }
}

function Get-AudioFormatProbe([string]$Url) {
    Ensure-Tools
    $lease = Enter-YtDlpUse $YtDlp
    $bridgeLease = $null
    try {
        $selected = Get-SelectedAuthenticationContext
        if ($selected.Mode -eq 'CookieBridge') { $bridgeLease = Enter-CookieBridgeDownloadLease }
        $credentials = Resolve-AuthenticationContextValue $selected $Url ($qualityModeBox.SelectedItem -eq '保留來源最佳品質') $true
        $cacheKey = "$Url`n$($credentials.Mode)`n$($credentials.CookiePath)`n$($credentials.Browser)`n$Deno"
        if ($Script:FormatProbeCache -and $Script:FormatProbeCache.CacheKey -eq $cacheKey) { return $Script:FormatProbeCache }
        $probe = Compare-ClientAudioFormats $Url $credentials $Deno
        $probe | Add-Member -NotePropertyName CacheKey -NotePropertyValue $cacheKey
        $Script:FormatProbeCache = $probe
        return $probe
    } finally {
        if ($bridgeLease) { Close-BridgeDownloadLease $bridgeLease }
        Exit-YtDlpUse $lease
    }
}

function Get-DetectedPlayerClients($Lines) {
    $clients = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $Lines) {
        if ($line -match '(?i)Downloading ([a-z0-9_]+) player API JSON') { $clients.Add($Matches[1]) }
        elseif ($line -match '(?i)Downloading web music player API JSON') { $clients.Add('web_music') }
    }
    return @($clients | Select-Object -Unique)
}

function Get-AuthenticationValidationSignals($Diagnostic) {
    # Diagnostic comparisons cannot establish a validated session.
    return [pscustomobject]@{
        LoginConfirmed = $false
        PremiumConfirmed = $false
    }
}

function Get-PremiumClientDiffWarning($Lines, [string]$Pattern) {
    $matches = @($Lines | Where-Object { -not $_.StartsWith('{') -and $_ -match $Pattern } | Select-Object -First 3)
    return [pscustomobject]@{ Present = ($matches.Count -gt 0); Detail = if ($matches.Count) { $matches -join ' | ' } else { 'none' } }
}

function Format-PremiumClientDiffAudio($Audio) {
    $mark = [System.Collections.Generic.List[string]]::new()
    if ($Audio.format_id -eq '251') { $mark.Add('format 251') }
    if ($Audio.format_id -eq '141') { $mark.Add('format 141') }
    if ($Audio.format_id -eq '774') { $mark.Add('format 774') }
    if ($Audio.IsBestOpus) { $mark.Add('Best Opus') }
    if ($Audio.IsBestAac) { $mark.Add('Best AAC') }
    $suffix = if ($mark.Count) { '  <-- ' + ($mark -join ', ') } else { '' }
    return ('[Diff] {0}: id={1}; ext={2}; codec={3}; abr={4:N1} kbps; tbr={5:N1} kbps; asr={6}; protocol={7}; note={8}{9}' -f `
        $Audio.Client, $Audio.format_id, $Audio.ext, $Audio.acodec, $Audio.abr, $Audio.tbr, $Audio.asr, $Audio.protocol, $Audio.format_note, $suffix)
}

function Get-PremiumClientDiffResult($Diagnostic) {
    $signals = Get-AuthenticationValidationSignals $Diagnostic
    $allFormats = if ($Diagnostic.Info) { @($Diagnostic.Info.formats) } else { @() }
    # yt-dlp represents storyboards as vcodec/acodec "none".  Exclude those
    # non-audio resources while retaining every actual audio-only stream.
    $audioFormats = @($allFormats | Where-Object { $_.vcodec -eq 'none' -and $_.acodec -and $_.acodec -ne 'none' } | ForEach-Object {
        [pscustomobject]@{
            Client = $Diagnostic.Client
            format_id = [string]$_.format_id
            ext = [string]$_.ext
            acodec = [string]$_.acodec
            abr = if ($null -eq $_.abr) { 0 } else { [double]$_.abr }
            tbr = if ($null -eq $_.tbr) { 0 } else { [double]$_.tbr }
            asr = if ($null -eq $_.asr) { 'Unknown' } else { [string]$_.asr }
            protocol = [string]$_.protocol
            format_note = [string]$_.format_note
        }
    } | Sort-Object abr -Descending)
    $bestOpus = @($audioFormats | Where-Object { $_.acodec -match '(?i)opus' } | Sort-Object abr -Descending | Select-Object -First 1)
    $bestAac = @($audioFormats | Where-Object { $_.acodec -match '(?i)aac|mp4a' } | Sort-Object abr -Descending | Select-Object -First 1)
    foreach ($audio in $audioFormats) {
        $audio | Add-Member -NotePropertyName IsBestOpus -NotePropertyValue ($bestOpus.Count -gt 0 -and $audio.format_id -eq $bestOpus[0].format_id)
        $audio | Add-Member -NotePropertyName IsBestAac -NotePropertyValue ($bestAac.Count -gt 0 -and $audio.format_id -eq $bestAac[0].format_id)
    }
    $ids = @($allFormats | ForEach-Object { [string]$_.format_id })
    $gvs = Get-PremiumClientDiffWarning $Diagnostic.Lines '(?i)(warning:.*gvs po.?token|gvs po.?token.*(require|skip|unavailable|missing))'
    $sabr = Get-PremiumClientDiffWarning $Diagnostic.Lines '(?i)sabr'
    $skippedHttps = Get-PremiumClientDiffWarning $Diagnostic.Lines '(?i)skip.*https.*format|https.*format.*skip'
    $skippedFormats = Get-PremiumClientDiffWarning $Diagnostic.Lines '(?i)skip(ped|ping).*format|format.*skip'
    $jsEjs = Get-PremiumClientDiffWarning $Diagnostic.Lines '(?i)(js challenge|ejs|signature solving|javascript.*warning)'
    $requestedUnavailable = Get-PremiumClientDiffWarning $Diagnostic.Lines '(?i)Requested format is not available'
    return [pscustomobject]@{
        Client = $Diagnostic.Client
        Success = ($Diagnostic.ExitCode -eq 0 -and $null -ne $Diagnostic.Info)
        ExitCode = $Diagnostic.ExitCode
        CookiesArgumentPresent = $Diagnostic.CookiesArgumentPresent
        LoginConfirmed = $signals.LoginConfirmed
        PremiumConfirmed = $signals.PremiumConfirmed
        PlayerClients = @(Get-DetectedPlayerClients $Diagnostic.Lines)
        FormatCount = $allFormats.Count
        AudioFormats = $audioFormats
        BestOpus = if ($bestOpus.Count) { $bestOpus[0] } else { $null }
        BestAac = if ($bestAac.Count) { $bestAac[0] } else { $null }
        Has141 = ($ids -contains '141')
        Has774 = ($ids -contains '774')
        GvsWarning = $gvs
        SabrWarning = $sabr
        SkippedHttps = $skippedHttps
        SkippedFormats = $skippedFormats
        JsEjsWarning = $jsEjs
        RequestedFormatUnavailable = $requestedUnavailable
        Lines = $Diagnostic.Lines
    }
}

function Check-Formats {
    $url = $urlBox.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($url) -or $url -match '[\r\n]') {
        [System.Windows.Forms.MessageBox]::Show('請貼上影片網址後再檢查格式。', '缺少網址', 'OK', 'Warning') | Out-Null
        return
    }
    try {
        $probeButton.Enabled = $false
        $Script:FormatProbeCache = $null
        [void](Get-AudioFormatProbe $url)
    } catch {
        Write-Log "[Probe] 錯誤：$($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show((Protect-DownloaderLog $_.Exception.Message), '格式檢查失敗', 'OK', 'Error') | Out-Null
    } finally { $probeButton.Enabled = $true }
}

function Get-TrackedPlaylistSnapshot {
    param(
        [string]$Url,
        $Authentication,
        [string]$StagedArchive = ''
    )
    $arguments = [System.Collections.Generic.List[string]]::new()
    $arguments.Add('--no-update')
    $arguments.Add('--flat-playlist')
    $arguments.Add('--skip-download')
    $arguments.Add('--dump-single-json')
    Add-YtDlpAccessArguments $arguments $Authentication

    if ($StagedArchive) {
        # --force-write-archive asks yt-dlp itself to generate its canonical
        # extractor/id archive keys even though this is a metadata-only run.
        $arguments.Add('--force-write-archive')
        $arguments.Add('--download-archive'); $arguments.Add($StagedArchive)
    }
    $arguments.Add('--'); $arguments.Add($Url)

    $result = Invoke-CapturedProcess $YtDlp $arguments.ToArray() -YtDlpUsePath $YtDlp
    if ($result.ExitCode -ne 0) {
        $message = "yt-dlp exit code $($result.ExitCode)"
        throw "無法取得播放清單：$message"
    }
    $jsonText = ($result.Stdout -join "`n").Trim()
    if ([string]::IsNullOrWhiteSpace($jsonText)) { throw 'yt-dlp 沒有回傳播放清單 JSON。' }
    try { $playlist = $jsonText | ConvertFrom-Json -ErrorAction Stop }
    catch { throw '無法解析播放清單資訊。' }
    if ([string]::IsNullOrWhiteSpace([string]$playlist.id)) { throw 'yt-dlp JSON 沒有 playlist ID。' }
    $entries = @($playlist.entries | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.id) })

    return [pscustomobject]@{
        PlaylistId = [string]$playlist.id
        PlaylistTitle = if ([string]::IsNullOrWhiteSpace([string]$playlist.title)) { [string]$playlist.id } else { [string]$playlist.title }
        ItemCount = $entries.Count
        VideoIds = @($entries | ForEach-Object { [string]$_.id })
    }
}

function Show-TrackerAddModeDialog {
    $dialog = [Windows.Forms.Form]@{
        Text='初始追蹤方式'; ClientSize=[Drawing.Size]::new(550,205); StartPosition='CenterParent'
        Font=$form.Font; AutoScaleMode='Font'; FormBorderStyle='FixedDialog'; MaximizeBox=$false; MinimizeBox=$false; ShowInTaskbar=$false
    }
    try {
        $layout=New-DownloaderTable 1 14
        $dialog.Controls.Add($layout)
        Add-DownloaderRow $layout (New-DownloaderLabel '初始追蹤方式' 'section')
        $fromNow=[Windows.Forms.RadioButton]@{Text='從現在開始追蹤（現有項目標記為已知）'; AutoSize=$true; Checked=$true}
        $backfill=[Windows.Forms.RadioButton]@{Text='補齊目前播放清單（下載封存未記錄的項目）'; AutoSize=$true}
        Add-DownloaderRow $layout $fromNow
        Add-DownloaderRow $layout $backfill
        Add-DownloaderRow $layout ([Windows.Forms.Panel]::new()) 100
        $ok=New-DownloaderButton '加入' 'primary'; $ok.DialogResult='OK'
        $cancel=New-DownloaderButton '取消'; $cancel.DialogResult='Cancel'
        Add-DownloaderRow $layout (New-DownloaderActions @($ok,$cancel))
        $dialog.AcceptButton=$ok
        $dialog.CancelButton=$cancel
        Set-DownloaderWindowTheme $dialog
        if ($dialog.ShowDialog($form) -ne 'OK') { return $null }
        if ($fromNow.Checked) { return 'FromNow' }
        return 'Backfill'
    } finally { $dialog.Dispose() }
}

function Add-TrackedPlaylist([string]$PlaylistUrl = '') {
    if ($Script:DownloadState -ne 'Idle') {
        [System.Windows.Forms.MessageBox]::Show('請先等待目前下載工作結束。', '播放清單追蹤', 'OK', 'Information') | Out-Null
        return
    }
    $url = if ([string]::IsNullOrWhiteSpace($PlaylistUrl)) { $urlBox.Text.Trim() } else { $PlaylistUrl.Trim() }
    if ([string]::IsNullOrWhiteSpace($url)) {
        [System.Windows.Forms.MessageBox]::Show('請先輸入 YouTube 播放清單網址。', '播放清單追蹤', 'OK', 'Warning') | Out-Null
        return
    }
    $mode = Show-TrackerAddModeDialog
    if (-not $mode) { return }
    $stage = $null
    $trackerLease = $null
    $bridgeLease = $null
    $initializationUse = $null
    try {
        $trackAddButton.Enabled = $false
        Ensure-Tools
        $preserveSource = $qualityModeBox.SelectedItem.ToString() -eq '保留來源最佳品質'
        $selected = Get-SelectedAuthenticationContext
        if ($selected.Mode -eq 'CookieBridge') {
            $trackerLease = Enter-TrackedPlaylistStorage
            $initializationUse = Enter-YtDlpUse $YtDlp
            $bridgeLease = Enter-CookieBridgeDownloadLease
        }
        $authentication = Resolve-AuthenticationContextValue $selected $url $preserveSource $true
        # First obtain the canonical playlist id/title.  FromNow then repeats
        # the lightweight listing with --force-write-archive so yt-dlp, not
        # this script, creates every archive entry.
        $snapshot = Get-TrackedPlaylistSnapshot $url $authentication
        $paths = Get-TrackedPlaylistStatePaths $snapshot.PlaylistId
        if (!$trackerLease) { $trackerLease = Enter-TrackedPlaylistStorage }
        if ($form.IsDisposed -or $form.Disposing -or $Script:GuiDownloadCoordinator.Closing) { return }
        foreach ($target in @($paths.ConfigPath,$paths.ArchivePath)) {
            if (Test-Path -LiteralPath $target) {
                $existing = Get-Item -LiteralPath $target -Force
                if ($existing.PSIsContainer -or $existing.Name -cne [IO.Path]::GetFileName($target) -or
                    ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw "追蹤檔案路徑衝突：$target"
                }
            }
        }
        if ([IO.File]::Exists($paths.ConfigPath) -and
            (Read-TrackedPlaylistConfiguration $paths.ConfigPath).playlist_id -cne $snapshot.PlaylistId) {
            throw '既有追蹤設定的播放清單 ID 不符。'
        }
        if ((Test-Path -LiteralPath $paths.ConfigPath) -or (Test-Path -LiteralPath $paths.ArchivePath)) {
            $action = if ($mode -eq 'FromNow') { '將目前項目加入封存，不立即下載。' } else { '立即補齊封存中未記錄的項目。' }
            $choice = [System.Windows.Forms.MessageBox]::Show("播放清單 $($snapshot.PlaylistId) 已有設定或封存。要儲存新的追蹤設定並啟用嗎？現有封存紀錄會保留。$action", '確認取代', 'YesNo', 'Warning')
            if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        }
        if ($mode -eq 'FromNow') {
            Write-Log "[Tracker] 正在初始化 archive；目前 $($snapshot.ItemCount) 個項目不會下載。"
            $initialPlaylistId = $snapshot.PlaylistId
            $stage = $paths.ArchivePath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
            if ([IO.File]::Exists($paths.ArchivePath)) {
                [IO.File]::Copy($paths.ArchivePath, $stage)
                # Keep the original bytes. Separate an unterminated final line before yt-dlp appends.
                Complete-TrackerArchiveLine $stage
            }
            $snapshot = Get-TrackedPlaylistSnapshot $url $authentication $stage
            if ($snapshot.PlaylistId -cne $initialPlaylistId) { throw '初始化期間播放清單 ID 發生變化；已取消保存追蹤設定。' }
            if (-not [IO.File]::Exists($stage)) {
                if ($snapshot.ItemCount) { throw 'yt-dlp 未建立初始封存。' }
                [IO.File]::WriteAllBytes($stage, [byte[]]@())
            }
        }
        if ($form.IsDisposed -or $form.Disposing -or $Script:GuiDownloadCoordinator.Closing) { return }
        $destination = $folderBox.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($destination)) { $destination = $OutputRoot }
        $configuration = New-TrackedPlaylistConfiguration -PlaylistId $snapshot.PlaylistId -PlaylistUrl $url -PlaylistTitle $snapshot.PlaylistTitle -OutputFolder $destination -Authentication $authentication -QualityMode $qualityModeBox.SelectedItem.ToString() -AudioFormat $formatBox.SelectedItem.ToString().ToLowerInvariant() -TranscodeQuality $qualityBox.SelectedItem.ToString()
        Save-TrackerInitialization $configuration $paths $trackerLease $stage
        $fingerprint = $null
        if ($mode -eq 'Backfill') {
            try { $fingerprint = Get-TrackerConfigFingerprint $paths.ConfigPath }
            catch { Write-Log '[Tracker] 無法確認已保存的設定指紋。' }
        }
        Write-Log "[Tracker] 已加入：$($snapshot.PlaylistTitle)"
        Write-Log "[Tracker] Playlist ID: $($snapshot.PlaylistId)"
        Write-Log "[Tracker] Archive: $($paths.ArchivePath)"
        if ($mode -eq 'FromNow') {
            Write-Log '[Tracker] 已保留封存並完成初始化；下載 0 首。'
        } else {
            return @{ Path=$paths.ConfigPath; PlaylistId=$snapshot.PlaylistId; Fingerprint=$fingerprint; Consumed=$false }
        }
    } catch {
        Write-Log '[Tracker] Check failed before playlist processing'
        Write-Log "[Tracker] Reason: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show((Protect-DownloaderLog $_.Exception.Message), '加入追蹤失敗', 'OK', 'Error') | Out-Null
    } finally {
        if ($stage) {
            try { [IO.File]::Delete($stage) } catch { Write-Log "[Tracker] 暫存檔清理失敗：$stage" }
        }
        if ($bridgeLease) { Close-BridgeDownloadLease $bridgeLease }
        if ($initializationUse) { Exit-YtDlpUse $initializationUse }
        if ($trackerLease) { $trackerLease.Dispose() }
        $trackAddButton.Enabled = $true
        if (-not $form.IsDisposed -and (Get-Command Refresh-TrackedPlaylistGrid -ErrorAction SilentlyContinue)) {
            try { Refresh-TrackedPlaylistGrid } catch { Write-Log "[Tracker] 重新整理失敗：$($_.Exception.Message)" }
        }
    }
}

function Start-SavedTrackerBackfill($Ticket) {
    if (-not $Ticket -or $Ticket.Consumed) { return }
    $Ticket.Consumed = $true
    $model = $Script:GuiDownloadCoordinator
    if ($model.Closing -or $form.IsDisposed -or $form.Disposing) { return }
    if (-not $model.Work -and -not $model.Auxiliary -and $Script:DownloadState -eq 'Idle') {
        try {
            if ($Ticket.Fingerprint -and $Ticket.PlaylistId -and
                $Ticket.Path -ceq (Get-TrackedPlaylistStatePaths $Ticket.PlaylistId).ConfigPath -and
                [IO.File]::Exists($Ticket.Path)) {
                Start-TrackedPlaylistBatch -ConfigPaths @($Ticket.Path) -Backfill $Ticket
            }
        }
        catch { Write-Log "[Tracker] $($_.Exception.Message)" }
        if ($model.Work) { return }
    }
    $notice = '追蹤設定已儲存，但補齊未啟動。請稍後選取該清單並執行檢查。'
    Write-Log "[Tracker] $notice"
    [System.Windows.Forms.MessageBox]::Show($notice, '播放清單追蹤', 'OK', 'Warning') | Out-Null
}

function Start-TrackedPlaylistBatch([string[]]$ConfigPaths = @(), $Backfill) {
    if (-not $Script:HeadlessMode -and (Test-MusicRenamerGuiBusy $Script:RenamerGuiSession)) {
        Show-MusicRenamerGuiNotice '請先關閉本次開啟的 Music Renamer，再開始追蹤批次。'
        return
    }
    if ($Script:DownloadState -ne 'Idle') {
        [System.Windows.Forms.MessageBox]::Show('已有下載工作進行中。', '播放清單追蹤', 'OK', 'Information') | Out-Null
        return
    }
    if (-not $PSBoundParameters.ContainsKey('ConfigPaths') -and -not $Backfill) {
        $ConfigPaths = @(Get-TrackedPlaylistConfigurations | Where-Object { $_.Configuration -and [bool]$_.Configuration.enabled } | ForEach-Object { $_.Path })
    }
    if (-not $ConfigPaths -or $ConfigPaths.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show('目前沒有已啟用的追蹤播放清單。', '播放清單追蹤', 'OK', 'Information') | Out-Null
        return
    }
    if ($Script:GuiDownloadCoordinator) {
        Start-GuiDownloadWork @{ TrackerPaths = @($ConfigPaths); Backfill = $Backfill }
        return
    }
    $Script:TrackedPlaylistQueue.Clear()
    foreach ($path in $ConfigPaths) { $Script:TrackedPlaylistQueue.Enqueue($path) }
    $Script:TrackerBatchActive = $true
    $trackCheckButton.Enabled = $false
    Start-NextTrackedPlaylistCheck
}

function Start-NextTrackedPlaylistCheck {
    if (-not $Script:TrackerBatchActive) { return }
    if ($Script:TrackedPlaylistQueue.Count -eq 0) {
        $Script:TrackerBatchActive = $false
        $trackCheckButton.Enabled = $true
        if ($trackSelectedButton) { $trackSelectedButton.Enabled = $true }
        Write-Log '[Tracker] 所有已啟用的追蹤播放清單檢查完成。'
        if (Get-Command Refresh-TrackedPlaylistGrid -ErrorAction SilentlyContinue) { Refresh-TrackedPlaylistGrid }
        return
    }
    $path = [string]$Script:TrackedPlaylistQueue.Dequeue()
    Invoke-TrackedPlaylistCheck $path
}

function Invoke-TrackedPlaylistCheck([string]$ConfigPath) {
    $trackerLease = $null
    $backfill = $Script:GuiDownloadWorker.Request.Backfill
    try {
        $trackerLease = Enter-TrackedPlaylistStorage
        if ($backfill -and ($ConfigPath -cne $backfill.Path -or
            (Get-Item -LiteralPath $ConfigPath -Force -ErrorAction Stop).Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or
            (Get-TrackerConfigFingerprint $ConfigPath) -cne $backfill.Fingerprint)) {
            throw '追蹤設定已變更，請重新確認。'
        }
        $configuration = Read-TrackedPlaylistConfiguration $ConfigPath
        if (-not [bool]$configuration.enabled) {
            Write-Log "[Tracker] 已停用，跳過：$($configuration.playlist_title)"
            $trackerLease.Dispose()
            $trackerLease = $null
            Start-NextTrackedPlaylistCheck
            return
        }
        $paths = Get-TrackedPlaylistStatePaths ([string]$configuration.playlist_id)
        if ($backfill) {
            if ($configuration.playlist_id -cne $backfill.PlaylistId) { throw '播放清單 ID 已變更。' }
            if ([IO.File]::Exists($paths.ArchivePath)) {
                if ([IO.File]::GetAttributes($paths.ArchivePath).HasFlag([IO.FileAttributes]::ReparsePoint)) {
                    throw '封存路徑已變更。'
                }
                Complete-TrackerArchiveLine $paths.ArchivePath
            }
        }
        Write-Log "[Tracker] Checking: $($configuration.playlist_title)"
        Write-Log "[Tracker] Playlist ID: $($configuration.playlist_id)"
        Write-Log "[Tracker] Auth: $($configuration.auth_mode)"
        Write-Log "[Tracker] Archive: $($paths.ArchivePath)"
        Start-Download -TrackerConfiguration $configuration -TrackerConfigPath $ConfigPath -TrackerArchivePath $paths.ArchivePath -TrackerLease $trackerLease
    } catch {
        Write-Log '[Tracker] Check failed before playlist processing'
        Write-Log "[Tracker] Reason: $($_.Exception.Message)"
        if ($backfill) {
            Write-Log '[Tracker] 追蹤設定已儲存，但補齊未啟動。請重新確認清單後再執行檢查。'
        } elseif ($trackerLease) {
            try { Update-TrackedPlaylistTimestamps $ConfigPath $false $trackerLease } catch { Write-Log "[Tracker] 無法更新檢查時間：$($_.Exception.Message)" }
            finally { $trackerLease.Dispose(); $trackerLease = $null }
        }
        if ($Script:GuiDownloadWorker) { Publish-DownloadWorkerStatus 'Idle' $null 'failed' }
        elseif ($Script:HeadlessMode) { throw }
        Start-NextTrackedPlaylistCheck
    } finally {
        if ($trackerLease -and $Script:DownloadContext.TrackerLease -ne $trackerLease) { $trackerLease.Dispose() }
    }
}

function New-DownloadStatistics {
    return [pscustomobject]@{
        ExpectedTotal = 0
        Range = $null
        RangeCount = $null
        RangeProgress = $null
        IsVideoBatch = $false
        PlaylistFinished = $false
        ListedCount = $null
        ArchiveSkips = 0
        ActiveKey = $null
        ReportedTotal = $null
        InconsistentTotal = $false
        JobWarning = $false
        ItemTitles = @{}
        SourceLists = @{}
        BoundaryPositions = [Collections.Generic.List[int]]::new()
        BoundaryInvalid = $false
        BoundaryVerified = $false
        ExpirySignals = 0
        VerifiedRemaining = $null
        TrustedExpiry = $false
        TreeExited = $false
        Drained = $false
        DrainOnly = $false
        FatalConflict = $false
        GuardFailure = $null
        UnsafeResume = $false
        Transport403 = $false
        ForbiddenIds = [Collections.Generic.HashSet[string]]::new()
        AmbiguousIds = [Collections.Generic.HashSet[string]]::new()
        WarningIds = [Collections.Generic.HashSet[string]]::new()
        Warned = [Collections.Generic.HashSet[string]]::new()
        PostprocessError = $false
        PositionKey = $null
        RequestedKey = $null
        Finalized = [Collections.Generic.HashSet[string]]::new()
        Finished = [Collections.Generic.HashSet[string]]::new()
        Unknown = [Collections.Generic.HashSet[string]]::new()
        Cancelled = [Collections.Generic.HashSet[string]]::new()
        VideoIds = [Collections.Generic.Dictionary[string,string]]::new()
        ErrorIds = [Collections.Generic.HashSet[string]]::new()
        UnboundError = $false
        OtherVideoError = $false
        WarningSeen = $false
        Settled = $false
        Items = [System.Collections.Generic.HashSet[string]]::new()
        Success = [System.Collections.Generic.HashSet[string]]::new()
        Failed = [System.Collections.Generic.HashSet[string]]::new()
        Skipped = [System.Collections.Generic.HashSet[string]]::new()
        SelectedByItem = [System.Collections.Generic.Dictionary[string,string]]::new()
        PoTokenRetryCount = 0
        JobFailureCategory = $null
        JobFailureReason = $null
        BrowserCookieErrorReported = $false
        AuthenticationFailureStopRequested = $false
        IsTracker = $false
        TrackerNewIds = [System.Collections.Generic.HashSet[string]]::new()
    }
}

function Test-BrowserCookieDatabaseLocked([string]$Line) {
    if ([string]::IsNullOrWhiteSpace($Line)) { return $false }
    return $Line -match '(?i)((?:could\s+not|failed\s+to|unable\s+to)\s+(?:copy|access|open|read)\s+(?:the\s+)?(?:google\s+)?chrome\s+cookies?\s+database|chrome[^\r\n]*cookies?\s+database[^\r\n]*(?:locked|lock|permission|access\s+denied|copy\s+failed)|(?:permission\s+denied|access\s+is\s+denied|database\s+is\s+locked)[^\r\n]*chrome[^\r\n]*cookies?)'
}

function Get-DownloadItemKey($Item) {
    if ($Item.id -isnot [string] -or $Item.id -notmatch '^[A-Za-z0-9_-]+$' -or $Item.id -eq 'NA' -or
        ($null -ne $Item.playlist_index -and ($Item.playlist_index -is [array] -or $Item.playlist_index -notmatch '^[1-9]\d*$'))) {
        throw '無效的項目識別資訊'
    }
    if ($Item.playlist_index -match '^[1-9]\d*$') { return "playlist:$($Item.playlist_index)" }
    if ($Item.id -and $Item.id -ne 'NA') { return "video:$($Item.id)" }
    throw '缺少項目識別資訊'
}

function Test-SelectedPosition($Statistics, $Position) {
    $range=$Statistics.Range
    if ((!$range.Positions -or $range.Positions -contains [int]$Position) -and $null -ne $Position -and [long]$Position -ge $range.Start -and
        (!$range.End -or [long]$Position -le $range.End)) { return $true }
    $Statistics.OtherVideoError=$true
    $Statistics.InconsistentTotal=$true
    return $false
}

# yt-dlp reports source positions in playlist_index, but numbers its selected run from 1.
function Set-RangeRunTotal($s,$Count) {
    if ($Count -notmatch '^[1-9][0-9]{0,8}$') { return }
    if ($s.ExpectedTotal -and $s.ExpectedTotal -ne [int]$Count) { $s.InconsistentTotal=$true }
    $s.ExpectedTotal=[int]$Count
}

function Register-DownloadStart($s, $key, $item) {
    # Both markers use stdout. A later boundary cannot authorize an earlier start.
    if ($s.Range.Positions -and !$s.BoundaryPositions.Count) { $s.BoundaryInvalid=$true }
    if ($s.BoundaryPositions.Count) {
        $position=$s.BoundaryPositions[$s.BoundaryPositions.Count-1]
        if ($key -cne "playlist:$position" -or $s.SelectedByItem.ContainsKey($key) -or
            $item.n_entries -notmatch '^[1-9][0-9]{0,8}$' -or [int]$item.n_entries -ne $resumeJob.Map.Ids.Count -or
            $item.playlist_count -notmatch '^[1-9][0-9]{0,8}$' -or [int]$item.playlist_count -ne $resumeJob.Map.Total) {
            $s.BoundaryInvalid=$true
        }
    }
    if (!$s.SelectedByItem.ContainsKey($key)) { $s.ActiveKey = $key }
    if ($s.Range) {
        Set-RangeRunTotal $s $item.n_entries
        $pos=[long]$item.playlist_index
        if ($item.playlist_count -match '^[1-9][0-9]{0,8}$') {
            if (($s.ReportedTotal -and $s.ReportedTotal -ne [int]$item.playlist_count) -or
                $pos -gt [int]$item.playlist_count) { $s.InconsistentTotal=$true }
            $s.ReportedTotal=[int]$item.playlist_count
        }
        $ordinal=$pos-$s.Range.Start+1
        if ($s.Range.Positions) { $ordinal=[array]::IndexOf($s.Range.Positions,[int]$pos)+1 }
        if ($s.PositionKey -and $s.PositionKey -ne $key) { $s.InconsistentTotal=$true }
        $source=if ($s.ReportedTotal -and !$s.InconsistentTotal) { "／$($s.ReportedTotal)" }
        $run=if ($s.ExpectedTotal -and !$s.InconsistentTotal) { "／$($s.ExpectedTotal)" }
        if ($resumeJob.Attempt -and !$s.InconsistentTotal) {
            $ordinal=$pos-$resumeJob.Map.First+1
            $run="／$($resumeJob.Map.Ids.Count)"
        }
        $s.RangeProgress="播放清單第 $pos$source 項"
        if (!$s.InconsistentTotal) { $s.RangeProgress += [Environment]::NewLine + "本次進度第 $ordinal$run 項" }
        Write-Log ($s.RangeProgress.Replace([Environment]::NewLine,'，'))
        return
    }
    $reported = if ($item.playlist_count -and $item.playlist_count -ne 'NA') { $item.playlist_count } else { $item.n_entries }
    if ($item.playlist_index -and $reported -match '^[1-9][0-9]{0,8}$') {
        if ($s.ReportedTotal -and $s.ReportedTotal -ne [int]$reported) { $s.InconsistentTotal = $true }
        $s.ReportedTotal = [int]$reported
    }
}

function Resolve-DownloadResults($s, [bool]$Stopped, [bool]$ProcessFailed) {
    if ($s.Settled) { return }
    $s.Settled = $true
    if ($s.JobFailureCategory) { $Stopped = $false; $ProcessFailed = $true }
    foreach ($key in $s.VideoIds.Keys) {
        if ($s.WarningIds.Contains($s.VideoIds[$key]) -and
            @($s.VideoIds.Values | Where-Object { $_ -ceq $s.VideoIds[$key] }).Count -eq 1) {
            [void]$s.Warned.Add($key)
        }
    }
    if ($s.RequestedKey -and $s.Transport403 -and $ProcessFailed -and !$Stopped -and
        $s.Items.Contains($s.RequestedKey) -and !$s.Finished.Contains($s.RequestedKey)) {
        [void]$s.Failed.Add($s.RequestedKey)
    }
    if ($s.WarningSeen -and $s.RequestedKey) { [void]$s.Warned.Add($s.RequestedKey) }
    if (!$s.RequestedKey -and $s.Warned.Count -lt $s.WarningIds.Count) { $s.JobWarning = $true }
    # Enumeration failures affect the job, not an already finalized output.
    if ($s.Range) {
        $source=if ($null -ne $s.ListedCount) { $s.ListedCount } else { $s.ReportedTotal }
        if ($null -ne $source) {
            $last=if ($s.Range.End -and $s.Range.End -lt $source) { $s.Range.End } else { $source }
            $s.RangeCount=if ($s.Range.Positions) { $s.Range.Positions.Count } else { [Math]::Max(0L,([long]$last-$s.Range.Start+1)) }
            if ($s.ExpectedTotal -and $s.ExpectedTotal -ne $s.RangeCount) { $s.InconsistentTotal=$true }
        } elseif ($s.ExpectedTotal) { $s.RangeCount=$s.ExpectedTotal }
        if ($s.Range.End -and $s.RangeCount -gt ($s.Range.End-$s.Range.Start+1)) { $s.InconsistentTotal=$true }
        if ($s.InconsistentTotal -or ($null -ne $s.RangeCount -and
            ($s.Items.Count -gt $s.RangeCount -or ($s.PlaylistFinished -and $s.Items.Count -ne $s.RangeCount)))) {
            $s.OtherVideoError=$true
            $s.RangeCount=$null
            $s.RangeProgress='本次範圍無法確認'
        }
        if ($s.PlaylistFinished -and $s.RangeCount -eq 0 -and !$Stopped -and !$ProcessFailed -and
            !$s.OtherVideoError -and !$s.UnboundError -and !$s.ErrorIds.Count) {
            $s.RangeProgress=if ($source -eq 0) { '播放清單沒有項目。' } else { '指定的起始項目超出播放清單範圍。' }
            Write-Log $s.RangeProgress
        }
    } elseif ($null -ne $s.ListedCount -and $s.ListedCount -ne $s.Items.Count) { $s.OtherVideoError = $true }
    if ($s.RequestedKey -and !$s.Items.Count) {
        [void]$s.Items.Add($s.RequestedKey)
        if ($ProcessFailed -and !$Stopped) { [void]$s.Failed.Add($s.RequestedKey) }
    }
    if ($s.RequestedKey -and ($s.Items.Count -ne 1 -or !$s.Items.Contains($s.RequestedKey))) { $s.UnboundError = $true }
    # Only bind stderr after both streams have drained. Duplicate IDs are ambiguous.
    foreach ($id in $s.ErrorIds) {
        $keys = @($s.Items | Where-Object { $s.VideoIds[$_] -ceq $id })
        if ($keys.Count -eq 1) { [void]$s.Failed.Add($keys[0]) }
        elseif (!$keys.Count) { $s.OtherVideoError = $true }
        else { [void]$s.AmbiguousIds.Add($id); $s.OtherVideoError = $true }
    }
    if (!$s.Items.Count -and !$s.PlaylistFinished -and !$Stopped -and !$s.TrustedExpiry) { $s.UnboundError = $true }
    if ($s.PostprocessError -and $s.SelectedByItem.Count -and $s.Items.Count -eq 1 -and !$s.ErrorIds.Count) {
        foreach ($key in $s.Items) { [void]$s.Failed.Add($key) }
    }
    # Unknown postprocessor failures can invalidate any possible output. A known
    # stop or network failure explains a nonzero exit without erasing earlier work.
    $ambiguous = $s.UnboundError -or ($ProcessFailed -and !$Stopped -and !$s.JobFailureCategory -and !$s.Failed.Count -and !$s.OtherVideoError)
    foreach ($key in $s.Items) {
        if ($s.Failed.Contains($key)) { [void]$s.Skipped.Remove($key); continue }
        if ($s.Skipped.Contains($key) -and !$s.SelectedByItem.ContainsKey($key)) { continue }
        [void]$s.Skipped.Remove($key)
        $uncertain = $ambiguous -or $s.AmbiguousIds.Contains($s.VideoIds[$key]) -or
            ($s.Range.Positions -and ($s.BoundaryInvalid -or !$s.BoundaryVerified))
        if (!$uncertain -and $s.SelectedByItem.ContainsKey($key) -and $s.Finalized.Contains($key) -and $s.Finished.Contains($key)) {
            [void]$s.Success.Add($key)
        } elseif ($Stopped -and !$uncertain -and !$s.Finished.Contains($key) -and !$s.Finalized.Contains($key) -and
            ($s.ActiveKey -ceq $key -or ($s.RequestedKey -ceq $key -and !$s.ActiveKey))) {
            [void]$s.Cancelled.Add($key)
        }
        else { [void]$s.Unknown.Add($key) }
    }
    if (!$s.JobFailureReason -and ($s.OtherVideoError -or $s.UnboundError -or $s.Unknown.Count -or $s.Failed.Count)) {
        $s.JobFailureReason = '下載或後處理失敗，或缺少完整完成證據。'
    }
}

function Get-SourceFormatEvidence($Item) {
    # A present but empty snapshot is an explicit rejection, never a fallback.
    $value = if ($Item.PSObject.Properties['yad_format']) { ,$Item.yad_format } else { ,$Item.format_id }
    if ($value -isnot [string] -and $value -isnot [int] -and $value -isnot [long]) { return '' }
    if ($value -isnot [string] -and $value -le 0) { return '' }
    if ($value -cnotmatch '\A[A-Za-z0-9_-][A-Za-z0-9_.-]{0,31}\z' -or $value -in 'NA','none','unknown','null','0') { return '' }
    return [string]$value
}

function Write-PreferredFormatSelectionLog([string]$Line, $Statistics = $null) {
    $prefix = '__YAD_PREFERRED_FORMAT__'
    if (-not $Line.StartsWith($prefix, [System.StringComparison]::Ordinal)) {
        Write-Log $Line -ProcessOutput
        return
    }

    try {
        $item = $Line.Substring($prefix.Length) | ConvertFrom-Json
        $position = if ($item.playlist_index -match '^[1-9]\d*$') { [string]$item.playlist_index }
        $total = if ($item.playlist_count -match '^[1-9]\d*$') { [string]$item.playlist_count } elseif (!$Statistics.Range -and $item.n_entries -match '^[1-9]\d*$') { [string]$item.n_entries }
        $label = if ($position -and $total) { "[$position/$total] " } elseif ($position) { "[$position] " } else { '' }
        $audioIds = @($item.formats | Where-Object {
            $_.vcodec -eq 'none' -and $_.acodec -and $_.acodec -ne 'none'
        } | ForEach-Object { [string]$_.format_id })
        $available = @('774', '141', '251') | Where-Object { $audioIds -contains $_ }
        $availableText = if ($available.Count) { $available -join '、' } elseif ($audioIds.Count) { '無' } else { '未提供清單' }
        Write-Log "$($label)可用優先格式：$availableText"

        $selectedId = Get-SourceFormatEvidence $item
        if ($Statistics) {
            $key = Get-DownloadItemKey $item
            if ($Statistics.Range -and !(Test-SelectedPosition $Statistics $item.playlist_index)) { return }
            [void]$Statistics.Items.Add($key)
            if ($Statistics.VideoIds.ContainsKey($key) -and $Statistics.VideoIds[$key] -cne $item.id) {
                $Statistics.UnboundError = $true
                return
            }
            $Statistics.VideoIds[$key] = [string]$item.id
            if ($item.title -is [string]) { $Statistics.ItemTitles[$key]=($item.title -replace '[\p{Cc}\p{Cf}]',' ') }
            $Statistics.SourceLists[$key]=$item.playlist_id
            Register-DownloadStart $Statistics $key $item
            $Statistics.SelectedByItem[$key] = $selectedId
            if ($Statistics.IsTracker -and $item.id -and $Statistics.TrackerNewIds.Add([string]$item.id)) {
                Write-Log "[Tracker] New item detected: $($item.id)"
            }
            $reportedTotal = if ($item.playlist_count -and $item.playlist_count -ne 'NA') { [int]$item.playlist_count } elseif ($item.n_entries -and $item.n_entries -ne 'NA') { [int]$item.n_entries } else { 1 }
            if (!$Statistics.Range -and $reportedTotal -gt $Statistics.ExpectedTotal) { $Statistics.ExpectedTotal = $reportedTotal }
        }
        # before_dl reports the source and planned handling, not a finished file.
        $shownId = if ($selectedId -match '^[\w.-]+$' -and $selectedId -notin 'NA','unknown','none','null') { $selectedId } else { '未知' }
        Write-Log "$($label)實際來源格式：$shownId"
        if ($item.ext -eq 'webm' -and $item.acodec -eq 'opus') {
            Write-Log "$($label)預計輸出格式：Opus。保留原始音訊，僅轉換容器。"
        } elseif ($item.ext -eq 'm4a' -and $item.acodec -match '^(aac|mp4a)(\.|$)') {
            Write-Log "$($label)預計輸出格式：M4A，保留原始 AAC。"
        } elseif ($item.ext -eq 'opus' -and $item.acodec -eq 'opus') {
            Write-Log "$($label)預計輸出格式：Opus，保留原始音訊。"
        } else {
            Write-Log "$($label)音訊處理：保留原始音訊。"
        }
    } catch {
        if ($Statistics) { $Statistics.UnboundError = $true }
        Write-Log '[Selection] 無法解析每首格式選擇紀錄。'
    }
}

function Write-DownloadProcessLine([string]$Line, [bool]$PreserveSource, $Statistics) {
    if ($Statistics.Settled) { return }
    if ($Line -cmatch '^__YAD_PLAYLIST_FINISHED__(\{.*\})$') {
        try {
            $list = $Matches[1] | ConvertFrom-Json -ErrorAction Stop
            if ($Statistics.Range -and $null -eq $list.playlist_count -and $list.id -is [string] -and $list.id) {
                # An extractor may know only the selected count. Do not invent a source total.
                Set-RangeRunTotal $Statistics $list.n_entries
                if (!$Statistics.Items.Count) { $Statistics.OtherVideoError=$true }
                $Statistics.ActiveKey=$null
                $Statistics.PlaylistFinished=$true
                return
            }
            if ($list.id -isnot [string] -or !$list.id -or $list.playlist_count -isnot [long] -and $list.playlist_count -isnot [int] -or $list.playlist_count -lt 0) { throw 'invalid playlist' }
            if ($Statistics.Range) { Set-RangeRunTotal $Statistics $list.n_entries }
            if (($null -ne $Statistics.ReportedTotal -and $Statistics.ReportedTotal -ne $list.playlist_count) -or
                ($null -ne $Statistics.ListedCount -and $Statistics.ListedCount -ne $list.playlist_count)) {
                $Statistics.InconsistentTotal = $true
                $Statistics.OtherVideoError = $true
            }
            $Statistics.ActiveKey = $null
            $Statistics.ListedCount = $list.playlist_count
            $Statistics.PlaylistFinished = $true
        } catch { $Statistics.UnboundError = $true }
        return
    }
    if (Test-BrowserCookieDatabaseLocked $Line) {
        $Statistics.JobFailureCategory = 'BrowserCookieDatabaseLocked'
        $Statistics.JobFailureReason = 'Chrome Cookie database 無法存取'
        if (-not $Statistics.BrowserCookieErrorReported) {
            $Statistics.BrowserCookieErrorReported = $true
            Write-Log '[Auth Error] 無法讀取 Chrome Cookie 資料庫。'
            Write-Log '[Auth Error] Chrome 可能仍在執行並鎖定 Cookies database。'
            Write-Log '[Auth Error] 請完全關閉 Chrome（包含背景 chrome.exe）後再重試。'
            Write-Log '[Auth Error] 或改用匯出的 cookies.txt。'
        }
    }
    if ($Line.StartsWith('__YAD_PREFERRED_FORMAT__', [System.StringComparison]::Ordinal)) {
        Write-PreferredFormatSelectionLog $Line $Statistics
        return
    }
    if ($Line.StartsWith('__YAD_ITEM_START__', [System.StringComparison]::Ordinal)) {
        try {
            $item = $Line.Substring('__YAD_ITEM_START__'.Length) | ConvertFrom-Json
            $key = Get-DownloadItemKey $item
            if ($Statistics.Range -and !(Test-SelectedPosition $Statistics $item.playlist_index)) { return }
            [void]$Statistics.Items.Add($key)
            if ($Statistics.VideoIds.ContainsKey($key) -and $Statistics.VideoIds[$key] -cne $item.id) {
                $Statistics.UnboundError = $true
                return
            }
            $Statistics.VideoIds[$key] = [string]$item.id
            $selectedId = Get-SourceFormatEvidence $item
            if ($item.title -is [string]) { $Statistics.ItemTitles[$key]=($item.title -replace '[\p{Cc}\p{Cf}]',' ') }
            $Statistics.SourceLists[$key]=$item.playlist_id
            Register-DownloadStart $Statistics $key $item
            $Statistics.SelectedByItem[$key] = $selectedId
            if (!$PreserveSource -and $selectedId -match '^[\w.-]+$' -and $selectedId -ne 'NA') {
                Write-Log "實際來源格式：$selectedId"
            }
            if ($Statistics.IsTracker -and $item.id -and $Statistics.TrackerNewIds.Add([string]$item.id)) {
                Write-Log "[Tracker] New item detected: $($item.id)"
            }
            $reportedTotal = if ($item.playlist_count -and $item.playlist_count -ne 'NA') { [int]$item.playlist_count } elseif ($item.n_entries -and $item.n_entries -ne 'NA') { [int]$item.n_entries } else { 1 }
            if (!$Statistics.Range -and $reportedTotal -gt $Statistics.ExpectedTotal) { $Statistics.ExpectedTotal = $reportedTotal }
        } catch { $Statistics.UnboundError = $true; Write-Log '[Summary] 無法解析項目開始紀錄。' }
        return
    }
    if ($Line -cmatch '^ERROR: YAD (?:destination already exists|unsupported audio format|missing title) (\{.*\})$') {
        try {
            $item = $Matches[1] | ConvertFrom-Json -ErrorAction Stop
            $key = Get-DownloadItemKey $item
            if ($Statistics.Range -and !(Test-SelectedPosition $Statistics $item.playlist_index)) { return }
            if (($Statistics.RequestedKey -and $Statistics.RequestedKey -cne $key) -or
                ($Statistics.VideoIds.ContainsKey($key) -and $Statistics.VideoIds[$key] -cne $item.id) -or
                @($item.PSObject.Properties.Name | Where-Object { $_ -notin 'id','playlist_index' }).Count) {
                throw 'invalid rejection'
            }
            $Statistics.VideoIds[$key] = $item.id
            [void]$Statistics.Items.Add($key)
            [void]$Statistics.Failed.Add($key)
        } catch { $Statistics.UnboundError = $true }
        Write-Log $Line -ProcessOutput
        return
    }
    if ($Line -cmatch '^__YAD_(FINALIZED|ITEM_SUCCESS|OUTPUT_FAILED)__(\{.*\})$') {
        try {
            $phase = $Matches[1]
            $item = $Matches[2] | ConvertFrom-Json
            if ($phase -ne 'ITEM_SUCCESS' -and @($item.PSObject.Properties.Name | Where-Object { $_ -notin 'id','playlist_index' }).Count) {
                $Statistics.UnboundError = $true
                return
            }
            $key = Get-DownloadItemKey $item
            if ($Statistics.Range -and !(Test-SelectedPosition $Statistics $item.playlist_index)) { return }
            if (!$item.id -or $Statistics.VideoIds[$key] -cne $item.id) { $Statistics.UnboundError = $true; return }
            if ($phase -eq 'OUTPUT_FAILED') {
                if ($Statistics.Failed.Add($key)) { Write-Log '必要的輸出處理失敗，請檢查檔案權限及音訊標籤。' }
            }
            elseif ($phase -eq 'FINALIZED') { [void]$Statistics.Finalized.Add($key) }
            else { [void]$Statistics.Finished.Add($key) }
        } catch { $Statistics.UnboundError = $true }
        return
    }
    if ($Line -match '^\[download\]\s+Downloading item\s+(\d+)\s+of\s+(\d+)') {
        if ($Statistics.Range) {
            $pos=[long]$Statistics.Range.Start+[long]$Matches[1]-1
            if ($Statistics.Range.Positions) { $pos=$Statistics.Range.Positions[([int]$Matches[1]-1)] }
            Set-RangeRunTotal $Statistics $Matches[2]
            if (!(Test-SelectedPosition $Statistics $pos)) {
                $Statistics.PositionKey=$null
                $Statistics.ActiveKey=$null
                return
            }
            $Statistics.PositionKey="playlist:$pos"
            if ($Statistics.ActiveKey -ne $Statistics.PositionKey) {
                $Statistics.ActiveKey=$null
                $Statistics.RangeProgress=$null
            }
            return
        }
        $Statistics.PositionKey = "playlist:$($Matches[1])"
        if ($Statistics.ActiveKey -ne $Statistics.PositionKey) { $Statistics.ActiveKey = $null }
        if ($Statistics.ReportedTotal -and $Statistics.ReportedTotal -ne [int]$Matches[2]) { $Statistics.InconsistentTotal = $true }
        $Statistics.ReportedTotal = [int]$Matches[2]
        $Statistics.ExpectedTotal = [Math]::Max($Statistics.ExpectedTotal,[int]$Matches[2])
    }
    if ($Line -match '^\[download\] .+ has already been (?:downloaded|recorded in the archive)\s*$') {
        # Archive filtering can precede position announcements. Each occurrence
        # represents a playlist entry, including repeated IDs.
        $skipKey = if ($Line -match '^\[download\] [\w-]+: .* has already been recorded in the archive\s*$' -and !$Statistics.RequestedKey) {
            $Statistics.ArchiveSkips++
            "archive:$($Statistics.ArchiveSkips)"
        } elseif ($Statistics.PositionKey) { $Statistics.PositionKey } else { $Statistics.RequestedKey }
        $Statistics.ActiveKey = $null
        if ($Statistics.Range -and $skipKey -notlike 'playlist:*') {
            $Statistics.OtherVideoError=$true
            return
        }
        if ($skipKey) {
            [void]$Statistics.Items.Add($skipKey)
            [void]$Statistics.Skipped.Add($skipKey)
        } else { $Statistics.UnboundError = $true }
    }
    if ($Line -match '^WARNING:|^\[download\].*Skipping fragment') { $Statistics.WarningSeen = $true }
    if ($Line -match '^WARNING:\s+\[youtube\]\s+([\w-]+):') { [void]$Statistics.WarningIds.Add($Matches[1]) }
    elseif ($Line -match '^WARNING:|^\[download\].*Skipping fragment') { $Statistics.JobWarning = $true }
    if ($Line -match '^ERROR:\s+\[youtube\]\s+([\w-]+):') {
        $errorId = $Matches[1]
        if ($Line -match '\bHTTP (?:Error |status )?403\b.*\bRetrying in \d+(?:\.\d+)?s\b') {
            $Statistics.WarningSeen = $true
            [void]$Statistics.WarningIds.Add($errorId)
            Write-Log '來源暫時拒絕存取（HTTP 403），正在重試。'
            return
        }
        [void]$Statistics.ErrorIds.Add($errorId)
        if ($Line -match '\bHTTP (?:Error |status )?403\b' -and $Line -notmatch '\bRetrying\b') {
            [void]$Statistics.ForbiddenIds.Add($errorId)
        }
    }
    elseif ($Line -match '^ERROR:\s*(?:extraction failed\b|unable to download (?:video data|webpage)|HTTP (?:Error |status )?403\b)') {
        # stderr may trail stdout. Only a single-input process identifies the request.
        $Statistics.OtherVideoError = $true
        if ($Line -match '\bHTTP (?:Error |status )?403\b' -and $Line -notmatch '\bRetrying\b') {
            $Statistics.Transport403=$true
        }
    }
    elseif ($Statistics.Range -and $Line -match '^ERROR:\s+\[[\w:.-]+\]\s+(?:Private\b|Video unavailable\b|This video (?:is private|has been removed)\b)') {
        # Extractor availability errors do not invalidate other finalized outputs.
        $Statistics.OtherVideoError=$true
    }
    elseif ($Line -match '^ERROR:') {
        $Statistics.UnboundError = $true
        if ($Line -match '^ERROR:\s+Postprocessing:') { $Statistics.PostprocessError = $true }
    }
    if ($Line -match '\[PO Token\] Retrying in 2 seconds') { $Statistics.PoTokenRetryCount++ }
    Write-Log $Line -ProcessOutput
}

function Get-DownloadFormatCounts($Statistics) {
    $counts = @{ '774' = 0; '141' = 0; '251' = 0; 'fallback' = 0; 'unknown' = 0 }
    foreach ($key in $Statistics.Success) {
        $selected = if ($Statistics.SelectedByItem.ContainsKey($key)) { $Statistics.SelectedByItem[$key] } else { '' }
        if ($selected -in @('774', '141', '251')) { $counts[$selected]++ }
        elseif ($selected -match '^[\w.-]+$' -and $selected -notin 'NA','unknown','none','null') { $counts['fallback']++ }
        else { $counts['unknown']++ }
    }
    return $counts
}

function Write-DownloadSummary($Statistics, [bool]$Stopped, [bool]$ProcessFailed, [bool]$PlaylistRequested) {
    if ($Statistics.JobFailureCategory) { $Stopped=$false; $ProcessFailed=$true }
    Resolve-DownloadResults $Statistics $Stopped $ProcessFailed
    $total = $Statistics.Items.Count
    Write-Log "已取消：$($Statistics.Cancelled.Count)；無法確認：$($Statistics.Unknown.Count)"
    if ($Statistics.WarningSeen -and $Statistics.Success.Count -and
        (Get-DownloadJobProjection $Statistics $Stopped $ProcessFailed).status -eq 'completed') {
        Write-Log '下載完成，過程中有警告。'
    }
    if ($Statistics.JobFailureCategory) { Write-Log "停止原因：$($Statistics.JobFailureReason)" }
    elseif ($Stopped) { Write-Log '停止原因：使用者已取消。' }
    elseif ($Statistics.JobFailureReason) { Write-Log $Statistics.JobFailureReason }
    if ($Statistics.JobWarning) { Write-Log '工作級警告：有（不另計項目）' }
    if ($Statistics.ExpirySignals -gt 1) { Write-Log "認證失效警告重複 $($Statistics.ExpirySignals-1) 次，已合併。" }
    $counts = Get-DownloadFormatCounts $Statistics
    Write-Log '=============================='
    Write-Log $(if ($Stopped) { '下載已終止' }
        elseif ($Statistics.Unknown.Count) { '部分結果無法確認' }
        elseif ($ProcessFailed -or $Statistics.Failed.Count -or $Statistics.UnboundError -or $Statistics.OtherVideoError) { '下載發生錯誤' }
        else { '下載完成摘要' })
    Write-Log '=============================='
    if ($PlaylistRequested) {
        $reported = if ($null -ne $Statistics.ListedCount) { $Statistics.ListedCount } else { $Statistics.ReportedTotal }
        $remaining = '未知'
        if ($Statistics.Range) {
            $first=$Statistics.Range.Start
            $end=$Statistics.Range.End
            if ($Statistics.Range.Positions) { Write-Log "補下載原始序號：$($Statistics.Range.Spec)" }
            elseif ($end) { Write-Log "下載範圍：第 $first 至 $end 項" }
            else { Write-Log "下載範圍：第 $first 項至最後" }
            if ($Statistics.RangeCount -gt 0 -and $null -ne $reported -and (!$end -or $end -gt $reported)) {
                Write-Log "實際範圍：第 $first 至 $reported 項"
            }
            Write-Log $(if ($null -ne $reported -and !$Statistics.InconsistentTotal) { "播放清單總數：$reported" } else { '播放清單總數：未知' })
            $reported=$Statistics.RangeCount
            Write-Log $(if ($null -ne $reported) { "本次範圍項目：$reported" } else { '本次範圍項目：未知' })
        }
        if ($null -ne $reported -and !$Statistics.InconsistentTotal -and $reported -ge $total) {
            if (!$Statistics.Range) { Write-Log "播放清單總數：$reported" }
            $first=if ($Statistics.Range) { $Statistics.Range.Start } else { 1 }
            if (($Statistics.PlaylistFinished -or ($Statistics.Range -and $Stopped)) -and $reported -eq $total) { $remaining=0 }
            elseif ($Stopped -and $Statistics.Cancelled.Count -eq 1 -and $Statistics.ActiveKey -eq "playlist:$([long]$first+$total-1)" -and
                $Statistics.PositionKey -eq $Statistics.ActiveKey -and !$Statistics.ArchiveSkips) {
                # Only an uninterrupted prefix ending at the cancelled position identifies the tail.
                $remaining=$reported-$total
                for ($i=1; $i -le $total; $i++) {
                    if (!$Statistics.Items.Contains("playlist:$([long]$first+$i-1)")) { $remaining='未知'; break }
                }
            }
        } elseif (!$Statistics.Range) { Write-Log '播放清單總數：未知' }
        if ($null -ne $Statistics.VerifiedRemaining) { $remaining=$Statistics.VerifiedRemaining }
        Write-Log "未執行：$remaining"
    }
    Write-Log "已辨識項目：$total"

    Write-Log "成功：$($Statistics.Success.Count)"
    Write-Log "774：$($counts['774'])"
    Write-Log "141：$($counts['141'])"
    Write-Log "251：$($counts['251'])"
    Write-Log "其他來源音訊：$($counts['fallback'])"
    Write-Log "來源格式未知：$($counts['unknown'])"
    Write-Log "有警告的項目：$($Statistics.Warned.Count)"
    Write-Log "失敗：$($Statistics.Failed.Count)"
    Write-Log "跳過：$($Statistics.Skipped.Count)"

    Write-Log "PO Token Retry：$($Statistics.PoTokenRetryCount)"
    Write-Log '=============================='
}

function Get-DownloadJobProjection($Statistics, [bool]$Stopped, [bool]$ProcessFailed) {
    if ($Statistics.JobFailureCategory) { $Stopped = $false; $ProcessFailed = $true }
    $success = !$Stopped -and !$ProcessFailed -and !$Statistics.Failed.Count -and !$Statistics.Unknown.Count -and !$Statistics.UnboundError -and !$Statistics.OtherVideoError
    $status = if ($Stopped) { 'cancelled' } elseif (-not $success) { 'failed' } else { 'completed' }
    # Retain result-envelope compatibility without any naming runtime or settings.
    return [pscustomobject]@{
        status=$status; requires_attention=$false; rename_errors=0
        missing_rename_results=$false; download_success=$success
    }
}

function Write-TrackedPlaylistSummary($Configuration, $Statistics, [bool]$Stopped, [bool]$ProcessFailed) {
    if ($Statistics.JobFailureReason -or $ProcessFailed) { Write-Log '[Tracker] Archive 可能已有紀錄，重試可能跳過。請核對輸出。' }
    if ($Statistics.Items.Count -eq 0 -and $ProcessFailed) {
        Write-Log '[Tracker] Check failed before playlist processing'
        if ($Statistics.JobFailureReason) { Write-Log "[Tracker] Reason: $($Statistics.JobFailureReason)" }
        return
    }
    if (-not $Statistics.JobFailureReason -and -not $Stopped -and -not $ProcessFailed -and $Statistics.Success.Count -eq 0 -and $Statistics.Failed.Count -eq 0) {
        Write-Log '[Tracker] No new videos found.'
    } else {
        Write-Log "[Tracker] New downloaded: $($Statistics.Success.Count)"
    }
    $counts = Get-DownloadFormatCounts $Statistics
    Write-Log '=============================='
    Write-Log '播放清單追蹤摘要'
    Write-Log '=============================='
    Write-Log "播放清單：$($Configuration.playlist_title)"
    Write-Log "原有/已跳過：$($Statistics.Skipped.Count)"
    Write-Log "新下載：$($Statistics.Success.Count)"
    Write-Log "失敗：$($Statistics.Failed.Count)"
    Write-Log "774：$($counts['774'])"
    Write-Log "141：$($counts['141'])"
    Write-Log "251：$($counts['251'])"
    Write-Log "其他來源音訊：$($counts.fallback)；來源格式未知：$($counts.unknown)"
    Write-Log '=============================='
}

function Close-DownloadJob {
    if ($Script:DownloadJobHandle -ne [IntPtr]::Zero) {
        [YtAudioDownloader.DownloadProcessController]::CloseJob($Script:DownloadJobHandle)
        $Script:DownloadJobHandle = [IntPtr]::Zero
    }
}

function Suspend-DownloadProcess {
    if ($Script:DownloadState -ne 'Running') { return $false }
    if (-not $Script:ActiveProcess -or $Script:ActiveProcess.HasExited) { return $false }
    try {
        $Script:SuspendedDownloadPids = @(
            [YtAudioDownloader.DownloadProcessController]::SuspendTree($Script:ActiveProcess.Id)
        )
        $Script:DownloadState = 'Paused'
        $cancelButton.Text = '已暫停'
        Write-Log '使用者已暫停下載。'
        return $true
    } catch {
        $Script:SuspendedDownloadPids = @()
        $Script:DownloadState = 'Running'
        $cancelButton.Text = '停止'
        Write-Log "無法暫停下載程序。"
        return $false
    }
}

function Resume-DownloadProcess {
    if ($Script:DownloadState -ne 'Paused') { return $false }
    try {
        if (-not $Script:ActiveProcess -or $Script:ActiveProcess.HasExited) {
            throw 'yt-dlp process 已經結束。'
        }
        [YtAudioDownloader.DownloadProcessController]::ResumeProcesses(
            [int[]]$Script:SuspendedDownloadPids
        )
        $Script:SuspendedDownloadPids = @()
        $Script:DownloadState = 'Running'
        $cancelButton.Text = '停止'
        Write-Log '使用者已繼續下載。'
        return $true
    } catch {
        Write-Log "無法繼續下載程序。"
        return $false
    }
}

function Stop-DownloadProcessTree {
    if ($Script:DownloadState -eq 'Stopping' -or $Script:DownloadState -eq 'Idle') { return }
    if (-not $Script:ActiveProcess -or $Script:ActiveProcess.HasExited) { return }
    $previousState = $Script:DownloadState
    $Script:DownloadState = 'Stopping'
    $Script:DownloadCancelled = $true
    $cancelButton.Text = '結束中…'
    $cancelButton.Enabled = $false
    Write-Log '使用者要求終止下載。'
    if ($previousState -eq 'Paused') {
        [YtAudioDownloader.DownloadProcessController]::ResumeProcesses([int[]]$Script:SuspendedDownloadPids)
        $Script:SuspendedDownloadPids=@()
    }
    Write-Log '正在終止目前的下載程序…'
    $terminated = $false
    try {
        if ($Script:DownloadJobHandle -ne [IntPtr]::Zero) {
            [YtAudioDownloader.DownloadProcessController]::TerminateJobAndTree(
                $Script:DownloadJobHandle,
                $Script:ActiveProcess.Id
            )
            $terminated = $true
        } elseif ($Script:ActiveProcess -and -not $Script:ActiveProcess.HasExited) {
            [YtAudioDownloader.DownloadProcessController]::TerminateTree($Script:ActiveProcess.Id)
            $terminated = $true
        }
    } catch {
        Write-Log "[Download] 無法終止下載程序樹。"
        if ($Script:ActiveProcess -and -not $Script:ActiveProcess.HasExited) {
            try {
                [YtAudioDownloader.DownloadProcessController]::TerminateTree($Script:ActiveProcess.Id)
                $terminated = $true
            }
            catch { Write-Log "[Download] 再次終止下載程序失敗。" }
        }
    }
    if (-not $terminated -and $Script:ActiveProcess -and -not $Script:ActiveProcess.HasExited) {
        $Script:DownloadCancelled = $false
        $Script:DownloadState = $previousState
        $cancelButton.Text = if ($previousState -eq 'Paused') { '已暫停' } else { '停止' }
        $cancelButton.Enabled = $true
    }
}

function Drain-DownloadProcessOutput($Context) {
    if (!$Context -or !$Context.LoggedProcess -or $Context.Statistics.Settled) { return }
    $queuedLine = $null
    while ($Context.LoggedProcess.Lines.TryDequeue([ref]$queuedLine)) {
        $tagged=$Context.LoggedProcess.TagDiagnostics
        $expiry=$false
        if ($tagged) {
            $stderr=$queuedLine.StartsWith('E')
            $queuedLine=$queuedLine.Substring(1)
            if ($queuedLine.StartsWith('__YAD_BOUNDARY__',[StringComparison]::Ordinal)) {
                $ledger=$Context.Statistics.BoundaryPositions
                if ($stderr -or $queuedLine -cnotmatch '\A__YAD_BOUNDARY__([1-9][0-9]{0,8})\z' -or $ledger.Count -ge 1500) {
                    $Context.Statistics.BoundaryInvalid=$true
                } else { $ledger.Add([int]$Matches[1]) }
                continue
            }
            $expiry=$stderr -and [string]::Equals($queuedLine,'WARNING: [youtube] The provided YouTube account cookies are no longer valid. They have likely been rotated in the browser as a security measure. For tips on how to effectively export YouTube cookies, refer to  https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies .',[StringComparison]::Ordinal)
            # Unknown diagnostic versions must still stop, but cannot authorize another export.
            if (!$expiry -and $stderr -and $queuedLine -match '^(?:WARNING|ERROR): (?:\[youtube(?::tab)?\] )?(?:[A-Za-z0-9_-]{11}: )?The provided YouTube account cookies are no longer valid\b') {
                $Context.Statistics.UnsafeResume=$true
                $Context.Statistics.FatalConflict=$true
                $Context.Statistics.JobFailureCategory='AuthenticationExpired'
                $Context.Statistics.JobFailureReason='收到 Cookie 失效提示，但無法確認格式。已停止，請檢查登入狀態。'
                continue
            }
            if ($expiry) {
                if ($Context.Statistics.JobFailureCategory -and $Context.Statistics.JobFailureCategory -ne 'AuthenticationExpired') {
                    $Context.Statistics.UnsafeResume=$true
                    $Context.Statistics.FatalConflict=$true
                }
                if ($resumeJob -and !$Context.Statistics.TrustedExpiry) {
                    Write-DownloadTiming 'ElapsedSinceCookieExport' $resumeJob.SinceExport
                    Write-DownloadTiming 'ElapsedSinceLoginValidation' $resumeJob.SinceValidation
                    Write-DownloadTiming 'ElapsedSinceDownloadStart' $Context.ItemClock
                }
                $Context.Statistics.TrustedExpiry=$true
            }
            if ($queuedLine -match '^(?:\[Source\w+\]\s+)?__YAD_(UNSAFE_PLAYLIST|RESIDUAL)__$') {
                $Context.Statistics.GuardFailure=if ($Matches[1] -eq 'RESIDUAL') {'ResidualConflict'} else {'PlaylistChanged'}
                $Context.Statistics.UnsafeResume=$true
                $Context.Statistics.JobFailureCategory='UnsafeResume'
                $Context.Statistics.JobFailureReason=if ($Matches[1] -eq 'RESIDUAL') {
                    if ($Context.Statistics.Range.Positions) { '補下載發現檔案衝突或無法排除殘留，已停止並保留原檔。' }
                    else { '重新認證已通過，但接續時發現檔案衝突或無法排除殘留檔案。請檢查輸出資料夾，原檔已保留。' }
                } else { '播放清單項目與快照不符，已停止。請核對清單順序。' }
                Write-Log $Context.Statistics.JobFailureReason
                continue
            }
            if ($queuedLine -match '^(__YAD_OUTPUT_FAILED__|ERROR:\s+Postprocessing)') { $Context.Statistics.UnsafeResume=$true }
        }
        if ($Context.FirstFormatClock -and $queuedLine -match '^__YAD_(?:PREFERRED_FORMAT|ITEM_START)__') {
            Write-DownloadTiming 'ResolveToBeforeDownload' $Context.FirstFormatClock
            $Context.FirstFormatClock = $null
        }
        $stats = $Context.Statistics
        if ($Context.Authentication.Mode -and $Context.Authentication.Mode -ne 'None' -and
            ($expiry -or (!$tagged -and $queuedLine -match '^(?:WARNING|ERROR):.*provided YouTube account cookies are no longer valid\b'))) {
            $stats.JobFailureCategory = 'AuthenticationExpired'
            $stats.JobFailureReason = if ($tagged) { '下載程序回報本次認證資料已失效，正在停止下載並保留已完成的結果。' } else { '帳號 Cookie 已失效，已停止下載。請重新登入後再試。' }
            if ($queuedLine -match '^WARNING:') { $stats.WarningSeen = $true; $stats.JobWarning = $true }
            if (!$expiry -and $queuedLine -match '^ERROR:\s+\[youtube\]\s+([\w-]+):') {
                [void]$stats.ErrorIds.Add($Matches[1])
            }
            $stats.ExpirySignals++
            if ($stats.ExpirySignals -gt 1) { continue }
            Write-Log $stats.JobFailureReason
            if ($Script:ActiveProcess -and !$Script:ActiveProcess.HasExited) { Stop-DownloadForAuthenticationFailure $Context }
            continue
        }
        if (($Context.Authentication.Mode -and $Context.Authentication.Mode -ne 'None' -and
            $queuedLine -match '^(?:WARNING|ERROR):.*(?:(?:could not|failed to|unable to) (?:load|read|decrypt|copy|find).{0,90}cooki|does not look like a Netscape format cookies file|failed to decrypt with DPAPI)') -or
            ($Context.VideoBatch -and $Context.Authentication.Mode -ne 'None' -and $queuedLine -match '^(?:WARNING|ERROR):.*sign in to confirm you.re not a bot')) {
            if (!$stats.JobFailureCategory) {
                $stats.JobFailureCategory = 'BatchAuthentication'
                $stats.JobFailureReason = '認證資料無法使用，已停止下載。請檢查登入設定。'
            }
        }
        if ($Context.VideoBatch -and $Context.PreserveSource -and
            $queuedLine -match '(?i)^ERROR:.*(?:PO Token|bgutil|127\.0\.0\.1:4416|localhost:4416)') {
            Stop-DownloadForProviderFailure $Context 'PO Token Provider 無法繼續，已停止批次。'
        }
        if ($queuedLine -match '^__YAD_(?:PREFERRED_FORMAT|ITEM_START)__|^\[download\] Downloading item ') {
            $Script:LogProgressBucket = $null
            Set-DownloadPhase '準備音訊' -NewItem
        } elseif ($queuedLine -match '^\[download\]\s+(?:Destination:|\d+(?:\.\d+)?%)') {
            if ($Script:LastDownloadPhase -ne '下載中') { Set-DownloadPhase '下載中' }
        } elseif ($queuedLine -match '^\[(?:ExtractAudio|Metadata|EmbedThumbnail|VideoRemuxer|Fixup\w*|SourceMetadata\w*)\]') {
            Set-DownloadPhase '處理音訊與標籤'
        }
        Write-DownloadProcessLine $queuedLine $Context.PreserveSource $stats
        if (!$stats.JobFailureCategory -and $stats.ForbiddenIds.Count -ge 3 -and
            $queuedLine -match '^(?:ERROR:|__YAD_(?:ITEM_START|PREFERRED_FORMAT)__)') {
            # Require consecutive source positions and unique IDs. Server errors
            # with no identity, fragment warnings and duplicate retries cannot vote.
            $run = 0; $last = -1
            foreach ($pos in @($stats.VideoIds.Keys | Where-Object { $_ -like 'playlist:*' } |
                ForEach-Object { [int]$_.Substring(9) } | Sort-Object)) {
                $id = $stats.VideoIds["playlist:$pos"]
                if (!$stats.ForbiddenIds.Contains($id) -or
                    @($stats.VideoIds.Values | Where-Object { $_ -ceq $id }).Count -ne 1) { $run=0; continue }
                $run = if ($pos -eq $last + 1) { $run+1 } else { 1 }
                $last = $pos
                if ($run -ge 3) {
                    $stats.JobFailureCategory='Consecutive403'
                    $stats.JobFailureReason='連續三個不同項目回報 HTTP 403，已停止下載。請檢查網路與存取權限。'
                    break
                }
            }
        }
    }
}

function Start-ProviderHealthPing($Context, [bool]$IsRetry) {
    try {
        if ($Script:PoTokenProviderProcess -and [YtAudioDownloader.DownloadProcessController]::LoopbackOwner(4416) -ne $Script:PoTokenProviderProcess.Process.Id) {
            throw 'Provider ownership changed'
        }
        $request = [System.Net.HttpWebRequest]::Create($Context.ProviderSession.BaseUrl.TrimEnd('/') + '/ping')
        $request.AllowAutoRedirect = $false
        $request.Method = 'GET'
        $request.Timeout = 3000
        $request.ReadWriteTimeout = 3000
        $Context.HealthRequest = $request
        $Context.HealthIsRetry = $IsRetry
        $Context.HealthStarted = Get-Date
        $Context.HealthAsync = $request.BeginGetResponse($null, $null)
    } catch {
        $Context.HealthRequest = $null
        $Context.HealthAsync = $null
        Complete-ProviderHealthPing $Context $false
    }
}

function Stop-DownloadForProviderFailure($Context, [string]$Message) {
    if ($Context.ProviderFailure) { return }
    $Context.ProviderFailure = $Message
    Write-Log "[PO Token] ERROR: $Message"
    $Script:DownloadState = 'Stopping'
    $cancelButton.Text = '結束中…'
    $cancelButton.Enabled = $false
    try {
        if ($Script:DownloadJobHandle -ne [IntPtr]::Zero) {
            [YtAudioDownloader.DownloadProcessController]::TerminateJobAndTree(
                $Script:DownloadJobHandle,
                $Script:ActiveProcess.Id
            )
        } elseif ($Script:ActiveProcess -and -not $Script:ActiveProcess.HasExited) {
            [YtAudioDownloader.DownloadProcessController]::TerminateTree($Script:ActiveProcess.Id)
        }
    } catch {
        Write-Log "[Download] 無法終止下載程序樹。"
    }
}

function Stop-DownloadForAuthenticationFailure($Context) {
    if ($Context.Statistics.AuthenticationFailureStopRequested) { return }
    $Context.Statistics.AuthenticationFailureStopRequested = $true
    $Script:DownloadState = 'Stopping'
    $cancelButton.Text = '結束中…'
    $cancelButton.Enabled = $false
    try {
        if ($Script:DownloadJobHandle -ne [IntPtr]::Zero) {
            [YtAudioDownloader.DownloadProcessController]::TerminateJobAndTree(
                $Script:DownloadJobHandle,
                $Script:ActiveProcess.Id
            )
        } elseif ($Script:ActiveProcess -and -not $Script:ActiveProcess.HasExited) {
            [YtAudioDownloader.DownloadProcessController]::TerminateTree($Script:ActiveProcess.Id)
        }
    } catch {
        Write-Log '無法透過工作物件停止下載，正在嘗試終止受控程序。'
        if ($Script:ActiveProcess -and !$Script:ActiveProcess.HasExited) {
            try { [YtAudioDownloader.DownloadProcessController]::TerminateTree($Script:ActiveProcess.Id) }
            catch { Write-Log '無法確認下載程序已退出，將繼續持有使用鎖。' }
        }
    }
}

function Complete-ProviderHealthPing($Context, [bool]$Succeeded) {
    $wasRetry = [bool]$Context.HealthIsRetry
    $Context.HealthRequest = $null
    $Context.HealthAsync = $null
    $Context.HealthStarted = $null
    if ($Succeeded) {
        if ($wasRetry) { Write-Log '[PO Token] Retry successful' }
        $Context.HealthIsRetry = $false
        $Context.RetryAt = $null
        $Context.NextHealthCheck = (Get-Date).AddSeconds(5)
        return
    }
    if (-not $wasRetry) {
        Write-Log '[PO Token] Temporary provider error: localhost /ping failed'
        Write-Log '[PO Token] Retrying in 2 seconds...'
        $Context.Statistics.PoTokenRetryCount++
        $Context.RetryAt = (Get-Date).AddSeconds(2)
        return
    }
    Write-Log '[PO Token] Retry failed'
    Write-Log '[PO Token] Continuing according to existing error handling'
    Stop-DownloadForProviderFailure $Context 'PO Token provider 在播放清單下載期間無法通過 /ping 健康檢查；下載已停止，不會降級成 Auto client。'
}

function Update-ProviderHealth($Context) {
    if (-not $Context.PreserveSource -or $Context.ProviderFailure) { return }
    Drain-PoTokenProviderOutput
    if ($Script:PoTokenProviderProcess -and $Script:PoTokenProviderProcess.Process.HasExited) {
        Stop-DownloadForProviderFailure $Context "PO Token provider 在播放清單下載期間意外結束（exit code $($Script:PoTokenProviderProcess.Process.ExitCode)）；下載已停止，不會降級成 Auto client。"
        return
    }

    $now = Get-Date
    if ($Context.HealthAsync) {
        if (-not $Context.HealthAsync.IsCompleted -and ($now - $Context.HealthStarted).TotalSeconds -lt 4) { return }
        $succeeded = $false
        try {
            if (-not $Context.HealthAsync.IsCompleted) {
                $Context.HealthRequest.Abort()
            } else {
                $response = $Context.HealthRequest.EndGetResponse($Context.HealthAsync)
                try { $succeeded = [int]$response.StatusCode -ge 200 -and [int]$response.StatusCode -lt 300 }
                finally { $response.Close() }
            }
        } catch { $succeeded = $false }
        Complete-ProviderHealthPing $Context $succeeded
        return
    }
    if ($Context.RetryAt) {
        if ($now -ge $Context.RetryAt) { Start-ProviderHealthPing $Context $true }
        return
    }
    if ($now -ge $Context.NextHealthCheck) { Start-ProviderHealthPing $Context $false }
}

function Complete-VideoBatchItem($Context, [bool]$ProcessFailed) {
    $batch = $Context.VideoBatch
    $key = $Context.VideoKey
    $item = $Context.Statistics
    Resolve-DownloadResults $item $Script:DownloadCancelled $ProcessFailed
    if (!$item.JobFailureCategory -and !$Script:DownloadCancelled -and
        ($item.Transport403 -or $item.ForbiddenIds.Contains($key.Substring(6))) -and
        !$item.Success.Count -and !$item.Skipped.Count -and $Script:ActiveProcess.ExitCode -ne 0) {
        [void]$batch.Denied.Add($key)
        if ($batch.Denied.Count -ge 3) {
            $item.JobFailureCategory='Consecutive403'
            $item.JobFailureReason='連續三個不同項目回報 HTTP 403，已停止下載。請檢查網路與存取權限。'
        }
    } else { $batch.Denied.Clear() }
    if ($item.WarningSeen) { $batch.Statistics.WarningSeen = $true }
    if ($item.JobWarning) { $batch.Statistics.JobWarning=$true }
    if ($item.JobFailureCategory) {
        $batch.Statistics.JobFailureCategory=$item.JobFailureCategory
        $batch.Statistics.JobFailureReason=$item.JobFailureReason
        $batch.Statistics.ExpirySignals=$item.ExpirySignals
    }
    if ($item.Warned.Contains($key)) { [void]$batch.Statistics.Warned.Add($key) }
    $result = if ($item.Failed.Contains($key)) {
        [void]$batch.Statistics.Failed.Add($key)
        '失敗'
    } elseif ($item.Skipped.Contains($key)) {
        [void]$batch.Statistics.Skipped.Add($key)
        '跳過'
    } elseif ($item.Success.Contains($key)) {
        [void]$batch.Statistics.Success.Add($key)
        $batch.Statistics.SelectedByItem[$key] = $item.SelectedByItem[$key]
        '成功'
    } elseif ($item.Cancelled.Contains($key)) {
        [void]$batch.Statistics.Cancelled.Add($key)
        '已中止'
    } elseif ($item.Unknown.Contains($key)) {
        [void]$batch.Statistics.Unknown.Add($key)
        '無法確認'
    } else {
        [void]$batch.Statistics.Failed.Add($key)
        '失敗'
    }
    if ($item.OtherVideoError -or $item.UnboundError) { $batch.Statistics.OtherVideoError = $true }
    $batch.Fatal = [bool]($Context.ProviderFailure -or $item.JobFailureCategory)
    $position = $batch.Statistics.Items.Count
    if ($ProcessFailed -and !$Script:DownloadCancelled -and $Script:ActiveProcess.HasExited -and $Script:ActiveProcess.ExitCode -ne 0) {
        Write-Log "[Batch] 第 $position 項 yt-dlp 結束代碼：$($Script:ActiveProcess.ExitCode)"
    }
    Write-Log "[Batch] 第 $position 項：$result"
    $Script:ActiveProcess = $null
    $Script:SuspendedDownloadPids = @()
    $Script:DownloadContext = $null
    $Script:DownloadState = 'Idle'
    Publish-DownloadWorkerStatus 'PreparingNextVideo' $batch.Statistics
}

function Write-VideoBatchResult($Batch, [string]$Result) {
    $statistics = $Batch.Statistics
    $remaining = $statistics.ExpectedTotal - $statistics.Items.Count
    if ($statistics.JobFailureCategory) {
        $Result='failed'
        Write-Log "[Batch] 停止原因：$($statistics.JobFailureReason)"
    }
    if ($statistics.JobWarning) { Write-Log '[Batch] 工作級警告：有（不另計項目）' }
    if ($statistics.ExpirySignals -gt 1) { Write-Log "認證失效警告重複 $($statistics.ExpirySignals-1) 次，已合併。" }
    if ($statistics.WarningSeen -and $Result -eq 'completed' -and $statistics.Success.Count) {
        Write-Log '[Batch] 下載完成，過程中有警告。'
    }
    $counts = Get-DownloadFormatCounts $statistics
    Write-Log "[Batch] 774：$($counts['774'])；141：$($counts['141'])；251：$($counts['251'])；其他：$($counts.fallback)；未知：$($counts.unknown)"
    Write-Log "[Batch] 有警告的項目：$($statistics.Warned.Count)"
    Write-Log "[Batch] 成功 $($statistics.Success.Count)；跳過 $($statistics.Skipped.Count)；失敗 $($statistics.Failed.Count)；已取消 $($statistics.Cancelled.Count)；無法確認 $($statistics.Unknown.Count)；未執行 $remaining"
    Publish-DownloadWorkerStatus 'Idle' $statistics $Result
}

function Close-RecoveryResources($Job,$UseLease,$Provider,$Bridge) {
    # One faulty release must not skip the other owners or erase the settled prefix.
    $Job.Released=$false
    $failed=$false
    try { if ($UseLease) {
        if ($Job.RetainUse) { Exit-YtDlpUse $UseLease -Uncertain; $failed=$true }
        else { Exit-YtDlpUse $UseLease }
    } } catch { $failed=$true }
    try { if ($Provider) { Stop-PoTokenProvider } } catch { $failed=$true }
    try { if ($Bridge) { Close-BridgeDownloadLease $Bridge -RequireClean } } catch { $failed=$true }
    $Job.Released=!($failed -or $Job.ProviderStopFailed)
    if (!$Job.Released) { Write-Log '[Recovery] StopReason=ResourceCleanupFailed' }
}

function Complete-DownloadSession($Context) {
    if ($Context.Statistics.Settled) { return }
    $downloadTimer.Stop()
    # Close the owned job before joining redirected streams: a surviving child
    # can otherwise keep an inherited pipe open in a headless worker.
    $receipt=$null
    if ($resumeJob) {
        $drainClock=[Diagnostics.Stopwatch]::StartNew()
        $reader=$Context.LoggedProcess
        $stats=$Context.Statistics
        $exited=$Script:ActiveProcess.HasExited
        $stats.TreeExited=$exited -and [YtAudioDownloader.DownloadProcessController]::DrainJob($Script:DownloadJobHandle)
        $joined=$stats.TreeExited -and $reader.JoinStreams(3000)
    }
    if ($Context.BridgeLease.Credential) {
        $treeSafe = if ($resumeJob) { $stats.TreeExited } else {
            $Script:ActiveProcess.HasExited -and [YtAudioDownloader.DownloadProcessController]::DrainJob($Script:DownloadJobHandle)
        }
        $Context.BridgeLease.Credential.MediaActive = !$treeSafe
        if (!$treeSafe -and $Context.VideoBatch) { $Context.VideoBatch.Fatal=$true }
    }
    Close-DownloadJob
    if (!$resumeJob -and $Context.LoggedProcess -and $Script:ActiveProcess.HasExited) { $Script:ActiveProcess.WaitForExit() }
    Drain-DownloadProcessOutput $Context
    if ($resumeJob) {
        $stats.Drained=$joined -and $reader.OutputEOF -and $reader.ErrorEOF -and
            !$reader.StreamFailure -and $reader.Lines.IsEmpty
        $elapsed=$drainClock.ElapsedMilliseconds
        Write-DownloadTiming 'OutputDrain' $drainClock
        if ($stats.Drained -and !$Context.BridgeLease.Credential) {
            try { $Context.DrainReservation.CompleteClean() }
            catch {
                $resumeJob.RetainUse=$true
                $stats.JobFailureCategory='UnsafeResume'
                $stats.JobFailureReason='無法確認下載安全保護已解除。'
                Write-Log '[Recovery] Pending=ReleaseFailed'
            } finally { $Context.DrainReservation.Dispose() }
        }
        if (!$stats.Drained) {
            $primary=if (!$stats.TreeExited) {'ProcessTreeNotExited'} elseif ($reader.StreamFailure) {'ReaderFault'} elseif (!$joined) {'ReaderTimeout'} else {'QueueIncomplete'}
            $attempt=1+[int][bool]$resumeJob.Attempt
            Write-Log "[Recovery] OutputDrainIncomplete Primary=$primary MediaAttempt=$attempt Exited=$exited TreeExited=$($stats.TreeExited) StdoutDone=$($reader.OutputDone) StderrDone=$($reader.ErrorDone) StdoutEOF=$($reader.OutputEOF) StderrEOF=$($reader.ErrorEOF) OutFault=$($reader.OutputFault) ErrFault=$($reader.ErrorFault) Queued=$($reader.Lines.Count) DrainMs=$elapsed JoinLimitMs=3000 Stop=$([bool]$Script:GuiDownloadWorker.Stop.IsSet)"
            try {
                Initialize-DrainReceipt
                $receipt=$Context.DrainReservation
                $receipt.BindTool($YtDlp)
                if ($Context.BridgeLease.Credential) {
                    $receipt.DeferCredential($Context.BridgeLease.Credential,$YtDlp)
                    $Context.BridgeLease.Credential.Reservation=$null
                    $Context.BridgeLease.Credential.MediaActive=$true
                }
            } catch {
                # Never truncate a preexisting marker. Retain the original use
                # marker when the independent pair could not be established.
                # The Bridge reservation predates media launch. Never retry
                # a failed path check with an unguarded file operation.
                $resumeJob.RetainUse=$true
                if ($Context.BridgeLease.Credential) { $Context.BridgeLease.Credential.MediaActive=$true }
                Write-Log '[Recovery] Pending=Unconfirmed'
            }
            $stats.DrainOnly=(!$stats.FatalConflict -and (!$stats.JobFailureCategory -or $stats.JobFailureCategory -eq 'AuthenticationExpired'))
            $stats.JobFailureCategory='UnsafeResume'
            $stats.JobFailureReason='無法完整核對程序輸出，請到 Cookie Bridge 管理檢查安全收尾。'
            Write-Log $stats.JobFailureReason
        }
    }
    if ($resumeJob.Boundary -and !$Context.LoggedProcess.UnfinishedLine -and $Context.LoggedProcess.Lines.IsEmpty) {
        $Context.Statistics.BoundaryVerified=Test-PlaylistBoundary $resumeJob.Boundary $Context.Statistics
    }
    if ($Context.Statistics.Range.Positions -and $Context.Statistics.Items.Count -and
        (!$Context.Statistics.BoundaryVerified -or $Context.Statistics.BoundaryInvalid) -and
        !$Context.Statistics.JobFailureCategory -and !$Script:DownloadCancelled) {
        $Context.Statistics.JobFailureCategory='UnsafeResume'
        $Context.Statistics.JobFailureReason='補下載寫入界線無法確認，已保留待處理項目。'
    }
    if ($Context.ProviderFailure -and !$Context.Statistics.JobFailureCategory) {
        $Context.Statistics.JobFailureCategory = 'Provider'
        $Context.Statistics.JobFailureReason = '下載服務發生錯誤，已停止下載。'
    }
    if ($Context.Statistics.JobFailureCategory) {
        $Script:DownloadCancelled = $false
        $Script:DownloadFatalStop = $true
    }
    if ($Context.PreserveSource) { Drain-PoTokenProviderOutput }
    if ($Context.HealthRequest) {
        try { $Context.HealthRequest.Abort() } catch { }
    }
    $processFailed = (
        [bool]$Context.ProviderFailure -or
        [bool]$Context.Statistics.JobFailureCategory -or
        $Script:ActiveProcess.ExitCode -ne 0
    )
    Write-DownloadTiming 'DownloadProcess' $Context.ItemClock
    if ($Context.VideoBatch) {
        Complete-VideoBatchItem $Context $processFailed
        return
    }
    $trackerSuccessful = $false
    try {
        if ($Context.ProviderFailure) {
            Write-Log "錯誤：$($Context.ProviderFailure)"
            if (-not $Script:HeadlessMode) {
                [System.Windows.Forms.MessageBox]::Show((Protect-DownloaderLog $Context.ProviderFailure), '下載失敗', 'OK', 'Error') | Out-Null
            }
        } elseif ($Context.Statistics.JobFailureCategory) {
            Write-Log '下載程序已停止，正在核對結果。'
        } elseif ($Script:DownloadCancelled) {
            Write-Log '使用者已終止下載。'
        } elseif ($Script:ActiveProcess.ExitCode -eq 0) {
            Write-Log '下載程序已結束，正在核對結果。'
        } else {
            Write-Log "下載結束，yt-dlp 結束代碼：$($Script:ActiveProcess.ExitCode)"
        }
    } finally {
        if ($resumeJob) {
            Close-RecoveryResources $resumeJob $Context.YtDlpLease $Context.ProviderSession $Context.BridgeLease
            try { $Script:ActiveProcess.Dispose() }
            catch { Write-Log '[Recovery] ProcessDisposeFailed'; $resumeJob.Released=$false }
            if (!$resumeJob.Released -and !$Context.Statistics.JobFailureCategory) {
                $Context.Statistics.JobFailureCategory='UnsafeResume'
                $Context.Statistics.JobFailureReason='無法確認下載服務或使用鎖已安全釋放。'
                $processFailed=$true
            }
            Resolve-DownloadResults $Context.Statistics $Script:DownloadCancelled $processFailed
            if ($receipt) {
                try {
                    if ($resumeJob.Released -and !$Context.ProviderFailure -and $stats.TreeExited -and $stats.Settled) {
                        $receipt.Seal()
                        Write-Log '[Recovery] Pending=Sealed Cleanup=Released'
                    } else { Write-Log '[Recovery] Pending=Unknown' }
                } catch { Write-Log '[Recovery] Pending=Unconfirmed' }
                finally { $reader.ReleaseAfterReaders($receipt) }
            }
            $resumeJob.Result=$Context.Statistics
            $resumeJob.Failed=$processFailed
            if ($Context.ProviderFailure) { $resumeJob.Released=$false }
            if (!$resumeJob.Released -or !$Context.Statistics.Drained) { $Context.Statistics.UnsafeResume=$true }
        } else {
            if ($Context.YtDlpLease) { Exit-YtDlpUse $Context.YtDlpLease }
            if ($Context.ProviderSession) { Stop-PoTokenProvider }
            if ($Context.BridgeLease) { Close-BridgeDownloadLease $Context.BridgeLease }
            if ($Script:GuiDownloadWorker -and $Context.PlaylistRequested -and !$Context.TrackerConfiguration) {
                Publish-PlaylistReview $Script:GuiDownloadWorker.Request $Context.Statistics $null
            }
            Write-DownloadSummary $Context.Statistics $Script:DownloadCancelled $processFailed $Context.PlaylistRequested
            $jobProjection = Get-DownloadJobProjection $Context.Statistics $Script:DownloadCancelled $processFailed
            if ($Script:GuiDownloadWorker) { Publish-DownloadWorkerStatus 'Idle' $Context.Statistics $jobProjection.status }
        }
        if ($Context.TrackerConfiguration) {
            $trackerSuccessful = $jobProjection.status -eq 'completed'
            Write-TrackedPlaylistSummary $Context.TrackerConfiguration $Context.Statistics $Script:DownloadCancelled $processFailed
            try { Update-TrackedPlaylistTimestamps $Context.TrackerConfigPath $trackerSuccessful $Context.TrackerLease }
            catch { Write-Log "[Tracker] 無法更新檢查時間：$($_.Exception.Message)" }
            finally { if ($Context.TrackerLease) { $Context.TrackerLease.Dispose() } }
            if ($Script:HeadlessMode) {
                $Script:HeadlessLastResult = [pscustomobject]@{
                    success = $trackerSuccessful
                    status = $jobProjection.status
                    download_success = $jobProjection.download_success
                    requires_attention = $jobProjection.requires_attention
                    rename_results = @()
                    rename_requested = $false
                    new_videos_downloaded = $Context.Statistics.Success.Count
                    no_change = ($trackerSuccessful -and $Context.Statistics.Success.Count -eq 0)
                    failed_items = $Context.Statistics.Failed.Count
                    skipped_items = $Context.Statistics.Skipped.Count
                    reason = if ($Context.ProviderFailure) { [string]$Context.ProviderFailure } elseif ($Context.Statistics.JobFailureReason) { [string]$Context.Statistics.JobFailureReason } elseif ($processFailed) { "yt-dlp exit code $($Script:ActiveProcess.ExitCode)" } else { '' }
                }
            }
        }
        $Script:ActiveProcess = $null
        $Script:SuspendedDownloadPids = @()
        $Script:DownloadContext = $null
        $Script:DownloadState = 'Idle'
        $startButton.Enabled = $true
        $cancelButton.Enabled = $false
        $cancelButton.Text = '停止'
        if ($Context.TrackerConfiguration) {
            if ($Context.Statistics.JobFailureCategory -or $Script:DownloadCancelled) {
                $Script:TrackedPlaylistQueue.Clear()
                $Script:TrackerBatchActive = $false
                $trackCheckButton.Enabled = $true
                if ($Script:DownloadCancelled) { Write-Log '[Tracker] 使用者已終止本次追蹤批次。' }
            } else { Start-NextTrackedPlaylistCheck }
        }
    }
}

function Update-DownloadSession {
    $context = $Script:DownloadContext
    if (-not $context) { return }
    try {
        Drain-DownloadProcessOutput $context
        if ($context.Statistics.JobFailureCategory -and
            -not $Script:ActiveProcess.HasExited) {
            Stop-DownloadForAuthenticationFailure $context
            return
        }
        if (-not $Script:ActiveProcess.HasExited) {
            $context.ExitObservedAt = $null
            Update-ProviderHealth $context
            return
        }
        # Give asynchronous stdout/stderr callbacks a short, non-blocking grace
        # period to enqueue the final lines before the summary is calculated.
        if (-not $context.ExitObservedAt) {
            Set-DownloadPhase '完成工作中'
            $context.ExitObservedAt = Get-Date
            return
        }
        if (((Get-Date) - $context.ExitObservedAt).TotalMilliseconds -lt 300) { return }
        Complete-DownloadSession $context
    } catch {
        Write-Log '[Download] MonitorFailure'
        Stop-DownloadForProviderFailure $context '下載監控失敗，已要求安全停止。'
    }
}

function Invoke-PreparedDownload {
    param(
        [string[]]$Arguments, $downloadStatistics, [bool]$preserveSource, $providerSession, $authentication,
        [bool]$playlistRequested, $TrackerConfiguration, [string]$TrackerConfigPath, [string]$TrackerArchivePath,
        $TrackerLease, $ytDlpLease, $bridgeLease, $VideoBatch, [string]$VideoKey
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $YtDlp
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.Arguments = (($Arguments | ForEach-Object { ConvertTo-ProcessArgument $_ }) -join ' ')
    # Do not forward obsolete automatic-naming opt-in state to the download child.
    $psi.EnvironmentVariables.Remove('YAD_MUSIC_RENAMER_CONFIG')
    $psi.EnvironmentVariables.Remove('YAD_RENAMER_GATE')
    $psi.EnvironmentVariables.Remove('YAD_RENAMER_CANCEL')
    # The CLR helper owns the async stream callbacks.  PowerShell itself
    # only reads the queue on the UI thread, avoiding deadlocks and event
    # callback failures in Windows PowerShell 5.1.
    $loggedProcess = [YtAudioDownloader.LoggedProcess]::new()
    $loggedProcess.CaptureSplitStreams = $false
    $loggedProcess.TagDiagnostics=[bool]$resumeJob
    $psi.EnvironmentVariables.Remove('YAD_PLAYLIST_GUARD')
    if ($resumeJob.Map) {
        $plan=@{}
        foreach ($field in $resumeJob.Map.Keys) { $plan[$field]=$resumeJob.Map[$field] }
        if (!$resumeJob.Attempt) {
            $resumeJob.Boundary=New-PlaylistBoundary $plan.Ids.Count
            if ($plan.Positions -and !$resumeJob.Boundary) { throw '無法建立補下載寫入保護。' }
            if ($resumeJob.Boundary) { $plan.BoundaryV3=$resumeJob.Boundary.Name }
        }
        $psi.EnvironmentVariables['YAD_PLAYLIST_GUARD']=ConvertTo-Json -InputObject $plan -Compress
    }
    Assert-DownloadNotCancelled
    $reservation=$null
    if ($providerSession -and $Script:PoTokenProviderProcess -and
        ($Script:PoTokenProviderProcess.Process.HasExited -or [YtAudioDownloader.DownloadProcessController]::LoopbackOwner(4416) -ne $Script:PoTokenProviderProcess.Process.Id)) {
        throw '派送前無法確認下載服務程序，已停止。'
    }
    $itemClock = if ($Script:GuiDownloadWorker) { [Diagnostics.Stopwatch]::StartNew() }
    try {
        $Script:LogProgressBucket = $null
        $Script:DownloadJobHandle = [YtAudioDownloader.DownloadProcessController]::CreateKillOnCloseJob()
        if ($resumeJob) {
            try {
                Initialize-DrainReceipt
                $reservation=if ($bridgeLease.Credential) { $bridgeLease.Credential.Reservation }
                    else { [YtAudioDownloader.DrainReceipt]::Reserve() }
                if (!$reservation) { throw 'Reservation unavailable' }
            } catch {
                Write-Log '[Recovery] Pending=ReservationFailed'
                throw '無法建立下載安全保護，未啟動媒體程序。'
            }
        }
        # A managed credential must cover the complete child tree, including batch items.
        if ($bridgeLease.Credential) { $bridgeLease.Credential.MediaActive=$true }
        if ($resumeJob -or $bridgeLease.Credential) {
            $loggedProcess.StartInJob($psi,$Script:DownloadJobHandle)
        }
        else {
            $loggedProcess.Start($psi)
            [YtAudioDownloader.DownloadProcessController]::AssignToJob($Script:DownloadJobHandle,$loggedProcess.Process.Handle)
        }
        $Script:ActiveProcess = $loggedProcess.Process
        if ($resumeJob.Attempt) {
            $resumeJob.Started=$true
            Write-Log "[Recovery] ResumeStarted=True ResumePosition=$($resumeJob.Next)"
        }
        Set-DownloadPhase $(if ($resumeJob.Attempt) { '繼續下載' } else { '解析影片與格式' })
        if ($VideoBatch) { [void]$VideoBatch.Statistics.Items.Add($VideoKey) }
    } catch {
        if ($reservation) {
            $resumeJob.RetainUse=$true
            $reservation.Dispose()
        }
        if ($loggedProcess.Started) { $Script:ActiveProcess = $loggedProcess.Process }
        if ($Script:ActiveProcess) { [YtAudioDownloader.DownloadProcessController]::TerminateTree($Script:ActiveProcess.Id) }
        if ($Script:DownloadJobHandle -ne [IntPtr]::Zero) {
            [YtAudioDownloader.DownloadProcessController]::CloseJob($Script:DownloadJobHandle)
            $Script:DownloadJobHandle=[IntPtr]::Zero
        }
        if ($loggedProcess.Started) { $loggedProcess.Process.WaitForExit() }
        throw "無法建立下載 process Job Object：$($_.Exception.Message)"
    }
    $Script:DownloadState = 'Running'
    $Script:DownloadContext = [pscustomobject]@{
        DrainReservation = $reservation
        LoggedProcess = $loggedProcess
        PreserveSource = $preserveSource
        ProviderSession = $providerSession
        Authentication = $authentication
        ProviderFailure = $null
        PlaylistRequested = $playlistRequested
        Statistics = $downloadStatistics
        VideoBatch = $VideoBatch
        VideoKey = $VideoKey
        ItemClock = $itemClock
        FirstFormatClock = $itemClock
        TrackerConfiguration = $TrackerConfiguration
        TrackerConfigPath = $TrackerConfigPath
        TrackerArchivePath = $TrackerArchivePath
        TrackerLease = $TrackerLease
        YtDlpLease = $ytDlpLease
        BridgeLease = $bridgeLease
        NextHealthCheck = (Get-Date).AddSeconds(5)
        RetryAt = $null
        HealthRequest = $null
        HealthAsync = $null
        HealthIsRetry = $false
        HealthStarted = $null
        ExitObservedAt = $null
    }
    if ($Script:HeadlessMode) {
        while ($Script:DownloadState -ne 'Idle') {
            if ($Script:GuiDownloadWorker) {
                if ($Script:GuiDownloadWorker.Stop.IsSet) { Stop-DownloadProcessTree }
                else {
                    $command = $null
                    while ($Script:GuiDownloadWorker.Commands.TryDequeue([ref]$command)) {
                    if ($VideoBatch) {
                        $action, $position = $command -split ':',2
                        if ($position -ne [string]$VideoBatch.Statistics.Items.Count) { continue }
                        $command = $action
                    }
                        if ($command -eq 'Pause') { [void](Suspend-DownloadProcess) }
                        elseif ($command -eq 'Resume') { [void](Resume-DownloadProcess) }
                    }
                }
                $visibleStatistics = if ($VideoBatch) { $VideoBatch.Statistics } else { $downloadStatistics }
                Publish-DownloadWorkerStatus $Script:DownloadState $visibleStatistics
            }
            Update-DownloadSession
            Start-Sleep -Milliseconds 100
        }
    } else { $downloadTimer.Start() }
}

function ConvertTo-ResumeMap($Id,[int]$First,[int]$Last,[string[]]$Rows,[hashtable]$Diagnostic=@{}) {
    # Keep the transient child environment bounded even for open-ended ranges.
    $Diagnostic.Code='EMPTY'
    if (!$Rows.Count) { return }
    $ids=[Collections.Generic.List[string]]::new()
    $total=0
    $incomplete=$false
    foreach($row in $Rows){
        if ($row -cmatch '^([A-Za-z0-9_-]+) ' -and $Matches[1] -cne 'NA' -and $Matches[1] -cne $Id) {
            throw '[SNAP-ID] 播放清單身分與要求不符，已停止。'
        }
        # yt-dlp prints playlist_index with leading zeroes (e.g. 061 of 148).
        # Parse only the decimal position; never normalize either identifier.
        if ($row -cmatch '^[\w-]+ ([1-9][0-9]{0,8}) ([0-9]{1,9}) ' -and
            ([int]$Matches[2] -gt [int]$Matches[1] -or [int]$Matches[2] -lt $First -or ($Last -and [int]$Matches[2] -gt $Last))) {
            throw '[SNAP-RANGE] 播放清單位置超出要求，已停止。'
        }
        if ($row -cnotmatch '^([\w-]+) ([1-9][0-9]{0,8}) ([0-9]{1,9}) ([A-Za-z0-9_-]{11})$') {
            if (!$incomplete) {
                $Diagnostic.Code='FORMAT'
                if ($row -cmatch '^[\w-]+ NA ') { $Diagnostic.Code='TOTAL' }
                elseif ($row -cmatch '^[\w-]+ [1-9][0-9]{0,8} ([0-9]{1,9}) ') {
                    $Diagnostic.Code='VIDEO'
                    $Diagnostic.Position=[int]$Matches[1]
                }
            }
            $incomplete=$true
            continue
        }
        if ($Matches[1] -cne $Id) { throw '[SNAP-ID] 播放清單身分與要求不符，已停止。' }
        if (!$incomplete -and [int]$Matches[3] -ne ($First+$ids.Count)) {
            throw '[SNAP-ORDER] 播放清單原始位置不連續，已停止。'
        }
        if ($total -and $total -ne [int]$Matches[2]) { throw '[SNAP-TOTAL] 播放清單總數已變動，已停止。' }
        $total=[int]$Matches[2]
        $ids.Add($Matches[4])
    }
    if (!$Last -or $Last -gt $total) { $Last=$total }
    if ($incomplete) { return }
    if ($ids.Count -gt 1500) { $Diagnostic.Code='LIMIT';return }
    if ($ids.Count -ne ($Last-$First+1)) {
        $Diagnostic.Code='COUNT'
        $Diagnostic.Expected=$Last-$First+1
        $Diagnostic.Received=$ids.Count
        return
    }
    $Diagnostic.Code='OK'
    [ordered]@{Id=$Id;First=$First;Last=$Last;From=$First;Total=$total;Ids=$ids.ToArray()}
}

function Get-ResumeMap($Job,$Authentication) {
    $a=[Collections.Generic.List[string]]::new()
    $a.AddRange([string[]]@('--ignore-config','--no-update','--no-cache-dir','--flat-playlist','--simulate','--yes-playlist',
        '--retries','0','--extractor-retries','0','--print','%(playlist_id)s %(playlist_count)s %(playlist_index)s %(id)s'))
    if ($Job.Range) { $a.Add('--playlist-items');$a.Add($Job.Range.Spec) }
    Add-YtDlpAccessArguments $a $Authentication
    $a.Add('--'); $a.Add($Job.Url)
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=$YtDlp
    $psi.UseShellExecute=$false
    $psi.CreateNoWindow=$true
    $psi.RedirectStandardError=$psi.RedirectStandardOutput=$true
    $psi.Arguments=(($a|ForEach-Object { ConvertTo-ProcessArgument $_ }) -join ' ')
    $child=[YtAudioDownloader.LoggedProcess]::new()
    $child.Limit=262144
    $handle=[YtAudioDownloader.DownloadProcessController]::CreateKillOnCloseJob()
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $assigned=$false
    try {
        Assert-DownloadNotCancelled
        $child.StartInJob($psi,$handle)
        $assigned=$true
        while(!$child.Process.WaitForExit(80)){
            if ($child.Overflow -or $clock.Elapsed.TotalSeconds -gt 60 -or $Script:GuiDownloadWorker.Stop.IsSet){break}
        }
    } finally {
        $safe=$false
        try {
            if ($child.Started -and !$assigned) { [YtAudioDownloader.DownloadProcessController]::TerminateTree($child.Process.Id) }
            $safe=$assigned -and [YtAudioDownloader.DownloadProcessController]::DrainJob($handle) -and $child.Process.WaitForExit(1000) -and $child.JoinStreams(3000) -and !$child.StreamFailure
        } finally {
            [YtAudioDownloader.DownloadProcessController]::CloseJob($handle)
            Write-DownloadTiming $(if($Job.Attempt){'ResumeSnapshot'}else{'InitialSnapshot'}) $clock
            if ($child.Started -and !$safe) {
                if ($bridgeLease.Credential) { $bridgeLease.Credential.MediaActive=$true }
                else { [IO.File]::WriteAllText($bridgeLease.Name+'.pending','snapshot exit unknown') }
                [void](New-YtDlpUseMarker (Get-YtDlpManagementRoot $YtDlp))
                throw '清單核對程序退出狀態不明，已停止。'
            }
        }
    }
    $exitCode=$child.Process.ExitCode
    $child.Process.Dispose()
    Assert-DownloadNotCancelled
    if ($child.ErrorLines.ToArray() -match 'provided YouTube account cookies are no longer valid|failed to decrypt|unable to load cookies|does not look like a Netscape') {
        throw '核對清單時認證失效，請檢查登入狀態。'
    }
    $diag=@{}
    $map=ConvertTo-ResumeMap $Job.Id $Job.First $Job.Last $child.OutputLines.ToArray() $diag
    if ($clock.Elapsed.TotalSeconds -gt 60) { $diag.Code='TIMEOUT' }
    elseif ($child.Overflow -or $child.OutputLines.Count -gt 1500) { $diag.Code='LIMIT' }
    elseif ($exitCode -ne 0) { $diag.Code='EXIT' }
    elseif ($map) { return $map }
    $reason=switch ($diag.Code) {
        'TIMEOUT' { '核對逾時，請檢查網路或縮小範圍。' }
        'LIMIT' { '超過安全容量，請縮小下載範圍。' }
        'EXIT' { "程序異常結束，退出碼 $exitCode。" }
        'EMPTY' { '未取得項目資料。' }
        'VIDEO' { "第 $($diag.Position) 項的影片身分不完整。" }
        'TOTAL' { '無法確認播放清單總數。' }
        'COUNT' { "範圍預期 $($diag.Expected) 項，取得 $($diag.Received) 項。" }
        default { '資料格式無法辨識。' }
    }
    Write-Log "[SNAP-$($diag.Code)] 播放清單快照未通過檢查。$reason"
}

function Get-ReauthenticationDecision($Request,$Job,$Stats,$Worker) {
    $map=$Job.Map
    $blocks=[Collections.Generic.List[string]]::new()
    if ($Request.WindowClosing) { $blocks.Add('WindowClosing') }
    elseif ($Worker.Stop.IsSet) { $blocks.Add('UserCancelled') }
    if ($Worker.Stop.IsSet -isnot [bool] -or $Request.Playlist -isnot [bool] -or !$Request.Playlist -or
        $Request.ResumeId -isnot [string] -or !$Request.ResumeId -or $Request.ResumeId -match '^RD' -or $Request.TrackerPaths) { $blocks.Add('UnsupportedJob') }
    if ($Request.Authentication.Mode -isnot [string] -or $Request.Authentication.Mode -ne 'CookieBridge') { $blocks.Add('UnsupportedAuthentication') }
    if ($Job.Attempt -isnot [int] -or $Job.Attempt -ne 0 -or $Request.ReauthUsed) { $blocks.Add('RetryLimitReached') }
    if (![object]::Equals($Stats.TrustedExpiry,$true)) { $blocks.Add('AuthenticationEvidenceInsufficient') }
    if (![object]::Equals($Stats.TreeExited,$true)) { $blocks.Add('ProcessTreeNotExited') }
    if (![object]::Equals($Stats.Settled,$true) -or ![object]::Equals($Stats.Drained,$true)) { $blocks.Add('OutputDrainIncomplete') }
    if (![object]::Equals($Job.Released,$true) -or $Job.ProviderStopFailed) { $blocks.Add('ResourceCleanupFailed') }
    if ($Stats.GuardFailure) { $blocks.Add('InitialIdentityConflict') }
    if ($Stats.FatalConflict -or $Stats.JobFailureCategory -isnot [string] -or
        ($Stats.JobFailureCategory -ne 'AuthenticationExpired' -and !(!$Stats.Drained -and $Stats.DrainOnly -eq $true))) { $blocks.Add('FatalCategoryConflict') }
    # Only a complete terminal set at the original identities proves exhaustion.
    $potential=$null
    if (!$map) { $blocks.Add('InitialSnapshotUnavailable') }
    elseif ($map.Id -isnot [string] -or $map.Id -cne $Request.ResumeId) { $blocks.Add('InitialIdentityConflict') }
    elseif ($Job.First -isnot [int] -or $Job.Last -isnot [int] -or $map.First -isnot [int] -or $map.Last -isnot [int] -or
        $map.Total -isnot [int] -or $map.First -lt 1 -or $map.Ids -isnot [string[]] -or $map.Ids.Count -gt 1500 -or
        !$map.Ids.Count -or $map.First -ne $Job.First -or $map.Last -gt $map.Total -or
        $map.Last -ne $(if ($Job.Last) {[Math]::Min([int]$Job.Last,[int]$map.Total)} else {$map.Total}) -or
        $map.Ids.Count -ne ($map.Last-$map.First+1)) { $blocks.Add('InitialSnapshotIncomplete') }
    elseif ($null -eq $Stats.VideoIds -or $null -eq $Stats.Items -or $null -eq $Stats.Success -or
        $null -eq $Stats.Skipped -or $null -eq $Stats.Failed -or $null -eq $Stats.Unknown) { $blocks.Add('IncompleteAccounting') }
    else {
        $potential=$false
        for ($i=$map.First;$i -le $map.Last;$i++) {
            $key="playlist:$i"
            $id=$map.Ids[$i-$map.First]
            if ($id -cnotmatch '^[A-Za-z0-9_-]{11}$') { $blocks.Add('InitialSnapshotIncomplete');$potential=$null;break }
            if ($Stats.VideoIds.ContainsKey($key) -and $Stats.VideoIds[$key] -cne $id) {
                $blocks.Add('InitialIdentityConflict');$potential=$null;break
            }
            if (!$Stats.Items.Contains($key) -or !$Stats.VideoIds.ContainsKey($key) -or
                !($Stats.Success.Contains($key) -or $Stats.Failed.Contains($key) -or $Stats.Skipped.Contains($key))) { $potential=$true }
        }
        if ($potential -eq $false) { $blocks.Add('NoRemainingItems') }
    }
    @{Allowed=(!$blocks.Count);PrimaryReason=$blocks[0];BlockingReasons=$blocks.ToArray();Potential=$potential}
}

function Get-DownloadResumeDecision($Map,$Stats) {
    $blocks=[Collections.Generic.List[string]]::new()
    if (!$Map) { $blocks.Add('InitialSnapshotUnavailable') }
    if (!$Stats.Settled -or !$Stats.TreeExited) { $blocks.Add('UnsafeProcessState') }
    if (!$Stats.TrustedExpiry -or $Stats.JobFailureCategory -ne 'AuthenticationExpired') { $blocks.Add('AuthenticationEvidenceInsufficient') }
    if ($Stats.UnsafeResume) { $blocks.Add('UnsafeOutput') }
    if ($Stats.InconsistentTotal -or ($Stats.ReportedTotal -and $Stats.ReportedTotal -ne $Map.Total) -or
        ($Stats.ExpectedTotal -and $Stats.ExpectedTotal -ne $Map.Ids.Count)) { $blocks.Add('TotalMismatch') }
    if ($Stats.OtherVideoError) { $blocks.Add('UnboundVideoError') }
    if ($Stats.UnboundError) { $blocks.Add('UnboundError') }
    if ($Stats.PostprocessError) { $blocks.Add('PostprocessError') }
    if ($Stats.ArchiveSkips) { $blocks.Add('ArchiveSkip') }
    if ($Stats.AmbiguousIds.Count) { $blocks.Add('AmbiguousVideoBinding') }
    if ($Stats.Cancelled.Count) { $blocks.Add('UserCancelled') }
    if ($Stats.PlaylistFinished) { $blocks.Add('PlaylistFinished') }
    $next=$Map.First
    foreach ($id in $Map.Ids) {
        $key="playlist:$next"
        if (!$Stats.Items.Contains($key)) { break }
        if ($Stats.VideoIds[$key] -cne $id) { $blocks.Add('ResumeIdentityUnknown');break }
        if ($Stats.Unknown.Contains($key)) {
            if ($Stats.ActiveKey -cne $key) { $blocks.Add('ActiveItemMismatch') }
            if ($Stats.Finalized.Contains($key) -or $Stats.Finished.Contains($key)) { $blocks.Add('ConflictingCompletionEvidence') }
            break
        }
        if (!$Stats.Success.Contains($key) -and !$Stats.Skipped.Contains($key) -and !$Stats.Failed.Contains($key)) {
            $blocks.Add('UnclassifiedItem');break
        }
        $next++
    }
    if ($Map -and $next -gt $Map.Last) { $blocks.Add('NoRemainingItems') }
    if ($Stats.Items.Count -ne ($next-$Map.First+$Stats.Unknown.Count)) { $blocks.Add('NonContiguousAccounting') }
    if ($Stats.Unknown.Count -and (!$Stats.Unknown.Contains("playlist:$next") -or $Stats.Unknown.Count -ne 1)) {
        $blocks.Add('AmbiguousInterruptedItem')
    }
    @{Allowed=(!$blocks.Count);PrimaryReason=$blocks[0];BlockingReasons=$blocks.ToArray();ResumePosition=$(if (!$blocks.Count) {$next})}
}

# Called only after revalidation and exact snapshot comparison. The original
# full decision remains authoritative. Only a contiguous unknown suffix of
# a completely observed prefix may be left behind.
# The worker keeps the mapping alive through process termination. An absent
# stdout line alone cannot rule out entry into the next pre_process hook.
function New-PlaylistBoundary([int]$Count) {
    $name='Local\YadBoundary-'+[guid]::NewGuid().ToString('N')
    $memory=$view=$null
    try {
        $memory=[IO.MemoryMappedFiles.MemoryMappedFile]::CreateNew($name,[long]($Count+17))
        $view=$memory.CreateViewAccessor()
        $view.Write(0,[byte]168)
        $stamp=([guid]$name.Substring($name.Length-32)).ToByteArray()
        $view.WriteArray(($Count+1),$stamp,0,16)
        return @{Memory=$memory;View=$view;Name=$name;Count=$Count}
    } catch {
        if ($view) { $view.Dispose() }
        if ($memory) { $memory.Dispose() }
        return $null
    }
}

function Test-PlaylistBoundary($Boundary,$Stats) {
    try {
        if (!$Boundary -or !$Stats.Drained -or !$Stats.TreeExited -or $Boundary.View.ReadByte(0) -ne 168) { return $false }
        if($Boundary.Name -cnotmatch '\ALocal\\YadBoundary-([a-f0-9]{32})\z' -or $Boundary.Count -notin 1..1500){return $false}
        $stamp=[byte[]]::new(16)
        if($Boundary.View.ReadArray(($Boundary.Count+1),$stamp,0,16) -ne 16 -or [guid]::new($stamp).ToString("N") -cne $Matches[1]){return $false}
        $count=$Stats.BoundaryPositions.Count
        if (!$count -or $count -gt $Boundary.Count) { return $false }
        if ($Stats.Range.Positions) {
            $prior=-1
            $expected=[byte[]]::new($Boundary.Count)
            foreach ($pos in $Stats.BoundaryPositions) {
                $index=[array]::IndexOf($Stats.Range.Positions,[int]$pos)
                if ($index -le $prior) { return $false }
                $expected[$index]=1
                $prior=$index
            }
            for ($i=0;$i -lt $Boundary.Count;$i++) { if ($Boundary.View.ReadByte($i+1) -ne $expected[$i]) { return $false } }
            return $true
        }
        for ($i=1;$i -le $Boundary.Count;$i++) {
            if ($Boundary.View.ReadByte($i) -ne [int]($i -le $count)) { return $false }
        }
        return $true
    } catch { return $false }
}

function Get-PlaylistDispatch($Map,$Stats) {
    $full=Get-DownloadResumeDecision $Map $Stats
    $full.Mode=if ($full.Allowed) {'FullResume'} elseif ($full.PrimaryReason -eq 'NoRemainingItems') {'NoRemainingWork'} else {'SafeStop'}
    if ($full.Allowed -or !$Stats.Unknown.Count -or ![object]::Equals($Stats.BoundaryVerified,$true)) { return $full }
    foreach ($reason in $full.BlockingReasons) {
        if ($reason -cnotin 'ActiveItemMismatch','AmbiguousInterruptedItem') { return $full }
    }
    foreach ($field in 'TreeExited','Drained','Settled','TrustedExpiry') {
        if (![object]::Equals($Stats.$field,$true)) { return $full }
    }
    foreach ($field in 'BoundaryInvalid','FatalConflict','UnsafeResume','InconsistentTotal','OtherVideoError','UnboundError','PostprocessError','PlaylistFinished') {
        if (![object]::Equals($Stats.$field,$false)) { return $full }
    }
    $ledger=$Stats.BoundaryPositions
    if ($ledger -isnot [Collections.Generic.List[int]] -or $ledger.Count -ne $Stats.Items.Count -or
        $Stats.VideoIds.Count -ne $ledger.Count -or $Stats.ActiveKey -or
        $Stats.ReportedTotal -ne $Map.Total -or ($Stats.Range -and $Stats.ExpectedTotal -ne $Map.Ids.Count)) { return $full }
    $next=$Map.First+$ledger.Count
    if ($next -gt $Map.Last -or $Stats.PositionKey -cne "playlist:$next") { return $full }
    if ($Stats.ArchiveSkips -isnot [int] -or $Stats.ArchiveSkips -ne 0 -or
        $Stats.Skipped.Count -or $Stats.Cancelled.Count -or $Stats.AmbiguousIds.Count -or
        !$Stats.SelectedByItem -or $null -eq $Stats.Finished -or $null -eq $Stats.Finalized) { return $full }
    $firstUnknown=$next-$Stats.Unknown.Count
    for ($i=$Map.First;$i -lt $next;$i++) {
        $k="playlist:$i"
        $offset=$i-$Map.First
        if ($ledger[$offset] -ne $i -or !$Stats.Items.Contains($k) -or
            ![string]::Equals($Stats.VideoIds[$k],$Map.Ids[$offset],[StringComparison]::Ordinal) -or
            $Stats.Unknown.Contains($k) -ne ($i -ge $firstUnknown)) { return $full }
        if ($i -ge $firstUnknown -and (!$Stats.SelectedByItem.ContainsKey($k) -or
            $Stats.SelectedByItem[$k] -cnotmatch '\A[A-Za-z0-9_-][A-Za-z0-9_.-]{0,31}\z' -or
            $Stats.Finalized.Contains($k) -or $Stats.Finished.Contains($k) -or
            $Stats.Success.Contains($k) -or $Stats.Skipped.Contains($k) -or $Stats.Failed.Contains($k))) { return $full }
    }
    return @{Allowed=$true;Mode='PartialResume';ResumePosition=$next;FirstIsolated=$firstUnknown
        IsolatedCount=$Stats.Unknown.Count;BlockingReasons=@();PrimaryReason='IsolationBoundaryVerified'}
}

function Get-ResumePosition($Map,$Stats) {
    (Get-DownloadResumeDecision $Map $Stats).ResumePosition
}

function Write-RecoveryDecision($Decision,$Stats) {
    $active=if ($Stats.ActiveKey -cmatch '^playlist:([0-9]{1,9})$') {$Matches[1]} else {'Unknown'}
    $progress=if ($Stats.PositionKey -cmatch '^playlist:([0-9]{1,9})$') {$Matches[1]} else {'Unknown'}
    $possible=if ($null -eq $Decision.Potential) {'Unknown'} else {$Decision.Potential}
    $trusted=[object]::Equals($Stats.TrustedExpiry,$true)
    $other=[object]::Equals($Stats.OtherVideoError,$true)
    Write-Log "[Recovery] TrustedExpiry=$trusted Recognized=$($Stats.Items.Count) Success=$($Stats.Success.Count) Failed=$($Stats.Failed.Count) Unknown=$($Stats.Unknown.Count) ActivePosition=$active ProgressPosition=$progress OtherVideoError=$other"
    $count=if ($resumeJob.Map) {$resumeJob.Map.Ids.Count} else {'Unknown'}
    Write-Log "[Recovery] InitialSnapshot=$([bool]$resumeJob.Map) OriginalSelectedCount=$count PotentialRemainingWork=$possible ReauthenticationAllowed=$($Decision.Allowed) BlockingReasons=$($Decision.BlockingReasons -join ',')"
}

function Merge-ResumeResults($Map,$Previous,$Current,$From) {
    # Never let a contradictory terminal event replace another item's result.
    foreach($key in @($Current.Items)) {
        if ($key -cmatch '^playlist:([1-9][0-9]{0,8})$' -and [int]$Matches[1] -ge $From -and
            [int]$Matches[1] -le $Map.Last -and $Current.VideoIds[$key] -ceq $Map.Ids[([int]$Matches[1]-$Map.First)]) { continue }
        foreach($kind in 'Items','Success','Skipped','Failed','Cancelled','Unknown','Warned'){
            [void]$Current.$kind.Remove($key)
        }
        $Current.InconsistentTotal=$true
        $Current.JobFailureCategory='UnsafeResume'
        $Current.JobFailureReason='接續項目的位置或影片身分無法確認，請核對輸出。'
    }
    foreach($key in $Previous.Items){
        if ($key -ceq "playlist:$From" -and $Current.Items.Contains($key) -and $Previous.Unknown.Contains($key) -and
            $Current.VideoIds[$key] -ceq $Previous.VideoIds[$key]) {
            # A skip proves neither completion nor a fresh failure of the interrupted item.
            if (!$Current.Skipped.Remove($key)) { continue }
        }
        [void]$Current.Items.Add($key)
        foreach($kind in 'Success','Skipped','Failed','Unknown'){
            if ($Previous.$kind.Contains($key)) { [void]$Current.$kind.Add($key) }
        }
        if ($Previous.ItemTitles -and $Current.ItemTitles) { $Current.ItemTitles[$key]=$Previous.ItemTitles[$key] }
        $Current.VideoIds[$key]=$Previous.VideoIds[$key]
        if ($Previous.SelectedByItem.ContainsKey($key)) { $Current.SelectedByItem[$key]=$Previous.SelectedByItem[$key] }
    }
    $Current.Warned.UnionWith($Previous.Warned)
    if ($Current.Failed.Count -and !$Current.JobFailureReason) { $Current.JobFailureReason='部分項目下載失敗。' }
    if ($Current.Items.Count -ne $Map.Ids.Count -and !$Current.JobFailureCategory -and !$Script:GuiDownloadWorker.Stop.IsSet) {
        $Current.OtherVideoError=$true
        $Current.JobFailureReason='接續結果不完整，請核對下載範圍。'
    }
    $Current.WarningSeen=$true
    $Current.JobWarning=$true
    $Current.PoTokenRetryCount+=$Previous.PoTokenRetryCount
    $Current.Range=$Previous.Range
    $Current.ReportedTotal=$Map.Total
    $Current.ExpectedTotal=$Map.Ids.Count
    $Current.RangeCount=if (!$Current.InconsistentTotal) { $Map.Ids.Count }
}


function New-ManualPlaylistPlan($Snapshot,$Selection) {
    if (!$Snapshot -or !$Selection.Count) { throw '無法完整核對補下載清單，已停止。' }
    $ids=[Collections.Generic.List[string]]::new()
    $positions=[Collections.Generic.List[int]]::new()
    $last=0
    foreach($entry in $Selection) {
        $pos=[int]$entry.Position
        if (!$entry.Eligible -or $pos -le $last -or $pos -lt $Snapshot.First -or $pos -gt $Snapshot.Last -or
            $entry.Id -cne $Snapshot.Ids[($pos-$Snapshot.First)] -or !$entry.Id) {
            throw '選取位置或影片身分已變動，未補下載。'
        }
        $positions.Add($pos)
        $ids.Add($entry.Id)
        $last=$pos
    }
    # A legacy contiguous guard must reject every manual position.
    @{Id=$Snapshot.Id;Total=$Snapshot.Total;First=($Snapshot.Total+1);From=$positions[0];Last=$last
      Positions=$positions.ToArray();Ids=$ids.ToArray()}
}

function Publish-PlaylistReview($Request,$Stats,$Map) {
    if (!$Stats.Settled -or !$Request.Playlist) { return }
    if ($Request.ManualSelection) {
        if (!$Map.Positions -or !$Stats.BoundaryVerified -or $Stats.BoundaryInvalid -or
            !$Stats.TreeExited -or !$Stats.Drained -or $Stats.InconsistentTotal -or $Stats.UnboundError) { return }
        $resolved=foreach($pos in $Stats.BoundaryPositions) {
            $key="playlist:$pos"
            $index=[array]::IndexOf($Map.Positions,[int]$pos)
            if ($index -ge 0 -and $Stats.Success.Contains($key) -and $Stats.Finalized.Contains($key) -and
                $Stats.Finished.Contains($key) -and $Stats.VideoIds[$key] -ceq $Map.Ids[$index]) { $pos }
        }
        $Request.Resolved=@($resolved)
        return
    }
    $rows=foreach($key in $Stats.Items) {
        if ($Stats.Success.Contains($key) -or $Stats.Skipped.Contains($key)) { continue }
        $pos=if ($key -cmatch '^playlist:([1-9][0-9]{0,8})$') { [int]$Matches[1] } else { 0 }
        $id=$Stats.VideoIds[$key]
        $valid=$Map -and $pos -ge $Map.First -and $pos -le $Map.Last -and $id -ceq $Map.Ids[($pos-$Map.First)]
        if (!$Map -and $Request.ResumeId -and $pos -and $Stats.SourceLists[$key] -ceq $Request.ResumeId -and
            $id -cmatch '^[a-zA-Z0-9_-]{11}$' -and !$Stats.InconsistentTotal) { $valid=$true }
        if ($Stats.Cancelled.Contains($key) -and !$valid) { continue }
        $state=if ($Stats.Failed.Contains($key)) {'失敗'} elseif ($Stats.Cancelled.Contains($key)) {'已取消'} else {'無法確認'}
        $why=if (!$valid) {'無法核對原始身分，不能補下載'} elseif ($state -eq '失敗') {'下載或輸出處理失敗'}
            elseif ($state -eq '已取消') {'工作已取消'} else {'缺少可靠完成證據，請先核對檔案'}
        @{Position=$pos;Id=$id;Title=$Stats.ItemTitles[$key];State=$state;Reason=$why;Eligible=[bool]$valid}
    }
    $pending=[Collections.Generic.List[object]]::new()
    foreach($row in $rows){$pending.Add($row)}
    if ($Map) {
        for($i=$Map.First;$i -le $Map.Last;$i++){
            if ($Stats.Items.Contains("playlist:$i")) { continue }
            $uncertain=$Stats.BoundaryPositions.Contains($i) -or !$Stats.Drained -or $Stats.OtherVideoError
            $pending.Add(@{Position=$i;Id=$Map.Ids[($i-$Map.First)];Eligible=$true
                State=$(if($uncertain){'無法確認'}else{'未執行'})
                Reason=$(if($uncertain){'沒有完整項目紀錄'}else{'工作結束前未取得項目紀錄'})})
        }
    }
    $Request.PendingRows=$pending
    $Request.OriginalMap=$Map
}

function Invoke-RecoverablePlaylist($Request) {
    if ($Request.RecoveryJobStarted -or $Request.ReauthUsed) {
        Write-Log '[Recovery] StopReason=JobAlreadyStarted'
        return
    }
    $Request.RecoveryJobStarted=$true
    # Both synchronous attempts share this worker-local scope. Never recurse on expiry.
    $resumeJob=@{Id=$Request.ResumeId;Url=$Request.Url;Range=$Request.Range;First=1;Last=0;Attempt=0}
    $decision=$null
    if ($Request.Range) { $resumeJob.First=$Request.Range.Start;$resumeJob.Last=$Request.Range.End }
    $clock=[Diagnostics.Stopwatch]::StartNew()
    try { Start-Download -Request $Request }
    finally {
        if ($resumeJob.Boundary) {
            $resumeJob.Boundary.View.Dispose()
            $resumeJob.Boundary.Memory.Dispose()
            $resumeJob.Boundary=$null
        }
    }
    $previous=$resumeJob.Result
    if (!$previous) {
        Write-DownloadTiming 'JobTotal' $clock
        Publish-DownloadWorkerStatus 'Idle' $null $(if($Script:GuiDownloadWorker.Stop.IsSet){'cancelled'}else{'failed'})
        return
    }
    $final=$previous
    $recovered=0
    $fullResumeCompleted=$false
    if (!$Request.ManualSelection -and ($previous.TrustedExpiry -or $previous.JobFailureCategory -eq 'AuthenticationExpired')) {
        $decision=Get-ReauthenticationDecision $Request $resumeJob $previous $Script:GuiDownloadWorker
        Write-RecoveryDecision $decision $previous
        if ($decision.Allowed) {
            # The request belongs to the GUI job, not to a lease or child process.
            $Request.ReauthUsed=$true
            $resumeJob.Attempt=1
            $resumeJob.Prefix=$previous
            $resumeJob.Result=$null
            $resumeJob.Reason='ResourcePreparationFailed'
            $resumeJob.Prepare=[Diagnostics.Stopwatch]::new()
            Write-Log "已保留 $($previous.Success.Count) 項成功結果，正在重新取得 Chrome 認證資料（1／1）。"
            $Script:DownloadFatalStop=$false
            Start-Download -Request ($Request.Clone())
            if ($resumeJob.Result) {
                $final=$resumeJob.Result
                $next=$resumeJob.Next
                $tail=@{First=$next;Last=$resumeJob.Map.Last;Total=$resumeJob.Map.Total;Ids=@($resumeJob.Map.Ids|Select-Object -Skip ($next-$resumeJob.Map.First))}
                $knownTail=Get-ResumePosition $tail $final
                # Capture the retry outcome before the in-place merge adds earlier failures.
                $retryProjection=Get-DownloadJobProjection $final $Script:GuiDownloadWorker.Stop.IsSet $resumeJob.Failed
                $tailComplete=$resumeJob.Isolated -and !$resumeJob.Failed -and $final.PlaylistFinished -and
                    !$final.JobFailureCategory -and !$final.InconsistentTotal -and !$final.OtherVideoError -and
                    $final.Success.Count -eq $tail.Ids.Count -and $final.Items.Count -eq $tail.Ids.Count
                Merge-ResumeResults $resumeJob.Map $previous $final $next
                $fullResumeCompleted=!$resumeJob.Isolated -and $retryProjection.status -eq 'completed' -and
                    !$final.JobFailureCategory -and !$final.InconsistentTotal -and !$final.OtherVideoError -and
                    !$final.Unknown.Count -and !$final.Cancelled.Count
                $recovered=$final.Success.Count-$previous.Success.Count
                if ($tailComplete -and !$final.JobFailureCategory -and !$final.InconsistentTotal -and
                    !$Script:GuiDownloadWorker.Stop.IsSet -and $recovered -eq $tail.Ids.Count) {
                    $resumeJob.PartialCompleted=$true
                    $final.VerifiedRemaining=0
                }
                if ($knownTail) { $final.VerifiedRemaining=$resumeJob.Map.Ids.Count-$final.Items.Count }
            } else {
                $resumeJob.Failed=$true
                $previous.JobFailureCategory='UnsafeResume'
                $previous.JobFailureReason=switch ($resumeJob.Reason) {
                    'CookieExportFailed' {'無法重新取得 Chrome 認證資料，請檢查 Chrome 與 Bridge。'}
                    'ReauthenticationTimeout' {'重新取得或驗證認證資料逾時，請檢查連線。'}
                    'LoginValidationFailed' {'無法重新確認 YouTube 登入及 Premium 資格。'}
                    'PremiumValidationFailed' {'無法重新確認 Premium 資格。'}
                    'ResumeSnapshotFailed' {'重新驗證成功，但無法重新核對播放清單。'}
                    'PlaylistChanged' {'播放清單內容或順序已變更，已停止接續。'}
                    'ResumeAttemptFailed' {'清單核對通過，但無法啟動接續下載。'}
                    'ResourcePreparationFailed' {'無法安全準備重新認證，請檢查下載服務及使用鎖。'}
                    default {'已重新確認登入及 Premium 資格，但無法安全確認中斷項目的下載狀態。請檢查輸出資料夾。'}
                }
            }
        } else {
            $reason=switch ($decision.PrimaryReason) {
                'NoRemainingItems' {'已無剩餘項目'}
                'InitialSnapshotUnavailable' {'初始播放清單快照不完整'}
                'InitialSnapshotIncomplete' {'初始播放清單快照不完整'}
                'InitialIdentityConflict' {'播放清單身分不一致'}
                'AuthenticationEvidenceInsufficient' {'無法確認認證失效訊號'}
                'RetryLimitReached' {'本次重新認證額度已用完'}
                'WindowClosing' {'視窗正在關閉'}
                'UserCancelled' {'使用者已取消'}
                default {'無法確認下載程序及資源已安全收尾，請檢查工作紀錄'}
            }
            Write-Log "因$reason，未執行自動重新認證。已保留先前完成的下載結果。"
        }
    }
    $cancel=$Script:GuiDownloadWorker.Stop.IsSet -and !$final.JobFailureCategory
    if ($decision -and $Script:GuiDownloadWorker.Stop.IsSet -and !$resumeJob.Started) {
        $cancel=$true
        $final.JobFailureCategory=$null
        $final.JobFailureReason=''
        $resumeJob.Failed=$false
    }
    $projection=Get-DownloadJobProjection $final $cancel $resumeJob.Failed
    if ($resumeJob.Attempt) {
        $auth=if ($resumeJob.Validated) {'成功'} elseif ($cancel) {'已取消'} else {'失敗'}
        $reason=if ($cancel -and $Request.WindowClosing) {'WindowClosing'}
            elseif ($cancel) {'UserCancelled'}
            elseif (!$resumeJob.Started) {$resumeJob.Reason}
            elseif ($final.JobFailureCategory -eq 'AuthenticationExpired') {'RetryLimitReached'}
            elseif ($final.GuardFailure) {$final.GuardFailure}
            elseif ($resumeJob.PartialCompleted) {'PartialResumeCompleted'}
            elseif ($fullResumeCompleted) {'ResumeCompleted'}
            else {'ResumeAttemptFailed'}
        $outcome=if (!$resumeJob.Started) {'未執行'}
            elseif ($cancel) {'已取消'}
            elseif ($reason -eq 'RetryLimitReached') {'再次發生認證失效，已用完本次自動接續機會'}
            elseif ($reason -eq 'PartialResumeCompleted') {'部分恢復完成'}
            elseif ($reason -eq 'ResumeCompleted') {'成功完成'}
            else {'未完成，請查看停止原因'}
        if ($resumeJob.Isolated) {
            Write-Log "需要人工確認：$($resumeJob.IsolatedRange)中斷，原有資料已保留。"
            if ($resumeJob.Started) { Write-Log "接續起始位置：第 $($resumeJob.Next) 項。" }
            Write-Log "[Recovery] PartialResumeCompleted=$([bool]$resumeJob.PartialCompleted) RetainedUnknownCount=$($final.Unknown.Count)"
        }
        $verified=if ($reason -eq 'ResumeCompleted') {0} elseif ($null -eq $final.VerifiedRemaining) {'Unknown'} else {$final.VerifiedRemaining}
        Write-Log "[Recovery] ReauthenticationAttempted=True ReauthenticationSucceeded=$([bool]$resumeJob.Validated) ResumeStarted=$([bool]$resumeJob.Started) ResumeSucceeded=$($reason -eq 'ResumeCompleted') StopReason=$reason VerifiedRemaining=$verified"
        Write-Log "重新認證嘗試次數：1。重新認證結果：$auth。自動接續結果：$outcome。接續後成功：$recovered 項。"
    }
    if (!$Request.ManualSelection -or $resumeJob.Released) { Publish-PlaylistReview $Request $final $resumeJob.Map }
    Write-DownloadSummary $final $cancel $resumeJob.Failed $true
    Publish-DownloadWorkerStatus 'Idle' $final $projection.status
    Write-DownloadTiming 'JobTotal' $clock
}


function Start-Download {
    param(
        $TrackerConfiguration = $null,
        [string]$TrackerConfigPath = '',
        [string]$TrackerArchivePath = '',
        [IO.FileStream]$TrackerLease,
        [hashtable]$Request
    )
    if (-not $Script:HeadlessMode -and (Test-MusicRenamerGuiBusy $Script:RenamerGuiSession)) {
        Show-MusicRenamerGuiNotice '請先關閉本次開啟的 Music Renamer，再開始下載。'
        return
    }
    $url = if ($TrackerConfiguration) { [string]$TrackerConfiguration.playlist_url } elseif ($Request) { $Request.Url } else { $urlBox.Text.Trim() }
    if ([string]::IsNullOrWhiteSpace($url)) {
        [System.Windows.Forms.MessageBox]::Show('請貼上影片或播放清單網址。', '缺少網址', 'OK', 'Warning') | Out-Null
        return
    }
    if ($Script:DownloadState -ne 'Idle' -or ($Script:ActiveProcess -and -not $Script:ActiveProcess.HasExited)) {
        [System.Windows.Forms.MessageBox]::Show('已有下載工作進行中。', '請稍候', 'OK', 'Information') | Out-Null
        return
    }

    $providerSession = $null
    $ytDlpLease = $null
    $bridgeLease = $null
    $downloadStatistics = New-DownloadStatistics
    $downloadStatistics.IsTracker = [bool]$TrackerConfiguration
    $videoBatch = if ($Script:GuiDownloadWorker -and $Request -and -not $Request.Playlist -and $Request.Urls.Count -gt 1) {
        $downloadStatistics.IsVideoBatch = $true
        $downloadStatistics.ExpectedTotal = $Request.Urls.Count
        @{ Statistics=$downloadStatistics; Fatal=$false; Denied=[Collections.Generic.HashSet[string]]::new() }
    }
    $jobClock = if ($Script:GuiDownloadWorker) { [Diagnostics.Stopwatch]::StartNew() }
    $Script:DownloadCancelled = $false
    try {
        $startButton.Enabled = $false
        $cancelButton.Enabled = $true
        Assert-DownloadNotCancelled
        Set-DownloadPhase '檢查下載依賴'
        Publish-DownloadWorkerStatus 'PreparingDependencies' $downloadStatistics
        $dependencyClock = if ($jobClock) { [Diagnostics.Stopwatch]::StartNew() }
        try { Ensure-Tools }
        catch {
            if ($Script:GuiDownloadWorker -and $Script:GuiDownloadWorker.Stop.IsSet) { throw }
            throw "下載依賴檢查或安裝失敗，請查看工具與維護中的依賴狀態。$($_.Exception.Message)"
        }
        finally { Write-DownloadTiming 'Dependencies' $dependencyClock }
        Assert-DownloadNotCancelled
        $ytDlpLease = Enter-YtDlpUse $YtDlp

        $format = if ($TrackerConfiguration -and $TrackerConfiguration.audio_format) { [string]$TrackerConfiguration.audio_format } elseif ($Request) { $Request.Format } else { $formatBox.SelectedItem.ToString().ToLowerInvariant() }
        $qualityMode = if ($TrackerConfiguration -and $TrackerConfiguration.quality_mode) { [string]$TrackerConfiguration.quality_mode } elseif ($Request) { $Request.QualityMode } else { $qualityModeBox.SelectedItem.ToString() }
        $preserveSource = $qualityMode -eq '保留來源最佳品質'
        $qualityLabel = if ($TrackerConfiguration -and $TrackerConfiguration.transcode_quality) { [string]$TrackerConfiguration.transcode_quality } elseif ($Request) { $Request.Quality } else { $qualityBox.SelectedItem.ToString() }
        $quality = if ($qualityLabel.StartsWith('0')) { '0' } else { $qualityLabel }
        $destination = if ($TrackerConfiguration) { [string]$TrackerConfiguration.output_folder } elseif ($Request) { $Request.Destination } else { $folderBox.Text.Trim() }
        if ([string]::IsNullOrWhiteSpace($destination)) { $destination = $OutputRoot }
        New-Item -ItemType Directory -Force -Path $destination | Out-Null

        $args = [System.Collections.Generic.List[string]]::new()
        $args.Add('--no-update')
        $args.Add('--newline')
        $args.Add('--no-mtime')
        $args.Add('--no-quiet')
        if ($videoBatch) {
            # Every child handles one input. The worker, not yt-dlp, advances the batch.
            $args.Add('--ignore-config')
            $args.Add('--abort-on-error')
        } else { $args.Add('--ignore-errors') }
        $args.Add('--windows-filenames')
        # Resolve authentication once per attempt.  In Cookie
        # Bridge mode this performs one fresh export and validation; every
        # item in the same playlist then reuses the resulting cookie file.
        Set-DownloadPhase '準備登入方式'
        Publish-DownloadWorkerStatus 'Authenticating' $downloadStatistics
        $selectedAuthentication = if ($TrackerConfiguration) { Get-TrackedPlaylistAuthenticationContext $TrackerConfiguration } elseif ($Request) { $Request.Authentication } else { Get-SelectedAuthenticationContext }
        if ($Request.ManualSelection -or $selectedAuthentication.Mode -eq 'CookieBridge') { $bridgeLease = Enter-CookieBridgeDownloadLease }
        # Use the same account probe as a playlist so an unavailable first item
        # is handled by its own download instead of rejecting batch admission.
        $validationUrl = if ($videoBatch) { $CookieBridgeValidationUrl } else { $url }
        # Each attempt owns its own leases, validated credentials and process tree.
        Assert-DownloadNotCancelled
        $authClock=[Diagnostics.Stopwatch]::StartNew()
        try { $authentication = Resolve-AuthenticationContextValue $selectedAuthentication $validationUrl $preserveSource $true }
        finally { if ($resumeJob.Attempt) { Write-DownloadTiming 'Reauthentication' $authClock } }
        if ($resumeJob) {
            Assert-DownloadNotCancelled
            if ($resumeJob.Attempt) {
                $resumeJob.Validated=$true
                $resumeJob.Reason='ResumeSnapshotFailed'
                Write-Log '已重新確認登入及 Premium 資格，正在核對播放清單及下載進度。'
            }
            Set-DownloadPhase $(if ($resumeJob.Attempt) {'確認播放清單是否變動'} else {'核對播放清單'})
            try { $snapshot=Get-ResumeMap $resumeJob $authentication }
            catch {
                if ($_.Exception.Message -cmatch '^\[SNAP-(ID|ORDER|TOTAL|RANGE)\]') {
                    if ($resumeJob.Attempt) { $resumeJob.Reason='PlaylistChanged' }
                    else { Write-Log '[Recovery] StopReason=InitialIdentityConflict' }
                }
                throw
            }
            if ($resumeJob.Attempt) {
                Assert-DownloadNotCancelled
                if (!$snapshot) { throw '無法重新核對播放清單。' }
                if (($snapshot|ConvertTo-Json -Compress) -cne ($resumeJob.Map|ConvertTo-Json -Compress)) {
                    $resumeJob.Reason='PlaylistChanged'
                    throw '播放清單已變動或無法核對，已停止接續。'
                }
                $dispatch=Get-PlaylistDispatch $snapshot $resumeJob.Prefix
                Assert-DownloadNotCancelled
                Write-Log "[Recovery] RecoveryMode=$($dispatch.Mode)"
                if ($dispatch.Mode -eq 'PartialResume') {
                    $resumeJob.Isolated=$dispatch.IsolatedCount
                    $first=$dispatch.FirstIsolated
                    $end=$dispatch.ResumePosition-1
                    $resumeJob.IsolatedRange=if ($first -eq $end) {"第 $first 項"} else {"第 $first 至 $end 項"}
                    Write-Log "[Recovery] IsolationBoundaryVerified IsolatedCount=$($dispatch.IsolatedCount) IsolatedPositions=$first-$end ResumeStart=$($dispatch.ResumePosition) ResumeEnd=$($snapshot.Last)"
                    Write-Log "$($resumeJob.IsolatedRange)的結果無法確認，已保留原有資料。"
                }
                Write-Log "[Recovery] ResumeAllowed=$($dispatch.Allowed) BlockingReasons=$($dispatch.BlockingReasons -join ',')"
                if (!$dispatch.Allowed) {
                    $resumeJob.Reason=$dispatch.PrimaryReason
                    throw '無法安全接續。'
                }
                $next=$dispatch.ResumePosition
                $resumeJob.Next=$next
                $resumeJob.Reason='ResumeAttemptFailed'
                $resumeJob.Prefix.VerifiedRemaining=$snapshot.Ids.Count-$resumeJob.Prefix.Items.Count
                $Request.Range=@{Start=$next;End=$snapshot.Last;Spec=("$next"+':'+$snapshot.Last);Hint="正在接續第 $next 項。"}
                Assert-DownloadNotCancelled
                $resumeJob.Map=$snapshot
                $resumeJob.Map.From=$resumeJob.Next
                $resumeJob.Prepare.Restart()
                Set-DownloadPhase '準備繼續下載'
            } elseif ($Request.ManualSelection) {
                $original=$Request.OriginalMap
                if ($original -and (!$snapshot -or $snapshot.Total -ne $original.Total -or $snapshot.First -ne $original.First -or
                    $snapshot.Last -ne $original.Last -or ($snapshot.Ids -join ',') -cne ($original.Ids -join ','))) {
                    throw '原播放清單範圍已變動，未補下載。'
                }
                $resumeJob.Map=New-ManualPlaylistPlan $snapshot $Request.ManualSelection
                $positions=$resumeJob.Map.Positions
                $Request.Range=@{Start=$positions[0];End=$positions[-1];Positions=$positions;Spec=($positions -join ',');Hint="人工補下載 $($positions.Count) 項"}
            } else { $resumeJob.Map=$snapshot }
            if ($snapshot) { Write-Log '已確認本次下載範圍。' }
            else { Write-Log '無法完整核對播放清單順序。本次下載將正常進行，但無法使用自動接續功能。' }
        }
        Assert-DownloadNotCancelled
        Add-YtDlpAccessArguments $args $authentication
        $selectedBrowser = if ($authentication.Mode -eq 'Browser') { $authentication.Browser } else { $null }
        if ($selectedBrowser -eq 'chrome' -and @(Get-Process -Name 'chrome' -ErrorAction SilentlyContinue).Count -gt 0) {
            Write-Log '[Auth Warning] 偵測到 Chrome 正在執行。'
            Write-Log '[Auth Warning] yt-dlp 在 Windows 上可能無法複製 Chrome Cookie database。'
            Write-Log '[Auth Warning] 如果出現 Cookie database 錯誤，請完全關閉 Chrome 後重試。'
        }
        $downloadClient = 'Auto'
        $formatSelector = 'bestaudio/best'
        if ($preserveSource) {
            Set-DownloadPhase '準備下載服務'
            Publish-DownloadWorkerStatus 'PreparingProvider' $downloadStatistics
            $providerClock = if ($jobClock) { [Diagnostics.Stopwatch]::StartNew() }
            try {
                $providerSession = Ensure-PoTokenProvider
                $confirmClock = if ($jobClock) { [Diagnostics.Stopwatch]::StartNew() }
                if (-not (Test-PoTokenProviderPing $providerSession.BaseUrl)) {
                    throw 'PO Token provider 未通過 /ping 健康檢查；不會以 Auto client 繼續。'
                }
                if ($confirmClock) { Write-DownloadTiming 'ProviderConfirm' $confirmClock }
            } catch {
                if ($Script:GuiDownloadWorker -and $Script:GuiDownloadWorker.Stop.IsSet) { throw }
                throw "下載服務準備失敗，請檢查 Deno、Provider 與本機連線。$($_.Exception.Message)"
            } finally { Write-DownloadTiming 'ProviderPreparation' $providerClock }
            Drain-PoTokenProviderOutput
            $downloadClient = 'web_music'
            # The cached upstream ZIP in the default search path would shadow the patched bundle.
            $args.Add('--no-plugin-dirs')
            $args.Add('--plugin-dirs'); $args.Add($providerSession.PluginRoot)
            $args.Add('--extractor-args'); $args.Add('youtube:player_client=web_music')
            $args.Add('--extractor-args'); $args.Add("youtubepot-bgutilhttp:base_url=$($providerSession.BaseUrl)")
            Write-Log '[Client] web_music'
            Write-Log '[PO Token] Provider ready'
            # yt-dlp evaluates slash-separated alternatives again for every
            # playlist item, so no format selected for one item is reused by
            # the next item. The final alternatives retain the existing
            # best-original-audio fallback without lossy conversion.
            $formatSelector = "(774/141/251/bestaudio)[vcodec=none][acodec!=none][ext~='^(webm|opus|m4a|mp4|flac|wav|mp3)$'][acodec~='^(opus|aac|mp4a.*|flac|pcm_.*|mp3)$']"
            $args.Add('-f'); $args.Add($formatSelector)
            $args.Add('--use-postprocessor'); $args.Add('SourceAudioFilter:when=pre_process')
            # Remux only WebM sources (774/251) to an Opus container. Format
            # 141 is already AAC/m4a and is intentionally left unchanged.
            $args.Add('--remux-video'); $args.Add('webm>opus')
            $args.Add('--print'); $args.Add('before_dl:__YAD_PREFERRED_FORMAT__%(.{id,playlist_index,playlist_count,n_entries,format_id,yad_format,ext,acodec,formats})j')
            Write-Log '逐項選擇來源音訊，保留原始編碼。'
        } else {
            $args.Add('-f'); $args.Add('bestaudio/best')
            $args.Add('--use-postprocessor'); $args.Add('SourceAudioFilter:when=pre_process;preserve=false')
            $args.Add('-x')
            $args.Add('--audio-format'); $args.Add($format)
            if ($format -notin @('flac', 'wav')) {
                $args.Add('--audio-quality'); $args.Add($quality)
            }
            $args.Add('--print'); $args.Add('before_dl:__YAD_ITEM_START__%(.{id,playlist_index,playlist_count,n_entries,format_id,yad_format})j')
            Write-Log "重新編碼為 $format，音質 $qualityLabel"
        }
        $args.Add('--plugin-dirs'); $args.Add($MetadataPluginRoot)
        $args.Add('--embed-metadata')
        # WAV has no interoperable cover-art convention supported by yt-dlp;
        # all source-preserving outputs (.opus/.m4a) and other GUI formats do.
        if ($preserveSource -or $format -ne 'wav') {
            $args.Add('--embed-thumbnail')
            $args.Add('--convert-thumbnails'); $args.Add('jpg')
        }
        $preserveMetadataValue = if ($preserveSource) { 'true' } else { 'false' }
        $args.Add('--use-postprocessor'); $args.Add("SourceMetadataPrepare:when=video;client=$downloadClient;preserve=$preserveMetadataValue;target=$format")
        $args.Add('--use-postprocessor'); $args.Add("SourceMetadata:when=after_move;client=$downloadClient;preserve=$preserveMetadataValue")
        # Preserve existing per-video after_video accounting. Under ignore-errors
        # this is not proof all postprocessors succeeded.
        $args.Add('--print'); $args.Add('after_video:__YAD_ITEM_SUCCESS__%(.{id,playlist_index,playlist_count,n_entries,format_id})j')
        $args.Add('--progress')
        $args.Add('--no-overwrites')
        $args.Add('-o'); $args.Add((Join-Path $destination '%(playlist_index&{} - |)s%(yad_title)s [%(yad_format|unknown)s] [%(id)s].%(ext)s'))
        $playlistRequested = if ($TrackerConfiguration) { $true } elseif ($Request) { $Request.Playlist } else { [bool]$playlistCheck.Checked }
        if ($TrackerConfiguration) {
            if ([string]::IsNullOrWhiteSpace($TrackerArchivePath)) { throw '追蹤下載缺少 archive 路徑。' }
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $TrackerArchivePath) | Out-Null
            $args.Add('--download-archive'); $args.Add($TrackerArchivePath)
        }
        if ($preserveSource) { Write-Log "開始下載：保留來源音訊（優先高音質），輸出至 $destination" }
        else { Write-Log "開始下載：重新編碼為 $format，輸出至 $destination" }
        if ($authentication.Mode -eq 'CookieFile') {
            Write-Log '[Auth] Download mode: cookies file'
        } elseif ($authentication.Mode -eq 'Browser') {
            $browserName = $authentication.Browser
            Write-Log '[Auth] Download mode: browser'
            Write-Log "[Auth] Browser: $browserName"
        } else {
            if ($authentication.Mode -eq 'None') { Write-Log '登入方式：不使用登入' }
        }


        if ($videoBatch) {
            foreach ($videoUrl in $Request.Urls) {
                if ($Script:GuiDownloadWorker.Stop.IsSet -or $videoBatch.Fatal) { break }
                if ($providerSession -and $Script:PoTokenProviderProcess -and $Script:PoTokenProviderProcess.Process.HasExited) {
                    $videoBatch.Fatal = $true
                    Write-Log '[Batch] PO Token Provider 已結束，停止其餘項目。'
                    break
                }
                $videoId = $videoUrl.Substring($videoUrl.LastIndexOf('=') + 1)
                $position = $downloadStatistics.Items.Count + 1
                Write-Log "[Batch] 第 $position／$($downloadStatistics.ExpectedTotal) 項"
                $itemArguments = $args.ToArray() + @('--no-playlist','--break-match-filters',"!playlist_id & id = $videoId",'--',$videoUrl)
                $itemStatistics = New-DownloadStatistics
                $itemStatistics.RequestedKey = "video:$videoId"
                Invoke-PreparedDownload -Arguments $itemArguments -downloadStatistics $itemStatistics `
                    -preserveSource $preserveSource -providerSession $providerSession -authentication $authentication `
                    -bridgeLease $bridgeLease -VideoBatch $videoBatch -VideoKey "video:$videoId"
            }
            Write-VideoBatchResult $videoBatch $(if ($Script:GuiDownloadWorker.Stop.IsSet) {'cancelled'} elseif ($videoBatch.Fatal -or $downloadStatistics.OtherVideoError -or $downloadStatistics.Failed.Count -or $downloadStatistics.Unknown.Count) {'failed'} else {'completed'})
        } else {
            if ($playlistRequested) {
                $args.Add('--yes-playlist')
                if (!$TrackerConfiguration -and $Request -and $Script:GuiDownloadWorker -and !$HeadlessTrackedConfig) {
                    # The title is for this session only. Keep tracker and headless event schemas unchanged.
                    for ($i=0;$i -lt $args.Count;$i++) {
                        if ($args[$i] -cmatch '^before_dl:__YAD_(PREFERRED_FORMAT|ITEM_START)__') {
                            $args[$i]=$args[$i].Replace('{id,playlist_index','{id,title,playlist_id,playlist_index')
                        }
                    }
                    # Keep both GUI scopes independent of external selection and ordering options.
                    $args.Add('--ignore-config')
                    if ($Request.Range) {
                        $downloadStatistics.Range=$Request.Range
                        $args.Add('--playlist-items')
                        $args.Add($Request.Range.Spec)
                        Write-Log $Request.Range.Hint
                    }
                }
                $args.Add('--print'); $args.Add('playlist:__YAD_PLAYLIST_FINISHED__%(.{id,playlist_count,n_entries})j')
            } else {
                $args.Add('--no-playlist')
                $downloadStatistics.RequestedKey = 'video:' + ($url -replace '^.*\?v=','')
                # Canonical video URLs should resolve without any collection context.
                $args.Add('--break-match-filters'); $args.Add('!playlist_id & id = ' + ($url -replace '^.*\?v=',''))
            }
            $args.Add('--'); $args.Add($url)
            if ($resumeJob.Map) {
                $filter=$args.FindIndex([Predicate[string]]{ param($s) $s.StartsWith('SourceAudioFilter:') })
                if ($filter -lt 0) { throw '無法啟用播放清單身分核對。' }
                if ($Request.ManualSelection) { $args.Insert(0,'--no-continue');$filter++ }
                $args[$filter]+=if ($Request.ManualSelection) {';guard=manual'} elseif ($resumeJob.Attempt) {';guard=resume'} else {';guard=initial'}
                if ($resumeJob.Attempt) {
                    $args.Insert(0,'--no-continue')
                    Write-DownloadTiming 'ResumePreparation' $resumeJob.Prepare
                    Set-DownloadPhase '繼續下載'
                }
            }
            Invoke-PreparedDownload -Arguments $args.ToArray() -downloadStatistics $downloadStatistics `
                -preserveSource $preserveSource -providerSession $providerSession -authentication $authentication `
                -playlistRequested $playlistRequested -TrackerConfiguration $TrackerConfiguration -TrackerConfigPath $TrackerConfigPath `
                -TrackerArchivePath $TrackerArchivePath -TrackerLease $TrackerLease -ytDlpLease $ytDlpLease -bridgeLease $bridgeLease
        }
    } catch {
        $cancelled = $Script:GuiDownloadWorker -and $Script:GuiDownloadWorker.Stop.IsSet
        if ($cancelled) { Write-Log '[Download] 準備已取消。' }
        elseif ($resumeJob -and $downloadStatistics.Settled) { Write-Log '[Recovery] StopReason=SettlementInterrupted' }
        elseif ($resumeJob.Attempt) { Write-Log "[Recovery] PreparationStopped=$($resumeJob.Reason)" }
        else { Write-Log "錯誤：$($_.Exception.Message)" }
        if ($videoBatch) {
            Write-VideoBatchResult $videoBatch $(if ($cancelled) {'cancelled'} else {'failed'})
        } elseif ($Script:GuiDownloadWorker -and !$resumeJob) {
            Publish-DownloadWorkerStatus 'Idle' $downloadStatistics $(if ($cancelled) {'cancelled'} else {'failed'})
        }
        if ($TrackerConfiguration) {
            Write-Log '[Tracker] Check failed before playlist processing'
            Write-Log "[Tracker] Reason: $($_.Exception.Message)"
        } elseif (-not $Script:GuiDownloadWorker) {
            [System.Windows.Forms.MessageBox]::Show((Protect-DownloaderLog $_.Exception.Message), '下載失敗', 'OK', 'Error') | Out-Null
        }
        Close-DownloadJob
        if (($TrackerLease -or $ytDlpLease) -and $Script:ActiveProcess) { $Script:ActiveProcess.WaitForExit() }
        if ($resumeJob) {
            # An exception after settlement must not discard the completed prefix or authorize another attempt.
            if ($downloadStatistics.Settled) {
                $downloadStatistics.FatalConflict=$true
                $downloadStatistics.JobFailureCategory='UnsafeResume'
                $downloadStatistics.JobFailureReason='下載結算中斷，已保留可確認的項目。'
                $resumeJob.Result=$downloadStatistics
                $resumeJob.Failed=$true
            }
            if (!$downloadStatistics.Settled -or !$resumeJob.ContainsKey('Released')) {
                Close-RecoveryResources $resumeJob $ytDlpLease $providerSession $bridgeLease
            }
            $ytDlpLease=$bridgeLease=$null
        } else {
            if ($ytDlpLease) { Exit-YtDlpUse $ytDlpLease; $ytDlpLease = $null }
            if ($providerSession) { Stop-PoTokenProvider }
            if ($bridgeLease) { Close-BridgeDownloadLease $bridgeLease; $bridgeLease = $null }
        }
        $Script:ActiveProcess = $null
        $Script:SuspendedDownloadPids = @()
        $Script:DownloadContext = $null
        $Script:DownloadState = 'Idle'
        $startButton.Enabled = $true
        $cancelButton.Enabled = $false
        $cancelButton.Text = '停止'
        if ($TrackerConfiguration) {
            if ($Script:HeadlessMode) {
                $Script:HeadlessLastResult = [pscustomobject]@{
                    success = $false
                    rename_requested = $false
                    rename_results = @()
                    new_videos_downloaded = 0
                    no_change = $false
                    failed_items = 0
                    skipped_items = 0
                    reason = $_.Exception.Message
                }
            }
            try { Update-TrackedPlaylistTimestamps $TrackerConfigPath $false $TrackerLease } catch { Write-Log "[Tracker] 無法更新檢查時間：$($_.Exception.Message)" }
            finally { if ($TrackerLease) { $TrackerLease.Dispose() } }
            Start-NextTrackedPlaylistCheck
        }
    } finally {
        $cleanupClock = if ($videoBatch -and $jobClock) { [Diagnostics.Stopwatch]::StartNew() }
        if ($videoBatch -and $providerSession) { Stop-PoTokenProvider }
        if ($bridgeLease -and $Script:DownloadContext.BridgeLease -ne $bridgeLease) { Close-BridgeDownloadLease $bridgeLease }
        if ($ytDlpLease -and $Script:DownloadContext.YtDlpLease -ne $ytDlpLease) {
            Exit-YtDlpUse $ytDlpLease -Uncertain:($Script:ActiveProcess -and -not $Script:ActiveProcess.HasExited)
        }
        Write-DownloadTiming 'BatchCleanup' $cleanupClock
        if (!$resumeJob) { Write-DownloadTiming 'JobTotal' $jobClock }
    }
}

function Write-HeadlessDownloadResult([string]$Path, $Result) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    $Path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $fullPath = [IO.Path]::GetFullPath($Path)
    $inputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($HeadlessTrackedConfig)
    $stateRoot = [IO.Path]::GetFullPath($Script:TrackedPlaylistsRoot).TrimEnd('\') + '\'
    if ($fullPath.StartsWith($stateRoot, [StringComparison]::OrdinalIgnoreCase) -or
        $fullPath -ieq $inputPath -or
        $fullPath -match '(?i)[\\/]data[\\/]tracked-playlists[\\/]') {
        throw 'Headless result output cannot target Tracker state.'
    }
    $directory = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($directory)) { New-Item -ItemType Directory -Force -Path $directory | Out-Null }
    $temporaryPath = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [System.IO.File]::WriteAllText($temporaryPath, (($Result | ConvertTo-Json -Depth 6) + "`r`n"), [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
    } finally {
        if (Test-Path -LiteralPath $temporaryPath) { Remove-Item -LiteralPath $temporaryPath -Force }
    }
}

if ($Script:HeadlessMode) {
    # Minimal non-visual state objects used by the existing download pipeline.
    # No WinForms assembly, Form, timer, picker, or MessageBox is created.
    $startButton = [pscustomobject]@{ Enabled = $true }
    $cancelButton = [pscustomobject]@{ Enabled = $false; Text = '停止' }
    $trackCheckButton = [pscustomobject]@{ Enabled = $true }
    $downloadTimer = [pscustomobject]@{}
    $downloadTimer | Add-Member -MemberType ScriptMethod -Name Start -Value { }
    $downloadTimer | Add-Member -MemberType ScriptMethod -Name Stop -Value { }

    if ($Script:GuiDownloadWorker) {
        $incoming=$Script:GuiDownloadWorker.Request
        if ($incoming.ContainsKey('ManualSelection') -and (!$incoming.ManualSelection.Count -or !$incoming.Playlist -or
            !$incoming.ResumeId -or $incoming.TrackerPaths)) { throw '補下載範圍無效，未開始下載。' }
        if ($Script:GuiDownloadWorker.Request.TrackerPaths) {
            foreach ($path in $Script:GuiDownloadWorker.Request.TrackerPaths) {
                if ($Script:GuiDownloadWorker.Stop.IsSet -or $Script:DownloadFatalStop) { break }
                Invoke-TrackedPlaylistCheck $path
            }
        } elseif ($Script:GuiDownloadWorker.Request.Playlist -and $Script:GuiDownloadWorker.Request.ResumeId -and ($Script:GuiDownloadWorker.Request.ManualSelection -or $Script:GuiDownloadWorker.Request.Authentication.Mode -eq 'CookieBridge')) {
            Invoke-RecoverablePlaylist $Script:GuiDownloadWorker.Request
        } else { Start-Download -Request $Script:GuiDownloadWorker.Request }
        return
    }

    $headlessExitCode = 1
    $externalConfigLease = $null
    try {
        $resolvedConfigPath = (Resolve-Path -LiteralPath $HeadlessTrackedConfig).Path
        $configDirectory = [IO.Path]::GetDirectoryName($resolvedConfigPath)
        if ($configDirectory -ine $Script:TrackedPlaylistsRoot) {
            # Direct callers may supply a config from another checkout.
            $externalConfigLease = Enter-TrackedPlaylistStorage $configDirectory
        }
        Invoke-TrackedPlaylistCheck $resolvedConfigPath
        if (-not $Script:HeadlessLastResult) {
            throw 'Headless tracker 沒有產生執行結果。'
        }
        $headlessExitCode = if ($Script:HeadlessLastResult.success) { 0 } else { 1 }
    } catch {
        Write-Log "[Tracker] Headless check failed: $($_.Exception.Message)"
        $Script:HeadlessLastResult = [pscustomobject]@{
            success = $false
            new_videos_downloaded = 0
            no_change = $false
            failed_items = 0
            skipped_items = 0
            reason = $_.Exception.Message
        }
        $headlessExitCode = 1
    } finally {
        if ($externalConfigLease) { $externalConfigLease.Dispose() }
    }
    $loadedAssemblyNames = @([AppDomain]::CurrentDomain.GetAssemblies() | ForEach-Object { $_.GetName().Name })
    $resultEnvelope = [ordered]@{
        success = [bool]$Script:HeadlessLastResult.success
        status = if ($Script:HeadlessLastResult.status) { $Script:HeadlessLastResult.status } elseif ($Script:HeadlessLastResult.success) { 'completed' } else { 'failed' }
        download_success = if ($null -ne $Script:HeadlessLastResult.PSObject.Properties['download_success']) { [bool]$Script:HeadlessLastResult.download_success } else { [bool]$Script:HeadlessLastResult.success }
        requires_attention = [bool]$Script:HeadlessLastResult.requires_attention
        rename_requested = $false
        rename_results = @()
        new_videos_downloaded = [int]$Script:HeadlessLastResult.new_videos_downloaded
        no_change = [bool]$Script:HeadlessLastResult.no_change
        failed_items = [int]$Script:HeadlessLastResult.failed_items
        skipped_items = [int]$Script:HeadlessLastResult.skipped_items
        reason = Protect-DownloaderLog ([string]$Script:HeadlessLastResult.reason)
        winforms_loaded = ($loadedAssemblyNames -contains 'System.Windows.Forms')
    }
    try { Write-HeadlessDownloadResult $HeadlessResultPath $resultEnvelope }
    catch {
        [Console]::Error.WriteLine('[Tracker] 無法寫入結果，請確認目錄權限與檔案是否使用中。')
        $headlessExitCode = 1
    }
    exit $headlessExitCode
}

. (Join-Path $AppRoot 'integrations\music-renamer\MusicRenamerLauncher.ps1')
$form = [System.Windows.Forms.Form]@{
    Text='YouTube 音訊下載器'; Size=[Drawing.Size]::new(1120,800); MinimumSize=[Drawing.Size]::new(900,680)
    StartPosition='CenterScreen'; Font=[Drawing.Font]::new('Microsoft JhengHei UI',10); AutoScaleMode='Font'
}
. (Join-Path $AppRoot 'DownloaderGuiStyle.ps1')
. (Join-Path $AppRoot 'DownloaderGuiLayout.ps1')
. (Join-Path $AppRoot 'DownloaderGuiWork.ps1')
$urlBox.Add_TextChanged({ Update-GuiDownloadInput })
$playlistCheck.Add_CheckedChanged({ Update-GuiDownloadInput })
$chooseEntries.Add_CheckedChanged({ Update-GuiDownloadInput })
$rangeStart.Add_TextChanged({ Update-GuiDownloadInput })
$rangeEnd.Add_TextChanged({ Update-GuiDownloadInput })
$useIndex.Add_Click({
    $location=Get-PlaylistLocation $urlBox.Text.Trim()
    if ($location.Index) {
        $chooseEntries.Checked=$true
        $rangeStart.Text=[string]$location.Index
        $rangeEnd.Clear()
        $rangeEnd.Focus() | Out-Null
    }
})
Update-GuiDownloadInput
. (Join-Path $AppRoot 'CookieBridgeGui.ps1')
$Script:GuiDownloadCoordinator = @{ Work=$null; Closing=$false; Auxiliary=$false; Result=''; Statistics=$null }

function Format-TrackerDate([object]$Value) {
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) { return '—' }
    try { return ([datetime]::Parse([string]$Value).ToLocalTime().ToString('yyyy-MM-dd HH:mm')) } catch { return [string]$Value }
}

function Get-TrackerArchiveCount([string]$PlaylistId) {
    try {
        $paths = Get-TrackedPlaylistStatePaths $PlaylistId
        if (-not (Test-Path -LiteralPath $paths.ArchivePath -PathType Leaf)) { return 0 }
        return @([System.IO.File]::ReadLines($paths.ArchivePath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and -not $_.StartsWith('#') }).Count
    } catch { return '錯誤' }
}

function Refresh-TrackedPlaylistGrid {
    if (-not $trackerGrid) { return }
    $selected = Get-SelectedTrackerPath
    $selectedRow = $null
    $trackerGrid.Rows.Clear()
    foreach ($item in @(Get-TrackedPlaylistConfigurations)) {
        if ($item.Configuration) {
            $c = $item.Configuration
            $rowIndex = $trackerGrid.Rows.Add(
                [string]$c.playlist_title,
                $(if ([bool]$c.enabled) { '已啟用' } else { '已停用' }),
                (Format-TrackerDate $c.last_checked_at),
                (Get-TrackerArchiveCount ([string]$c.playlist_id))
            )
            $trackerGrid.Rows[$rowIndex].Tag = $item.Path
            $trackerGrid.Rows[$rowIndex].Cells[0].Tag = $c
        } else {
            $rowIndex = $trackerGrid.Rows.Add([IO.Path]::GetFileName($item.Path),'設定錯誤','—','—')
            $trackerGrid.Rows[$rowIndex].Cells[0].Tag = Protect-DownloaderLog $item.Error
        }
        if ($item.Path -eq $selected) { $selectedRow=$trackerGrid.Rows[$rowIndex] }
    }
    if ($selectedRow) { $trackerGrid.CurrentCell=$selectedRow.Cells[0] }
    Update-TrackerSelectionDetails
}

function Get-SelectedTrackerPath {
    if ($trackerGrid.SelectedRows.Count -eq 0) { return '' }
    return [string]$trackerGrid.SelectedRows[0].Tag
}

function Update-TrackerSelectionDetails {
    $item = if ($trackerGrid.SelectedRows.Count) { $trackerGrid.SelectedRows[0].Cells[0].Tag }
    $actionable = $item -and $item -isnot [string]
    foreach ($button in $trackEditButton,$trackToggleButton,$trackRemoveButton) {
        $button.Enabled=[bool]($actionable -and -not $Script:GuiDownloadCoordinator.Work)
    }
    $trackSelectedButton.Enabled=[bool]($actionable -and $startButton.Enabled -and -not $Script:TrackerBatchActive)
    if ($actionable) {
        $trackToggleButton.Text=if ($item.enabled) { '停用' } else { '啟用' }
        $trackerDetails.Lines = @(
            "認證：$(Get-DownloaderAuthLabel $item.auth_mode)    上次成功：$(Format-TrackerDate $item.last_success_at)"
            "輸出資料夾：$($item.output_folder)"
            "網址：$($item.playlist_url)"
        )
    } else {
        $trackToggleButton.Text='啟用／停用'
        $trackerDetails.Text=if ($item) { [string]$item } else { '選取清單以查看詳細資料。' }
    }
}

function Show-TrackerUrlDialog {
    $dialog=[Windows.Forms.Form]@{
        Text='新增播放清單'; ClientSize=[Drawing.Size]::new(560,188); StartPosition='CenterParent'
        Font=$form.Font; AutoScaleMode='Font'; FormBorderStyle='FixedDialog'; MaximizeBox=$false; MinimizeBox=$false; ShowInTaskbar=$false
    }
    try {
        $layout=New-DownloaderTable 1 14
        $dialog.Controls.Add($layout)
        Add-DownloaderRow $layout (New-DownloaderLabel 'YouTube 播放清單網址' 'section')
        $box=[Windows.Forms.TextBox]@{ Dock='Top'; AccessibleName='YouTube 播放清單網址' }
        Add-DownloaderRow $layout $box
        Add-DownloaderRow $layout (New-DownloaderLabel '沿用「下載音訊」的登入、音質與輸出資料夾。' 'muted')
        Add-DownloaderRow $layout ([Windows.Forms.Panel]::new()) 100
        $ok=New-DownloaderButton '下一步' 'primary'; $ok.DialogResult='OK'
        $cancel=New-DownloaderButton '取消'; $cancel.DialogResult='Cancel'
        Add-DownloaderRow $layout (New-DownloaderActions @($ok,$cancel))
        $dialog.AcceptButton=$ok
        $dialog.CancelButton=$cancel
        Set-DownloaderWindowTheme $dialog
        if ($dialog.ShowDialog($form) -ne 'OK') { return '' }
        return $box.Text.Trim()
    } finally { $dialog.Dispose() }
}

function Show-TrackerEditDialog([string]$ConfigPath) {
    $c=Read-TrackedPlaylistConfiguration $ConfigPath
    $dialog=[Windows.Forms.Form]@{
        Text='編輯播放清單'; ClientSize=[Drawing.Size]::new(650,490); MinimumSize=[Drawing.Size]::new(540,470)
        StartPosition='CenterParent'; Font=$form.Font; AutoScaleMode='Font'; MinimizeBox=$false; ShowInTaskbar=$false
    }
    try {
        $layout=New-DownloaderTable 1 14
        $dialog.Controls.Add($layout)
        Add-DownloaderRow $layout (New-DownloaderLabel '編輯播放清單' 'section')
        $scroller=[Windows.Forms.Panel]@{ Dock='Fill'; AutoScroll=$true }
        Add-DownloaderRow $layout $scroller 100
        $fields=New-DownloaderTable
        $fields.Dock='Top'; $fields.AutoSize=$true
        $scroller.Controls.Add($fields)
        $title=[Windows.Forms.TextBox]@{ Dock='Top'; Text=[string]$c.playlist_title; AccessibleName='播放清單名稱' }
        $url=[Windows.Forms.TextBox]@{ Dock='Top'; Text=[string]$c.playlist_url; ReadOnly=$true; AccessibleName='播放清單網址' }
        $folder=[Windows.Forms.TextBox]@{ Dock='Top'; Text=[string]$c.output_folder; AccessibleName='輸出資料夾' }
        foreach ($pair in @(@('播放清單名稱',$title),@('播放清單網址',$url),@('輸出資料夾',$folder))) {
            Add-DownloaderRow $fields (New-DownloaderLabel $pair[0])
            Add-DownloaderRow $fields $pair[1]
        }
        $folderPick=New-DownloaderButton '選擇資料夾…'
        Add-DownloaderRow $fields (New-DownloaderActions @($folderPick))
        $folderPick.Add_Click({
            $picker=[Windows.Forms.FolderBrowserDialog]@{ SelectedPath=$folder.Text }
            try { if ($picker.ShowDialog($dialog) -eq 'OK') { $folder.Text=$picker.SelectedPath } }
            finally { $picker.Dispose() }
        })
        $authModes=@('None','CookieFile','CookieBridge','Browser')
        $auth=New-DownloaderChoice @($authModes | ForEach-Object { Get-DownloaderAuthLabel $_ }) 220 ([array]::IndexOf($authModes,[string]$c.auth_mode))
        $auth.AccessibleName='認證方式'
        Add-DownloaderRow $fields (New-DownloaderLabel '認證方式')
        Add-DownloaderRow $fields $auth
        $cookieGroup=New-DownloaderTable
        $cookieGroup.AutoSize=$true
        $cookie=[Windows.Forms.TextBox]@{ Dock='Top'; Text=[string]$c.cookie_file_path; AccessibleName='Cookie 檔案路徑' }
        Add-DownloaderRow $cookieGroup (New-DownloaderLabel 'Cookie 檔案路徑')
        Add-DownloaderRow $cookieGroup $cookie
        Add-DownloaderRow $fields $cookieGroup
        $browser=New-DownloaderChoice @('chrome','edge','firefox','brave') 140
        $browser.AccessibleName='瀏覽器'
        if ($c.browser) { $browser.SelectedItem=([string]$c.browser).ToLowerInvariant() }
        $browserGroup=New-DownloaderActions @((New-DownloaderLabel '瀏覽器'),$browser)
        Add-DownloaderRow $fields $browserGroup
        $mode=New-DownloaderChoice @('保留來源最佳品質','重新編碼') 270
        $mode.SelectedItem=[string]$c.quality_mode
        $mode.AccessibleName='音質模式'
        Add-DownloaderRow $fields (New-DownloaderLabel '音質模式')
        Add-DownloaderRow $fields $mode
        $audio=New-DownloaderChoice @('opus','mp3','m4a','flac','wav') 115
        $bitrate=New-DownloaderChoice @('0（最佳）','64K','96K','128K','160K','192K','256K','320K') 130
        $audio.AccessibleName='音訊格式'; $bitrate.AccessibleName='轉碼品質'
        $audio.SelectedItem=[string]$c.audio_format; $bitrate.SelectedItem=[string]$c.transcode_quality
        $transcode=New-DownloaderActions @((New-DownloaderLabel '格式'),$audio,(New-DownloaderLabel '品質'),$bitrate)
        Add-DownloaderRow $fields $transcode
        $ok=New-DownloaderButton '儲存' 'primary'; $ok.DialogResult='OK'
        $cancel=New-DownloaderButton '取消'; $cancel.DialogResult='Cancel'
        Add-DownloaderRow $layout (New-DownloaderActions @($ok,$cancel))
        $updateEditState={
            $cookieGroup.Visible=$auth.SelectedIndex -eq 1
            $browserGroup.Visible=$auth.SelectedIndex -eq 3
            $transcode.Visible=$mode.SelectedItem -eq '重新編碼'
        }
        $auth.Add_SelectedIndexChanged($updateEditState)
        $mode.Add_SelectedIndexChanged($updateEditState)
        & $updateEditState
        $dialog.AcceptButton=$ok
        $dialog.CancelButton=$cancel
        Set-DownloaderWindowTheme $dialog
        if($dialog.ShowDialog($form)-ne 'OK'){return $false}
        if([string]::IsNullOrWhiteSpace($title.Text)-or[string]::IsNullOrWhiteSpace($url.Text)-or[string]::IsNullOrWhiteSpace($folder.Text)){throw '名稱、網址與輸出資料夾不可為空白。'}
        $trackerLease = Enter-TrackedPlaylistStorage
        try {
            $current = Read-TrackedPlaylistConfiguration $ConfigPath
            if ($current.created_at -ne $c.created_at) { throw '追蹤設定已被替換，請重新開啟編輯視窗。' }
            $current.playlist_title=$title.Text.Trim();$current.playlist_url=$url.Text.Trim();$current.output_folder=$folder.Text.Trim();$current.auth_mode=if($auth.SelectedIndex-ge 0){$authModes[$auth.SelectedIndex]}else{[string]$current.auth_mode}
            $current.cookie_file_path=$(if($current.auth_mode-eq'CookieFile'){$cookie.Text.Trim()}else{''});$current.browser=$(if($current.auth_mode-eq'Browser'){[string]$browser.SelectedItem}else{''})
            $current.quality_mode=[string]$mode.SelectedItem;$current.audio_format=[string]$audio.SelectedItem;$current.transcode_quality=[string]$bitrate.SelectedItem
            Save-TrackedPlaylistConfiguration $current $ConfigPath $trackerLease
        } finally { $trackerLease.Dispose() }
        return $true
    } finally {$dialog.Dispose()}
}

function Update-ScheduleModeControls {
    $intervalSettingsPanel.Visible=$scheduleModeBox.SelectedItem-eq'固定間隔'
    $dailySettingsPanel.Visible=$scheduleModeBox.SelectedItem-eq'每日固定時間'
    $weeklySettingsPanel.Visible=$scheduleModeBox.SelectedItem-eq'每週指定時間'
    Update-ScheduleDraftStatus
}

function Test-ScheduleTimeInput([string]$Value) {
    if($Value-notmatch'^(?:[01]\d|2[0-3]):[0-5]\d$'){throw '執行時間必須是有效的 24 小時 HH:mm，例如 08:30 或 20:00。'}
    return $Value
}

function Get-SelectedScheduleDays {
    return @($weekdayChecks.Keys|Where-Object{$weekdayChecks[$_].Checked})
}

function Update-ScheduleDraftStatus {
    $draft = switch ($scheduleModeBox.SelectedItem) {
        '固定間隔' { "Interval/$($intervalBox.SelectedItem -replace '\D','')" }
        '每日固定時間' { "Daily/$($dailyTimeBox.Text)" }
        '每週指定時間' { "Weekly/$($weeklyTimeBox.Text)/$(@(Get-SelectedScheduleDays | Sort-Object) -join ',')" }
    }
    $scheduleDraftLabel.Text = if ($Script:AppliedSchedule -and $draft -eq $Script:AppliedSchedule) { '與目前排程相同' }
    else { '設定尚未套用' }
}

function Refresh-AutomationStatus([switch]$AdoptDraft) {
    $taskScript=Join-Path $AppRoot 'PlaylistMonitorTask.ps1';$shell=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $Script:AppliedSchedule=$null
    if(-not(Test-Path -LiteralPath $taskScript -PathType Leaf)){$automationStatusLabel.Text='找不到排程管理工具';Update-ScheduleDraftStatus;return}
    try {
        $result=Invoke-CapturedProcess $shell @('-NoProfile','-ExecutionPolicy','Bypass','-File',$taskScript,'-Status')
        $values=@{};foreach($line in $result.Stdout){if($line-match '^([^:]+):\s*(.*)$'){$values[$matches[1].Trim()]=$matches[2].Trim()}}
        $installed=[string]$values['Installed'];$enabled=[string]$values['Enabled'];$mode=[string]$values['Schedule Mode']
        $autoState=if($installed-ne'Yes'){'未安裝'}elseif($enabled-eq'Yes'){'已啟用'}else{'已停用'}
        $scheduleText='—';$modeText='—'
        if($installed-eq'Yes'){
            switch($mode){
                'Interval'{
                    $modeText='固定間隔';$interval=[string]$values['Schedule Interval Minutes']
                    $Script:AppliedSchedule="Interval/$interval"
                    if ($AdoptDraft) {
                        $scheduleModeBox.SelectedItem=$modeText
                        if($intervalBox.Items.Contains("$interval 分鐘")){$intervalBox.SelectedItem="$interval 分鐘"}
                    }
                    $scheduleText="每 $interval 分鐘"
                }
                'Daily'{
                    $modeText='每日固定時間';$time=[string]$values['Schedule Time']
                    $Script:AppliedSchedule="Daily/$time"
                    if ($AdoptDraft) {
                        $scheduleModeBox.SelectedItem=$modeText
                        if($time-match'^\d{2}:\d{2}$'){$dailyTimeBox.Text=$time.Replace(':','')}
                    }
                    $scheduleText="每天 $time"
                }
                'Weekly'{
                    $modeText='每週指定時間';$time=[string]$values['Schedule Time']
                    $selectedDays=@(([string]$values['Schedule Days'])-split','|Where-Object{-not[string]::IsNullOrWhiteSpace($_)})
                    $Script:AppliedSchedule="Weekly/$time/$(@($selectedDays | ForEach-Object { $_.Trim() } | Sort-Object) -join ',')"
                    if ($AdoptDraft) {
                        $scheduleModeBox.SelectedItem=$modeText
                        if($time-match'^\d{2}:\d{2}$'){$weeklyTimeBox.Text=$time.Replace(':','')}
                        foreach($key in $weekdayChecks.Keys){$weekdayChecks[$key].Checked=$key -in @($selectedDays | ForEach-Object { $_.Trim() })}
                    }
                    $dayNames=@($selectedDays|ForEach-Object{switch($_.Trim()){'Monday'{'一'}'Tuesday'{'二'}'Wednesday'{'三'}'Thursday'{'四'}'Friday'{'五'}'Saturday'{'六'}'Sunday'{'日'}}})
                    $scheduleText="每週 $($dayNames-join'、') $time"
                }
                default{$modeText='未知';$scheduleText=[string]$values['Schedule']}
            }
        }
        Update-ScheduleModeControls
        $lastResult=[string]$values['Last Result']
        $lastResultText=if($lastResult-eq'0'){'成功'}elseif($lastResult-eq'267009'){'執行中'}elseif($lastResult-in@('N/A','Never run','')){'尚未執行'}else{"失敗（代碼 $lastResult）"}
        $automationStatusLabel.Text="自動追蹤：$autoState`r`n排程模式：$modeText    排程：$scheduleText`r`n上次執行：$($values['Last Run'])    上次結果：$lastResultText`r`n下次執行：$($values['Next Run'])"
    } catch {$automationStatusLabel.Text=Protect-DownloaderLog "無法讀取排程狀態：$($_.Exception.Message)"}
    Update-ScheduleDraftStatus
}

function Invoke-PlaylistMonitorTaskCommand {
    param(
        [string]$Operation,
        [ValidateSet('Interval','Daily','Weekly')][string]$Mode='Interval',
        [int]$IntervalMinutes=60,
        [string]$ScheduleTime='',
        [string[]]$Days=@()
    )
    $taskScript=Join-Path $AppRoot 'PlaylistMonitorTask.ps1';$shell=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $Script:GuiLogChannel='Tracker'
    try {
        $arguments=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$taskScript,$Operation)
        if($Operation-eq'-Install'){
            $arguments+=@('-Mode',$Mode)
            switch($Mode){
                'Interval'{if($IntervalMinutes-lt 30-or$IntervalMinutes-gt 1440){throw "檢查間隔超出允許範圍：$IntervalMinutes"};$arguments+=@('-IntervalMinutes',[string]$IntervalMinutes)}
                'Daily'{$arguments+=@('-Time',(Test-ScheduleTimeInput $ScheduleTime))}
                'Weekly'{if($Days.Count-eq 0){throw '每週排程至少必須選擇一天。'};$arguments+=@('-Days');$arguments+=@($Days);$arguments+=@('-Time',(Test-ScheduleTimeInput $ScheduleTime))}
            }
        }
        $result=Invoke-CapturedProcess $shell $arguments
        foreach($line in $result.Stdout){Write-Log $line}
        if ($result.Stderr.Count) { Write-Log '[Task] 排程工具回報錯誤，請檢查權限及排程狀態。' }
        if($result.ExitCode-ne 0){Write-Log "[Task] 操作失敗，exit code $($result.ExitCode)"}
    } catch {Write-Log "[Task] 操作失敗：$($_.Exception.Message)"} finally {Refresh-AutomationStatus}
}

function Apply-ScheduleFromGui {
    try {
        switch([string]$scheduleModeBox.SelectedItem){
            '固定間隔'{$minutes=[int]([regex]::Match([string]$intervalBox.SelectedItem,'\d+').Value);Invoke-PlaylistMonitorTaskCommand -Operation '-Install' -Mode Interval -IntervalMinutes $minutes}
            '每日固定時間'{Invoke-PlaylistMonitorTaskCommand -Operation '-Install' -Mode Daily -ScheduleTime (Test-ScheduleTimeInput $dailyTimeBox.Text)}
            '每週指定時間'{$days=@(Get-SelectedScheduleDays);if($days.Count-eq 0){throw '每週排程至少必須選擇一天。'};Invoke-PlaylistMonitorTaskCommand -Operation '-Install' -Mode Weekly -Days $days -ScheduleTime (Test-ScheduleTimeInput $weeklyTimeBox.Text)}
            default{throw '請選擇排程模式。'}
        }
    }catch{$Script:GuiLogChannel='Tracker';Write-Log "[Task] 排程設定錯誤：$($_.Exception.Message)";[System.Windows.Forms.MessageBox]::Show((Protect-DownloaderLog $_.Exception.Message),'排程設定錯誤','OK','Warning')|Out-Null}
}

$downloadTimer = [System.Windows.Forms.Timer]::new()
$downloadTimer.Interval = 100
$downloadTimer.Add_Tick({ Receive-GuiDownloadWork })
$form.Add_FormClosing({
    param($sender,$event)
    if ($Script:GuiDownloadCoordinator.Work) {
        $event.Cancel = $true
        $Script:GuiDownloadCoordinator.Closing = $true
        if ($Script:GuiDownloadCoordinator.Work) { $Script:GuiDownloadCoordinator.Work.Request.WindowClosing=$true }
        Request-GuiDownloadStop
    }
})
$form.Add_Shown({ Start-BridgeWarmup })
$authModeBox.Add_SelectedIndexChanged({ if ($form.Visible) { Start-BridgeWarmup } })
$form.Add_FormClosed({
    Stop-BridgeWarmup
    Close-BridgeNotification $Script:GuiDownloadCoordinator.Work.Notification
    $downloadTimer.Dispose()
})
$probeButton.Add_Click({
    if ($Script:GuiDownloadCoordinator.Work -or $Script:GuiDownloadCoordinator.Auxiliary) { return }
    $Script:GuiDownloadCoordinator.Auxiliary = $true
    try { $Script:GuiLogChannel='Download'; Check-Formats }
    finally { $Script:GuiDownloadCoordinator.Auxiliary = $false }
})
$startButton.Add_Click({ $Script:GuiLogChannel='Download'; Start-SelectedGuiDownload })
$cancelButton.Add_Click({
    if ($Script:GuiDownloadCoordinator.Work -and $Script:DownloadState -eq 'Running') {
        Send-GuiDownloadCommand 'Pause'
    }
})
$resumeButton.Add_Click({
    if ($Script:GuiDownloadCoordinator.Work -and $Script:DownloadState -eq 'Paused') {
        Send-GuiDownloadCommand 'Resume'
    }
})
$endButton.Add_Click({
    $work = $Script:GuiDownloadCoordinator.Work
    if (-not $work -or $Script:DownloadState -eq 'Stopping') { return }
    if ((Show-DownloaderConfirmation $form '結束目前工作' '要結束目前下載工作嗎？已完成的項目會保留。' '結束下載' 'danger') -and
        [object]::ReferenceEquals($work,$Script:GuiDownloadCoordinator.Work)) {
        Request-GuiDownloadStop
    }
})
$openButton.Add_Click({ New-Item -ItemType Directory -Force -Path $folderBox.Text | Out-Null; Start-Process explorer.exe $folderBox.Text })
Initialize-MusicRenamerFolderHandoff $renamerFolderButton $renamerFolderStatus $renamerSettingsButton $renamerSettingsStatus
. (Join-Path $AppRoot 'YtDlpVersionTasks.ps1')
. (Join-Path $AppRoot 'YtDlpVersionGui.ps1')
Initialize-YtDlpVersionGui $form
$updateButton.Add_Click({ Show-YtDlpVersionWindow })
$cookieBridgeManage.Add_Click({ Show-CookieBridgeManagement })
$trackAddButton.Add_Click({
    if ($Script:GuiDownloadCoordinator.Work -or $Script:GuiDownloadCoordinator.Auxiliary -or $Script:GuiDownloadCoordinator.Closing) { return }
    $ticket = $null
    $Script:GuiDownloadCoordinator.Auxiliary = $true
    try {
        $playlistUrl = Show-TrackerUrlDialog
        if ($playlistUrl) { $Script:GuiLogChannel='Tracker'; $ticket = Add-TrackedPlaylist $playlistUrl }
    } finally { $Script:GuiDownloadCoordinator.Auxiliary = $false }
    Start-SavedTrackerBackfill $ticket
})
$trackEditButton.Add_Click({$path=Get-SelectedTrackerPath;if(-not $path){[System.Windows.Forms.MessageBox]::Show('請先選擇一個播放清單。','播放清單追蹤','OK','Information')|Out-Null;return};try{if(Show-TrackerEditDialog $path){$Script:GuiLogChannel='Tracker';Write-Log '[Tracker] 設定已更新。';Refresh-TrackedPlaylistGrid}}catch{[System.Windows.Forms.MessageBox]::Show((Protect-DownloaderLog $_.Exception.Message),'編輯失敗','OK','Error')|Out-Null}})
$trackToggleButton.Add_Click({
    $path = Get-SelectedTrackerPath
    if (-not $path) {
        [System.Windows.Forms.MessageBox]::Show('請先選擇一個播放清單。','播放清單追蹤','OK','Information') | Out-Null
        return
    }
    $lease = $null
    try {
        $lease = Enter-TrackedPlaylistStorage
        $c = Read-TrackedPlaylistConfiguration $path
        $c.enabled = -not [bool]$c.enabled
        Save-TrackedPlaylistConfiguration $c $path $lease
        $Script:GuiLogChannel = 'Tracker'
        Write-Log "[Tracker] $($c.playlist_title)：$(if($c.enabled){'已啟用'}else{'已停用'})"
        Refresh-TrackedPlaylistGrid
    } catch { [System.Windows.Forms.MessageBox]::Show((Protect-DownloaderLog $_.Exception.Message),'更新失敗','OK','Error') | Out-Null }
    finally { if ($lease) { $lease.Dispose() } }
})
$trackRemoveButton.Add_Click({
    $path = Get-SelectedTrackerPath
    if (-not $path) {
        [System.Windows.Forms.MessageBox]::Show('請先選擇一個播放清單。','播放清單追蹤','OK','Information') | Out-Null
        return
    }
    $lease = $null
    try {
        $lease = Enter-TrackedPlaylistStorage
        $c = Read-TrackedPlaylistConfiguration $path
        $choice = [System.Windows.Forms.MessageBox]::Show("只移除追蹤設定「$($c.playlist_title)」嗎？`r`n已下載音訊與 archive 都會保留。",'確認移除','YesNo','Warning')
        if ($choice -eq 'Yes') {
            Remove-Item -LiteralPath $path -Force -ErrorAction Stop
            $Script:GuiLogChannel = 'Tracker'
            Write-Log "[Tracker] 已移除設定：$($c.playlist_title)；archive 與音訊均保留。"
            Refresh-TrackedPlaylistGrid
        }
    } catch { [System.Windows.Forms.MessageBox]::Show((Protect-DownloaderLog $_.Exception.Message),'移除失敗','OK','Error') | Out-Null }
    finally { if ($lease) { $lease.Dispose() } }
})
$trackSelectedButton.Add_Click({$path=Get-SelectedTrackerPath;if(-not $path){[System.Windows.Forms.MessageBox]::Show('請先選擇一個播放清單。','播放清單追蹤','OK','Information')|Out-Null;return};$Script:GuiLogChannel='Tracker';$trackSelectedButton.Enabled=$false;Start-TrackedPlaylistBatch @($path);if(-not $Script:TrackerBatchActive){$trackSelectedButton.Enabled=$true}})
$trackCheckButton.Add_Click({$Script:GuiLogChannel='Tracker';$trackSelectedButton.Enabled=$false;Start-TrackedPlaylistBatch;if(-not $Script:TrackerBatchActive){$trackSelectedButton.Enabled=$true}})
$exportClick = {
    . (Join-Path $AppRoot 'PlaylistTrackerBackup.ps1')
    . (Join-Path $AppRoot 'PlaylistTrackerBackupGui.ps1')
    Show-TrackerBackupExport $form
}
$importClick = {
    . (Join-Path $AppRoot 'PlaylistTrackerBackup.ps1')
    . (Join-Path $AppRoot 'PlaylistTrackerBackupGui.ps1')
    Show-TrackerBackupImport $form
}
$maintenanceExport.Add_Click($exportClick)
$maintenanceImport.Add_Click($importClick)
$scheduleModeBox.Add_SelectedIndexChanged({Update-ScheduleModeControls})
$intervalBox.Add_SelectedIndexChanged({Update-ScheduleDraftStatus})
$dailyTimeBox.Add_TextChanged({Update-ScheduleDraftStatus})
$weeklyTimeBox.Add_TextChanged({Update-ScheduleDraftStatus})
foreach ($weekday in $weekdayChecks.Values) { $weekday.Add_CheckedChanged({Update-ScheduleDraftStatus}) }
$taskApplyButton.Add_Click({Apply-ScheduleFromGui})
$taskRemoveButton.Add_Click({Invoke-PlaylistMonitorTaskCommand '-Remove'})
$taskRunNowButton.Add_Click({Invoke-PlaylistMonitorTaskCommand '-RunNow'})
$trackerGrid.Add_SelectionChanged({ Update-TrackerSelectionDetails })
$taskRefreshButton.Add_Click({ Refresh-AutomationStatus })

Write-Log '就緒。保留來源音訊（優先高音質）依序選擇 774 → 141 → 251，再選其他可保留的音訊。各影片提供的格式不同，優先序不保證絕對音質。僅「重新編碼」套用轉碼設定。'
Update-ScheduleModeControls
Refresh-TrackedPlaylistGrid
Refresh-AutomationStatus -AdoptDraft
Update-DownloadGuiStatus
if ($env:YAD_TEST_NO_SHOW -ne '1') { [void]$form.ShowDialog() }
