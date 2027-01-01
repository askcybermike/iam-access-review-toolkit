<#
.SYNOPSIS
    Finds application accounts that have no accountable owner and suggests
    who should own them.

.DESCRIPTION
    This script supports a User Access Review (UAR) or audit request for
    non-person accounts (service accounts, shared logins, vendor accounts and
    accounts nobody can explain).

    It reads:
      1. An HR roster export.
      2. The same source config file used by Get-TerminatedUserAccess.ps1,
         which describes each application export.
      3. One CSV export per application.
      4. An account owner register - a list of approved non-person accounts,
         who owns each one and when the owner must review it next.

    Any account that does not match a worker in HR is in scope. Accounts that
    match HR are skipped (Get-TerminatedUserAccess.ps1 covers those).

    Findings:

      Unowned - In Use          High    Active, not in the register and logged in recently
      Owner Left                High    In the register but the owner is terminated in HR
      Owner Not Found           High    In the register but the owner is blank or not in HR
      Unowned - Unused          Medium  Active, not in the register and no recent login
      Owner Review Overdue      Medium  In the register but the next review date has passed
      Owner On Leave            Low     In the register but the owner is on leave of absence
      Unowned - Disabled        Low     Disabled, not in the register and still in the app
      Owner Confirmed           Info    In the register with an active owner and a current review
      Registered Not In Export  Info    In the register but not found in that app's export

    For unowned accounts the script also checks if the account's display name
    matches someone in HR. That is only a lead (for example an account created
    with a nonstandard email) and a person has to confirm it.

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
    Path to the account owner register CSV. If the file is missing the script
    still runs and treats every account as unregistered.

.PARAMETER OutputFolder
    Folder where the report is written. Created if it does not exist.

.PARAMETER AsOfDate
    The date the review is "as of". Defaults to today. Set it to the date the
    exports were pulled so the day counts are accurate.

.PARAMETER UnusedDays
    An unowned account with no login in this many days counts as unused.
    Default is 90.

.PARAMETER PassThru
    Also returns the findings as objects so they can be piped to other commands.

.EXAMPLE
    .\Get-OrphanedAccounts.ps1 -AsOfDate 2026-11-30

    Runs against the sample data in this repo and writes the report to
    .\sample-output.

.EXAMPLE
    .\Get-OrphanedAccounts.ps1 -AsOfDate 2026-11-30 -PassThru |
        Where-Object PossibleOwner | Format-Table Application, AccountId, PossibleOwner

    Shows only the unowned accounts that have a possible owner from HR.

.NOTES
    Author:  Michael Roberson (Ask Cyber Mike)
    Version: 1.0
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
    [ValidateRange(1, 3650)]
    [int]$UnusedDays      = 90,
    [switch]$PassThru
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$culture = [System.Globalization.CultureInfo]::InvariantCulture

# ---------------------------------------------------------------------------
# Helper functions (same ones used in Get-TerminatedUserAccess.ps1 so each
# script can run on its own)
# ---------------------------------------------------------------------------

# Makes match keys consistent: trims spaces and lowercases.
function Get-NormalizedKey {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    return $Value.Trim().ToLowerInvariant()
}

