# Sample Data

Everything in [sample-data](../sample-data/) is fictional. Names were randomly combined and every email uses the reserved `example.com` domain. The application names are generic.

The data is set as of **2026-11-30**. Run the script with `-AsOfDate 2026-11-30` to reproduce the sample report.

## Files

| File | Rows | Matches HR on | Notes |
| --- | --- | --- | --- |
| hr-roster.csv | 60 | - | 51 active, 8 terminated, 1 on leave of absence |
| app-exports/directory-accounts.csv | 62 | Employee ID | Directory style export. `Enabled` is True or False. Dates are `yyyy-MM-dd` |
| app-exports/finance-app-users.csv | 17 | Email | Status is Active, Locked or Disabled. Dates are `MM/dd/yyyy` |
| app-exports/ticketing-app-users.csv | 20 | Email | `IsActive` is Y or N. Dates include a time: `yyyy-MM-dd HH:mm` |
| app-sources.csv | 3 | - | Tells the script how to read each export |

The three exports intentionally use different column names, status values and date formats because real exports never line up neatly.

## HR roster columns

| Column | Example | Notes |
| --- | --- | --- |
| EmployeeId | E10008 | Unique worker ID |
| FirstName / LastName | Ryan / Ashford | |
| WorkEmail | ryan.ashford@example.com | |
| Department / JobTitle | Finance / Accountant | |
| WorkerType | Employee or Contractor | |
| EmploymentStatus | Active, Terminated or Leave of Absence | |
| HireDate / TerminationDate | 2026-10-15 | `yyyy-MM-dd`. Termination date is blank for active workers |
| ManagerId | E10003 | |

## Scenarios built into the data

Each terminated worker was set up to test a specific case.

| Worker | Terminated | Scenario | Expected result |
| --- | --- | --- | --- |
| Ryan Ashford (E10008) | 2026-10-15 | Finance App still active with an Approver role and a login on 2026-11-03. Directory still enabled | Critical in Finance App. High in Directory |
| George Kessler (E10042) | 2026-08-31 | Ticketing App is now disabled but shows activity on 2026-09-12 | Critical: disabled now but used after termination |
| Emily Corwin (E10034) | 2026-11-20 | Directory still enabled with no login recorded | High with LastLogin "None recorded" |
| Rebecca Ellison (E10046) | 2026-11-25 | Finance App email has extra spaces and capital letters | Still matched. High in Finance App and Directory |
| Linda Holloway (E10053) | 2026-10-31 | Finance App status is Locked | High: locked still counts as active |
| Emily Radford (E10028) | 2026-11-10 | Contractor. Directory disabled but Ticketing App still active | High in Ticketing App. Info in Directory |
| Patricia Radford (E10013) | 2026-11-29 | Terminated one day before the as-of date | Low: inside the 1 day grace period |
| Anthony Garrison (E10019) | 2026-09-30 | Contractor. Disabled everywhere | Info only |

Accounts with no HR match:

| Account | App | Scenario |
| --- | --- | --- |
| svc-backup | Directory | Service account with no Employee ID |
| tempadmin2 | Directory | Employee ID E19999 does not exist in HR |
| ap.vendor@partner-firm.example | Finance App | Shared vendor login |
| olivia.marsh@example.com | Ticketing App | Company email with no HR record |

Jessica Fairbanks (E10021) is on leave of absence with active access. She is **not** flagged because leave of absence is out of scope for this script.

## Expected totals

With `-AsOfDate 2026-11-30` and the default 1 day grace period: 2 Critical, 6 High, 4 Medium, 2 Low and 9 Info (23 findings).
