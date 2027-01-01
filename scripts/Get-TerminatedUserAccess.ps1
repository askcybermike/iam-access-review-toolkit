<#
.SYNOPSIS
    Cross-checks HR termination data against application access exports and
    reports terminated users who still have access.

.DESCRIPTION
    This script supports a User Access Review (UAR) or offboarding audit.

    It reads:
      1. An HR roster export (one row per worker, with employment status and
         termination date).
      2. A source config file that describes each application export - which
         column to match on, which column holds the account status, what an
         "active" value looks like and how dates are formatted.
      3. One CSV export per application listing its user accounts.
      4. An optional account owner register - the approved non-person accounts
         (service, shared and vendor accounts) and who owns each one.

    For every application account it looks up the matching HR record and
    flags these findings:

      Used After Termination        Critical  Last login is after the HR termination date
      Active After Termination      High      Account still active past the grace period
      No HR Match                   Medium    Account does not match anyone in HR and is not in the register
      Active - Within Grace Period  Low       Still active but inside the allowed grace period
      Disabled Not Removed          Info      Disabled but still present in the application
      Registered Account            Info      No HR match but listed in the account owner register

    Registered accounts still appear (as Info) so the report shows every account
    reviewed. Get-OrphanedAccounts.ps1 checks whether their owners are still valid.

    Results are written to a CSV report and a short summary prints to the console.

    Read-only: the script never changes any account. It only reads CSV files
    and writes a report.

.PARAMETER HrFile
    Path to the HR roster CSV.

.PARAMETER SourceConfig
    Path to the CSV that describes each application export.

.PARAMETER ExportFolder
    Folder that holds the application export CSVs named in the source config.

.PARAMETER RegisterFile
    Path to the account owner register CSV. Optional. If the file is missing the
    script still runs and every unmatched active account is flagged No HR Match.

.PARAMETER OutputFolder
    Folder where the report is written. Created if it does not exist.

.PARAMETER AsOfDate
    The date the review is "as of". Defaults to today. Set it to the date the
    exports were pulled so the day counts are accurate.

.PARAMETER GracePeriodDays
    How many days after termination an account can still be active before it
    is flagged High. Set this to match your offboarding policy. Default is 1.

.PARAMETER PassThru
    Also returns the findings as objects so they can be piped to other commands.

.EXAMPLE
    .\Get-TerminatedUserAccess.ps1 -AsOfDate 2026-11-30

    Runs against the sample data in this repo and writes the report to
    .\sample-output.

.EXAMPLE
    .\Get-TerminatedUserAccess.ps1 -AsOfDate 2026-11-30 -PassThru |
        Where-Object Severity -eq 'Critical' | Format-Table

    Shows only the Critical findings on screen.

.NOTES
    Author:  Michael Roberson (Ask Cyber Mike)
    Version: 1.2
    Works with Windows PowerShell 5.1 and PowerShell 7.
    All sample data in this repo is fictional.
#>

