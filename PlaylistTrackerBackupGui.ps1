# WinForms-only adapter for the Tracker backup data layer.

function Show-TrackerBackupMessage($Owner, [string]$Title, [string]$Message, [string]$Icon = 'Information') {
    [void][System.Windows.Forms.MessageBox]::Show($Owner, (Protect-DownloaderLog $Message), $Title, 'OK', $Icon)
}

function Get-TrackerBackupFailureKind([Exception]$Failure) {
    while ($Failure) {
        if ($Failure.Data.Contains('TrackerBackupFailure')) { return $Failure.Data['TrackerBackupFailure'] }
        $Failure = $Failure.InnerException
    }
}

function Show-TrackerBackupFailure($Owner, [string]$Operation, [Exception]$Failure, [string]$DefaultTitle) {
    $title = switch (Get-TrackerBackupFailureKind $Failure) {
        'StorageUnavailable' { '追蹤儲存區忙碌或無法鎖定' }
        'InvalidBackup' { '備份無效或已變更' }
        'Conflict' { '匯入衝突' }
        default { $DefaultTitle }
    }
    Show-TrackerBackupMessage $Owner $title ("$Operation 未完成。`r`n" + $Failure.Message) 'Warning'
}

function Show-TrackerBackupExport($Owner) {
    $picker = [System.Windows.Forms.SaveFileDialog]::new()
    try {
        $picker.Title = '匯出備份（不含媒體、舊下載路徑及認證設定）'
        $picker.Filter = 'Tracker ZIP (*.zip)|*.zip'
        $picker.DefaultExt = 'zip'
        $picker.AddExtension = $true
        $picker.OverwritePrompt = $false  # Data layer refuses an existing file.
        $picker.FileName = 'tracker-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.zip'
        if ($picker.ShowDialog($Owner) -ne 'OK') { return }
        try { $result = Export-TrackerBackup -Path $picker.FileName }
        catch {
            Show-TrackerBackupFailure $Owner '匯出' $_.Exception '匯出失敗'
            return
        }
        $trackers = @($result.Items | Where-Object Configuration).Count
        $archives = @($result.Items | Where-Object HasArchive).Count
        $message = @(
            "已匯出 $trackers 個 Tracker、$archives 個 Archive。"
            $picker.FileName
            '備份不含媒體、舊下載路徑或認證設定。ZIP 未加密，請妥善保存。'
        ) -join [Environment]::NewLine
        Show-TrackerBackupMessage $Owner '匯出完成' $message
    } finally { $picker.Dispose() }
}

