# TEMP-115: New read-only test procedure to look up a rule value

Status: Approved
Approved by: Abhijeet Dighe
Approved on: 15-12-2026

<!-- Only a person may change Status to Approved and fill in "Approved by" and "Approved on". Claude must leave all
     three as they are here; the scope guard blocks it from approving or pre-filling a name or date.
     If the plan is rewritten after approval, Status goes back to Draft and needs approving again. -->

## Ticket
- Jira: TEMP-115 — https://armstrongltd.atlassian.net/browse/TEMP-115
- Change type: Product (set by the developer at `/start-ticket`; the Jira project has no Change Type field — see the Jira comment)
- Fix version: none

## Goal
Add a new, read-only stored procedure `dbo.ASRS_KitTest_RuleValue_Get @RuleName VARCHAR(100)` that returns the value of
one rule from `dbo.Common_Master_Rule` as one row `Msg, Status, RuleName, RuleValue`. No existing object changes.

Acceptance criteria (from the ticket):
1. Known rule name → Status 1, Msg 'OK', the rule's name and value.
2. Unknown rule name → Status 0, Msg 'Rule not found', RuleValue NULL.
3. Empty or NULL rule name → Status 0, Msg 'Rule name required'.
4. The procedure only reads data (no INSERT / UPDATE / DELETE), and no existing object is changed.
5. A database test proves cases 1–3.

