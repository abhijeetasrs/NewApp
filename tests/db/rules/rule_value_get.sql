-- Test    : ASRS_KitTest_RuleValue_Get returns one rule's value from Common_Master_Rule (known / unknown / no name / inactive), read-only
-- Area    : rules
-- Type    : ROLLBACK            (ROLLBACK = nothing kept; REAL = data committed, the runner resets the DB afterwards)
-- Ref     : TEMP-115 (database/TEMP-115_ASRS_KitTest_RuleValue_Get.sql)
-- Owner   : Abhijeet            Created: 15-12-2026
-- Was     : -
/* Cases (expected result):
     C1 known active rule TST-AD-RuleOn (value TST-AD-VAL)    -> 'OK', 1, TST-AD-RuleOn, TST-AD-VAL
     C2 unknown name TST-AD-NoSuchRule                         -> 'Rule not found', 0, RuleValue NULL
     C3 NULL name                                              -> 'Rule name required', 0
     C4 empty '' and blanks '   '                              -> 'Rule name required', 0 (both)
     C5 inactive rule TST-AD-RuleOff                           -> 'Rule not found', 0, RuleValue NULL
     C6 read-only: no INSERT / UPDATE / DELETE / MERGE in the procedure text; Common_Master_Rule unchanged by the calls
   Test data: the two TST-AD-* rule rows are inserted inside the transaction and rolled back. */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
