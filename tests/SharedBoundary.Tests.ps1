# Windows PowerShell 5.1. No network, account, or external processes.
$ErrorActionPreference='Stop'
$file=Join-Path (Split-Path $PSScriptRoot) 'YoutubeAudioDownloader.ps1'
$ast=[Management.Automation.Language.Parser]::ParseFile($file,[ref]$null,[ref]$null)
foreach($fn in $ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
    $node.Name -in 'New-PlaylistBoundary','Test-PlaylistBoundary'},$true)){
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Assert-Mark($case,$actual,$expected){
    if(![object]::Equals($actual,$expected)){throw "$case got $actual"}
    "PASS $case"
}
$stats=@{TreeExited=$true;Drained=$true;BoundaryPositions=@(1)}
$one=New-PlaylistBoundary 2
$two=New-PlaylistBoundary 2
try {
    foreach($b in $one,$two){$b.View.Write(1,[byte]1)}
    Assert-Mark M01 (Test-PlaylistBoundary $one $stats) $true
    Assert-Mark M02 (Test-PlaylistBoundary $null $stats) $false
    $other=$one.Clone()
    $other.View=$two.View
    Assert-Mark M04 (Test-PlaylistBoundary $other $stats) $false
    Assert-Mark M15 (Test-PlaylistBoundary $two $stats) $true
    $other=$one.Clone()
    $other.Count=1
    Assert-Mark M08 (Test-PlaylistBoundary $other $stats) $false
    $other.Count=1501
    Assert-Mark M07 (Test-PlaylistBoundary $other $stats) $false
    $one.View.Write(0,[byte]0)
    Assert-Mark M09 (Test-PlaylistBoundary $one $stats) $false
    $two.View.Write(2,[byte]1)
    Assert-Mark M19 (Test-PlaylistBoundary $two $stats) $false
    $stats.BoundaryPositions=@(1,2)
    $stats.Drained=$false
    Assert-Mark M10 (Test-PlaylistBoundary $two $stats) $false
} finally {
    foreach($b in $one,$two){$b.View.Dispose();$b.Memory.Dispose()}
}
foreach($b in $one,$two){
    try {
        $leak=[IO.MemoryMappedFiles.MemoryMappedFile]::OpenExisting($b.Name)
        $leak.Dispose()
        throw 'mapping still exists'
    } catch [IO.FileNotFoundException] { 'PASS M20' }
}
