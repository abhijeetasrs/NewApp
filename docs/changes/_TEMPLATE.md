# <KEY>: <Ticket summary>

Status: Draft
Approved by:
Approved on:

<!-- Only a person may change Status to Approved and fill in "Approved by" and "Approved on". Claude must leave all
     three as they are here; the scope guard blocks it from approving or pre-filling a name or date.
     If the plan is rewritten after approval, Status goes back to Draft and needs approving again. -->

## Ticket
- Jira: <KEY> — <link>
- Change type: Product | Project (customer: <name>)
- Fix version: <version>

## Goal
<What problem this solves, in two or three sentences, and the acceptance criteria from the ticket.>

## Current behaviour
<What the code does today — with file and class references found while exploring.>

## Proposed change
<Step-by-step approach.>

## Files to change
<!-- Every file, by full repository path, including tests and docs. CI warns about changed files not listed here. -->
| File | Change |
|------|--------|
| `src/...` | ... |
| `tests/...` | ... |

## Out of scope
<Things deliberately not changed, including anything noticed while exploring that deserves its own ticket.>

## Impact and risks
- Other modules / customer projects affected:
- Database migration: yes/no
- Configuration change: yes/no
- Equipment / safety-relevant behaviour: yes/no
- Backward compatibility:

## Database objects
<!-- Write "none" if no database change. One row per stored procedure, function, trigger, table, index or job. -->
| Object | System / database | New or changed | Script | Rollback script |
|--------|-------------------|----------------|--------|-----------------|
| `dbo.<name>` | <e.g. GTP / ASRS> | new / changed | `database/<KEY>_<name>.sql` | `database/<KEY>_<name>_rollback.sql` |

- Based on the current live text of each changed object (exported read-only from <dev database> on <date>): yes/no
- Callers of each changed object (procedures, jobs, API, Edge) and whether parameters / result sets change:
- New tables, columns, indexes or rule rows: <list, or "none">
- Site values (rules, settings) in a separate `_SiteValues.sql` with an undo line: yes/no/not needed
- Scripts can be run twice safely (CREATE OR ALTER / IF EXISTS): yes/no
- Database test suite command: `tests/db/run_suite.ps1 -WithFile <script>` (the result goes in the PR description, not here: editing an approved plan sends it back to Draft)
- Data fix needed for records already affected: yes/no (script and who runs it)

## Feature switch
- Switch: <setting name and default, or "none">
- Behaviour with the switch off: <must be identical to today>
- Read per call or needs a restart:

## Deployment and rollback
- Deployment order: <e.g. 1. back up the database (COPY_ONLY)  2. SQL scripts  3. build with switch off  4. check  5. switch on>
- Deployed by: <a person — never Claude on a shared database>
- Backup taken before deployment: <file name>
- Checks after deployment: <live object text == script; `run_suite.ps1 -Tier smoke`; queries or screens that prove it works>
- Rollback: <switch off / previous build / rollback SQL; which data needs repairing first and how>
- Can the old build run against the new database: yes/no

## Test plan
- New / updated unit tests:
- New / updated database tests (`tests/db/<area>/<file>.sql`, tier smoke/full):
- Existing tests to run for regression (database suite: full run with `-WithFile`):
- Manual or integration checks:

## Documentation and release notes
- Docs to update:
- Release note line (draft):
