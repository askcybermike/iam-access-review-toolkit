# Home IAM Lab

A Windows Server 2022 domain controller built from scratch in VirtualBox so the toolkit can run against a live Active Directory instead of only sample CSV files.

The lab loads the same fictional HR roster and directory export the toolkit already uses. Then it exports AD back out and runs all three review scripts against it. That is the full access review loop: pull the export, run the checks, review the findings.

All data is fictional. No real company, person or system is represented.

## At a glance

| Item | Value |
| --- | --- |
| Host | MacBook Pro (Intel), VirtualBox 7.2 |
| VM | DC01, Windows Server 2022 Standard Evaluation (Desktop Experience), 4 GB RAM, 2 CPUs, 50 GB disk |
| Domain | lab.askcybermike.local (NetBIOS name LAB) |
| Network | VirtualBox NAT, static IP 10.0.2.15, gateway 10.0.2.2 |
| DNS | DC01 itself (127.0.0.1) with the VirtualBox NAT DNS (10.0.2.3) as backup |

## Lab scripts

| Script | What it does |
| --- | --- |
| [New-LabDirectory.ps1](scripts/New-LabDirectory.ps1) | Builds OUs, department groups and 65 accounts from the sample data. Safe to run more than once. Supports `-WhatIf` |
| [Export-LabDirectory.ps1](scripts/Export-LabDirectory.ps1) | Exports the lab accounts to CSV in the same layout as the toolkit's directory export |
| [Invoke-LabReview.ps1](scripts/Invoke-LabReview.ps1) | Exports AD then runs all three review scripts against it in one step |

## Phase 1: build the domain controller

1. Create the VM in VirtualBox (settings above) and install Windows Server 2022 Standard Evaluation (Desktop Experience) from the Microsoft evaluation ISO.
2. Install VirtualBox Guest Additions (Devices > Insert Guest Additions CD image) and set Devices > Shared Clipboard to Bidirectional so commands can be pasted into the VM.
3. Set the time zone, a static IP and the computer name in PowerShell:

```powershell
Set-TimeZone -Id "Eastern Standard Time"
$nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
Remove-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Confirm:$false
Remove-NetRoute -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Confirm:$false -ErrorAction SilentlyContinue
Set-NetIPInterface -InterfaceIndex $nic.ifIndex -Dhcp Disabled
New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress 10.0.2.15 -PrefixLength 24 -DefaultGateway 10.0.2.2
Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses 127.0.0.1,10.0.2.3
Rename-Computer -NewName DC01 -Restart -Force
```

4. Install the AD DS role and promote DC01 to a new forest with DNS. It prompts for a Directory Services Restore Mode (DSRM) password, which is typed in and never stored:

```powershell
Install-WindowsFeature AD-Domain-Services -IncludeManagementTools
Install-ADDSForest -DomainName "lab.askcybermike.local" -DomainNetbiosName "LAB" -InstallDns -Force
```

5. After the restart, sign in as LAB\Administrator and confirm the domain is healthy:

```powershell
Get-ADDomain | Format-List DNSRoot,NetBIOSName,DomainMode
Get-ADDomainController | Format-List HostName,IPv4Address,IsGlobalCatalog
Get-Service NTDS,DNS,Netlogon,Kdc | Format-Table Name,Status -AutoSize
Resolve-DnsName lab.askcybermike.local -Type A
```

Expected: DC01.lab.askcybermike.local at 10.0.2.15, Global Catalog True and all four services Running.

![DC01 health check in PowerShell](images/health-check.png)

Server Manager now lists the AD DS and DNS roles:

![Server Manager showing the AD DS and DNS roles](images/server-manager-roles.png)

6. Shut down and take a VirtualBox snapshot so the clean domain can be restored in seconds.

## Phase 2: load the sample data into AD

On DC01, download the toolkit and load the data:

