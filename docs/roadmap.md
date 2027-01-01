# Roadmap

Planned scripts, all built on the same pattern: CSV exports in, a dated CSV report out, read-only.

| Script | Question it answers |
| --- | --- |
| Get-TerminatedUserAccess.ps1 (done) | Did everyone who left lose their access? |
| Get-OrphanedAccounts.ps1 (done) | Which accounts have no HR owner and who should own them? |
| Get-DormantAccounts.ps1 (done) | Which active accounts have not logged in for 90+ days? |
| Get-ContractorEndDateCheck.ps1 | Which contractors have access past their contract end date? |
| Get-MoverAccessReview.ps1 | Who changed departments but kept access from their old role? |
| Get-ReviewCampaignStatus.ps1 | How complete is an access certification campaign by reviewer and app? |
| Test-SegregationOfDuties.ps1 | Who holds role combinations that should not go together (for example create vendor plus approve payment)? |

## Improvements to the first script

- Optional HTML summary for reviewers who do not want to open a CSV
- Handle rehires (more than one HR record for the same person)
- ~~Read the account owner register so approved service accounts stop showing as No HR Match~~ (done: they now show as Registered Account)
- Pester tests that run against the sample data

## Improvements to the orphaned account check

- Nickname matching for possible owners (Jess and Jessica)
- Raise Owner On Leave to Medium when the leave runs past a set number of days
- Pester tests that run against the sample data

## Improvements to the dormant account check

- Treat single sign-on activity as a login where an app exports it separately
- Pester tests that run against the sample data
