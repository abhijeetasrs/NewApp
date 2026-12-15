## Jira
Ticket: <!-- e.g. WMS-123 (required) -->
Plan: docs/changes/<!-- KEY -->.md

## Change type
<!-- Tick exactly one. Must match the branch name. -->
- [ ] Product (shared code, all customers)
- [ ] Project (customer: )

## What changed and why
<!-- Short summary. Link the acceptance criteria. -->

## Scope
<!-- What is in scope. List any file changed that is NOT in the approved plan, and why. -->

## Tests
- [ ] Unit tests added or updated
- [ ] Database tests added or updated (`tests/db/...`)
- [ ] Database test suite run with the change (`run_suite.ps1 -WithFile ...`)
- [ ] Regression tests run (which suites):
- [ ] Manual / integration check done (describe):

Results:
<!-- Paste test summaries, e.g. the database suite line "Result: 58 of 58 tests passed". -->

## Database deployment
<!-- "none" if no database change. Scripts in the order a person runs them; Claude never deploys. -->
| Order | Script | Rollback | Database |
|-------|--------|----------|----------|
| 1 | `database/<KEY>_<object>.sql` | `database/<KEY>_<object>_rollback.sql` | <e.g. ASRS> |

Steps: back up the database (COPY_ONLY) → run the scripts in order → check live object text == script →
`run_suite.ps1 -Tier smoke` → note backup file and time in Jira.

## Impact
- Database migration / objects changed:
- Configuration change:
- Equipment / safety-relevant behaviour:
- Breaking change:

## AI assistance
- [ ] Plan approved before coding (approved by: )
- [ ] `/review-scope` run and findings addressed
- [ ] I have reviewed every AI-generated line in this PR

## Release note
<!-- One line for the release notes, written for the customer/operations reader. -->
