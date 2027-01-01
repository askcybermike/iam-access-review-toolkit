# How the Orphaned Account Check Works

This page walks through [Get-OrphanedAccounts.ps1](../scripts/Get-OrphanedAccounts.ps1) in plain language.

## The problem

Every application has accounts that do not belong to a person in HR: service accounts that run jobs, shared logins, vendor accounts and old test accounts. Some are needed. Some were forgotten. Auditors ask the same question about all of them: **who owns this account and does it still need to exist?**

The terminated user check only notes whether these accounts are on the register (Registered Account or No HR Match) and stops there. This script picks up where that one leaves off. It checks each account against a register of approved owners, flags the ones nobody owns and suggests a possible owner when it can.

> **Plain language - orphaned account:** An account with no person accountable for it. If nobody owns it, nobody notices when it is misused, nobody rotates its password and nobody removes it when it is no longer needed.

## What goes in

| File | Purpose |
| --- | --- |
| [hr-roster.csv](../sample-data/hr-roster.csv) | Who works here and their status |
| [app-sources.csv](../sample-data/app-sources.csv) | How to read each app export (same file the terminated user check uses) |
| [app-exports](../sample-data/app-exports/) | One user export per app |
| [account-owners.csv](../sample-data/account-owners.csv) | The account owner register |

### The account owner register

The register is the list of non-person accounts the business has approved. Each row names an owner and a date when that owner has to confirm the account is still needed.

| Column | Example | Purpose |
| --- | --- | --- |
| AppName | Directory | Must match AppName in app-sources.csv |
| AccountId | svc-backup | Must match the account ID in that app's export |
| AccountType | Service | Service, Shared, Vendor or whatever your team uses |
| OwnerEmployeeId | E10002 | The person accountable for the account |
| Purpose | Runs the nightly file server backup | Why the account exists |
| NextReviewDate | 2027-03-31 | `yyyy-MM-dd`. When the owner must review it next |

> **Plain language - why a register:** Without one, every service account shows up as a finding every review cycle. The register turns "we know about that one" into written evidence an auditor can check. It also gives each account a person to call when something goes wrong.

If the register file is missing the script still runs and treats every account as unregistered.

## The six steps

### Step 1 - Load HR and build lookup tables

Same as the terminated user check: hashtables by Employee ID and by work email. This script adds a third one keyed by full name. Names are not unique, so each name points to a list of HR records instead of one.

### Step 2 - Load the register

Each register row is stored under a key made of the app name and account ID (for example `directory|svc-backup`). The same account name can exist in two apps without colliding. The script also tracks whether each register entry is found in an export so Step 4 can spot stale entries.

### Step 3 - Check each application export

For each account:

1. **Skip it if it matches HR.** Accounts that belong to a worker are covered by the terminated user check.
2. **If it is in the register, check the owner.** The checks run in this order and the first one that applies wins:

| Order | Check | Finding |
| --- | --- | --- |
| 1 | Owner is blank or not in HR | Owner Not Found (High) |
| 2 | Owner is terminated | Owner Left (High) |
| 3 | Owner is not active (for example leave of absence) | Owner On Leave (Low) |
| 4 | Next review date has passed or is blank | Owner Review Overdue (Medium) |
| 5 | None of the above | Owner Confirmed (Info) |

3. **If it is not in the register, decide how urgent it is:**

| Check | Finding |
| --- | --- |
| Disabled | Unowned - Disabled (Low) |
| Active and logged in within `-UnusedDays` | Unowned - In Use (High) |
| Active with no login in `-UnusedDays` or no login recorded | Unowned - Unused (Medium) |

4. **Look for a possible owner.** For unregistered accounts the script compares the account's display name to HR names. If exactly one person matches it shows them in the PossibleOwner column. If several people share the name it says so instead of guessing.

> **Plain language - why In Use is High:** An unused orphan is clutter. An orphan that is being used means someone is logging in and nobody can say who. That is the one to chase first.

> **Plain language - name matches are leads, not matches:** In the sample data `jess.holloway@example.com` is not Jessica Holloway's HR email, so it does not match. But the display name does. The likely story is an account created with a nonstandard email. The script points to her so a reviewer can confirm instead of starting from nothing. It never treats a name match as proof.

### Step 4 - Find register entries that are not in any export

If a register entry was never seen in its app's export, it is flagged as Registered Not In Export (Info). The account was probably removed and the register needs cleanup. The script only checks apps whose export loaded. If an export file was missing it cannot say the account is gone.

### Step 5 - Write the report

Findings are sorted by severity then finding type then application. The CSV file name includes the as-of date.

### Step 6 - Console summary

Counts by severity plus how many possible owners were found by name.

## Report columns

| Column | Description |
| --- | --- |
| Severity | High, Medium, Low or Info |
| FindingType | One of the nine finding types |
| Application | App the account belongs to |
| AccountId | Account name or email in that app |
| AccountName | Display name from the app (if the config names a NameColumn) |
| AccountStatus | Status as it appears in the app export |
| Role | Role or access level if the app provides one |
| LastLogin | Last login from the app (or "None recorded") |
| DaysSinceLogin | As-of date minus last login |
| Registered | Yes or No |
| AccountType / Purpose / OwnerEmployeeId / NextReviewDate | From the register |
| OwnerName / OwnerStatus | From HR. OwnerStatus says "Not in HR" if the owner ID was not found |
| PossibleOwner | Name match lead for unregistered accounts |
| RecommendedAction | Suggested next step |

## Configuration

The script reuses [app-sources.csv](../sample-data/app-sources.csv). It reads one extra optional column:

| Column | Example | Purpose |
| --- | --- | --- |
| NameColumn | DisplayName | Column in the export that holds the display name. Used for possible owner leads |

Config files without NameColumn still work. The script just skips the name lead.

## Error handling

- Missing HR file or source config: the script stops with a clear message.
- Missing register: warning, then every account is treated as unregistered.
- Missing app export: that app is skipped with a warning. Its register entries are not flagged as missing.
- Missing column: the script stops and lists the columns it did find.
- Duplicate register entry: warning, the first one is kept.
- Unreadable date: a warning is shown and the date is treated as blank.

## PowerShell concepts used

Everything from the [terminated user check](terminated-user-access-check.md) plus:

| Concept | Where | Why |
| --- | --- | --- |
| Composite hashtable key (`"app\|account"`) | Step 2 | Looks up an account in a specific app with one key |
| Hashtable of arrays | Step 1 name lookup | One name can belong to more than one person |
| `-replace '\s+', ' '` | `Get-NameKey` | Regular expression that collapses extra spaces in names |
| `PSObject.Properties.Name` | `Get-OptionalValue` | Checks if a column exists before reading it so optional columns do not break the script |
| A function that builds report rows | `New-Finding` | Every row has the same columns in the same order |
| `Write-Warning` with `continue` | Throughout | Reports a problem and keeps going when the rest of the data is still usable |

## Limitations

- Only accounts that do not match HR are in scope. A person's account that is also listed in the register is skipped.
- Name matching is exact after trimming and ignoring case. Nicknames (Jess vs Jessica) are not matched.
- An owner on leave is Low no matter how long the leave lasts.
- A registered account is checked the same way whether it is active or disabled.
- Last login is only as good as what the application records.
