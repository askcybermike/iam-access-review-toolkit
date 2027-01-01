# IAM Access Review Toolkit

PowerShell scripts for Identity and Access Management (IAM) and IT compliance work. Each script automates a check that is usually done by hand in spreadsheets during User Access Reviews (UARs) and audit prep.

All data in this repo is fictional. No real company, person or system is represented.

## Why this exists

In access reviews the same manual steps come up every cycle: pull an HR export, pull an export from each application, then line them up in Excel to find people who left but still have access. It is slow and easy to miss a row.

These scripts turn those repeatable steps into something that runs the same way every time and leaves a report an auditor can follow. The decisions (revoke, keep, escalate) stay with people. The scripts just do the matching and flag what needs a decision.

## Scripts

| Script | What it does | Status |
| --- | --- | --- |
| [Get-TerminatedUserAccess.ps1](scripts/Get-TerminatedUserAccess.ps1) | Cross-checks HR terminations against application accounts and flags anyone who left but still has access | Done |
| [Get-OrphanedAccounts.ps1](scripts/Get-OrphanedAccounts.ps1) | Finds accounts with no accountable owner, checks them against an owner register and suggests possible owners | Done |
| [Get-DormantAccounts.ps1](scripts/Get-DormantAccounts.ps1) | Finds current workers' accounts with no login in 90+ days, with privileged roles flagged High | Done |
| Get-ReviewCampaignStatus.ps1 | Completion summary for an access certification campaign | Planned |

See [docs/roadmap.md](docs/roadmap.md) for the full list.

## Home lab: running against live Active Directory

The [lab](lab/) folder runs the toolkit against a real domain instead of only sample files. I built a Windows Server 2022 domain controller (DC01, domain lab.askcybermike.local) in VirtualBox, loaded the fictional sample data into AD with PowerShell, then exported AD back out and ran all three checks against it.

```powershell
.\lab\scripts\New-LabDirectory.ps1     # OUs, department groups and 65 accounts with planted problems
.\lab\scripts\Invoke-LabReview.ps1     # export AD and run all three checks
```

The reports from live AD match the committed sample reports exactly. See the [lab guide](lab/README.md) for the full build, from a blank VM to a working domain controller.

## Terminated user access cross-check

The first script answers one audit question: **Did everyone who left the company actually lose their access?**

It reads an HR roster plus one export per application then flags each account:

| Finding | Severity | Meaning |
| --- | --- | --- |
| Used After Termination | Critical | Account was used after the person's termination date |
| Active After Termination | High | Account is still active past the allowed grace period |
| No HR Match | Medium | Active account that does not match anyone in HR and is not in the account owner register |
| Active - Within Grace Period | Low | Still active but inside the grace period, so not late yet |
| Disabled Not Removed | Info | Disabled but still sitting in the application |
| Registered Account | Info | No HR match but listed in the account owner register (an approved service, shared or vendor account) |

If [sample-data/account-owners.csv](sample-data/account-owners.csv) is missing, the script still runs and every unmatched active account is flagged No HR Match.

### Quick start

Requires Windows PowerShell 5.1 or PowerShell 7. No modules to install.

```powershell
git clone https://github.com/askcybermike/iam-access-review-toolkit.git
cd iam-access-review-toolkit
.\scripts\Get-TerminatedUserAccess.ps1 -AsOfDate 2026-11-30
```

Console output:

```
Terminated User Access Cross-Check
As of 2026-11-30  |  Grace period: 1 day(s)
HR records: 60  |  Terminated: 8  |  Register entries: 7
  Directory: 65 accounts reviewed
  Finance App: 18 accounts reviewed
  Ticketing App: 22 accounts reviewed

Findings by severity:
  Critical  2
  High      6
  Medium    3
  Low       2
  Info      15

Report saved to: ...\sample-output\terminated-user-access-report-2026-11-30.csv
```

A copy of the full report is in [sample-output](sample-output/).

### Common options

