<#
.SYNOPSIS
    Loads the toolkit's fictional sample data into a lab Active Directory
    domain so the review scripts can run against real AD.

.DESCRIPTION
    Run this on a lab domain controller (built in lab/README.md). It reads the
    same fictional files the toolkit already uses:

      1. sample-data/hr-roster.csv                      People, departments, managers
      2. sample-data/app-exports/directory-accounts.csv The directory accounts to create

    Then it builds:

      OU=Corp
        OU=Users
          OU=<one per department>     People who match HR
          OU=Unassigned               Accounts with no HR match (test and temp accounts)
        OU=Service Accounts           Accounts that start with svc-
        OU=Groups                     One security group per department (GRP-<Department>)

    Each account gets its Employee ID, title, department, email and manager
    from HR so the directory looks like a real company. Accounts marked
    Enabled = False in the export are created disabled.

    The sample export is messy on purpose (a temp admin not in HR, a test
    account, service accounts, people who left). Those problems are loaded as
    is so the review scripts have something to find. The temp admin account
    is also added to Domain Admins as a planted privileged-access finding.

    About last logon dates: AD sets LastLogonDate itself when someone signs
    in, so it cannot be backdated. To keep the sample scenarios (dormant
    accounts, use after termination), the date from the export is saved in
    each account's Notes field (the "info" attribute) as
    "SimulatedLastLogon=yyyy-MM-dd". Export-LabDirectory.ps1 can use either
    that simulated date or the real LastLogonDate.

    Passwords: every account gets a long random password that is never shown
    or saved. Nobody needs to sign in as these users. Reset one in Active
    Directory Users and Computers if you want to test a real login.

    Safe to run more than once: anything that already exists is skipped.
    Use -WhatIf to see what would be created without changing anything.

    LAB USE ONLY. This creates objects in Active Directory. Never run it
    against a production domain.

.PARAMETER HrFile
    Path to the HR roster CSV.

.PARAMETER DirectoryExport
    Path to the directory export CSV that lists the accounts to create.

.PARAMETER RootOuName
    Name of the top-level OU the lab objects go in. Default is Corp.

.PARAMETER PrivilegedAccount
    Account added to Domain Admins as the planted privileged-access finding.
    Default is tempadmin2. Pass an empty string to skip it.

.EXAMPLE
    .\lab\scripts\New-LabDirectory.ps1 -WhatIf

    Shows what would be created without changing anything.

.EXAMPLE
    .\lab\scripts\New-LabDirectory.ps1

    Builds the OUs, groups and accounts.

.NOTES
    Requires the ActiveDirectory module (installed with the AD DS role) and a
    Domain Admin account. Written for Windows PowerShell 5.1 on Windows
    Server 2022.
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$HrFile            = (Join-Path $PSScriptRoot '../../sample-data/hr-roster.csv'),
    [string]$DirectoryExport   = (Join-Path $PSScriptRoot '../../sample-data/app-exports/directory-accounts.csv'),
    [string]$RootOuName        = 'Corp',
    [string]$PrivilegedAccount = 'tempadmin2'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ActiveDirectory

# ---------------------------------------------------------------------------
# Helper functions
# ---------------------------------------------------------------------------

# Builds a random 24 character password with upper, lower, number and symbol.
# It is used once to create the account and then thrown away.
function New-RandomPassword {
    $upper  = 'ABCDEFGHJKLMNPQRSTUVWXYZ'.ToCharArray()
    $lower  = 'abcdefghijkmnopqrstuvwxyz'.ToCharArray()
    $number = '23456789'.ToCharArray()
    $symbol = '!@#$%*-+=?'.ToCharArray()
    $all    = $upper + $lower + $number + $symbol

    # One of each type so it always meets the domain complexity rule
    $chars = @(
        ($upper  | Get-Random)
        ($lower  | Get-Random)
        ($number | Get-Random)
        ($symbol | Get-Random)
    )
    $chars += $all | Get-Random -Count 20

    # Shuffle so the first four characters are not always in the same order
    $plain = -join ($chars | Get-Random -Count $chars.Count)
    return (ConvertTo-SecureString $plain -AsPlainText -Force)
}

