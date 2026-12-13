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
| Get-OrphanedAccounts.ps1 | Deeper review of accounts with no HR owner | Planned |
| Get-DormantAccounts.ps1 | Active accounts with no login in a set number of days | Planned |
| Get-ReviewCampaignStatus.ps1 | Completion summary for an access certification campaign | Planned |

See [docs/roadmap.md](docs/roadmap.md) for the full list.

## Terminated user access cross-check

The first script answers one audit question: **Did everyone who left the company actually lose their access?**

It reads an HR roster plus one export per application then flags each account:

| Finding | Severity | Meaning |
| --- | --- | --- |
| Used After Termination | Critical | Account was used after the person's termination date |
| Active After Termination | High | Account is still active past the allowed grace period |
| No HR Match | Medium | Active account that does not match anyone in HR (service account, vendor or orphan) |
| Active - Within Grace Period | Low | Still active but inside the grace period, so not late yet |
| Disabled Not Removed | Info | Disabled but still sitting in the application |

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
HR records: 60  |  Terminated: 8
  Directory: 62 accounts reviewed
  Finance App: 17 accounts reviewed
  Ticketing App: 20 accounts reviewed

Findings by severity:
  Critical  2
  High      6
  Medium    4
  Low       2
  Info      9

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
.\scripts\Get-TerminatedUserAccess.ps1 -HrFile .\hr.csv -SourceConfig .\sources.csv -ExportFolder .\exports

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

## Repo layout

```
iam-access-review-toolkit/
  scripts/        PowerShell scripts
  sample-data/    Fictional HR roster, app exports and source config
  sample-output/  Example report produced from the sample data
  docs/           How each script works, sample data notes and roadmap
```

## Documentation

- [How the terminated user check works](docs/terminated-user-access-check.md) - step by step walkthrough of the logic
- [Sample data](docs/sample-data.md) - what each file contains and the scenarios built into it
- [Roadmap](docs/roadmap.md) - planned scripts

## Design choices

- **Read-only.** Scripts only read exports and write reports. They never change accounts.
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

## License

[MIT](LICENSE)