```powershell
# Match a 3 day offboarding policy instead of the 1 day default
.\scripts\Get-TerminatedUserAccess.ps1 -AsOfDate 2026-11-30 -GracePeriodDays 3

# Show only Critical findings on screen
.\scripts\Get-TerminatedUserAccess.ps1 -AsOfDate 2026-11-30 -PassThru |
    Where-Object Severity -eq 'Critical' | Format-Table Name, Application, LastLogin

# Point at your own files
.\scripts\Get-TerminatedUserAccess.ps1 -HrFile .\hr.csv -SourceConfig .\sources.csv -ExportFolder .\exports -RegisterFile .\account-owners.csv

# Full help
Get-Help .\scripts\Get-TerminatedUserAccess.ps1 -Full
```

### Adding an application

Every application exports users differently. One matches on Employee ID while another only has email. One says `Active` while another says `Y`. Dates come in different formats.

Instead of changing the script for each app, add one row to [sample-data/app-sources.csv](sample-data/app-sources.csv) that describes the export:

| Column | Example | Purpose |
| --- | --- | --- |
| AppName | Finance App | Name shown in the report |
| FileName | finance-app-users.csv | Export file in the export folder |
| MatchOn | Email | `EmployeeId` or `Email` |
| MatchColumn | UserEmail | Column in the export that holds that value |
| AccountIdColumn | UserEmail | Column that identifies the account |
| StatusColumn | Status | Column that holds the account status |
| ActiveValues | Active;Locked | Values that mean the account still exists and can be used (separate with `;`) |
| LastLoginColumn | LastLogin | Last login column |
| DateFormat | MM/dd/yyyy | Format of that date |
| RoleColumn | Role | Optional role or access level column |
| NameColumn | FullName | Optional display name column. The orphaned account check uses it to suggest possible owners |

## Orphaned account check

The second script answers the follow-up question: **Who owns the accounts that do not belong to a person?**

The first script only confirms these accounts are on the register. This one checks each of them against an account owner register ([sample-data/account-owners.csv](sample-data/account-owners.csv)) that lists the approved owner and next review date for each account.

| Finding | Severity | Meaning |
| --- | --- | --- |
| Unowned - In Use | High | Not in the register and someone logged in recently |
| Owner Left | High | In the register but the owner is terminated |
| Owner Not Found | High | In the register but the owner is blank or not in HR |
| Unowned - Unused | Medium | Not in the register and no login in 90 days (or never) |
| Owner Review Overdue | Medium | Owner is active but the review date has passed |
| Owner On Leave | Low | Owner is on leave so a backup is needed |
| Unowned - Disabled | Low | Disabled but still sitting in the app |
| Owner Confirmed | Info | Registered with an active owner and a current review. Kept as evidence |
| Registered Not In Export | Info | On the register but no longer in the app. Register needs cleanup |

For unowned accounts it also compares the account's display name to HR and suggests a possible owner. That is a lead for a reviewer to confirm, not a match.

```powershell
.\scripts\Get-OrphanedAccounts.ps1 -AsOfDate 2026-11-30
```

Console output:

```
Orphaned Account Review
As of 2026-11-30  |  Unused after: 90 day(s)
HR records: 60  |  Register entries: 7
  Directory: 65 accounts reviewed
  Finance App: 18 accounts reviewed
  Ticketing App: 22 accounts reviewed

Findings by severity:
  High    4
  Medium  2
  Low     2
  Info    3
Possible owners found by name: 1

Report saved to: ...\sample-output\orphaned-accounts-report-2026-11-30.csv
```

```powershell
# Treat 60 days without a login as unused instead of 90
.\scripts\Get-OrphanedAccounts.ps1 -AsOfDate 2026-11-30 -UnusedDays 60

# Show only accounts with a possible owner from HR
.\scripts\Get-OrphanedAccounts.ps1 -AsOfDate 2026-11-30 -PassThru |
    Where-Object PossibleOwner | Format-Table Application, AccountId, PossibleOwner

# Point at your own register
.\scripts\Get-OrphanedAccounts.ps1 -RegisterFile .\account-owners.csv
```

