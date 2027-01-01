<#
.SYNOPSIS
    Runs all three review scripts against the lab Active Directory in one step.

.DESCRIPTION
    Puts the whole access review loop in one command:

      1. Copies the sample application exports into lab/output/exports.
      2. Replaces the directory export with a fresh export from lab AD
         (Export-LabDirectory.ps1).
      3. Runs Get-TerminatedUserAccess.ps1, Get-OrphanedAccounts.ps1 and
         Get-DormantAccounts.ps1 against that folder.

    The Finance App and Ticketing App exports stay as sample files because
    those apps do not exist in the lab. Only the directory data comes from AD.

    Reports are written to lab/output/reports. The lab/output folder is in
    .gitignore so lab results are never committed by accident.

    Read-only: nothing in AD is changed.

.PARAMETER AsOfDate
    Review date passed to all three scripts. Default is 2026-11-30, the date
    the sample exports represent, so results line up with the sample reports.

.PARAMETER LastLogonSource
    Simulated or Real. Passed to Export-LabDirectory.ps1. Default is Simulated.

.EXAMPLE
    .\lab\scripts\Invoke-LabReview.ps1

.EXAMPLE
    .\lab\scripts\Invoke-LabReview.ps1 -LastLogonSource Real -AsOfDate (Get-Date).Date
#>

[CmdletBinding()]
param(
    [datetime]$AsOfDate = '2026-11-30',
    [ValidateSet('Simulated', 'Real')]
    [string]$LastLogonSource = 'Simulated'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot     = Resolve-Path (Join-Path $PSScriptRoot '../..')
$scriptsDir   = Join-Path $repoRoot 'scripts'
$sampleData   = Join-Path $repoRoot 'sample-data'
$outputRoot   = Join-Path $PSScriptRoot '../output'
$exportFolder = Join-Path $outputRoot 'exports'
$reportFolder = Join-Path $outputRoot 'reports'

foreach ($folder in @($exportFolder, $reportFolder)) {
    if (-not (Test-Path $folder)) {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
    }
}

# Step 1: start from the sample app exports
Copy-Item -Path (Join-Path $sampleData 'app-exports/*.csv') -Destination $exportFolder -Force

# Step 2: swap in the live directory export from lab AD
& (Join-Path $PSScriptRoot 'Export-LabDirectory.ps1') `
    -OutputFile (Join-Path $exportFolder 'directory-accounts.csv') `
    -LastLogonSource $LastLogonSource

# Step 3: run the three reviews against the lab exports
$common = @{
    HrFile       = Join-Path $sampleData 'hr-roster.csv'
    SourceConfig = Join-Path $sampleData 'app-sources.csv'
    ExportFolder = $exportFolder
    OutputFolder = $reportFolder
    AsOfDate     = $AsOfDate
}
$register = Join-Path $sampleData 'account-owners.csv'

& (Join-Path $scriptsDir 'Get-TerminatedUserAccess.ps1') @common -RegisterFile $register
& (Join-Path $scriptsDir 'Get-OrphanedAccounts.ps1')     @common -RegisterFile $register
& (Join-Path $scriptsDir 'Get-DormantAccounts.ps1')      @common

Write-Host ''
Write-Host "Lab review complete. Reports are in: $((Resolve-Path $reportFolder).Path)"
