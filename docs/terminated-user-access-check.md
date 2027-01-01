# How the Terminated User Access Check Works

This page walks through [Get-TerminatedUserAccess.ps1](../scripts/Get-TerminatedUserAccess.ps1) in plain language.

## The problem

When someone leaves, HR marks them terminated. Each application still has to remove or disable their account. If one is missed, a former worker (or anyone who has their password) can still get in. Auditors test for this in almost every access review.

Doing it by hand means lining up an HR export against every application export in Excel. With a handful of apps and a few thousand users it takes hours and it is easy to miss someone whose email is typed slightly differently.

## The four steps

### Step 1 - Load HR and build lookup tables

The script reads the HR roster and builds two **hashtables**: one keyed by Employee ID and one keyed by work email.

> **Plain language:** A hashtable is like a phone book. Instead of scrolling every row to find someone (what VLOOKUP does), you jump straight to their entry by key. That keeps it fast even with tens of thousands of rows.

It also warns about duplicate Employee IDs because a duplicate means HR data has a quality problem that someone should know about.

### Step 2 - Read each application export

The source config file ([app-sources.csv](../sample-data/app-sources.csv)) tells the script how to read each export: which column to match on, what counts as active and how dates are written.

> **Plain language:** Every system exports users differently. This keeps the script the same and puts the differences in a simple config file. Adding a new app means adding a row, not editing code.

For each account the script:

1. **Normalizes the key** - trims spaces and lowercases it. `" Rebecca.Ellison@Example.com "` matches `rebecca.ellison@example.com`. This is one of the most common reasons manual reviews miss people.
2. **Looks up the HR record** by Employee ID or email.
3. **Reads the status** and compares it to the active values list. `Locked` counts as active in the sample config because a locked account still exists and can be unlocked.
4. **Reads the last login date** using the exact format for that app. A blank date is treated as "none recorded" instead of an error.

### Step 3 - Decide the finding

The checks run from most serious to least serious so each account gets one finding:

| Order | Check | Finding |
| --- | --- | --- |
| 1a | No HR record, account is active and it is in the account owner register | Registered Account (Info) |
| 1b | No HR record, account is active and it is not in the register | No HR Match (Medium) |
| 2 | Last login is after the termination date | Used After Termination (Critical) |
| 3 | Active and days since termination is more than the grace period | Active After Termination (High) |
| 4 | Active but inside the grace period | Active - Within Grace Period (Low) |
| 5 | Not active but still in the app | Disabled Not Removed (Info) |

Workers who are still active in HR are skipped. They are not in scope for this check.

> **Plain language - grace period:** Most offboarding policies allow a short window (often 24 hours) to remove access. Without a grace period, someone terminated yesterday afternoon would show up as a High finding even though the team is not late yet. `-GracePeriodDays` lets the report match the actual policy.

> **Plain language - why Critical beats High:** An account left active is a control gap. An account that was actually *used* after termination is a possible incident. It goes to security, not just the access team. That is why a disabled account can still be Critical if the last login happened after the termination date.

### Step 4 - Write the report

Findings are sorted by severity then application then name and saved as a CSV with the as-of date in the file name. A short summary prints to the console.

Each row includes a **recommended action** so the report can go straight to the person who has to act on it.

## Report columns

| Column | Description |
| --- | --- |
| Severity | Critical, High, Medium, Low or Info |
| FindingType | One of the five finding types above |
| Application | App the account belongs to |
| AccountId | Account name or email in that app |
| EmployeeId / Name / Department / WorkerType | From HR (blank for No HR Match and Registered Account) |
| TerminationDate | From HR |
| DaysSinceTermination | As-of date minus termination date |
| AccountStatus | Status as it appears in the app export |
| Role | Role or access level if the app provides one |
| LastLogin | Last login from the app (or "None recorded") |
| LoginAfterTermination | Yes or No |
| RecommendedAction | Suggested next step |

## Error handling

- Missing HR file or source config: the script stops with a clear message.
- Missing app export: that app is skipped with a warning and the rest still run.
- Missing column: the script stops and lists the columns it did find.
- Unreadable date: a warning is shown and the date is treated as blank.

## PowerShell concepts used

| Concept | Where | Why |
| --- | --- | --- |
| Comment-based help | Top of the script | `Get-Help` works like a built-in cmdlet |
| `[CmdletBinding()]` and `param()` | Parameters | Named parameters with defaults plus `-Verbose` support |
| `Import-Csv` / `Export-Csv` | Steps 1 and 4 | Read exports and write the report |
| Hashtables | Step 1 | Fast lookups by Employee ID or email |
| `[datetime]::ParseExact` | Step 2 | Reads each app's date format exactly |
| `[pscustomobject]` | Step 3 | Builds each report row with named columns |
| `Set-StrictMode` / `$ErrorActionPreference = 'Stop'` | Top | Catches typos and stops on errors instead of continuing quietly |