function Show-TrackerBackupImportPreview($Owner, [string]$Path, $Preview) {
    $dialog = [Windows.Forms.Form]@{
        Text='匯入備份預覽'; StartPosition='CenterParent'; ClientSize=[Drawing.Size]::new(960,510)
        MinimumSize=[Drawing.Size]::new(790,480); MinimizeBox=$false; Font=$Owner.Font; AutoScaleMode='Font'
    }
    try {
        $layout=New-DownloaderTable 1 14
        $dialog.Controls.Add($layout)
        Add-DownloaderRow $layout (New-DownloaderLabel '預覽與還原設定' 'section')
        Add-DownloaderRow $layout (New-DownloaderLabel '匯入後清單為停用。封存記錄不代表媒體仍存在，Windows 排程不會重建。' 'muted')
        $body=New-DownloaderTable 2
        [void]$body.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',53))
        [void]$body.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new('Percent',47))
        Add-DownloaderRow $layout $body 100
        $grid=[Windows.Forms.DataGridView]@{
            Dock='Fill'; ReadOnly=$true; AllowUserToAddRows=$false; AllowUserToDeleteRows=$false
            RowHeadersVisible=$false; SelectionMode='FullRowSelect'; MultiSelect=$false
            AutoSizeColumnsMode='Fill'; ColumnHeadersHeightSizeMode='AutoSize'; AccessibleName='備份項目'
        }
        foreach ($column in @(@('Title','項目',42),@('Archive','封存狀態',29),@('Ready','設定狀態',29))) {
            [void]$grid.Columns.Add($column[0],$column[1])
            $grid.Columns[$column[0]].FillWeight=$column[2]
        }
        $grid.RowTemplate.Height=29
        $body.Controls.Add($grid,0,0)
        $edit=New-DownloaderTable 1 12
        $edit.Tag='surface'
        $body.Controls.Add($edit,1,0)
        Add-DownloaderRow $edit (New-DownloaderLabel '選取項目設定' 'section')
        $identity=[Windows.Forms.TextBox]@{ ReadOnly=$true; Dock='Top'; AccessibleName='選取項目的名稱與 ID' }
        Add-DownloaderRow $edit $identity
        $instructions=New-DownloaderLabel '選擇一筆清單。' 'muted'
        Add-DownloaderRow $edit $instructions
        $fields=New-DownloaderTable
        $fields.AutoSize=$true
        Add-DownloaderRow $edit $fields
        $pathEntry=[Windows.Forms.TextBox]@{ Dock='Top'; AccessibleName='新下載資料夾' }
        $browse=New-DownloaderButton '選擇資料夾…'
        Add-DownloaderRow $fields (New-DownloaderLabel '新下載資料夾')
        Add-DownloaderRow $fields $pathEntry
        Add-DownloaderRow $fields (New-DownloaderActions @($browse))
        $modes=@('None','CookieFile','CookieBridge','Browser')
        $auth=New-DownloaderChoice (@('請選擇認證方式') + @($modes | ForEach-Object { Get-DownloaderAuthLabel $_ })) 216
        $auth.AccessibleName='新認證方式'
        Add-DownloaderRow $fields (New-DownloaderLabel '認證方式')
        Add-DownloaderRow $fields $auth
        $cookieGroup=New-DownloaderTable
        $cookieGroup.AutoSize=$true
        $cookie=[Windows.Forms.TextBox]@{ Dock='Top'; AccessibleName='新 Cookie 檔案路徑' }
        Add-DownloaderRow $cookieGroup (New-DownloaderLabel '新 Cookie 檔案路徑')
        Add-DownloaderRow $cookieGroup $cookie
        Add-DownloaderRow $fields $cookieGroup
        $browserGroup=New-DownloaderTable
        $browserGroup.AutoSize=$true
        $browser=New-DownloaderChoice @('請選擇瀏覽器','chrome','edge','firefox','brave') 155
        $browser.AccessibleName='瀏覽器'
        Add-DownloaderRow $browserGroup (New-DownloaderLabel '瀏覽器')
        Add-DownloaderRow $browserGroup $browser
        Add-DownloaderRow $fields $browserGroup

        $summary=New-DownloaderLabel '' 'muted'
        Add-DownloaderRow $layout $summary
        $confirm=New-DownloaderButton '確認還原' 'primary'
        $cancel=New-DownloaderButton '取消'
        $cancel.DialogResult='Cancel'
        $dialog.CancelButton=$cancel
        Add-DownloaderRow $layout (New-DownloaderActions @($confirm,$cancel))
        $editor=@{ Loading=$false }
        foreach ($item in $Preview.Items) {
            $name=if ($item.Configuration) { $item.Configuration.playlist_title } else { $item.Id }
            $archive=if ($item.IsOrphanArchive) {'孤立封存'} elseif (-not $item.HasArchive) {'缺少封存'} elseif ($item.ArchiveBytes -eq 0) {'空封存'} else {'已配對'}
            $index=$grid.Rows.Add($name,$archive,$(if ($item.IsOrphanArchive) {'無需設定'} else {'待填寫'}))
            $grid.Rows[$index].Tag=@{ Item=$item; OutputFolder=''; AuthMode=''; CookieFilePath=''; Browser=''; Ready=$item.IsOrphanArchive }
        }
        $updateReadiness={
            $missing=@($grid.Rows | Where-Object { -not $_.Tag.Ready }).Count
            $summary.Text=if ($missing) { "尚有 $missing 個項目需要填寫設定。" } else { '設定已填寫。確認還原時會驗證後再寫入。' }
            $confirm.Enabled=$grid.Rows.Count -gt 0 -and $missing -eq 0
        }
        $loadItem={
            $editor.Loading=$true
            try {
                $entry=if ($grid.CurrentRow) {$grid.CurrentRow.Tag}
                $identity.Text=if ($entry.Item.Configuration) { "$($entry.Item.Configuration.playlist_title) [$($entry.Item.Id)]" } else { [string]$entry.Item.Id }
                $fields.Visible=$entry -and -not $entry.Item.IsOrphanArchive
                $instructions.Text=if ($entry.Item.IsOrphanArchive) {'保留孤立封存，無需額外設定。'} elseif ($entry) {'指定這台電腦的既有資料夾與認證方式。'} else {'選擇一筆清單。'}
                $pathEntry.Text=[string]$entry.OutputFolder
                $auth.SelectedIndex=1+[array]::IndexOf($modes,[string]$entry.AuthMode)
                $cookie.Text=[string]$entry.CookieFilePath
                $browser.SelectedIndex=[Math]::Max(0,$browser.Items.IndexOf([string]$entry.Browser))
                $cookieGroup.Visible=$entry.AuthMode -eq 'CookieFile'
                $browserGroup.Visible=$entry.AuthMode -eq 'Browser'
            } finally { $editor.Loading=$false }
        }
        $saveItem={
            if ($editor.Loading -or -not $grid.CurrentRow -or $grid.CurrentRow.Tag.Item.IsOrphanArchive) { return }
            $row=$grid.CurrentRow
            $entry=$row.Tag
            $entry.OutputFolder=$pathEntry.Text.Trim()
            $entry.AuthMode=if ($auth.SelectedIndex -gt 0) { $modes[$auth.SelectedIndex-1] } else { '' }
            $entry.CookieFilePath=$cookie.Text.Trim()
            $entry.Browser=if ($browser.SelectedIndex -gt 0) { [string]$browser.SelectedItem } else { '' }
            $cookieGroup.Visible=$entry.AuthMode -eq 'CookieFile'
            $browserGroup.Visible=$entry.AuthMode -eq 'Browser'
            $entry.Ready=[bool]($entry.OutputFolder -and $entry.AuthMode -and
                ($entry.AuthMode -ne 'CookieFile' -or $entry.CookieFilePath) -and ($entry.AuthMode -ne 'Browser' -or $entry.Browser))
            $row.Cells['Ready'].Value=if ($entry.Ready) {'已填寫'} else {'待填寫'}
            & $updateReadiness
        }
        $grid.Add_CurrentCellChanged({ & $loadItem })
        $pathEntry.Add_TextChanged({ & $saveItem })
        $auth.Add_SelectedIndexChanged({ & $saveItem })
        $cookie.Add_TextChanged({ & $saveItem })
        $browser.Add_SelectedIndexChanged({ & $saveItem })
        $browse.Add_Click({
            $picker=[Windows.Forms.FolderBrowserDialog]::new()
            try { if ($picker.ShowDialog($dialog) -eq 'OK') { $pathEntry.Text=$picker.SelectedPath } }
            finally { $picker.Dispose() }
        })
        $confirm.Add_Click({
            $settings=@{}
            foreach ($row in $grid.Rows) {
                $entry=$row.Tag
                if ($entry.Item.IsOrphanArchive) { continue }
                if (-not $entry.Ready) { return }
                $setting=@{ OutputFolder=$entry.OutputFolder; AuthMode=$entry.AuthMode }
                if ($setting.AuthMode -eq 'CookieFile') { $setting.CookieFilePath=$entry.CookieFilePath }
                if ($setting.AuthMode -eq 'Browser') { $setting.Browser=$entry.Browser }
                $settings.Add($entry.Item.Id,$setting)
            }
            if (-not (Show-DownloaderConfirmation $dialog '確認還原' '還原已確認的項目？匯入的追蹤清單將保持停用。' '還原')) { return }
            $confirm.Enabled=$false
            try {
                $dialog.Tag=Import-TrackerBackup -Path $Path -ExpectedFingerprint $Preview.Fingerprint -TrackerSettings $settings -Confirmed
                $dialog.DialogResult='OK'
            } catch { Show-TrackerBackupFailure $dialog '匯入' $_.Exception '無法還原備份' }
            finally { & $updateReadiness }
        })
        if ($grid.Rows.Count) { $grid.CurrentCell=$grid.Rows[0].Cells[0] }
        & $loadItem
        & $updateReadiness
        Set-DownloaderWindowTheme $dialog
        if ($dialog.ShowDialog($Owner) -eq 'OK') { return $dialog.Tag }
    } finally { $dialog.Dispose() }
}