[CmdletBinding()]
param(
    [string]$HrFile       = (Join-Path $PSScriptRoot '../sample-data/hr-roster.csv'),
    [string]$SourceConfig = (Join-Path $PSScriptRoot '../sample-data/app-sources.csv'),
    [string]$ExportFolder = (Join-Path $PSScriptRoot '../sample-data/app-exports'),
    [string]$RegisterFile = (Join-Path $PSScriptRoot '../sample-data/account-owners.csv'),
    [string]$OutputFolder = (Join-Path $PSScriptRoot '../sample-output'),
    [datetime]$AsOfDate   = (Get-Date).Date,
    [ValidateRange(0, 365)]
    [int]$GracePeriodDays = 1,
    [switch]$PassThru
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$culture = [System.Globalization.CultureInfo]::InvariantCulture

# ---------------------------------------------------------------------------
# Helper functions
# ---------------------------------------------------------------------------

# Makes match keys consistent: trims spaces and lowercases.
# " Jane.Doe@Example.com " and "jane.doe@example.com" become the same key.
function Get-NormalizedKey {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    return $Value.Trim().ToLowerInvariant()
}

# Converts a text date to a real date using the exact format the export uses.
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

# Fails early with a clear message if a file or column is missing,
# instead of producing a report with silent gaps.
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
# Step 1 - Load the HR roster and build lookup tables
# ---------------------------------------------------------------------------

if (-not (Test-Path $HrFile))       { throw "HR file not found: $HrFile" }
if (-not (Test-Path $SourceConfig)) { throw "Source config not found: $SourceConfig" }

$hrRows = @(Import-Csv -Path $HrFile)
Assert-Columns -Rows $hrRows -Label 'HR roster' -Required @(
    'EmployeeId','FirstName','LastName','WorkEmail','Department',
    'WorkerType','EmploymentStatus','TerminationDate'
)

# Two hashtables (key -> HR record) so each lookup is instant,
# one by Employee ID and one by work email.
$hrById    = @{}
$hrByEmail = @{}

foreach ($person in $hrRows) {
    $idKey    = Get-NormalizedKey $person.EmployeeId
    $emailKey = Get-NormalizedKey $person.WorkEmail

    if ($idKey) {
        if ($hrById.ContainsKey($idKey)) {
            Write-Warning "Duplicate Employee ID in HR file: $($person.EmployeeId). Keeping the first record."
        }
        else { $hrById[$idKey] = $person }
    }
    if ($emailKey -and -not $hrByEmail.ContainsKey($emailKey)) {
        $hrByEmail[$emailKey] = $person
    }
}

$terminatedCount = @($hrRows | Where-Object { $_.EmploymentStatus -eq 'Terminated' }).Count
Write-Verbose "Loaded $($hrRows.Count) HR records ($terminatedCount terminated)."

# ---------------------------------------------------------------------------
# Step 1b - Load the account owner register (optional)
# ---------------------------------------------------------------------------

# Key is "app|account" so the same account name can exist in two apps.
# The value is the register row, so the report can show the owner.
$register = @{}

if (Test-Path $RegisterFile) {
    $registerRows = @(Import-Csv -Path $RegisterFile)
    Assert-Columns -Rows $registerRows -Label 'Account owner register' -Required @(
        'AppName','AccountId','OwnerEmployeeId'
    )
    foreach ($entry in $registerRows) {
        $regKey = "$(Get-NormalizedKey $entry.AppName)|$(Get-NormalizedKey $entry.AccountId)"
        if (-not $register.ContainsKey($regKey)) { $register[$regKey] = $entry }
    }
    Write-Verbose "Loaded $($register.Count) register entries."
}
else {
    Write-Warning "Register file not found: $RegisterFile. Unmatched active accounts will all be flagged No HR Match."
}

# ---------------------------------------------------------------------------
# Step 2 - Check each application export
# ---------------------------------------------------------------------------

$sources  = @(Import-Csv -Path $SourceConfig)
$findings = New-Object System.Collections.Generic.List[object]
$reviewed = @{}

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

    # "Active;Locked" becomes a list of values that count as active access.
    $activeValues = @($src.ActiveValues -split ';' | ForEach-Object { $_.Trim().ToLowerInvariant() })
    $reviewed[$src.AppName] = $accounts.Count

    foreach ($acct in $accounts) {

        $key = Get-NormalizedKey $acct.($src.MatchColumn)

        # Look up the HR record using the key type this app supports.
        $person = $null
        if ($key) {
            if ($src.MatchOn -eq 'EmployeeId') { $person = $hrById[$key] }
            else                               { $person = $hrByEmail[$key] }
        }

        $status    = [string]$acct.($src.StatusColumn)
        $isActive  = $activeValues -contains (Get-NormalizedKey $status)
        $lastLogin = ConvertTo-DateOrNull -Value $acct.($src.LastLoginColumn) -Format $src.DateFormat
        $role      = ''
        if ($src.RoleColumn) { $role = $acct.($src.RoleColumn) }

        # --- No HR match: could be a service account, vendor or orphan ----
        if (-not $person) {
            if ($isActive) {
                # Is this an approved non-person account in the register?
                $accountId = ([string]$acct.($src.AccountIdColumn)).Trim()
                $regKey    = "$(Get-NormalizedKey $src.AppName)|$(Get-NormalizedKey $accountId)"

                if ($register.ContainsKey($regKey)) {
                    $severity = 'Info'; $type = 'Registered Account'
                    $action   = "Owned per the register (owner $($register[$regKey].OwnerEmployeeId)). Run Get-OrphanedAccounts.ps1 to check the owner is still valid."
                }
                else {
                    $severity = 'Medium'; $type = 'No HR Match'
                    $action   = 'Identify an owner. Confirm if service, vendor or orphaned account and document or remove.'
                }

                $findings.Add([pscustomobject]@{
                    Severity              = $severity
                    FindingType           = $type
                    Application           = $src.AppName
                    AccountId             = $accountId
                    EmployeeId            = ''
                    Name                  = ''
                    Department            = ''
                    WorkerType            = ''
                    TerminationDate       = ''
                    DaysSinceTermination  = ''
                    AccountStatus         = $status
                    Role                  = $role
                    LastLogin             = $(if ($lastLogin) { $lastLogin.ToString('yyyy-MM-dd') } else { '' })
                    LoginAfterTermination = ''
                    RecommendedAction     = $action
                })
            }
            continue
        }

        # --- Only terminated workers are in scope for this report ----------
        if ($person.EmploymentStatus -ne 'Terminated') { continue }

        $termDate = ConvertTo-DateOrNull -Value $person.TerminationDate -Format 'yyyy-MM-dd'
        if (-not $termDate) {
            Write-Warning "$($person.EmployeeId) is Terminated but has no valid termination date. Skipped."
            continue
        }

        $daysSince  = ($AsOfDate - $termDate).Days
        $usedAfter  = ($lastLogin -and $lastLogin.Date -gt $termDate)

        # Decide the finding. Order matters: the most serious check runs first.
        if ($usedAfter) {
            $severity = 'Critical'; $type = 'Used After Termination'
            $action   = 'Disable now. Escalate to security to review activity after the termination date.'
        }
        elseif ($isActive -and $daysSince -gt $GracePeriodDays) {
            $severity = 'High'; $type = 'Active After Termination'
            $action   = 'Disable or remove access now and find out why offboarding missed it.'
        }
        elseif ($isActive) {
            $severity = 'Low'; $type = 'Active - Within Grace Period'
            $action   = 'Confirm the offboarding ticket is open and recheck after the grace period.'
        }
        else {
            $severity = 'Info'; $type = 'Disabled Not Removed'
            $action   = 'Remove the account per the data retention policy.'
        }

        $findings.Add([pscustomobject]@{
            Severity              = $severity
            FindingType           = $type
            Application           = $src.AppName
            AccountId             = ([string]$acct.($src.AccountIdColumn)).Trim()
            EmployeeId            = $person.EmployeeId
            Name                  = "$($person.FirstName) $($person.LastName)"
            Department            = $person.Department
            WorkerType            = $person.WorkerType
            TerminationDate       = $termDate.ToString('yyyy-MM-dd')
            DaysSinceTermination  = $daysSince
            AccountStatus         = $status
            Role                  = $role
            LastLogin             = $(if ($lastLogin) { $lastLogin.ToString('yyyy-MM-dd') } else { 'None recorded' })
            LoginAfterTermination = $(if ($usedAfter) { 'Yes' } else { 'No' })
            RecommendedAction     = $action
        })
    }
}

