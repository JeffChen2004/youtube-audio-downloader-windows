# WinForms helpers shared by the main window and custom dialogs.

function Get-DownloaderTheme([string]$Name) {
    $values = if ($Name -eq 'Dark') {
        @('#171A20','#232730','#343B47','#E5E7EB','#A8B3C5','#2563EB','#31527D','#101318',
          '#303846','#526074','#3D495B','#293140','#2B3039','#404854','#8993A3','#A62D3C','#BE3C4A','#872331','#9CC4FF')
    } else {
        @('#F2F4F8','#FFFFFF','#DFE4EC','#1E293B','#52647A','#2563EB','#D8E5FF','#EBEFF5',
          '#FFFFFF','#9BAAC0','#EAF0FA','#DDE7F6','#E9EDF3','#CCD5E2','#54657D','#AA2938','#901E2C','#751A26','#172F6A')
    }
    $theme = @{}
    $keys = 'Background','Surface','Border','Text','Muted','Accent','Selected','Log',
        'Button','ButtonBorder','Hover','Pressed','Disabled','DisabledBorder','DisabledText','Danger','DangerHover','DangerPressed','Focus'
    for ($i=0; $i -lt $keys.Count; $i++) {
        $theme[$keys[$i]] = [Drawing.ColorTranslator]::FromHtml($values[$i])
    }
    return $theme
}

function Get-DownloaderThemePath {
    return Join-Path $AppRoot 'data\gui-theme.txt'
}

function Read-DownloaderTheme {
    try {
        if ([IO.File]::Exists((Get-DownloaderThemePath))) {
            $saved=[IO.File]::ReadAllText((Get-DownloaderThemePath)).Trim()
            if ($saved -cin @('Light','Dark')) { return $saved }
        }
    } catch { }
    return 'Dark'
}

function Save-DownloaderTheme([string]$Name) {
    $path = Get-DownloaderThemePath
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $temporary = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temporary,$Name)
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($temporary,$path,[NullString]::Value) }
        else { [IO.File]::Move($temporary,$path) }
    } finally { [IO.File]::Delete($temporary) }
}

function Set-DownloaderControlTheme($Control, $Theme, $Background = $Theme.Background) {
    $Control.ForeColor = $Theme.Text
    $Control.BackColor = if ($Control.Tag -in @('surface','navigation','selected')) { $Theme.Surface } else { $Background }
    switch ($Control.Tag) {
        'muted' { $Control.ForeColor = $Theme.Muted }
        'log' { $Control.BackColor = $Theme.Log }
    }
    if ($Control -is [Windows.Forms.Button]) {
        $Control.UseVisualStyleBackColor = $false
        $Control.FlatStyle = 'Flat'
        $Control.BackColor = $Theme.Button
        $Control.FlatAppearance.BorderColor = $Theme.ButtonBorder
        $Control.FlatAppearance.BorderSize = 1
        $Control.FlatAppearance.MouseOverBackColor = $Theme.Hover
        $Control.FlatAppearance.MouseDownBackColor = $Theme.Pressed
        if (-not $Control.Enabled) {
            $Control.BackColor = $Theme.Disabled
            $Control.ForeColor = $Theme.DisabledText
            $Control.FlatAppearance.BorderColor = $Theme.DisabledBorder
        } elseif ($Control.Tag -in @('primary','danger')) {
            $Control.ForeColor = [Drawing.Color]::White
            if ($Control.Tag -eq 'danger') {
                $Control.BackColor = $Theme.Danger
                $Control.FlatAppearance.MouseOverBackColor = $Theme.DangerHover
                $Control.FlatAppearance.MouseDownBackColor = $Theme.DangerPressed
            } else {
                $Control.BackColor = $Theme.Accent
                $Control.FlatAppearance.MouseOverBackColor = [Drawing.ColorTranslator]::FromHtml('#1D4ED8')
                $Control.FlatAppearance.MouseDownBackColor = [Drawing.ColorTranslator]::FromHtml('#1E40AF')
            }
            $Control.FlatAppearance.BorderColor = $Control.BackColor
        } elseif ($Control.Tag -in @('navigation','selected')) {
            $Control.FlatAppearance.BorderSize = 0
            $Control.BackColor = if ($Control.Tag -eq 'selected') { $Theme.Selected } else { $Theme.Surface }
        }
        $Control.Invalidate()
    } elseif ($Control -is [Windows.Forms.DataGridView]) {
        $Control.BackgroundColor = $Theme.Surface
        $Control.GridColor = $Theme.Border
        $Control.EnableHeadersVisualStyles = $false
        foreach ($style in @($Control.DefaultCellStyle,$Control.ColumnHeadersDefaultCellStyle,$Control.RowHeadersDefaultCellStyle)) {
            $style.BackColor = $Theme.Surface
            $style.ForeColor = $Theme.Text
            $style.SelectionBackColor = $Theme.Selected
            $style.SelectionForeColor = $Theme.Text
        }
        $Control.ColumnHeadersDefaultCellStyle.BackColor = $Theme.Log
    } elseif ($Control -is [Windows.Forms.TextBoxBase] -or $Control -is [Windows.Forms.ComboBox] -or $Control -is [Windows.Forms.ListBox]) {
        if ($Control.Tag -ne 'log') { $Control.BackColor = $Theme.Surface }
        if ($Control -is [Windows.Forms.ComboBox]) { $Control.FlatStyle = 'Flat' }
    }
    foreach ($child in $Control.Controls) { Set-DownloaderControlTheme $child $Theme $Control.BackColor }
}

