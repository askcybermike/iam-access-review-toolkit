<#
.SYNOPSIS
    Exports the lab Active Directory accounts to a CSV in the same layout as
    the toolkit's directory export.

.DESCRIPTION
    This is the "pull the export" step of an access review, done against a
    live domain instead of a sample file.

    It reads every user account under the lab OU (Corp by default) and writes:

      AccountName,EmployeeId,DisplayName,Enabled,LastLogonDate

    That matches sample-data/app-exports/directory-accounts.csv, so the
    review scripts and app-sources.csv work with no changes.

    Last logon source:

      Simulated (default)  Uses the date New-LabDirectory.ps1 saved in each
                           account's Notes field. This keeps the sample
                           scenarios (dormant accounts, use after
                           termination) because AD will not let you backdate
                           a real logon.
      Real                 Uses AD's own LastLogonDate. In a new lab almost
                           every account shows as never logged in, which is
                           accurate but makes most findings "Never Used".

    Read-only: the script only reads AD and writes a CSV.

.PARAMETER OutputFile
    Path of the CSV to write. The folder is created if it does not exist.

.PARAMETER RootOuName
    Name of the top-level lab OU to export. Default is Corp.

.PARAMETER LastLogonSource
    Simulated or Real. See the description. Default is Simulated.

.EXAMPLE
    .\lab\scripts\Export-LabDirectory.ps1 -OutputFile .\lab\output\directory-accounts.csv

.EXAMPLE
    .\lab\scripts\Export-LabDirectory.ps1 -OutputFile .\lab\output\directory-accounts.csv -LastLogonSource Real

.NOTES
    Requires the ActiveDirectory module. Written for Windows PowerShell 5.1.
#>

[CmdletBinding()]
param(
    [string]$OutputFile = (Join-Path $PSScriptRoot '../output/directory-accounts.csv'),
    [string]$RootOuName = 'Corp',
    [ValidateSet('Simulated', 'Real')]
    [string]$LastLogonSource = 'Simulated'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ActiveDirectory

$domainDn = (Get-ADDomain).DistinguishedName
$rootDn   = "OU=$RootOuName,$domainDn"

$users = Get-ADUser -Filter * -SearchBase $rootDn `
    -Properties EmployeeID, DisplayName, Enabled, LastLogonDate, info

$rows = foreach ($user in $users) {

    # Pick the last logon date based on the chosen source
    $lastLogon = ''
    if ($LastLogonSource -eq 'Real') {
        if ($user.LastLogonDate) {
            $lastLogon = $user.LastLogonDate.ToString('yyyy-MM-dd')
        }
    }
    elseif ($user.info -match 'SimulatedLastLogon=(\d{4}-\d{2}-\d{2})') {
        $lastLogon = $Matches[1]
    }

    [pscustomobject]@{
        AccountName   = $user.SamAccountName
        EmployeeId    = $user.EmployeeID
        DisplayName   = $user.DisplayName
        Enabled       = $user.Enabled.ToString()    # True or False, same as the sample
        LastLogonDate = $lastLogon
    }
}

# Same order as the sample file: people by Employee ID, then accounts with no ID
$rows = $rows | Sort-Object @{ Expression = { -not $_.EmployeeId } }, EmployeeId, AccountName

$outFolder = Split-Path $OutputFile -Parent
if ($outFolder -and -not (Test-Path $outFolder)) {
    New-Item -ItemType Directory -Path $outFolder | Out-Null
}

$rows | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8

Write-Host ''
Write-Host 'Lab Directory Export'
Write-Host "Searched: $rootDn"
Write-Host "Accounts exported: $(@($rows).Count)  |  Last logon source: $LastLogonSource"
Write-Host "Saved to: $OutputFile"