# Creates an OU if it does not already exist and returns its distinguished name.
function New-LabOu {
    param([string]$Name, [string]$ParentDn)

    $dn = "OU=$Name,$ParentDn"
    $existing = Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$dn'" -ErrorAction SilentlyContinue
    if (-not $existing) {
        if ($PSCmdlet.ShouldProcess($dn, 'Create OU')) {
            # Not protected from deletion so the lab is easy to reset
            New-ADOrganizationalUnit -Name $Name -Path $ParentDn -ProtectedFromAccidentalDeletion $false
            Write-Host "  Created OU  $dn"
            $script:created.OUs++
        }
    }
    return $dn
}

# Finds an account by its logon name. Returns nothing if it does not exist.
function Get-LabUser {
    param([string]$SamAccountName)
    return Get-ADUser -Filter "SamAccountName -eq '$SamAccountName'" -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# Read the input files
# ---------------------------------------------------------------------------

foreach ($file in @($HrFile, $DirectoryExport)) {
    if (-not (Test-Path $file)) {
        throw "File not found: $file"
    }
}

$hrRows      = Import-Csv $HrFile
$accountRows = Import-Csv $DirectoryExport

# Hashtable lookup: Employee ID -> HR row (like a VLOOKUP, but instant)
$hrById = @{}
foreach ($row in $hrRows) {
    $hrById[$row.EmployeeId] = $row
}

$domain    = Get-ADDomain
$domainDn  = $domain.DistinguishedName
$upnSuffix = $domain.DNSRoot

$script:created = @{ OUs = 0; Groups = 0; Users = 0; Managers = 0; Memberships = 0 }
$skipped = 0

Write-Host ''
Write-Host 'Lab Directory Build'
Write-Host "Domain: $upnSuffix  |  HR records: $($hrRows.Count)  |  Accounts in export: $($accountRows.Count)"
Write-Host ''

# ---------------------------------------------------------------------------
# Step 1: OU structure
# ---------------------------------------------------------------------------

Write-Host 'Step 1: OUs'
$rootDn       = New-LabOu -Name $RootOuName -ParentDn $domainDn
$usersDn      = New-LabOu -Name 'Users' -ParentDn $rootDn
$unassignedDn = New-LabOu -Name 'Unassigned' -ParentDn $usersDn
$serviceDn    = New-LabOu -Name 'Service Accounts' -ParentDn $rootDn
$groupsDn     = New-LabOu -Name 'Groups' -ParentDn $rootDn

# One OU per department found in HR
$departments = $hrRows | Select-Object -ExpandProperty Department -Unique | Sort-Object
$deptOuDn = @{}
foreach ($dept in $departments) {
    $deptOuDn[$dept] = New-LabOu -Name $dept -ParentDn $usersDn
}

# ---------------------------------------------------------------------------
# Step 2: One security group per department
# ---------------------------------------------------------------------------

Write-Host 'Step 2: Groups'
foreach ($dept in $departments) {
    $groupName = "GRP-$dept"
    $existing = Get-ADGroup -Filter "Name -eq '$groupName'" -ErrorAction SilentlyContinue
    if (-not $existing) {
        if ($PSCmdlet.ShouldProcess($groupName, 'Create group')) {
            New-ADGroup -Name $groupName -GroupScope Global -GroupCategory Security `
                -Path $groupsDn -Description "All $dept staff (lab)"
            Write-Host "  Created group  $groupName"
            $script:created.Groups++
        }
    }
}

# ---------------------------------------------------------------------------
# Step 3: Accounts
# ---------------------------------------------------------------------------

Write-Host 'Step 3: Accounts'
foreach ($acct in $accountRows) {
    $sam = $acct.AccountName

    if (Get-LabUser $sam) {
        $skipped++
        continue
    }

    # Decide where the account goes and what details it gets
    $hr = $null
    if ($acct.EmployeeId -and $hrById.ContainsKey($acct.EmployeeId)) {
        $hr = $hrById[$acct.EmployeeId]
    }

    if ($hr) {
        $path = $deptOuDn[$hr.Department]
    }
    elseif ($sam -like 'svc-*') {
        $path = $serviceDn
    }
    else {
        $path = $unassignedDn
    }

    $newUser = @{
        Name              = $acct.DisplayName
        DisplayName       = $acct.DisplayName
        SamAccountName    = $sam
        UserPrincipalName = "$sam@$upnSuffix"
        Path              = $path
        AccountPassword   = (New-RandomPassword)
        Enabled           = ($acct.Enabled -eq 'True')
    }

    if ($acct.EmployeeId) { $newUser.EmployeeID = $acct.EmployeeId }

    if ($hr) {
        $newUser.GivenName    = $hr.FirstName
        $newUser.Surname      = $hr.LastName
        $newUser.EmailAddress = $hr.WorkEmail
        $newUser.Department   = $hr.Department
        $newUser.Title        = $hr.JobTitle
        $newUser.Description  = "$($hr.WorkerType) - $($hr.JobTitle)"
    }
    elseif ($sam -like 'svc-*') {
        $newUser.Description = 'Service account (lab)'
    }
    else {
        $newUser.Description = 'No HR record (lab)'
    }

    # Keep the export's last logon date so the sample scenarios still work.
    # See the note about last logon dates in the help at the top.
    if ($acct.LastLogonDate) {
        $newUser.OtherAttributes = @{ info = "SimulatedLastLogon=$($acct.LastLogonDate)" }
    }

    if ($PSCmdlet.ShouldProcess($sam, "Create account in $path")) {
        New-ADUser @newUser
        $script:created.Users++
    }
}
Write-Host "  Created $($script:created.Users) account(s), skipped $skipped that already existed"

# ---------------------------------------------------------------------------
# Step 4: Managers and group membership
# ---------------------------------------------------------------------------

Write-Host 'Step 4: Managers and groups'

# Employee ID -> logon name, so a ManagerId from HR can be turned into an account
$samById = @{}
foreach ($acct in $accountRows) {
    if ($acct.EmployeeId) { $samById[$acct.EmployeeId] = $acct.AccountName }
}

foreach ($acct in $accountRows) {
    if (-not $acct.EmployeeId -or -not $hrById.ContainsKey($acct.EmployeeId)) { continue }
    $hr   = $hrById[$acct.EmployeeId]
    $user = Get-ADUser -Filter "SamAccountName -eq '$($acct.AccountName)'" -Properties Manager -ErrorAction SilentlyContinue
    if (-not $user) { continue }   # Only happens with -WhatIf

    # Manager (skipped if it is already set correctly)
    if ($hr.ManagerId -and $samById.ContainsKey($hr.ManagerId)) {
        $manager = Get-LabUser $samById[$hr.ManagerId]
        $alreadySet = $manager -and ($user.Manager -eq $manager.DistinguishedName)
        if ($manager -and -not $alreadySet -and $PSCmdlet.ShouldProcess($acct.AccountName, "Set manager to $($manager.SamAccountName)")) {
            Set-ADUser -Identity $user -Manager $manager
            $script:created.Managers++
        }
    }

    # Department group
    $groupName = "GRP-$($hr.Department)"
    $isMember = Get-ADGroupMember -Identity $groupName |
        Where-Object { $_.SamAccountName -eq $acct.AccountName }
    if (-not $isMember -and $PSCmdlet.ShouldProcess($acct.AccountName, "Add to $groupName")) {
        Add-ADGroupMember -Identity $groupName -Members $user
        $script:created.Memberships++
    }
}

# Planted finding: a temp admin with no HR record in Domain Admins
if ($PrivilegedAccount) {
    $priv = Get-LabUser $PrivilegedAccount
    if ($priv) {
        $isAdmin = Get-ADGroupMember -Identity 'Domain Admins' |
            Where-Object { $_.SamAccountName -eq $PrivilegedAccount }
        if (-not $isAdmin -and $PSCmdlet.ShouldProcess($PrivilegedAccount, 'Add to Domain Admins (planted finding)')) {
            Add-ADGroupMember -Identity 'Domain Admins' -Members $priv
            Write-Host "  Added $PrivilegedAccount to Domain Admins (planted finding)"
        }
    }
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

Write-Host ''
Write-Host 'Done.'
Write-Host "  OUs created:          $($script:created.OUs)"
Write-Host "  Groups created:       $($script:created.Groups)"
Write-Host "  Accounts created:     $($script:created.Users)"
Write-Host "  Managers set:         $($script:created.Managers)"
Write-Host "  Group members added:  $($script:created.Memberships)"
Write-Host ''
Write-Host "Next: .\lab\scripts\Invoke-LabReview.ps1"