function Set-DownloaderWindowTheme($Window) {
    Set-DownloaderControlTheme $Window (Get-DownloaderTheme $Script:DownloaderTheme)
}

function New-DownloaderTable([int]$Columns = 1, [int]$Padding = 0) {
    $table = [Windows.Forms.TableLayoutPanel]@{
        Dock='Fill'; ColumnCount=$Columns; Padding=[Windows.Forms.Padding]::new($Padding)
        Margin=[Windows.Forms.Padding]::new(0)
    }
    return $table
}

function Add-DownloaderRow($Table, $Control, [int]$Percent = 0) {
    $index = $Table.RowStyles.Count
    if ($Percent) { [void]$Table.RowStyles.Add([Windows.Forms.RowStyle]::new('Percent',$Percent)) }
    else { [void]$Table.RowStyles.Add([Windows.Forms.RowStyle]::new('AutoSize')) }
    $Table.RowCount = $index + 1
    $Table.Controls.Add($Control,0,$index)
}

function New-DownloaderLabel([string]$Text, [string]$Kind = '') {
    $label = [Windows.Forms.Label]@{ Text=$Text; AutoSize=$true; Tag=$Kind; Margin=[Windows.Forms.Padding]::new(0,4,0,5) }
    if ($Kind -eq 'heading') { $label.Font = [Drawing.Font]::new('Microsoft JhengHei UI',[single]20,[Drawing.FontStyle]::Bold) }
    if ($Kind -eq 'section') { $label.Font = [Drawing.Font]::new('Microsoft JhengHei UI',[single]12,[Drawing.FontStyle]::Bold) }
    return $label
}

