# How the Dormant Account Check Works

This page walks through [Get-DormantAccounts.ps1](../scripts/Get-DormantAccounts.ps1) in plain language.

## The problem

People change jobs, stop using a tool or only needed access for one project. The access stays. An account nobody uses is still an account someone could break into. If it has an admin role the damage can be bigger. Auditors call this out under least privilege: people should only keep the access they actually use.

> **Plain language - dormant account:** An active account that has not been logged into for a long time, usually 90 days. It still works. Nobody is using it.

## Where this script fits

The three scripts split every application account into one of three groups so nothing is checked twice:

| Account belongs to | Checked by |
| --- | --- |
| A worker HR marks as terminated | [Get-TerminatedUserAccess.ps1](terminated-user-access-check.md) |
| Nobody in HR (service, shared, vendor or unknown accounts) | [Get-OrphanedAccounts.ps1](orphaned-accounts-check.md) |
| A current worker (active or on leave) | This script |

## The four steps

### Step 1 - Load HR and build lookup tables

Same as the other scripts: hashtables by Employee ID and by work email. It also cleans the list of privileged role names so "Admin", "admin" and " ADMIN " all match.

### Step 2 - Check each application export

For each account the script skips anything out of scope first:

1. **Disabled accounts.** They cannot be used, so they cannot be dormant.
2. **No HR match.** The orphaned account check covers those.
3. **Terminated workers.** The terminated user check covers those.

For what is left it works out the days since the last login, whether the role is privileged, whether the worker was hired recently and whether they are on leave. Then the first rule that matches wins:

| Order | Check | Finding |
| --- | --- | --- |
| 1 | Worker is on leave and the account is dormant or never used | On Leave - Dormant (Low) |
| 2 | Never used and hired within `-NewHireDays` | New Hire - Not Used Yet (Low) |
| 3 | Privileged role and dormant or never used | Dormant - Privileged (High) |
| 4 | No login in `-DormantDays` or more | Dormant (Medium) |
| 5 | No login recorded | Never Used (Medium) |
| 6 | No login in `-WarningDays` or more | Nearing Dormant (Info) |

Anything used more recently than `-WarningDays` is not reported.

> **Plain language - why the order matters:** Someone on leave is expected to be away, so their account going quiet is not a surprise. A new hire may not have logged in yet. Checking those first keeps them out of the High and Medium findings so reviewers spend time on real problems.

> **Plain language - privileged:** A role that can change things other people rely on, like an admin, an approver or a supervisor. An unused admin account is a bigger risk than an unused read-only account, so it is High. You can set your own list with `-PrivilegedRoles`.

### Step 3 - Write the report

Findings are sorted by severity then finding type then application. The CSV file name includes the as-of date.

### Step 4 - Console summary

Counts by severity plus how many active accounts of current workers were in scope.

## Settings

| Parameter | Default | Purpose |
| --- | --- | --- |
| `-DormantDays` | 90 | No login in this many days counts as dormant |
| `-WarningDays` | 60 | Early heads-up window. Must be less than `-DormantDays` |
| `-NewHireDays` | 30 | Grace period before a new hire's unused account is flagged |
| `-PrivilegedRoles` | Admin, Approver, Supervisor | Role names treated as privileged |

## Report columns

| Column | Description |
| --- | --- |
| Severity | High, Medium, Low or Info |
| FindingType | One of the six finding types |
| Application | App the account belongs to |
| AccountId | Account name or email in that app |
| EmployeeId / Name / Department / JobTitle | From HR |
| EmploymentStatus / HireDate | From HR |
| AccountStatus | Status as it appears in the app export |
| Role | Role or access level if the app provides one |
| Privileged | Yes if the role is on the privileged list |
| LastLogin | Last login from the app (or "None recorded") |
| DaysSinceLogin | As-of date minus last login |
| RecommendedAction | Suggested next step |

## Error handling

- Missing HR file or source config: the script stops with a clear message.
- `-WarningDays` equal to or more than `-DormantDays`: the script stops with a clear message.
- Missing app export: that app is skipped with a warning.
- Missing column: the script stops and lists the columns it did find.
- Unreadable date: a warning is shown and the date is treated as blank.

## PowerShell concepts used

Everything from the [terminated user check](terminated-user-access-check.md) plus:

| Concept | Where | Why |
| --- | --- | --- |
| `[string[]]` parameter | `-PrivilegedRoles` | Takes a list of values from the command line |
| Input check before any work | Top of the script | Stops early if the settings do not make sense |
| True or false variables (`$isDormant`, `$isNever`) | Step 2 | Each rule reads like a sentence and the decision list stays short |

## Limitations

- Only as good as the last login each application records. Some apps only update it on a full sign-in, not on single sign-on.
- Accounts with no HR match and terminated workers are left to the other two scripts.
- The Directory sample export has no role column, so Directory accounts are never treated as privileged in the sample.