BEGIN TRAN;
    DECLARE @Actual NVARCHAR(200), @Before INT, @After INT, @RowsBefore INT, @RowsAfter INT;
    CREATE TABLE #TS_RVG_Out (Msg VARCHAR(50), [Status] INT, RuleName VARCHAR(125), RuleValue NVARCHAR(100));
    CREATE TABLE #TS_RVG_Res (CaseId VARCHAR(5), Msg VARCHAR(50), [Status] INT, RuleName VARCHAR(125), RuleValue NVARCHAR(100), Rows_ INT);

    -- test rules (RuleId has no identity: MAX + 1, as order\mandatory_fields.sql does)
    INSERT INTO Common_Master_Rule (RuleId, RuleName, Process, DefaultValue, Description, IsActive, CreatedOn, CreatedBy)
    SELECT MAX(RuleId) + 1, 'TST-AD-RuleOn', 'Test', N'TST-AD-VAL', N'TEMP-115 test', 1, GETDATE(), 1 FROM Common_Master_Rule;
    INSERT INTO Common_Master_Rule (RuleId, RuleName, Process, DefaultValue, Description, IsActive, CreatedOn, CreatedBy)
    SELECT MAX(RuleId) + 1, 'TST-AD-RuleOff', 'Test', N'TST-AD-OFF', N'TEMP-115 test', 0, GETDATE(), 1 FROM Common_Master_Rule;

    SELECT @RowsBefore = COUNT(*), @Before = CHECKSUM_AGG(BINARY_CHECKSUM(*)) FROM Common_Master_Rule;

    -- one call per case; the result set is captured (exactly one row expected each time)
    DELETE FROM #TS_RVG_Out; INSERT INTO #TS_RVG_Out EXEC dbo.ASRS_KitTest_RuleValue_Get @RuleName = 'TST-AD-RuleOn';
    INSERT INTO #TS_RVG_Res SELECT 'C1', MAX(Msg), MAX([Status]), MAX(RuleName), MAX(RuleValue), COUNT(*) FROM #TS_RVG_Out;
    DELETE FROM #TS_RVG_Out; INSERT INTO #TS_RVG_Out EXEC dbo.ASRS_KitTest_RuleValue_Get @RuleName = 'TST-AD-NoSuchRule';
    INSERT INTO #TS_RVG_Res SELECT 'C2', MAX(Msg), MAX([Status]), MAX(RuleName), MAX(RuleValue), COUNT(*) FROM #TS_RVG_Out;
    DELETE FROM #TS_RVG_Out; INSERT INTO #TS_RVG_Out EXEC dbo.ASRS_KitTest_RuleValue_Get @RuleName = NULL;
    INSERT INTO #TS_RVG_Res SELECT 'C3', MAX(Msg), MAX([Status]), MAX(RuleName), MAX(RuleValue), COUNT(*) FROM #TS_RVG_Out;
    DELETE FROM #TS_RVG_Out; INSERT INTO #TS_RVG_Out EXEC dbo.ASRS_KitTest_RuleValue_Get @RuleName = '';
    INSERT INTO #TS_RVG_Res SELECT 'C4a', MAX(Msg), MAX([Status]), MAX(RuleName), MAX(RuleValue), COUNT(*) FROM #TS_RVG_Out;
    DELETE FROM #TS_RVG_Out; INSERT INTO #TS_RVG_Out EXEC dbo.ASRS_KitTest_RuleValue_Get @RuleName = '   ';
    INSERT INTO #TS_RVG_Res SELECT 'C4b', MAX(Msg), MAX([Status]), MAX(RuleName), MAX(RuleValue), COUNT(*) FROM #TS_RVG_Out;
    DELETE FROM #TS_RVG_Out; INSERT INTO #TS_RVG_Out EXEC dbo.ASRS_KitTest_RuleValue_Get @RuleName = 'TST-AD-RuleOff';
    INSERT INTO #TS_RVG_Res SELECT 'C5', MAX(Msg), MAX([Status]), MAX(RuleName), MAX(RuleValue), COUNT(*) FROM #TS_RVG_Out;

    SELECT @RowsAfter = COUNT(*), @After = CHECKSUM_AGG(BINARY_CHECKSUM(*)) FROM Common_Master_Rule;
    SELECT * FROM #TS_RVG_Res;

    -- C1 known active rule
    SELECT @Actual = CONCAT(Rows_, ' row | ', Msg, ' | ', [Status], ' | ', RuleName, ' | ', ISNULL(RuleValue, '<NULL>')) FROM #TS_RVG_Res WHERE CaseId = 'C1';
    EXEC #TS_Check 'C1 known rule -> OK, 1, name, value', '1 row | OK | 1 | TST-AD-RuleOn | TST-AD-VAL', @Actual;
    -- C2 unknown name
    SELECT @Actual = CONCAT(Rows_, ' row | ', Msg, ' | ', [Status], ' | ', ISNULL(RuleValue, '<NULL>')) FROM #TS_RVG_Res WHERE CaseId = 'C2';
    EXEC #TS_Check 'C2 unknown rule -> Rule not found, 0, NULL', '1 row | Rule not found | 0 | <NULL>', @Actual;
    -- C3 NULL name
    SELECT @Actual = CONCAT(Rows_, ' row | ', Msg, ' | ', [Status], ' | ', ISNULL(RuleValue, '<NULL>')) FROM #TS_RVG_Res WHERE CaseId = 'C3';
    EXEC #TS_Check 'C3 NULL name -> Rule name required, 0', '1 row | Rule name required | 0 | <NULL>', @Actual;
    -- C4 empty and blank name
    SELECT @Actual = CONCAT(Rows_, ' row | ', Msg, ' | ', [Status], ' | ', ISNULL(RuleValue, '<NULL>')) FROM #TS_RVG_Res WHERE CaseId = 'C4a';
    EXEC #TS_Check 'C4a empty name -> Rule name required, 0', '1 row | Rule name required | 0 | <NULL>', @Actual;
    SELECT @Actual = CONCAT(Rows_, ' row | ', Msg, ' | ', [Status], ' | ', ISNULL(RuleValue, '<NULL>')) FROM #TS_RVG_Res WHERE CaseId = 'C4b';
    EXEC #TS_Check 'C4b blank name -> Rule name required, 0', '1 row | Rule name required | 0 | <NULL>', @Actual;
    -- C5 inactive rule counts as not set
    SELECT @Actual = CONCAT(Rows_, ' row | ', Msg, ' | ', [Status], ' | ', ISNULL(RuleValue, '<NULL>')) FROM #TS_RVG_Res WHERE CaseId = 'C5';
    EXEC #TS_Check 'C5 inactive rule -> Rule not found, 0, NULL', '1 row | Rule not found | 0 | <NULL>', @Actual;
    -- C6 read-only
    SELECT @Actual = CASE WHEN OBJECT_DEFINITION(OBJECT_ID('dbo.ASRS_KitTest_RuleValue_Get')) LIKE '%INSERT%'
                            OR OBJECT_DEFINITION(OBJECT_ID('dbo.ASRS_KitTest_RuleValue_Get')) LIKE '%UPDATE%'
                            OR OBJECT_DEFINITION(OBJECT_ID('dbo.ASRS_KitTest_RuleValue_Get')) LIKE '%DELETE%'
                            OR OBJECT_DEFINITION(OBJECT_ID('dbo.ASRS_KitTest_RuleValue_Get')) LIKE '%MERGE%'
                          THEN 'writes found' ELSE 'no writes' END;
    EXEC #TS_Check 'C6a procedure text has no INSERT / UPDATE / DELETE / MERGE', 'no writes', @Actual;
    SELECT @Actual = CASE WHEN @RowsBefore = @RowsAfter AND @Before = @After THEN 'unchanged' ELSE 'changed' END;
    EXEC #TS_Check 'C6b Common_Master_Rule unchanged by the calls', 'unchanged', @Actual;
ROLLBACK;
GO
SELECT CASE WHEN EXISTS (SELECT 1 FROM Common_Master_Rule WHERE RuleName LIKE 'TST-AD-%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
GO
:r _common\_end.sql
