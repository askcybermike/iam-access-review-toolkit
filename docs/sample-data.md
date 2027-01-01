# Sample Data

Everything in [sample-data](../sample-data/) is fictional. Names were randomly combined and every email uses the reserved `example.com` domain. The application names are generic.

The data is set as of **2026-11-30**. Run any of the scripts with `-AsOfDate 2026-11-30` to reproduce the sample reports.

## Files

| File | Rows | Matches HR on | Notes |
| --- | --- | --- | --- |
| hr-roster.csv | 60 | - | 51 active, 8 terminated, 1 on leave of absence |
| app-exports/directory-accounts.csv | 65 | Employee ID | Directory style export. `Enabled` is True or False. Dates are `yyyy-MM-dd` |
| app-exports/finance-app-users.csv | 18 | Email | Status is Active, Locked or Disabled. Dates are `MM/dd/yyyy` |
| app-exports/ticketing-app-users.csv | 22 | Email | `IsActive` is Y or N. Dates include a time: `yyyy-MM-dd HH:mm` |
| app-sources.csv | 3 | - | Tells the scripts how to read each export |
| account-owners.csv | 7 | - | Account owner register used by the orphaned account check |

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

## Scenarios for the terminated user check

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

Accounts with no HR match. The six on the account owner register show as Registered Account (Info). The other three show as No HR Match (Medium). The orphaned account check looks at all of them in more detail:

| Account | App | Scenario |
| --- | --- | --- |
| svc-backup | Directory | Service account with no Employee ID |
| svc-scanner | Directory | Service account with no Employee ID |
| svc-reporting | Directory | Service account with no Employee ID |
| tempadmin2 | Directory | Employee ID E19999 does not exist in HR |
| ap.vendor@partner-firm.example | Finance App | Shared vendor login |
| jess.holloway@example.com | Finance App | Email does not match HR |
| olivia.marsh@example.com | Ticketing App | Company email with no HR record |
| helpdesk.shared@example.com | Ticketing App | Shared login |
| marketing.requests@example.com | Ticketing App | Shared intake login |

test-user01 in Directory also has no HR match but it is disabled so this script does not flag it.

Jessica Fairbanks (E10021) is on leave of absence with active access. She is **not** flagged because leave of absence is out of scope for this script.

### Expected totals

With `-AsOfDate 2026-11-30` and the default 1 day grace period: 2 Critical, 6 High, 3 Medium, 2 Low and 15 Info (28 findings). The 3 Medium are tempadmin2, jess.holloway@example.com and olivia.marsh@example.com. Without the register file all 9 unmatched accounts are Medium.

## Scenarios for the orphaned account check

Each account with no HR match was set up to test a specific case.

| Account | App | Scenario | Expected result |
| --- | --- | --- | --- |
| svc-reporting | Directory | Registered. Owner Ryan Ashford (E10008) was terminated 2026-10-15 | High: Owner Left |
| helpdesk.shared@example.com | Ticketing App | Registered. Owner E10099 does not exist in HR | High: Owner Not Found |
| jess.holloway@example.com | Finance App | Not registered. Used 2026-11-24. Display name matches Jessica Holloway (E10002) | High: Unowned - In Use with a possible owner |
| olivia.marsh@example.com | Ticketing App | Not registered. Used 2026-11-21. No name match in HR | High: Unowned - In Use |
| svc-backup | Directory | Registered. Owner is active but the review was due 2026-09-30 | Medium: Owner Review Overdue |
| tempadmin2 | Directory | Not registered. Last login 2026-06-02 (181 days) | Medium: Unowned - Unused |
| marketing.requests@example.com | Ticketing App | Registered. Owner Jessica Fairbanks (E10021) is on leave of absence | Low: Owner On Leave |
| test-user01 | Directory | Not registered. Disabled with no login recorded | Low: Unowned - Disabled |
| svc-scanner | Directory | Registered. Owner active and review due 2027-03-31 | Info: Owner Confirmed |
| ap.vendor@partner-firm.example | Finance App | Registered. Owner active and review due 2027-01-31 | Info: Owner Confirmed |
| svc-oldftp | Directory | On the register but not in the Directory export | Info: Registered Not In Export |

### Expected totals

With `-AsOfDate 2026-11-30` and the default 90 unused days: 4 High, 2 Medium, 2 Low and 3 Info (11 findings). One possible owner is found by name.

## Scenarios for the dormant account check

These accounts belong to current workers (active or on leave), so the other two scripts do not report them.

| Account | App | Scenario | Expected result |
| --- | --- | --- | --- |
| cynthia.kessler@example.com | Finance App | Admin role. Last login 2026-07-15 (138 days) | High: Dormant - Privileged |
| thomas.sheffield@example.com | Ticketing App | Supervisor role. Last login 2026-06-01 (182 days) | High: Dormant - Privileged |
| michael.kessler@example.com | Finance App | Preparer role. Last login 2026-08-10 (112 days) | Medium: Dormant |
| munderwood | Directory | Hired 2016. No login recorded | Medium: Never Used |
| anorwood | Directory | Hired 2026-11-16. No login recorded | Low: New Hire - Not Used Yet |
| jfairbanks | Directory | On leave of absence. Last login 2026-07-01 (152 days) | Low: On Leave - Dormant |
| joshua.zeller@example.com | Ticketing App | Last login 2026-09-20 (71 days) | Info: Nearing Dormant |

### Expected totals

With `-AsOfDate 2026-11-30` and the defaults (90 dormant days, 60 warning days, 30 new hire days): 2 High, 2 Medium, 2 Low and 1 Info (7 findings).
