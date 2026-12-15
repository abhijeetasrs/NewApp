# Changes in v3 draft — phase 1: SQL workflow (2026-12-15)

Phase 1 = rules and instructions only. No script, hook or CI change; the Pester tests and `check-pr.ps1` behave
exactly as in v2 (new config keys are not read by the scripts yet).

| # | File | Change | Why |
|---|------|--------|-----|
| 1 | `scripts/ai-workflow/workflow.config.json` | `database/` and `tests/db/` added to `productPaths`; new keys `dbFolder`, `dbTestsFolder`, `dbRollbackSuffix`, `dbTestDatabasePattern` (for phase 2) | SQL scripts and database tests need a ticket and an approved plan like code |
| 2 | `CLAUDE.md` | Layout lists `database/` and `tests/db/`; "Database safety" rewritten (shared databases read-only, scripts only on `*_Tests`, no passwords in files); new section "SQL changes" (live text as base, rollback file, marked lines, re-runnable, no FKs / seed data, site values separate, keep result sets, prove with the suite); Tests section adds database tests | The v2 text assumed EF Core migrations; most of the logic here is stored procedures |
| 3 | `docs/changes/_TEMPLATE.md` | Database objects: `<KEY>_<name>.sql` / `_rollback.sql` naming, live-text check, callers, new tables/columns, site values, suite result; Deployment: backup, "deployed by a person", live == script check; Test plan: database tests | The plan records what reviewers and deployers need for SQL |
| 4 | `.claude/commands/plan-change.md` | Read the live definition, callers and existing database tests; list scripts and test in "Files to change" | Older scripts can be out of date; callers decide the risk |
| 5 | `.claude/commands/implement.md` | Database steps: export live text → rollback file → change file with marked lines; re-runnable; never run on a shared database; run the suite with `-WithFile`; list scripts in deployment order, no deploy | Same method that kept V3 changes safe (live == file, undo files) |
| 6 | `.claude/agents/test-writer.md` | New section for SQL tests in `tests/db/` (template, `#TS_Check`, rollback, `#TS_` temp tables, no fixed ids, `suite_list.txt`, run with `-WithFile`, never change expected values just to pass) | v2 only knew .NET unit tests "without real databases" |
| 7 | `.claude/commands/gen-tests.md` | Report database tests and the suite result | |
| 8 | `.claude/agents/scope-reviewer.md` | Step 5 for `database/`: rollback pairing, only marked lines differ, objects in plan, re-runnable, contracts unchanged, no credentials, test present | Catches reformatting and objects changed outside the plan |
| 9 | `.claude/commands/create-pr.md` | Run the suite for `database/` changes; fill "Database deployment" | |
| 10 | `.github/pull_request_template.md` | Test boxes for database tests / suite; new section "Database deployment" (scripts, rollbacks, order, steps) | `check-pr.ps1` still requires only its three sections, so old PR texts remain valid |
| 11 | `README.md` | Title, v3 note, setup step 12 (suite, `_Tests` database, test login), new section "Database (SQL) changes" | |

## Still open after phase 2
- Optional CI job running `run_suite.ps1 -WithFile` (needs a build agent with database access and a test login).

# Phase 2: database guard and rollback check (2026-12-15)

| # | File | Change |
|---|------|--------|
| 12 | `scripts/ai-workflow/ScopeRules.psm1` | New functions: `Test-DbCommand` (sqlcmd / Invoke-Sqlcmd: read-only anywhere, writes and script files only on databases matching `dbTestDatabasePattern`, no passwords on the command line), `Test-TextHasSecret` (passwords in file edits), `Get-DbNamesInCommand`, `Test-IsDbScript`, `Get-DbScriptProblem` (rollback pairing, plan listing; `dbNoRollbackPattern` default `_SiteValues\.sql$`; also checks `database/` folders inside customer projects) |
| 13 | `scripts/ai-workflow/db-guard.ps1` (new) | PreToolUse hook for Bash, PowerShell, Edit, MultiEdit, Write; fails closed like `scope-guard.ps1` |
| 14 | `.claude/settings.json` | Second PreToolUse entry calling `db-guard.ps1` |
| 15 | `scripts/ai-workflow/check-pr.ps1` | Step 4b: errors for a SQL script without rollback or not in the plan; warning for a rollback changed alone |
| 16 | `scripts/ai-workflow/ScopeRules.Tests.ps1` | 33 new tests (34 -> 67) |
| 17 | `README.md` | "What enforces what" rows, contents row, what the database guard does and its limits |

Tested on Windows 11, Windows PowerShell 5.1, Pester 6.3.0: 67/67 rule tests; `db-guard.ps1` called with hook JSON
(git command, read-only query on the dev database, UPDATE on it, script on a `_Tests` database, `run_suite.ps1`, file
with a password, normal file, broken JSON -> allowed / blocked / blocked-safe as expected, ~0.6 s each);
`check-pr.ps1` in a throwaway git repository: a branch with a script without rollback plus a script not in the plan
failed with 3 errors; after adding the rollback and removing the unplanned script it passed.
PowerShell 7.7.1 (as used by CI): 67/67 rule tests; `check-pr.ps1` with a PR description and `-RequirePrBody`
failed a script without rollback (1 error) and passed after the rollback was added.
Headless Claude Code (`claude -p`, throwaway repository, unreachable server 127.0.0.1,1): UPDATE on the dev database
blocked by `db-guard.ps1` with its message; the same UPDATE on a `_Tests` database ran (connection failed as expected);
writing a file containing a SQLCMDPASSWORD value blocked, file not created. Hooks ran although the workspace was not
trusted (only the `allow` list was ignored).
Not tested: a real GitHub Actions run.

Known limits: the guard reads the command text only (it cannot see SQL inside a script run by another script, or a
database chosen by a login's default); keyword matching can block a harmless query (e.g. `EXEC` of a read-only
procedure not on the allow list) — the developer then runs it.

## End-to-end test (15-12-2026)

A throwaway repo (kit v3 + the database test suite in `tests/db/`) ran test ticket TST-2 through every command in headless
Claude Code: a small change to `ASRS_HA_Task_Sync` (the "HA slot freed" log names the failed HA task). V3 was only read;
scripts ran only on `AD_A1636_ASRS_Dev_V3_Tests`; nothing was deployed.

| Step | Result |
|---|---|
| `/start-ticket` | Stopped: ticket not in Jira (same as v2). Branch created by hand. |
| `/plan-change` | Plan with Database objects table, live text read from V3, callers, rollback, test, deployment steps. |
| `/implement` | Rollback file = live text; change file differs only in 4 lines marked `-- TST-2`; test extended; suite run with `-WithFile`; no deploy. |
| `/gen-tests` | Covered all 3 acceptance criteria; new checks fail on the old procedure and pass on the new one. |
| `/review-scope` | Checked rollback pairing and marked lines; found an unplanned file, unplanned extra checks and an unused variable. |
| `/create-pr` | First run refused (unplanned `.gitignore`); after moving it to `main`, PR body with "Database deployment" section written; `check-pr.ps1` passed (exit 0). |

Fixed because of this test:
- `docs/changes/_TEMPLATE.md`: the suite result goes in the PR description, not in the approved plan (editing the plan sends it back to Draft).
- `.gitignore.append`: adds `tests/db/results/` (suite output).
- Test suite `run_suite.ps1` (outside the kit): `-WithFile` paths are now read from the folder the runner is called from.

Not a kit problem: `git commit` is refused in a headless run, so commits were made by hand (as the developer would).
