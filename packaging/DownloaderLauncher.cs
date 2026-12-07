using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

internal static class DownloaderLauncher
{
    [STAThread]
    private static int Main()
    {
        try
        {
            string root = AppDomain.CurrentDomain.BaseDirectory;
            string script = Path.Combine(root, "YoutubeAudioDownloader.ps1");
            string shell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(script))
                throw new FileNotFoundException("找不到同一資料夾內的 YoutubeAudioDownloader.ps1。請檢查候選版檔案是否完整。");
            if (!File.Exists(shell))
                throw new FileNotFoundException("找不到 Windows 內建的 Windows PowerShell 5.1。");

            // A Windows filename cannot contain quotes, and the script path ends in .ps1.
            var settings = new ProcessStartInfo(shell,
                "-NoProfile -STA -ExecutionPolicy Bypass -File \"" + script + "\"");
            settings.WorkingDirectory = root;
            settings.UseShellExecute = false;
            settings.CreateNoWindow = true;
            using (Process child = Process.Start(settings))
            {
                child.WaitForExit();
                if (child.ExitCode == 0)
                    return 0;
                ShowError("Windows PowerShell 已結束，代碼 " + child.ExitCode + "。");
                return child.ExitCode;
            }
        }
        catch (Exception error)
        {
            ShowError(error.Message);
            return 1;
        }
    }

    private static void ShowError(string message)
    {
        MessageBox.Show(message + "\n\n可使用同一資料夾內的「啟動下載器.cmd」查看診斷訊息。",
            "YouTube 音訊下載器啟動失敗", MessageBoxButtons.OK, MessageBoxIcon.Error);
    }
}
