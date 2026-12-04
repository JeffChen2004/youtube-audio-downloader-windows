# WinForms-only adapter for the Tracker backup data layer.

function Show-TrackerBackupMessage($Owner, [string]$Title, [string]$Message, [string]$Icon = 'Information') {
    [void][System.Windows.Forms.MessageBox]::Show($Owner, $Message, $Title, 'OK', $Icon)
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
    $dialog = [System.Windows.Forms.Form]@{
        Text = '匯入備份預覽'; StartPosition = 'CenterParent'; ClientSize = [Drawing.Size]::new(920, 440)
        MinimumSize = [Drawing.Size]::new(750, 360); ShowInTaskbar = $true; MinimizeBox = $false
        Font = $Owner.Font
    }
    try {
        $layout = [System.Windows.Forms.TableLayoutPanel]@{ Dock='Fill'; RowCount=3; ColumnCount=1; Padding=[System.Windows.Forms.Padding]::new(10) }
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('AutoSize'))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Percent',100))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('AutoSize'))
        $dialog.Controls.Add($layout)
        $hint = [System.Windows.Forms.Label]@{
            AutoSize=$true; MaximumSize=[Drawing.Size]::new(700,0)
            Text=('請逐項填寫既存的絕對下載路徑並選擇認證。CookieFile 需填新 Cookie 檔案路徑，Browser 需選瀏覽器。' +
                  [Environment]::NewLine + '匯入的 Tracker 一律停用。Archive 記錄不代表實際媒體仍存在。')
        }
        $layout.Controls.Add($hint,0,0)
        $grid = [System.Windows.Forms.DataGridView]@{
            Dock='Fill'; AllowUserToAddRows=$false; AllowUserToDeleteRows=$false; RowHeadersVisible=$false
            AutoSizeColumnsMode='Fill'; MultiSelect=$false; EditMode='EditOnEnter'
            AccessibleName='備份項目和還原設定'
        }
        $layout.Controls.Add($grid,0,1)
        foreach ($column in @(
            @{ Name='Identity'; Header='Tracker / ID'; Weight=140; ReadOnly=$true }
            @{ Name='Archive'; Header='Archive 狀態'; Weight=100; ReadOnly=$true }
            @{ Name='OutputFolder'; Header='新下載資料夾'; Weight=160; ReadOnly=$false }
            @{ Name='AuthMode'; Header='認證方式'; Weight=90; Values=@('None','CookieFile','CookieBridge','Browser') }
            @{ Name='CookieFilePath'; Header='新 Cookie 檔案路徑'; Weight=145; ReadOnly=$false }
            @{ Name='Browser'; Header='瀏覽器'; Weight=75; Values=@('chrome','edge','firefox','brave') }
        )) {
            if ($column['Values']) {
                $control = [System.Windows.Forms.DataGridViewComboBoxColumn]::new()
                $control.Items.AddRange([object[]]$column['Values'])
            } else {
                $control = [System.Windows.Forms.DataGridViewTextBoxColumn]::new()
                $control.ReadOnly = $column.ReadOnly
            }
            $control.Name = $column.Name
            $control.HeaderText = $column.Header
            $control.FillWeight = $column.Weight
            $control.SortMode = 'NotSortable'
            [void]$grid.Columns.Add($control)
        }
        $firstEditableRow = $null
        foreach ($item in $Preview.Items) {
            $name = $item.Id
            if ($item.Configuration -and $item.Configuration.playlist_title -cne $item.Id) {
                $name = "$($item.Configuration.playlist_title) [$($item.Id)]"
            }
            $archive = if ($item.IsOrphanArchive) { '孤立 Archive' } elseif ($item.HasArchive) { '含 Archive' } else { '缺少 Archive' }
            $index = $grid.Rows.Add([object[]]@($name,$archive))
            $row = $grid.Rows[$index]
            $row.Tag = $item
            $row.ReadOnly = $item.IsOrphanArchive
            $row.Cells['Identity'].ToolTipText = $name
            if (-not $row.ReadOnly -and $null -eq $firstEditableRow) { $firstEditableRow = $row }
        }
        $buttons = [System.Windows.Forms.FlowLayoutPanel]@{ Dock='Fill'; AutoSize=$true; FlowDirection='RightToLeft' }
        $confirm = [System.Windows.Forms.Button]@{ Text='確認還原'; AutoSize=$true; Enabled=($Preview.Items.Count -gt 0) }
        $cancel = [System.Windows.Forms.Button]@{ Text='取消'; AutoSize=$true; DialogResult='Cancel' }
        $buttons.Controls.AddRange(@($cancel,$confirm))
        $layout.Controls.Add($buttons,0,2)
        $dialog.CancelButton = $cancel
        $dialog.Tag = $null
        if ($null -ne $firstEditableRow) {
            $grid.CurrentCell = $firstEditableRow.Cells['OutputFolder']
        }
        $confirm.Add_Click({
            if (-not $grid.EndEdit()) { return }
            $settings = @{}
            foreach ($row in $grid.Rows) {
                if ($row.Tag.IsOrphanArchive) { continue }
                $setting = @{
                    OutputFolder = ([string]$row.Cells['OutputFolder'].Value).Trim()
                    AuthMode = [string]$row.Cells['AuthMode'].Value
                }
                if ($setting.AuthMode -eq 'CookieFile') { $setting.CookieFilePath = ([string]$row.Cells['CookieFilePath'].Value).Trim() }
                if ($setting.AuthMode -eq 'Browser') { $setting.Browser = [string]$row.Cells['Browser'].Value }
                $settings.Add($row.Tag.Id, $setting)
            }
            $confirm.Enabled = $false
            try {
                $dialog.Tag = Import-TrackerBackup -Path $Path -ExpectedFingerprint $Preview.Fingerprint -TrackerSettings $settings -Confirmed
                $dialog.DialogResult = 'OK'
            } catch {
                Show-TrackerBackupFailure $dialog '匯入' $_.Exception '無法還原備份'
            } finally { $confirm.Enabled = $true }
        })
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