# Turns a name into a lookup key. Extra spaces are collapsed so
# "Jessica  Holloway" and "jessica holloway" become the same key.
function Get-NameKey {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    return (($Value.Trim() -replace '\s+', ' ').ToLowerInvariant())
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

# Reads a column only if the config names one and the row has it.
# Used for optional columns like Role and Name.
function Get-OptionalValue {
    param([object]$Row, [string]$Column)
    if (-not $Column) { return '' }
    if ($Row.PSObject.Properties.Name -notcontains $Column) { return '' }
    return [string]$Row.$Column
}

# ---------------------------------------------------------------------------
# Step 1 - Load HR and build lookup tables
# ---------------------------------------------------------------------------

if (-not (Test-Path $HrFile))       { throw "HR file not found: $HrFile" }
if (-not (Test-Path $SourceConfig)) { throw "Source config not found: $SourceConfig" }

$hrRows = @(Import-Csv -Path $HrFile)
Assert-Columns -Rows $hrRows -Label 'HR roster' -Required @(
    'EmployeeId','FirstName','LastName','WorkEmail','Department','EmploymentStatus'
)

$hrById    = @{}   # Employee ID -> HR record
$hrByEmail = @{}   # work email  -> HR record
$hrByName  = @{}   # "first last" -> list of HR records (names are not unique)

foreach ($person in $hrRows) {
    $idKey    = Get-NormalizedKey $person.EmployeeId
    $emailKey = Get-NormalizedKey $person.WorkEmail
    $nameKey  = Get-NameKey "$($person.FirstName) $($person.LastName)"

    if ($idKey -and -not $hrById.ContainsKey($idKey))       { $hrById[$idKey] = $person }
    if ($emailKey -and -not $hrByEmail.ContainsKey($emailKey)) { $hrByEmail[$emailKey] = $person }
    if ($nameKey) {
        if (-not $hrByName.ContainsKey($nameKey)) { $hrByName[$nameKey] = @() }
        $hrByName[$nameKey] += $person
    }
}

Write-Verbose "Loaded $($hrRows.Count) HR records."

# ---------------------------------------------------------------------------
# Step 2 - Load the account owner register
# ---------------------------------------------------------------------------

# Key is "app|account" so the same account name can exist in two apps.
$register = @{}

if (Test-Path $RegisterFile) {
    $registerRows = @(Import-Csv -Path $RegisterFile)
    Assert-Columns -Rows $registerRows -Label 'Account owner register' -Required @(
        'AppName','AccountId','AccountType','OwnerEmployeeId','Purpose','NextReviewDate'
    )
    foreach ($entry in $registerRows) {
        $regKey = "$(Get-NormalizedKey $entry.AppName)|$(Get-NormalizedKey $entry.AccountId)"
        if ($register.ContainsKey($regKey)) {
            Write-Warning "Duplicate register entry for $($entry.AppName) / $($entry.AccountId). Keeping the first one."
            continue
        }
        # Track whether the account shows up in an export (used in Step 4).
        $register[$regKey] = [pscustomobject]@{ Entry = $entry; Found = $false }
    }
}
else {
    Write-Warning "Register file not found: $RegisterFile. Every account will be treated as unregistered."
}

# ---------------------------------------------------------------------------
# Step 3 - Check each application export
# ---------------------------------------------------------------------------

$sources     = @(Import-Csv -Path $SourceConfig)
$findings    = New-Object System.Collections.Generic.List[object]
$reviewed    = @{}
$loadedApps  = @()

# Builds one report row. Keeps every finding in the same column order.
function New-Finding {
    param($Severity, $Type, $App, $AccountId, $AccountName, $Status, $Role,
          $LastLogin, $DaysSinceLogin, $Entry, $Owner, $PossibleOwner, $Action)

    $ownerName   = ''
    $ownerStatus = ''
    if ($Owner) {
        $ownerName   = "$($Owner.FirstName) $($Owner.LastName)"
        $ownerStatus = $Owner.EmploymentStatus
    }
    elseif ($Entry) {
        $ownerStatus = 'Not in HR'
    }

    [pscustomobject]@{
        Severity          = $Severity
        FindingType       = $Type
        Application       = $App
        AccountId         = $AccountId
        AccountName       = $AccountName
        AccountStatus     = $Status
        Role              = $Role
        LastLogin         = $LastLogin
        DaysSinceLogin    = $DaysSinceLogin
        Registered        = $(if ($Entry) { 'Yes' } else { 'No' })
        AccountType       = $(if ($Entry) { $Entry.AccountType } else { '' })
        Purpose           = $(if ($Entry) { $Entry.Purpose } else { '' })
        OwnerEmployeeId   = $(if ($Entry) { $Entry.OwnerEmployeeId } else { '' })
        OwnerName         = $ownerName
        OwnerStatus       = $ownerStatus
        NextReviewDate    = $(if ($Entry) { $Entry.NextReviewDate } else { '' })
        PossibleOwner     = $PossibleOwner
        RecommendedAction = $Action
    }
}

foreach ($src in $sources) {

    $path = Join-Path $ExportFolder $src.FileName
    if (-not (Test-Path $path)) {
        Write-Warning "Skipping $($src.AppName): file not found at $path"
        continue
    }

    $accounts = @(Import-Csv -Path $path)
    Assert-Columns -Rows $accounts -Label $src.AppName -Required @(
        $src.MatchColumn, $src.AccountIdColumn, $src.StatusColumn, $src.LastLoginColumn
    )

    # NameColumn is optional. Older config files without it still work.
    $nameColumn = ''
    if ($src.PSObject.Properties.Name -contains 'NameColumn') { $nameColumn = $src.NameColumn }

    $activeValues = @($src.ActiveValues -split ';' | ForEach-Object { $_.Trim().ToLowerInvariant() })
    $reviewed[$src.AppName] = $accounts.Count
    $loadedApps += (Get-NormalizedKey $src.AppName)

    foreach ($acct in $accounts) {

        # --- Skip accounts that belong to a worker in HR -------------------
        $key = Get-NormalizedKey $acct.($src.MatchColumn)
        $person = $null
        if ($key) {
            if ($src.MatchOn -eq 'EmployeeId') { $person = $hrById[$key] }
            else                               { $person = $hrByEmail[$key] }
        }
        if ($person) { continue }

        # --- Read the account details ------------------------------------
        $accountId   = ([string]$acct.($src.AccountIdColumn)).Trim()
        $accountName = Get-OptionalValue -Row $acct -Column $nameColumn
        $role        = Get-OptionalValue -Row $acct -Column $src.RoleColumn
        $status      = [string]$acct.($src.StatusColumn)
        $isActive    = $activeValues -contains (Get-NormalizedKey $status)
        $lastLogin   = ConvertTo-DateOrNull -Value $acct.($src.LastLoginColumn) -Format $src.DateFormat

        $lastLoginText = 'None recorded'
        $daysSince     = ''
        if ($lastLogin) {
            $lastLoginText = $lastLogin.ToString('yyyy-MM-dd')
            $daysSince     = ($AsOfDate - $lastLogin.Date).Days
        }

        # --- Registered account: check the owner -------------------------
        $regKey = "$(Get-NormalizedKey $src.AppName)|$(Get-NormalizedKey $accountId)"

        if ($register.ContainsKey($regKey)) {
            $register[$regKey].Found = $true
            $entry = $register[$regKey].Entry

            $owner = $null
            $ownerKey = Get-NormalizedKey $entry.OwnerEmployeeId
            if ($ownerKey) { $owner = $hrById[$ownerKey] }

            $reviewDate = ConvertTo-DateOrNull -Value $entry.NextReviewDate -Format 'yyyy-MM-dd'

            # Owner problems come first because an account without a real
            # owner matters more than a late review.
            if (-not $owner) {
                $severity = 'High'; $type = 'Owner Not Found'
                $action   = 'Owner is blank or not in HR. Assign a current owner and update the register.'
            }
            elseif ($owner.EmploymentStatus -eq 'Terminated') {
                $severity = 'High'; $type = 'Owner Left'
                $action   = "Owner was terminated $($owner.TerminationDate). Assign a new owner and rotate the account's password or keys."
            }
            elseif ($owner.EmploymentStatus -ne 'Active') {
                $severity = 'Low'; $type = 'Owner On Leave'
                $action   = 'Owner is not active right now. Name a backup owner until they return.'
            }
            elseif (-not $reviewDate -or $reviewDate -lt $AsOfDate) {
                $severity = 'Medium'; $type = 'Owner Review Overdue'
                $action   = 'Ask the owner to confirm the account is still needed and set a new review date.'
            }
            else {
                $severity = 'Info'; $type = 'Owner Confirmed'
                $action   = 'No action. Keep as evidence that this account has an owner.'
            }

            $findings.Add((New-Finding -Severity $severity -Type $type -App $src.AppName `
                -AccountId $accountId -AccountName $accountName -Status $status -Role $role `
                -LastLogin $lastLoginText -DaysSinceLogin $daysSince -Entry $entry -Owner $owner `
                -PossibleOwner '' -Action $action))
            continue
        }

        # --- Unregistered account: look for a possible owner by name -----
        $possibleOwner = ''
        $nameKey = Get-NameKey $accountName
        if ($nameKey -and $hrByName.ContainsKey($nameKey)) {
            $nameMatches = @($hrByName[$nameKey])
            if ($nameMatches.Count -eq 1) {
                $m = $nameMatches[0]
                $possibleOwner = "$($m.EmployeeId) $($m.FirstName) $($m.LastName) ($($m.EmploymentStatus), $($m.Department)) - name match only, confirm"
            }
            else {
                $possibleOwner = "$($nameMatches.Count) HR records share this name - confirm manually"
            }
        }

        # Decide the finding for an account nobody has claimed.
        if (-not $isActive) {
            $severity = 'Low'; $type = 'Unowned - Disabled'
            $action   = 'Remove the account per the data retention policy.'
        }
        elseif ($lastLogin -and $daysSince -le $UnusedDays) {
            $severity = 'High'; $type = 'Unowned - In Use'
            $action   = 'Someone is using this account. Find the owner and register it or disable it.'
        }
        else {
            $severity = 'Medium'; $type = 'Unowned - Unused'
            $action   = 'No recent use. Disable now and remove if nobody claims it.'
        }

        if ($possibleOwner -and $isActive) {
            $action = 'Confirm with the possible owner. If it is theirs, fix the account so it matches HR. ' + $action
        }

        $findings.Add((New-Finding -Severity $severity -Type $type -App $src.AppName `
            -AccountId $accountId -AccountName $accountName -Status $status -Role $role `
            -LastLogin $lastLoginText -DaysSinceLogin $daysSince -Entry $null -Owner $null `
            -PossibleOwner $possibleOwner -Action $action))
    }
}

# ---------------------------------------------------------------------------
# Step 4 - Register entries that were not found in any export
# ---------------------------------------------------------------------------

# Only check apps that were actually loaded. If an export file was missing
# we cannot say the account is gone.
foreach ($item in $register.Values) {
    if ($item.Found) { continue }
    $entry = $item.Entry
    if ($loadedApps -notcontains (Get-NormalizedKey $entry.AppName)) { continue }

    $owner = $null
    $ownerKey = Get-NormalizedKey $entry.OwnerEmployeeId
    if ($ownerKey) { $owner = $hrById[$ownerKey] }

    $findings.Add((New-Finding -Severity 'Info' -Type 'Registered Not In Export' -App $entry.AppName `
        -AccountId $entry.AccountId -AccountName '' -Status '' -Role '' `
        -LastLogin '' -DaysSinceLogin '' -Entry $entry -Owner $owner `
        -PossibleOwner '' -Action 'Confirm the account was removed then take it off the register.'))
}

# ---------------------------------------------------------------------------
# Step 5 - Sort and write the report
# ---------------------------------------------------------------------------

$severityOrder = @{ 'High' = 1; 'Medium' = 2; 'Low' = 3; 'Info' = 4 }
$sorted = @($findings | Sort-Object @{ Expression = { $severityOrder[$_.Severity] } }, FindingType, Application, AccountId)

if (-not (Test-Path $OutputFolder)) {
    New-Item -Path $OutputFolder -ItemType Directory | Out-Null
}
$OutputFolder = (Resolve-Path $OutputFolder).Path
$reportPath   = Join-Path $OutputFolder ("orphaned-accounts-report-{0}.csv" -f $AsOfDate.ToString('yyyy-MM-dd'))

# Windows PowerShell 5.1 needs -NoTypeInformation. PowerShell 7 does not.
$exportParams = @{ Path = $reportPath }
if ($PSVersionTable.PSVersion.Major -lt 6) { $exportParams['NoTypeInformation'] = $true }
$sorted | Export-Csv @exportParams

# ---------------------------------------------------------------------------
# Step 6 - Console summary
# ---------------------------------------------------------------------------

Write-Host ''
Write-Host 'Orphaned Account Review' -ForegroundColor Cyan
Write-Host ("As of {0}  |  Unused after: {1} day(s)" -f $AsOfDate.ToString('yyyy-MM-dd'), $UnusedDays)
Write-Host ("HR records: {0}  |  Register entries: {1}" -f $hrRows.Count, $register.Count)
foreach ($app in ($reviewed.Keys | Sort-Object)) {
    Write-Host ("  {0}: {1} accounts reviewed" -f $app, $reviewed[$app])
}
Write-Host ''
Write-Host 'Findings by severity:'
foreach ($level in 'High','Medium','Low','Info') {
    $n = @($sorted | Where-Object { $_.Severity -eq $level }).Count
    Write-Host ("  {0,-7} {1}" -f $level, $n)
}
$leads = @($sorted | Where-Object { $_.PossibleOwner }).Count
Write-Host ("Possible owners found by name: {0}" -f $leads)
Write-Host ''
Write-Host "Report saved to: $reportPath" -ForegroundColor Green

if ($PassThru) { $sorted }
