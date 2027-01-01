<#
.SYNOPSIS
    Finds active application accounts that belong to current workers but have
    not been used in a set number of days.

.DESCRIPTION
    This script supports a User Access Review (UAR) or least-privilege cleanup.
    Access nobody uses is still access someone could misuse, so dormant
    accounts are a common audit finding.

    It reads:
      1. An HR roster export.
      2. The same source config file used by the other scripts, which
         describes each application export.
      3. One CSV export per application.

    Only active accounts that match a current worker in HR are in scope.
    Terminated workers are covered by Get-TerminatedUserAccess.ps1 and accounts
    with no HR match are covered by Get-OrphanedAccounts.ps1.

    Findings:

      Dormant - Privileged       High    Admin-level role and no login in DormantDays (or never)
      Dormant                    Medium  No login in DormantDays or more
      Never Used                 Medium  No login recorded and hired more than NewHireDays ago
      New Hire - Not Used Yet    Low     No login recorded but hired within NewHireDays
      On Leave - Dormant         Low     Worker is on leave and the account is dormant or never used
      Nearing Dormant            Info    No login in WarningDays or more but not yet DormantDays

    Results are written to a CSV report and a short summary prints to the console.

    Read-only: the script never changes any account. It only reads CSV files
    and writes a report.

.PARAMETER HrFile
    Path to the HR roster CSV.

.PARAMETER SourceConfig
    Path to the CSV that describes each application export.

.PARAMETER ExportFolder
    Folder that holds the application export CSVs named in the source config.

.PARAMETER OutputFolder
    Folder where the report is written. Created if it does not exist.

.PARAMETER AsOfDate
    The date the review is "as of". Defaults to today. Set it to the date the
    exports were pulled so the day counts are accurate.

.PARAMETER DormantDays
    No login in this many days or more counts as dormant. Default is 90.

.PARAMETER WarningDays
    No login in this many days or more (but less than DormantDays) is flagged
    Nearing Dormant. Default is 60. Must be less than DormantDays.

.PARAMETER NewHireDays
    A worker hired within this many days gets time to log in for the first
    time before a never-used account is flagged. Default is 30.

.PARAMETER PrivilegedRoles
    Role names that count as privileged. Matching ignores case.
    Default is Admin, Approver and Supervisor.

.PARAMETER PassThru
    Also returns the findings as objects so they can be piped to other commands.

.EXAMPLE
    .\Get-DormantAccounts.ps1 -AsOfDate 2026-11-30

    Runs against the sample data in this repo and writes the report to
    .\sample-output.

.EXAMPLE
    .\Get-DormantAccounts.ps1 -AsOfDate 2026-11-30 -DormantDays 60 -WarningDays 45

    Uses a stricter 60 day policy.

.NOTES
    Author:  Michael Roberson (Ask Cyber Mike)
    Version: 1.0
    Works with Windows PowerShell 5.1 and PowerShell 7.
    All sample data in this repo is fictional.
#>