```powershell
cd $env:USERPROFILE\Desktop
Invoke-WebRequest https://github.com/askcybermike/iam-access-review-toolkit/archive/refs/heads/main.zip -OutFile toolkit.zip
Expand-Archive toolkit.zip -DestinationPath . -Force
cd .\iam-access-review-toolkit-main
Set-ExecutionPolicy -Scope Process Bypass -Force

.\lab\scripts\New-LabDirectory.ps1 -WhatIf   # preview
.\lab\scripts\New-LabDirectory.ps1           # build
```

What it builds:

```
Corp
  Users
    Finance, HR, IT, Marketing, Operations, Sales   People who match HR
    Unassigned                                       tempadmin2 and test-user01 (no HR record)
  Service Accounts                                   svc-backup, svc-reporting, svc-scanner
  Groups                                             GRP-Finance, GRP-HR, GRP-IT and so on
```

![Active Directory Users and Computers showing the Corp OU and department groups](images/ad-groups.png)

The Finance OU after the build. Linda Holloway shows the disabled-account icon because she left the company:

![Active Directory Users and Computers showing the Finance OU with 13 fictional staff](images/finance-users.png)

Each account gets its Employee ID, title, department, email and manager from HR. Accounts that are disabled in the sample export are created disabled. Every account gets a long random password that is never shown or saved.

### Planted findings

The sample data is messy on purpose so the review scripts have something to find in AD:

| Account | Problem |
| --- | --- |
| rashford, pradford, rellison and others | Left the company but the account is still enabled |
| tempadmin2 | No HR record and a member of Domain Admins |
| test-user01 | Leftover test account with no owner |
| svc-backup, svc-reporting, svc-scanner | Service accounts that must have an owner in the register |
| ecorwin, anorwood, munderwood | Never logged in |

### A note on last logon dates

AD sets LastLogonDate itself when someone signs in, so it cannot be backdated. To keep the sample scenarios working, New-LabDirectory.ps1 saves each account's sample last logon date in its Notes field as `SimulatedLastLogon=yyyy-MM-dd`. Export-LabDirectory.ps1 uses that date by default. Use `-LastLogonSource Real` to export AD's real LastLogonDate instead.

## Phase 3: run the review against AD

```powershell
.\lab\scripts\Invoke-LabReview.ps1
```

This exports the lab accounts from AD, swaps that export in for the sample directory file and runs all three review scripts. Reports go to `lab/output/reports`, which is ignored by git.

With the simulated last logon dates the results match the committed sample reports exactly:

| Script | Critical | High | Medium | Low | Info |
| --- | --- | --- | --- | --- | --- |
| Terminated user access | 2 | 6 | 3 | 2 | 15 |
| Orphaned accounts | - | 4 | 2 | 2 | 3 |
| Dormant accounts | - | 2 | 2 | 2 | 1 |

Matching totals prove the scripts read live AD data the same way they read the sample files.

To see what a brand-new directory really looks like, use AD's real logon dates and today's date:

```powershell
.\lab\scripts\Invoke-LabReview.ps1 -LastLogonSource Real -AsOfDate (Get-Date).Date
```

Most accounts then show as Never Used, which is accurate for a lab where nobody has signed in.

## Reset the lab

The fastest reset is to restore the VirtualBox snapshot taken in phase 1. To remove only the lab objects and keep the domain:

```powershell
Remove-ADGroupMember -Identity 'Domain Admins' -Members tempadmin2 -Confirm:$false
Remove-ADOrganizationalUnit -Identity "OU=Corp,$((Get-ADDomain).DistinguishedName)" -Recursive -Confirm:$false
```

## Notes

- Lab use only. New-LabDirectory.ps1 creates objects in AD and should never be run against a production domain.
- No passwords, keys or tokens are stored in this repo. The DSRM and Administrator passwords were typed in during setup.
- 8 GB of host RAM is enough for one domain controller. A second VM (for example a Windows client joined to the domain) will be tight on 8 GB.
