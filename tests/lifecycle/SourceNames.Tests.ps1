param([Parameter(Mandatory)][string]$EvidenceRoot)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Accounting.Tests.ps1"
$cases = if (Test-Path "$EvidenceRoot/priority.stdout") {
    'priority','partial','conflict','singleRepeat','mp3Repeat','names','ids'
} else { 'mix','mp3','convert','unsafe','archive','repeat','different','failure','single' }
foreach ($case in $cases) {
    $stats = New-DownloadStatistics
    $bad = $case -in 'unsafe','repeat','failure','priority','partial','conflict','singleRepeat','mp3Repeat'
    if ($case -eq 'singleRepeat') { $stats.RequestedKey = 'video:fixture0000' }
    foreach ($stream in 'stdout','stderr') {
        foreach ($line in Get-Content -LiteralPath "$EvidenceRoot/$case.$stream" -Encoding UTF8) {
            Write-DownloadProcessLine $line ($case -notin 'mp3','convert') $stats
        }
    }
    Resolve-DownloadResults $stats $false $bad
    $job = Get-DownloadJobProjection $stats $false $bad
    $counts = Get-DownloadFormatCounts $stats
    $actual = ($counts['774'],$counts['141'],$counts['251'],$counts.fallback,$counts.unknown) -join '/'
    $expected = switch ($case) {
        mix { '1/1/1/2/3' }
        mp3 { '1/0/0/0/0' }
        single { '1/0/0/0/0' }
        convert { '0/1/0/0/0' }
        different { '0/0/1/0/0' }
        priority { '2/1/1/1/0' }
        partial { '1/0/1/0/0' }
        conflict { '0/1/0/0/0' }
        names { '0/0/5/0/0' }
        ids { '0/0/0/2/7' }
        default { '0/0/0/0/0' }
    }
    "$case $actual status=$($job.status) success=$($stats.Success.Count) skipped=$($stats.Skipped.Count) failed=$($stats.Failed.Count)"
    Assert-True ($actual -eq $expected -and $job.download_success -eq (!$bad)) $case
    if ($case -eq 'archive') { Assert-True ($stats.Skipped.Count -eq 8) $case }
    $failuresByCase = @{failure=1;unsafe=2;repeat=2;priority=1;partial=2;conflict=7;singleRepeat=1;mp3Repeat=1}
    Assert-True ($stats.Failed.Count -eq [int]$failuresByCase[$case] -and !$stats.Unknown.Count) $case
    Assert-True (($counts.Values | Measure-Object -Sum).Sum -eq $stats.Success.Count) 'format total'
}