See [how the orphaned account check works](docs/orphaned-accounts-check.md) for the full logic.

## Dormant account check

The third script answers: **Which current workers have access they are not using?**

It only looks at active accounts of workers who are still employed or on leave. Terminated workers and accounts with no HR match are left to the first two scripts, so no account is checked twice.

| Finding | Severity | Meaning |
| --- | --- | --- |
| Dormant - Privileged | High | Admin, approver or supervisor role with no login in 90 days (or never) |
| Dormant | Medium | No login in 90 days or more |
| Never Used | Medium | No login recorded and not a recent hire |
| New Hire - Not Used Yet | Low | No login yet but hired in the last 30 days |
| On Leave - Dormant | Low | Worker is on leave and the account is dormant or never used |
| Nearing Dormant | Info | No login in 60 days or more. Early heads-up |

```powershell
.\scripts\Get-DormantAccounts.ps1 -AsOfDate 2026-11-30
```

Console output:

```
Dormant Account Review
As of 2026-11-30  |  Dormant after: 90 days  |  Warning after: 60 days
HR records: 60  |  Active accounts of current workers: 76
  Directory: 65 accounts reviewed
  Finance App: 18 accounts reviewed
  Ticketing App: 22 accounts reviewed

Findings by severity:
  High    2
  Medium  2
  Low     2
  Info    1

Report saved to: ...\sample-output\dormant-accounts-report-2026-11-30.csv
```

```powershell
# Use a stricter 60 day policy
.\scripts\Get-DormantAccounts.ps1 -AsOfDate 2026-11-30 -DormantDays 60 -WarningDays 45

# Choose which roles count as privileged
.\scripts\Get-DormantAccounts.ps1 -AsOfDate 2026-11-30 -PrivilegedRoles Admin, Owner
```

See [how the dormant account check works](docs/dormant-accounts-check.md) for the full logic.

## Repo layout

```
iam-access-review-toolkit/
  scripts/        PowerShell scripts
  sample-data/    Fictional HR roster, app exports, source config and account owner register
  sample-output/  Example reports produced from the sample data
  docs/           How each script works, sample data notes and roadmap
  lab/            Home lab guide plus scripts that load the sample data into AD and run the checks against it
```

## Documentation

- [How the terminated user check works](docs/terminated-user-access-check.md) - step by step walkthrough of the logic
- [How the orphaned account check works](docs/orphaned-accounts-check.md) - register checks, severity rules and possible owner leads
- [How the dormant account check works](docs/dormant-accounts-check.md) - scope, privileged roles and the new hire and leave rules
- [Sample data](docs/sample-data.md) - what each file contains and the scenarios built into it
- [Roadmap](docs/roadmap.md) - planned scripts

## Design choices

- **Read-only.** The review scripts only read exports and write reports. They never change accounts. The one exception is the lab builder (lab/scripts/New-LabDirectory.ps1), which creates objects in a lab domain and is never meant for production.
- **Plain CSV in and out.** Works with whatever export a system can produce and opens in Excel for reviewers.
- **No extra modules.** Runs on a standard Windows build with no installs or admin rights.
- **Fail loud.** A missing file or column stops the run with a clear message instead of producing a report with silent gaps.
- **Evidence friendly.** Report file names include the as-of date so each run can be kept as audit evidence.

## Limitations

- Matching is exact on Employee ID or email after trimming spaces and ignoring case. It does not match on names.
- Rehires and people with more than one HR record are not handled yet.
- Only workers with an HR status of `Terminated` are checked. Leave of absence and transfers are out of scope for this script.
- Last login is only as good as what the application records.

## About

Built by Michael Roberson ([Ask Cyber Mike](https://github.com/askcybermike)), IAM engineer with 10+ years in enterprise IT including user access reviews, certification campaigns, joiner/mover/leaver processes and audit readiness.

Built with AI-assisted development. Logic, scenarios and audit rules come from my hands-on UAR and IAM experience. I reviewed and tested every script and can walk through any line.

## License

[MIT](LICENSE)
