-- Test    : Order_Add rejects orders of the rule's request types without StoreCode / StoreDesc / Route (whole call, message names the order)
-- Area    : order
-- Type    : ROLLBACK
-- Ref     : OUT-7 / FSD 6.4 order fields (SQL\V3\OUT-7_Order_Mandatory_Fields.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_out7_mandatory_fields.sql
/* =====================================================================================
   Test OUT-7 (02-12-2026, FSD 6.4 order fields) - SQL\V3\OUT-7_Order_Mandatory_Fields.sql
   V3 test copy only, ALL ROLLED BACK. Rule StoreOutDispatchSlotRequiredTypes set inside the test.
     M1 rule empty, DEF without StoreCode / StoreDesc / Route / slot -> accepted (check off, as today)
     M2 rule DEF, slot ok, no StoreCode, no Route                    -> rejected "Mandatory order fields missing: ZZM-2 [StoreCode, Route]" (old: accepted)
     M3 rule DEF, slot ok, StoreDesc only blank ('  ')               -> rejected "[StoreDesc]" (old: accepted)
     M4 rule DEF, all 4 fields                                       -> accepted
     M5 rule DEF, DMSR without fields                                -> accepted (type not in the rule)
     M6 rule DEF, 2 orders in one call, one complete, one without Route -> whole call rejected, message names only ZZM-6B [Route]
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #Add @Case VARCHAR(5), @Json NVARCHAR(MAX), @Host VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #M_Out (Msg NVARCHAR(4000), [Status] INT);
    DECLARE @n0 INT = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE @Host + '%');
    BEGIN TRY INSERT INTO #M_Out EXEC ASRS_StoreOUT_Order_Add @Json, 0, NULL, 0, 1, 0; END TRY
    BEGIN CATCH INSERT INTO #M_Out VALUES (CONCAT('CALL ERROR ', ERROR_MESSAGE()), 0); END CATCH
    INSERT INTO #M_Res SELECT @Case,
           CONCAT((SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE @Host + '%') - @n0, ' order(s) created'),
           LEFT((SELECT TOP 1 Msg FROM #M_Out), 150);
END
GO
DECLARE @J NVARCHAR(MAX);
DECLARE @Line NVARCHAR(200) = N'"LineItems":[{"SKU":"000420360","OrderQty":"5","Batch":"","IsHUQty":0,"LineItemSequence":1}]';
DECLARE @Slot NVARCHAR(100) = N'"DispatchSlot":"2026-12-02 21:00:00"';
DECLARE @Full NVARCHAR(200) = N'"StoreCode":"ST01","StoreDesc":"Store 1","Route":"R1"';
CREATE TABLE #M_Res (CaseId VARCHAR(5), Result VARCHAR(30), Msg NVARCHAR(150));
DECLARE @K TABLE (CaseId VARCHAR(5), Result VARCHAR(30), Msg NVARCHAR(150));
BEGIN TRAN;
IF NOT EXISTS (SELECT 1 FROM Common_Master_Rule WHERE RuleName = 'StoreOutDispatchSlotRequiredTypes')
    INSERT INTO Common_Master_Rule (RuleId, RuleName, Process, DefaultValue, Description, IsActive, CreatedOn, CreatedBy)
    SELECT MAX(RuleId) + 1, 'StoreOutDispatchSlotRequiredTypes', 'StoreOut', '', 'test', 1, GETDATE(), 1 FROM Common_Master_Rule;
UPDATE Common_Master_Rule SET DefaultValue = '', IsActive = 1 WHERE RuleName = 'StoreOutDispatchSlotRequiredTypes';
SET @J = N'[{"HostOrderId":"ZZM-1","StoreOutRequestType":"DEF",' + @Line + N'}]'; EXEC #Add 'M1', @J, 'ZZM-1';
UPDATE Common_Master_Rule SET DefaultValue = 'DEF' WHERE RuleName = 'StoreOutDispatchSlotRequiredTypes';
SET @J = N'[{"HostOrderId":"ZZM-2","StoreOutRequestType":"DEF",' + @Slot + N',"StoreDesc":"Store 2",' + @Line + N'}]'; EXEC #Add 'M2', @J, 'ZZM-2';
SET @J = N'[{"HostOrderId":"ZZM-3","StoreOutRequestType":"DEF",' + @Slot + N',"StoreCode":"ST03","StoreDesc":"  ","Route":"R3",' + @Line + N'}]'; EXEC #Add 'M3', @J, 'ZZM-3';
SET @J = N'[{"HostOrderId":"ZZM-4","StoreOutRequestType":"DEF",' + @Slot + N',' + @Full + N',' + @Line + N'}]'; EXEC #Add 'M4', @J, 'ZZM-4';
SET @J = N'[{"HostOrderId":"ZZM-5","StoreOutRequestType":"DMSR",' + @Line + N'}]'; EXEC #Add 'M5', @J, 'ZZM-5';
SET @J = N'[{"HostOrderId":"ZZM-6A","StoreOutRequestType":"DEF",' + @Slot + N',' + @Full + N',' + @Line + N'},'
              + N'{"HostOrderId":"ZZM-6B","StoreOutRequestType":"DEF",' + @Slot + N',"StoreCode":"ST06","StoreDesc":"Store 6",' + @Line + N'}]'; EXEC #Add 'M6', @J, 'ZZM-6';
INSERT INTO @K SELECT * FROM #M_Res;
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '=== Expect new: M1 1 created | M2 0 [StoreCode, Route] | M3 0 [StoreDesc] | M4 1 | M5 1 | M6 0, message ZZM-6B [Route]';
PRINT '=== Old code:   M1-M6 all accepted (M6 2 created)';
SELECT * FROM @K;
SELECT CASE WHEN EXISTS (SELECT 1 FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZM-%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
DECLARE @M1 VARCHAR(30) = (SELECT Result FROM @K WHERE CaseId = 'M1'), @M4 VARCHAR(30) = (SELECT Result FROM @K WHERE CaseId = 'M4'),
        @M5 VARCHAR(30) = (SELECT Result FROM @K WHERE CaseId = 'M5'),
        @M2 NVARCHAR(200) = (SELECT CONCAT(Result, ' | ', CASE WHEN Msg LIKE '%ZZM-2 `[StoreCode, Route`]%' ESCAPE '`' THEN 'ZZM-2 [StoreCode, Route]' ELSE Msg END) FROM @K WHERE CaseId = 'M2'),
        @M3 NVARCHAR(200) = (SELECT CONCAT(Result, ' | ', CASE WHEN Msg LIKE '%`[StoreDesc`]%' ESCAPE '`' THEN '[StoreDesc]' ELSE Msg END) FROM @K WHERE CaseId = 'M3'),
        @M6 NVARCHAR(200) = (SELECT CONCAT(Result, ' | ', CASE WHEN Msg LIKE '%ZZM-6B `[Route`]%' ESCAPE '`' AND Msg NOT LIKE '%ZZM-6A%' THEN 'ZZM-6B [Route] only' ELSE Msg END) FROM @K WHERE CaseId = 'M6'),
        @Left INT = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZM-%');
EXEC #TS_Check 'M1 rule empty, DEF without fields -> accepted', '1 order(s) created', @M1;
EXEC #TS_Check 'M2 no StoreCode, no Route -> rejected [StoreCode, Route]', '0 order(s) created | ZZM-2 [StoreCode, Route]', @M2;
EXEC #TS_Check 'M3 StoreDesc blank -> rejected [StoreDesc]', '0 order(s) created | [StoreDesc]', @M3;
EXEC #TS_Check 'M4 all 4 fields -> accepted', '1 order(s) created', @M4;
EXEC #TS_Check 'M5 DMSR (not in the rule) -> accepted', '1 order(s) created', @M5;
EXEC #TS_Check 'M6 one of 2 orders incomplete -> whole call rejected, names ZZM-6B [Route]', '0 order(s) created | ZZM-6B [Route] only', @M6;
EXEC #TS_Check 'no test orders left after rollback', 0, @Left;
GO
:r _common\_end.sql