# ---------------------------------------------------------------------------
# Step 3 - Sort and write the report
# ---------------------------------------------------------------------------

$severityOrder = @{ 'Critical' = 1; 'High' = 2; 'Medium' = 3; 'Low' = 4; 'Info' = 5 }
$sorted = @($findings | Sort-Object @{ Expression = { $severityOrder[$_.Severity] } }, Application, Name, AccountId)

if (-not (Test-Path $OutputFolder)) {
    New-Item -Path $OutputFolder -ItemType Directory | Out-Null
}
# Resolve-Path turns "scripts/../sample-output" into a clean full path.
$OutputFolder = (Resolve-Path $OutputFolder).Path
$reportPath   = Join-Path $OutputFolder ("terminated-user-access-report-{0}.csv" -f $AsOfDate.ToString('yyyy-MM-dd'))

# Windows PowerShell 5.1 needs -NoTypeInformation to keep a type line out of
# the CSV. PowerShell 7 does that by default and warns if the switch is used.
$exportParams = @{ Path = $reportPath }
if ($PSVersionTable.PSVersion.Major -lt 6) { $exportParams['NoTypeInformation'] = $true }
$sorted | Export-Csv @exportParams

# ---------------------------------------------------------------------------
# Step 4 - Console summary
# ---------------------------------------------------------------------------

Write-Host ''
Write-Host 'Terminated User Access Cross-Check' -ForegroundColor Cyan
Write-Host ("As of {0}  |  Grace period: {1} day(s)" -f $AsOfDate.ToString('yyyy-MM-dd'), $GracePeriodDays)
Write-Host ("HR records: {0}  |  Terminated: {1}  |  Register entries: {2}" -f $hrRows.Count, $terminatedCount, $register.Count)
foreach ($app in ($reviewed.Keys | Sort-Object)) {
    Write-Host ("  {0}: {1} accounts reviewed" -f $app, $reviewed[$app])
}
Write-Host ''
Write-Host 'Findings by severity:'
foreach ($level in 'Critical','High','Medium','Low','Info') {
    $n = @($sorted | Where-Object { $_.Severity -eq $level }).Count
    Write-Host ("  {0,-9} {1}" -f $level, $n)
}
Write-Host ''
Write-Host "Report saved to: $reportPath" -ForegroundColor Green

if ($PassThru) { $sorted }