[CmdletBinding()]
param(
    [string]$HrFile         = (Join-Path $PSScriptRoot '../sample-data/hr-roster.csv'),
    [string]$SourceConfig   = (Join-Path $PSScriptRoot '../sample-data/app-sources.csv'),
    [string]$ExportFolder   = (Join-Path $PSScriptRoot '../sample-data/app-exports'),
    [string]$OutputFolder   = (Join-Path $PSScriptRoot '../sample-output'),
    [datetime]$AsOfDate     = (Get-Date).Date,
    [ValidateRange(1, 3650)]
    [int]$DormantDays       = 90,
    [ValidateRange(1, 3650)]
    [int]$WarningDays       = 60,
    [ValidateRange(0, 365)]
    [int]$NewHireDays       = 30,
    [string[]]$PrivilegedRoles = @('Admin', 'Approver', 'Supervisor'),
    [switch]$PassThru
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$culture = [System.Globalization.CultureInfo]::InvariantCulture

# The warning window has to end before the dormant window starts.
if ($WarningDays -ge $DormantDays) {
    throw "WarningDays ($WarningDays) must be less than DormantDays ($DormantDays)."
}

# ---------------------------------------------------------------------------
# Helper functions (same ones used in the other scripts so each script can
# run on its own)
# ---------------------------------------------------------------------------

# Makes match keys consistent: trims spaces and lowercases.
function Get-NormalizedKey {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    return $Value.Trim().ToLowerInvariant()
}

# Converts a text date to a real date using the exact format given.
# Returns $null for blank values so "never logged in" does not break the script.
function ConvertTo-DateOrNull {
    param([string]$Value, [string]$Format)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    try {
        return [datetime]::ParseExact($Value.Trim(), $Format, $culture)
    }
    catch {
        Write-Warning "Could not read date '$Value' using format '$Format'. Treated as blank."
        return $null
    }
}

# Fails early with a clear message if a column is missing.
function Assert-Columns {
    param([object[]]$Rows, [string[]]$Required, [string]$Label)
    if (-not $Rows -or $Rows.Count -eq 0) {
        throw "$Label has no rows."
    }
    $have = $Rows[0].PSObject.Properties.Name
    foreach ($col in $Required) {
        if ($col -and ($have -notcontains $col)) {
            throw "$Label is missing the column '$col'. Columns found: $($have -join ', ')"
        }
    }
}

# ---------------------------------------------------------------------------
# Step 1 - Load HR and build lookup tables
# ---------------------------------------------------------------------------

if (-not (Test-Path $HrFile))       { throw "HR file not found: $HrFile" }
if (-not (Test-Path $SourceConfig)) { throw "Source config not found: $SourceConfig" }

$hrRows = @(Import-Csv -Path $HrFile)
Assert-Columns -Rows $hrRows -Label 'HR roster' -Required @(
    'EmployeeId','FirstName','LastName','WorkEmail','Department',
    'JobTitle','EmploymentStatus','HireDate'
)

$hrById    = @{}   # Employee ID -> HR record
$hrByEmail = @{}   # work email  -> HR record

foreach ($person in $hrRows) {
    $idKey    = Get-NormalizedKey $person.EmployeeId
    $emailKey = Get-NormalizedKey $person.WorkEmail
    if ($idKey -and -not $hrById.ContainsKey($idKey))          { $hrById[$idKey] = $person }
    if ($emailKey -and -not $hrByEmail.ContainsKey($emailKey)) { $hrByEmail[$emailKey] = $person }
}

# Privileged role names, cleaned the same way as the role values we compare.
$privilegedKeys = @($PrivilegedRoles | ForEach-Object { Get-NormalizedKey $_ })

Write-Verbose "Loaded $($hrRows.Count) HR records."

# ---------------------------------------------------------------------------
# Step 2 - Check each application export
# ---------------------------------------------------------------------------

$sources  = @(Import-Csv -Path $SourceConfig)
$findings = New-Object System.Collections.Generic.List[object]
$reviewed = @{}
$inScope  = 0

foreach ($src in $sources) {

    $path = Join-Path $ExportFolder $src.FileName
    if (-not (Test-Path $path)) {
        Write-Warning "Skipping $($src.AppName): file not found at $path"
        continue
    }

    $accounts = @(Import-Csv -Path $path)
    Assert-Columns -Rows $accounts -Label $src.AppName -Required @(
        $src.MatchColumn, $src.AccountIdColumn, $src.StatusColumn,
        $src.LastLoginColumn, $src.RoleColumn
    )

    $activeValues = @($src.ActiveValues -split ';' | ForEach-Object { $_.Trim().ToLowerInvariant() })
    $reviewed[$src.AppName] = $accounts.Count

    foreach ($acct in $accounts) {

        # --- Only active accounts can be dormant -------------------------
        $status   = [string]$acct.($src.StatusColumn)
        $isActive = $activeValues -contains (Get-NormalizedKey $status)
        if (-not $isActive) { continue }

        # --- Only current workers are in scope ---------------------------
        $key = Get-NormalizedKey $acct.($src.MatchColumn)
        $person = $null
        if ($key) {
            if ($src.MatchOn -eq 'EmployeeId') { $person = $hrById[$key] }
            else                               { $person = $hrByEmail[$key] }
        }
        if (-not $person) { continue }                                  # orphaned check covers these
        if ($person.EmploymentStatus -eq 'Terminated') { continue }     # terminated check covers these
        $inScope++

        # --- Read the details ---------------------------------------------
        $role = ''
        if ($src.RoleColumn) { $role = [string]$acct.($src.RoleColumn) }
        $isPrivileged = $privilegedKeys -contains (Get-NormalizedKey $role)

        $lastLogin = ConvertTo-DateOrNull -Value $acct.($src.LastLoginColumn) -Format $src.DateFormat
        $hireDate  = ConvertTo-DateOrNull -Value $person.HireDate -Format 'yyyy-MM-dd'

        $daysSince = $null
        if ($lastLogin) { $daysSince = ($AsOfDate - $lastLogin.Date).Days }

        $isOnLeave  = ($person.EmploymentStatus -ne 'Active')
        $isDormant  = ($lastLogin -and $daysSince -ge $DormantDays)
        $isNever    = (-not $lastLogin)
        $isNewHire  = ($hireDate -and ($AsOfDate - $hireDate).Days -le $NewHireDays)
        $isNearing  = ($lastLogin -and $daysSince -ge $WarningDays -and $daysSince -lt $DormantDays)

        # --- Decide the finding. The first rule that matches wins. ---------
        $severity = $null
        if ($isOnLeave -and ($isDormant -or $isNever)) {
            $severity = 'Low'; $type = 'On Leave - Dormant'
            $action   = 'Confirm access is suspended per the leave policy. Recheck when the worker returns.'
        }
        elseif ($isNever -and $isNewHire) {
            $severity = 'Low'; $type = 'New Hire - Not Used Yet'
            $action   = 'Recent hire. Recheck after the new hire window. If still unused, confirm they need it.'
        }
        elseif ($isPrivileged -and ($isDormant -or $isNever)) {
            $severity = 'High'; $type = 'Dormant - Privileged'
            $action   = 'Remove or downgrade the privileged role now. Ask the manager to confirm before restoring it.'
        }
        elseif ($isDormant) {
            $severity = 'Medium'; $type = 'Dormant'
            $action   = 'Ask the manager if the access is still needed. Disable if not confirmed.'
        }
        elseif ($isNever) {
            $severity = 'Medium'; $type = 'Never Used'
            $action   = 'Account was never used. Ask the manager if it is needed and remove it if not.'
        }
        elseif ($isNearing -and -not $isOnLeave) {
            $severity = 'Info'; $type = 'Nearing Dormant'
            $action   = 'No action yet. Will be flagged Dormant if it stays unused.'
        }

        if (-not $severity) { continue }   # recently used, nothing to report

        $findings.Add([pscustomobject]@{
            Severity          = $severity
            FindingType       = $type
            Application       = $src.AppName
            AccountId         = ([string]$acct.($src.AccountIdColumn)).Trim()
            EmployeeId        = $person.EmployeeId
            Name              = "$($person.FirstName) $($person.LastName)"
            Department        = $person.Department
            JobTitle          = $person.JobTitle
            EmploymentStatus  = $person.EmploymentStatus
            HireDate          = $person.HireDate
            AccountStatus     = $status
            Role              = $role
            Privileged        = $(if ($isPrivileged) { 'Yes' } else { 'No' })
            LastLogin         = $(if ($lastLogin) { $lastLogin.ToString('yyyy-MM-dd') } else { 'None recorded' })
            DaysSinceLogin    = $(if ($lastLogin) { $daysSince } else { '' })
            RecommendedAction = $action
        })
    }
}

# ---------------------------------------------------------------------------
# Step 3 - Sort and write the report
# ---------------------------------------------------------------------------

$severityOrder = @{ 'High' = 1; 'Medium' = 2; 'Low' = 3; 'Info' = 4 }
$sorted = @($findings | Sort-Object @{ Expression = { $severityOrder[$_.Severity] } }, FindingType, Application, Name)

if (-not (Test-Path $OutputFolder)) {
    New-Item -Path $OutputFolder -ItemType Directory | Out-Null
}
$OutputFolder = (Resolve-Path $OutputFolder).Path
$reportPath   = Join-Path $OutputFolder ("dormant-accounts-report-{0}.csv" -f $AsOfDate.ToString('yyyy-MM-dd'))

# Windows PowerShell 5.1 needs -NoTypeInformation. PowerShell 7 does not.
$exportParams = @{ Path = $reportPath }
if ($PSVersionTable.PSVersion.Major -lt 6) { $exportParams['NoTypeInformation'] = $true }
$sorted | Export-Csv @exportParams

# ---------------------------------------------------------------------------
# Step 4 - Console summary
# ---------------------------------------------------------------------------

Write-Host ''
Write-Host 'Dormant Account Review' -ForegroundColor Cyan
Write-Host ("As of {0}  |  Dormant after: {1} days  |  Warning after: {2} days" -f $AsOfDate.ToString('yyyy-MM-dd'), $DormantDays, $WarningDays)
Write-Host ("HR records: {0}  |  Active accounts of current workers: {1}" -f $hrRows.Count, $inScope)
foreach ($app in ($reviewed.Keys | Sort-Object)) {
    Write-Host ("  {0}: {1} accounts reviewed" -f $app, $reviewed[$app])
}
Write-Host ''
Write-Host 'Findings by severity:'
foreach ($level in 'High','Medium','Low','Info') {
    $n = @($sorted | Where-Object { $_.Severity -eq $level }).Count
    Write-Host ("  {0,-7} {1}" -f $level, $n)
}
Write-Host ''
Write-Host "Report saved to: $reportPath" -ForegroundColor Green

if ($PassThru) { $sorted }