function New-DownloaderButton([string]$Text, [string]$Kind = '') {
    $height = if ($Kind -in @('primary','danger')) { 39 } else { 35 }
    $button = [Windows.Forms.Button]@{
        Text=$Text; Tag=$Kind; AutoSize=$true; Padding=[Windows.Forms.Padding]::new(10,2,10,2)
        Margin=[Windows.Forms.Padding]::new(0,2,7,5); MinimumSize=[Drawing.Size]::new(0,$height)
    }
    $button.Add_EnabledChanged({ param($sender) Set-DownloaderWindowTheme $sender })
    $button.Add_Paint({
        param($sender,$event)
        $bounds=$sender.ClientRectangle
        if (-not $sender.Enabled) {
            # Overlay the legacy flat renderer's disabled text. WinForms still owns input and Enabled.
            $brush=[Drawing.SolidBrush]::new($sender.BackColor)
            try { $event.Graphics.FillRectangle($brush,$bounds) } finally { $brush.Dispose() }
            $bounds.Width--; $bounds.Height--
            $pen=[Drawing.Pen]::new($sender.FlatAppearance.BorderColor)
            try { $event.Graphics.DrawRectangle($pen,$bounds) } finally { $pen.Dispose() }
            $flags=[Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, SingleLine, EndEllipsis'
            [Windows.Forms.TextRenderer]::DrawText($event.Graphics,$sender.Text,$sender.Font,$bounds,$sender.ForeColor,$flags)
        } elseif ($sender.Focused) {
            $bounds.Inflate(-3,-3)
            $pen=[Drawing.Pen]::new((Get-DownloaderTheme $Script:DownloaderTheme).Focus, [single]2)
            try { $event.Graphics.DrawRectangle($pen,$bounds) } finally { $pen.Dispose() }
        }
    })
    return $button
}

function Set-DownloaderNavigationIcon($Button, [char]$Glyph, [Drawing.Color]$Color) {
    $previous=$Button.Image
    $bitmap=[Drawing.Bitmap]::new(19,19)
    $graphics=[Drawing.Graphics]::FromImage($bitmap)
    $font=[Drawing.Font]::new('Segoe MDL2 Assets',[single]16,[Drawing.GraphicsUnit]::Pixel)
    try {
        [Windows.Forms.TextRenderer]::DrawText($graphics,[string]$Glyph,$font,[Drawing.Point]::new(1,1),$Color,'NoPadding')
        $Button.Image=$bitmap
    } finally {
        $font.Dispose()
        $graphics.Dispose()
        if ($previous) { $previous.Dispose() }
    }
}

function New-DownloaderActions([Windows.Forms.Control[]]$Controls) {
    $line = [Windows.Forms.FlowLayoutPanel]@{ Dock='Fill'; AutoSize=$true; Margin=[Windows.Forms.Padding]::new(0) }
    $line.Controls.AddRange($Controls)
    return $line
}

function New-DownloaderChoice([object[]]$Items, [int]$Width, [int]$Selected = 0) {
    $choice = [Windows.Forms.ComboBox]@{ DropDownStyle='DropDownList'; DrawMode='OwnerDrawFixed'; Width=$Width; Margin=[Windows.Forms.Padding]::new(0,3,8,5) }
    $choice.Add_DrawItem({
        param($sender,$event)
        $theme=Get-DownloaderTheme $Script:DownloaderTheme
        $background=if ($event.State -band [Windows.Forms.DrawItemState]::Selected) { $theme.Selected } else { $theme.Surface }
        $foreground=if ($sender.Enabled) { $theme.Text } else { $theme.DisabledText }
        $brush=[Drawing.SolidBrush]::new($background)
        try { $event.Graphics.FillRectangle($brush,$event.Bounds) } finally { $brush.Dispose() }
        if ($event.Index -ge 0) {
            $bounds=$event.Bounds
            $bounds.Inflate(-4,0)
            $flags=[Windows.Forms.TextFormatFlags]'VerticalCenter, SingleLine, EndEllipsis'
            # The original item remains the persisted Tracker/backup value.
            $caption = [string]$sender.Items[$event.Index]
            if ($caption -ceq '保留來源最佳品質') { $caption = '保留來源音訊（優先高音質）' }
            [Windows.Forms.TextRenderer]::DrawText($event.Graphics,$caption,$event.Font,$bounds,$foreground,$flags)
        }
        $event.DrawFocusRectangle()
    })
    $choice.Items.AddRange($Items)
    $choice.SelectedIndex = $Selected
    return $choice
}

function New-DownloaderLog([string]$Name) {
    return [Windows.Forms.TextBox]@{ Dock='Fill'; Tag='log'; AccessibleName=$Name; Multiline=$true; ReadOnly=$true; ScrollBars='Vertical' }
}

function Get-DownloaderAuthLabel([string]$Mode) {
    switch ($Mode) {
        'None' {'不使用登入'}
        'CookieFile' {'Cookie 檔案'}
        'CookieBridge' {'Chrome Cookie Bridge'}
        'Browser' {'瀏覽器直接讀取'}
        default {$Mode}
    }
}

function Show-DownloaderConfirmation($Owner, [string]$Title, [string]$Message, [string]$Action, [string]$Kind = 'primary', [switch]$LongMessage) {
    $dialog = [Windows.Forms.Form]@{
        Text=$Title; StartPosition='CenterParent'; ClientSize=[Drawing.Size]::new(440,154)
        MinimumSize=[Drawing.Size]::new(440,190); Font=$Owner.Font; ShowInTaskbar=$false
        FormBorderStyle='FixedDialog'; MaximizeBox=$false; MinimizeBox=$false; AutoScaleMode='Font'
    }
    if ($LongMessage) { $dialog.ClientSize=[Drawing.Size]::new(690,340) }
    try {
        $layout = New-DownloaderTable 1 14
        $dialog.Controls.Add($layout)
        if ($LongMessage) {
            $detail = [Windows.Forms.TextBox]@{
                Text=$Message; Dock='Fill'; Multiline=$true; ReadOnly=$true; ScrollBars='Vertical'
                AccessibleName='確認內容'
            }
            Add-DownloaderRow $layout $detail 100
        } else {
            $label = New-DownloaderLabel $Message
            $label.MaximumSize=[Drawing.Size]::new(410,0)
            Add-DownloaderRow $layout $label 100
        }
        $confirm = New-DownloaderButton $Action $Kind
        $confirm.DialogResult='OK'
        $cancel = New-DownloaderButton '取消'
        $cancel.DialogResult='Cancel'
        Add-DownloaderRow $layout (New-DownloaderActions @($confirm,$cancel))
        $dialog.CancelButton=$cancel
        $dialog.AcceptButton=$cancel
        $dialog.ActiveControl=$cancel
        Set-DownloaderWindowTheme $dialog
        return ($dialog.ShowDialog($Owner) -eq 'OK')
    } finally { $dialog.Dispose() }
}
