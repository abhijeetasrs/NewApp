# Blinkit WCS DB – test suite

Regression tests for the WCS database (procedures, views, triggers). Run them before and after every DB change,
so a change never breaks something that worked.

## Folder layout

```
tests\
  run_suite.ps1      runner (refresh test DB, run tests, summary)
  suite_list.txt     which tests run, and in which tier (smoke / full / manual)
  _template.sql      copy this to write a new test
  _common\           00_TestData.sql (test data), 01_TestHelpers.sql (team ZZTEST helper procs, test DB only),
                     _begin.sql / _end.sql (check helpers), rename_map.txt
  order\  marking\  storein\  observer\  gtp_qc\  dms_repl\  ha_repl\  dispatch\  jobs_alerts\  rules\
  results\           one folder per run: summary.txt + the full output of every test (newest 20 kept, -KeepResults)
```

| Folder | What is tested |
|---|---|
| order | Order intake (Order_Add), waves, priority, qty change, cancel, order / slot close |
| marking | HU marking engine: FEFO / LSD, source zones, short orders, VSKU, batch |
| storein | Store-in location finding (restricted zones such as HA) |
| observer | Observer V4: commands, round robin, levels, orphan commands, blockers |
| gtp_qc | GTP station, tote pick, QC station, tote transfer, pick log |
| dms_repl | DMS replenishment: scheduler, DMSR orders, alerts, failed moves |
| ha_repl | HA replenishment planner P1–P11, HAT / HAR, wave close, failures |
| dispatch | Dispatch totes, inventory by zone, confirm outbound |
| jobs_alerts | SQL Agent jobs, alerts (notification outbox) |
| rules | Rule lookups on Common_Master_Rule |

## Running the suite

PowerShell, from any folder:

```powershell
.\run_suite.ps1 -Tier smoke                                   # main flows, about 10 min
.\run_suite.ps1                                               # full suite
.\run_suite.ps1 -WithFile ..\SQL\V3\My_Change.sql             # test a change before deploying it
.\run_suite.ps1 -Area dms_repl                                # one area
.\run_suite.ps1 -Only ha_repl\hat_wave_close.sql -NoRefresh   # one test, reuse the last clean test DB (also for a new file not yet listed)
.\run_suite.ps1 -NoRefresh -Reseed                            # reload _common\0*.sql (after changing test data / helpers), new snapshot
```

What the runner does:
1. Refreshes `AD_A1636_ASRS_Dev_V3_Tests` from `AD_A1636_ASRS_Dev_V3` (COPY_ONLY backup + restore; V3 is not changed).
2. Runs the `-WithFile` change files on the test DB.
3. Loads `_common\00_TestData.sql` and `_common\01_TestHelpers.sql` (every `_common\0*.sql`, in name order) and takes a database snapshot (the clean state).
4. Runs each test. After a `REAL` test it reverts the DB to the snapshot, so every test starts clean.
5. Writes `results\<date_time>\summary.txt` and prints `n of m tests passed`. Exit code 0 = all passed.

Test status: **PASS** all checks passed · **FAIL** a check failed · **ERROR** SQL error in the output ·
**ABORTED** the script did not reach its end · **NOCHECKS** no check in the script.

Password: taken from `$env:SQLCMDPASSWORD`, else asked once. It is never written to a file.
Only a database whose name ends in `_Tests` is ever changed.

## When to run

- **Every change:** `run_suite.ps1 -WithFile <change.sql>` before deploying; `-Tier smoke` after deploying.
- **New fix:** add a test for it in the same step.
- (Planned) nightly full run, to catch changes made directly on V3.

## Adding a test

1. Copy `_template.sql` into the right area folder. Name it after what it tests, in lower case with `_`
   (e.g. `dms_repl\failed_move_close.sql`). No review codes in the name; put them in the `Ref` line.
2. Fill in the header. `Type` is `ROLLBACK` (everything in a transaction that is rolled back – preferred) or
   `REAL` (data must be committed, e.g. procedures that refuse to run inside a transaction).
3. Write the steps. After each step, add a check:
   `EXEC #TS_Check 'C1 short line -> pending', 'PENDING', @Status;`
   Arguments must be values or variables (compute expressions into a variable first).
4. Add the file to `suite_list.txt` (`smoke` only for main flows; most tests are `full`).
5. Run it: `.\run_suite.ps1 -Only <area\file.sql> -NoRefresh` until it passes. Then run `-Tier smoke`.

Rules (more in `_template.sql`):
- Test data: barcodes / codes start with `TST-<your initials>-` (older tests use `ZZ...`). Never use fixed ids – look
  them up by code. Use the SKUs / pallets of `_common\00_TestData.sql` or create your own inside the test.
- Never change table definitions or procedures in a test. Never point a test at V3 or production.
- No passwords, server names or personal data in test files.
- A test must not depend on another test having run before it.

## Run a single test by hand (without the runner)

From the `tests` folder (the `:r _common\...` includes are relative to it):

```
sqlcmd -S 10.10.12.236,1437 -U ASRS -C -I -d AD_A1636_ASRS_Dev_V3_Tests -i ha_repl\hat_wave_close.sql
```

Check lines look like `##RESULT|case|PASS|expected|actual|note`.

## History

The tests were renamed on 14-12-2026 (old names in `_common\rename_map.txt` and in each file's `Was` line).