## Current behaviour
- `dbo.ASRS_KitTest_RuleValue_Get` does not exist on `AD_A1636_ASRS_Dev_V3` (`OBJECT_ID` is NULL, checked read-only 15-12-2026).
- `dbo.Common_Master_Rule` (99 rows, 94 active): `RuleId int`, `RuleName varchar(125)` (primary key `PK_ASRS_MasterRule`,
  so a name matches at most one row), `Process varchar(20)`, `DefaultValue nvarchar(100) NULL` (the rule's value),
  `Description`, `IsActive bit`, audit columns. The longest rule name today has 38 characters.
- Product procedures read a rule as
  `SELECT ... DefaultValue FROM dbo.Common_Master_Rule WHERE RuleName = '<name>' AND ISNULL(IsActive, 1) = 1`
  (e.g. `ASRS_HA_Plan_Release`, `ASRS_Notify`, `ASRS_SO4_Config_Load`): an inactive rule counts as not set.

## Proposed change
1. `database/TEMP-115_ASRS_KitTest_RuleValue_Get.sql`: `CREATE OR ALTER PROCEDURE dbo.ASRS_KitTest_RuleValue_Get @RuleName VARCHAR(100)`
   with a header comment (`-- TEMP-115 15-12-2026: ...`):
   - `SET NOCOUNT ON;` trim the input: `@Name = LTRIM(RTRIM(@RuleName))`.
   - `@Name` NULL or `''` → `SELECT 'Rule name required' AS Msg, 0 AS [Status], @RuleName AS RuleName, CAST(NULL AS nvarchar(100)) AS RuleValue`.
   - Else read `RuleName, DefaultValue` of the row `WHERE RuleName = @Name AND ISNULL(IsActive, 1) = 1` (the product's
     rule-reading convention).
     Found → `'OK', 1, <RuleName from the table>, <DefaultValue>`; not found → `'Rule not found', 0, @Name, NULL`.
   - Exactly one result set with one row in every case; column types fixed (`Msg varchar(50)`, `Status int`,
     `RuleName varchar(125)`, `RuleValue nvarchar(100)`). Only `SELECT` statements; no transaction, no temp tables.
2. `database/TEMP-115_ASRS_KitTest_RuleValue_Get_rollback.sql`: `DROP PROCEDURE IF EXISTS dbo.ASRS_KitTest_RuleValue_Get;`
   (new object: there is no live text to export).
3. New database test and suite list entry (below).

## Files to change
<!-- Every file, by full repository path, including tests and docs. CI warns about changed files not listed here. -->
| File | Change |
|------|--------|
| `database/TEMP-115_ASRS_KitTest_RuleValue_Get.sql` | New: `CREATE OR ALTER PROCEDURE dbo.ASRS_KitTest_RuleValue_Get` |
| `database/TEMP-115_ASRS_KitTest_RuleValue_Get_rollback.sql` | New: `DROP PROCEDURE IF EXISTS dbo.ASRS_KitTest_RuleValue_Get` |
| `tests/db/rules/rule_value_get.sql` | New database test (cases C1–C6 below), from `tests/db/_template.sql`, Type ROLLBACK |
| `tests/db/suite_list.txt` | Add `full    rules\rule_value_get.sql` |
| `tests/db/README.md` | Add the new area `rules` to the folder table |
| `docs/changes/TEMP-115.md` | This plan |

## Out of scope
- Any change to `Common_Master_Rule`, its rows, or the existing rule procedures (`Common_Master_Rule_Editable_List`, etc.).
- Rule overrides per criteria (`Common_Master_Criteria_Rule_Mapping`) and `ASRS_Master_Rule_GRN`: the ticket asks for
  the `Common_Master_Rule` value only.
- Callers in C# / API / Edge: none planned by the ticket; the procedure is a kit test object.
- Noticed while exploring, not changed: none.

## Impact and risks
- Other modules / customer projects affected: none (new object; nothing calls it).
- Database migration: no (new procedure only; no table, column or index).
- Configuration change: no.
- Equipment / safety-relevant behaviour: no (read-only lookup, no equipment interaction).
- Backward compatibility: no existing object changes. `@RuleName` is `VARCHAR(100)` as the ticket says while
  `RuleName` is `varchar(125)`: a name longer than 100 characters cannot be looked up (longest today: 38).

## Database objects
<!-- Write "none" if no database change. One row per stored procedure, function, trigger, table, index or job. -->
| Object | System / database | New or changed | Script | Rollback script |
|--------|-------------------|----------------|--------|-----------------|
| `dbo.ASRS_KitTest_RuleValue_Get` | WCS / ASRS (`AD_A1636_ASRS_Dev_V3`) | new | `database/TEMP-115_ASRS_KitTest_RuleValue_Get.sql` | `database/TEMP-115_ASRS_KitTest_RuleValue_Get_rollback.sql` |

- Based on the current live text of each changed object (exported read-only from AD_A1636_ASRS_Dev_V3 on 15-12-2026):
  not applicable (new object; confirmed it does not exist yet)
- Callers of each changed object (procedures, jobs, API, Edge) and whether parameters / result sets change: none (new)
- New tables, columns, indexes or rule rows: none
- Site values (rules, settings) in a separate `_SiteValues.sql` with an undo line: not needed
- Scripts can be run twice safely (CREATE OR ALTER / IF EXISTS): yes
- Database test suite command: `powershell -NoProfile -File tests/db/run_suite.ps1 -Tier smoke -WithFile database/TEMP-115_ASRS_KitTest_RuleValue_Get.sql`,
  then `-Only rules\rule_value_get.sql -NoRefresh` (the new test is tier `full`, so smoke alone does not run it)
  (the result goes in the PR description, not here: editing an approved plan sends it back to Draft)
- Data fix needed for records already affected: no

## Feature switch
- Switch: none (new, uncalled procedure)
- Behaviour with the switch off: not applicable
- Read per call or needs a restart: not applicable

## Deployment and rollback
- Deployment order: 1. back up the database (COPY_ONLY)  2. run `database/TEMP-115_ASRS_KitTest_RuleValue_Get.sql`  3. checks below
- Deployed by: a person — never Claude on a shared database
- Backup taken before deployment: <file name, filled in by the person deploying>
- Checks after deployment: live `OBJECT_DEFINITION` of `dbo.ASRS_KitTest_RuleValue_Get` == the script;
  `EXEC dbo.ASRS_KitTest_RuleValue_Get 'NotificationEnabled'` returns Status 1; `run_suite.ps1 -Tier smoke`
- Rollback: run `database/TEMP-115_ASRS_KitTest_RuleValue_Get_rollback.sql`; no data to repair
- Can the old build run against the new database: yes (no C# change)

## Test plan
- New / updated unit tests: none (no C# change)
- New / updated database tests (`tests/db/rules/rule_value_get.sql`, tier full, Type ROLLBACK): the test inserts its own
  rule rows `TST-AD-RuleOn` (active, value `TST-AD-VAL`) and `TST-AD-RuleOff` (inactive) inside the rolled-back
  transaction (RuleId = MAX + 1, as `order\mandatory_fields.sql` does), then one `#TS_Check` per value:
  - C1 known active rule → Status 1, Msg `OK`, RuleName `TST-AD-RuleOn`, RuleValue `TST-AD-VAL` (AC1)
  - C2 unknown name `TST-AD-NoSuchRule` → Status 0, Msg `Rule not found`, RuleValue NULL (AC2)
  - C3 NULL name → Status 0, Msg `Rule name required` (AC3)
  - C4 empty `''` and blanks `'   '` → Status 0, Msg `Rule name required` (AC3)
  - C5 inactive rule `TST-AD-RuleOff` → Status 0, Msg `Rule not found` (assumption, see open question 1)
  - C6 read-only: the procedure text has no INSERT / UPDATE / DELETE / MERGE, and the row count and a checksum of
    `Common_Master_Rule` are unchanged after the calls (AC4)
- Existing tests to run for regression (database suite with `-WithFile`): smoke tier (no existing object changes, so
  this only proves the script applies cleanly on a fresh copy).
- Manual or integration checks: none

## Documentation and release notes
- Docs to update: `tests/db/README.md` (new area `rules`)
- Release note line (draft): New read-only procedure `ASRS_KitTest_RuleValue_Get` returns the value of one rule from `Common_Master_Rule`.
