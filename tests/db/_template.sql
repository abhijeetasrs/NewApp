-- Test    : <one line: what is tested and what should happen>
-- Area    : <order | marking | storein | observer | gtp_qc | dms_repl | ha_repl | dispatch | jobs_alerts>
-- Type    : ROLLBACK            (ROLLBACK = nothing kept; REAL = data committed, the runner resets the DB afterwards)
-- Ref     : <review point / FSD section / ticket>
-- Owner   : <name>              Created: <dd-mm-yyyy>
-- Was     : <old file name, if renamed>
/* Cases (expected result):
     C1 <case> -> <expected>
     C2 <case> -> <expected>
   Test data: barcodes start with TST-<your initials>- ; never use fixed ids (look them up by code).
   Rules learned the hard way:
   - Temp tables / temp procs: prefix them with #TS_<test>_ (e.g. #TS_FMC_Orders). Short names such as #A #C #D #L #O #P #R #S #T #U
     are used inside product procedures (marking engine, wave procs) and break them ("Invalid column name").
   - Variable names are not case-sensitive: @p1 and @P1 are the same variable.
   - EXEC #TS_Check takes values or variables only - compute expressions into a variable first.
   - Team helpers ZZTEST_HM21_Pallet / ZZTEST_SC_MkHU / ZZTEST_11_Place / ZZTEST_HM21_Cycle are available (_common\01_TestHelpers.sql).
   - SQL Agent jobs live in msdb and are NOT reset by the snapshot: name test jobs TEST_<what>_<DB_NAME()>, delete any leftover
     at the start and delete them at the end.
   - Do not depend on the time of day; if a feature has a time window, set the window in the test. */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
BEGIN TRAN;
    DECLARE @Actual NVARCHAR(200);
    -- C1: set up data, call the procedure under test, read the result
    -- ... your steps ...
    SELECT @Actual = '<value read from the DB>';
    EXEC #TS_Check 'C1 <case>', '<expected>', @Actual;
ROLLBACK;
GO
:r _common\_end.sql