function Show-TrackerBackupImport($Owner) {
    $picker = [System.Windows.Forms.OpenFileDialog]@{
        Title='選取 Tracker 備份'; Filter='Tracker ZIP (*.zip)|*.zip'; CheckFileExists=$true; Multiselect=$false
    }
    try {
        if ($picker.ShowDialog($Owner) -ne 'OK') { return }
        $path = $picker.FileName
    } finally { $picker.Dispose() }
    try { $preview = Get-TrackerBackupPreview -Path $path }
    catch {
        Show-TrackerBackupMessage $Owner '備份無效或損毀' $_.Exception.Message 'Warning'
        return
    }
    $result = Show-TrackerBackupImportPreview $Owner $path $preview
    if (-not $result) { return }
    switch ($result.Status) {
        'Restored' {
            Refresh-TrackedPlaylistGrid
            Show-TrackerBackupMessage $Owner '還原完成' '追蹤清單已刷新。匯入的 Tracker 一律停用。Archive 記錄不代表實際媒體仍存在。'
        }
        'RolledBack' {
            Show-TrackerBackupMessage $Owner '還原失敗，已回復' $result.Reason 'Warning'
        }
        'RecoveryIncomplete' {
            Refresh-TrackedPlaylistGrid
            $details = @('還原失敗。請先檢查下列殘留路徑，再重試。', $result.Reason) + $result.ResidualPaths
            Show-TrackerBackupMessage $Owner '還原回復不完整' ($details -join [Environment]::NewLine) 'Error'
        }
        default { Show-TrackerBackupMessage $Owner '無法確認還原結果' ([string]$result.Status) 'Error' }
    }
}
