-- Test    : Dispatch slot required for DEF (date-time, one slot per order per day) and wave order priority by dispatch slot
-- Area    : order
-- Type    : ROLLBACK
-- Ref     : DS-06 / FSD 6.4 dispatch slot (SQL\V3\DS-06_DispatchSlot.sql + DS-06_DispatchSlot_SiteValue.sql)
-- Owner   : Abhijeet            Created: 01-12-2026
-- Was     : tests\v3\test_v3_ds06_dispatch_slot.sql
/* =====================================================================================
   Test DS-06 (01-12-2026, FSD 6.4 dispatch slot) - SQL\V3\DS-06_DispatchSlot.sql (+ rule in DS-06_DispatchSlot_SiteValue.sql)
   V3 test copy only, ALL ROLLED BACK. Rule StoreOutDispatchSlotRequiredTypes is set inside the test (DEF / empty).
   Order intake (ASRS_StoreOUT_Order_Add, order only):
     D1 DEF without slot                         -> rejected "Dispatch slot missing or not a date-time"   (old: accepted)
     D2 DEF slot 'tonight'                       -> rejected                                              (old: accepted)
     D3 DEF slot 2026-12-02 21:00                -> accepted
     D4 same HostOrderId again after D3 closed, same day, slot 23:00 -> rejected "One dispatch slot per order per day" (old: accepted)
     D5 same HostOrderId, same slot 21:00        -> accepted (resend of a finished order, as SC-03)
     D6 DMSR order without slot                  -> accepted (type not in the rule)
     D7 rule empty: DEF without slot             -> accepted (check off)
   Wave order (ASRS_StoreOUT_Wave_Create_Execute, caller sequence 1, 2, 3):
     W1 slots 23:00 / 21:00 / none -> Wave_Orders.Priority 2 / 1 / 3   (old: 1 / 2 / 3)
     W2 no slots                    -> 1 / 2 / 3 (unchanged)
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #Add @Case VARCHAR(5), @Host VARCHAR(40), @Type VARCHAR(10), @Slot VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @j NVARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","HostOrderDate":"2026-12-01","StoreOutRequestType":"', @Type, '"',
        CASE WHEN @Slot IS NOT NULL THEN CONCAT(',"DispatchSlot":"', @Slot, '"') ELSE '' END,
        ',"StoreCode":"ST01","StoreDesc":"Store 1","Route":"R1"',   -- OUT-7 (02-12-2026): fields required too, so this test checks only the slot
        ',"LineItems":[{"SKU":"000420360","OrderQty":"5","Batch":"","IsHUQty":0,"LineItemSequence":1}]}]');
    -- (suite 14-12-2026) was #A: same name as a temp table of the marking engine (Invalid column name LId)
    CREATE TABLE #T_Ack (Msg NVARCHAR(4000), [Status] INT);
    DECLARE @n0 INT = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId = @Host);
    BEGIN TRY INSERT INTO #T_Ack EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0; END TRY
    BEGIN CATCH INSERT INTO #T_Ack VALUES (CONCAT('CALL ERROR ', ERROR_MESSAGE()), 0); END CATCH
    INSERT INTO #D_Res SELECT @Case, @Host, @Type, ISNULL(@Slot, '(none)'),
           CASE WHEN (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId = @Host) > @n0 THEN 'ACCEPTED' ELSE 'REJECTED' END,
           LEFT((SELECT TOP 1 Msg FROM #T_Ack), 120), @@TRANCOUNT, XACT_STATE();
END
GO
CREATE OR ALTER PROCEDURE #Wave @Case VARCHAR(5), @H1 VARCHAR(40), @H2 VARCHAR(40), @H3 VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @o VARCHAR(MAX) = (SELECT StoreOutOrderId, CASE HostOrderId WHEN @H1 THEN 1 WHEN @H2 THEN 2 ELSE 3 END AS [sequence]
                               FROM ASRS_StoreOut_Order WHERE HostOrderId IN (@H1, @H2, @H3) FOR JSON PATH);
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    -- (suite 14-12-2026) was #S: same name as a temp table of the marking engine
    CREATE TABLE #T_WcSink (Msg NVARCHAR(4000), [Status] INT);
    INSERT INTO #T_WcSink (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @o, @WaveName = NULL, @SoStation = '2', @Priority = 1,
         @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
    INSERT INTO #W_Res
    SELECT @Case, O.HostOrderId, ISNULL(O.DispatchSlot, '(none)'), CASE O.HostOrderId WHEN @H1 THEN 1 WHEN @H2 THEN 2 ELSE 3 END, WO.[Priority],
           (SELECT MIN(WS.StoreOutOrderSequence) FROM ASRS_StoreOut_Wave_SKU WS WHERE WS.Ref_StoreOutOrdertId = O.StoreOutOrderId),
           LEFT(COALESCE((SELECT TOP 1 Msg FROM #WC_Response ORDER BY Id), (SELECT TOP 1 Msg FROM #T_WcSink)), 40)
    FROM ASRS_StoreOut_Order O LEFT JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_StoreOutOrderId = O.StoreOutOrderId
    WHERE O.HostOrderId IN (@H1, @H2, @H3);
END
GO
CREATE TABLE #D_Res (CaseId VARCHAR(5), Host VARCHAR(40), [Type] VARCHAR(10), Slot VARCHAR(40), Result VARCHAR(10), Msg NVARCHAR(120), TranCount INT, XState INT);
CREATE TABLE #W_Res (CaseId VARCHAR(5), Host VARCHAR(40), Slot VARCHAR(40), CallerSeq INT, WaveOrderPriority INT, WaveSKUOrderSeq INT, WaveMsg VARCHAR(40));
BEGIN TRAN;
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
IF EXISTS (SELECT 1 FROM Common_Master_Rule WHERE RuleName = 'StoreOutDispatchSlotRequiredTypes')
    UPDATE Common_Master_Rule SET DefaultValue = 'DEF', IsActive = 1 WHERE RuleName = 'StoreOutDispatchSlotRequiredTypes';
ELSE
    INSERT INTO Common_Master_Rule (RuleId, RuleName, Process, DefaultValue, Description, IsActive, CreatedOn, CreatedBy)
    SELECT MAX(RuleId) + 1, 'StoreOutDispatchSlotRequiredTypes', 'StoreOut', 'DEF', 'test', 1, GETDATE(), 1 FROM Common_Master_Rule;
EXEC #Add 'D1', 'ZZDS-1', 'DEF', NULL;
EXEC #Add 'D2', 'ZZDS-2', 'DEF', 'tonight';
EXEC #Add 'D3', 'ZZDS-3', 'DEF', '2026-12-02T21:00:00';
UPDATE ASRS_StoreOut_Order SET Ref_StatusId = dbo.ASRS_StatusId_Get('OZ') WHERE HostOrderId = 'ZZDS-3';   -- finished
EXEC #Add 'D4', 'ZZDS-3', 'DEF', '2026-12-02T23:00:00';
EXEC #Add 'D5', 'ZZDS-3', 'DEF', '2026-12-02T21:00:00';
EXEC #Add 'D6', 'ZZDS-6', 'DMSR', NULL;
UPDATE Common_Master_Rule SET DefaultValue = '' WHERE RuleName = 'StoreOutDispatchSlotRequiredTypes';
EXEC #Add 'D7', 'ZZDS-7', 'DEF', NULL;
-- wave order
EXEC #Add 'W1', 'ZZDS-WA', 'DEF', '2026-12-02T23:00:00';
EXEC #Add 'W1', 'ZZDS-WB', 'DEF', '2026-12-02T21:00:00';
EXEC #Add 'W1', 'ZZDS-WC', 'DEF', NULL;
EXEC #Wave 'W1', 'ZZDS-WA', 'ZZDS-WB', 'ZZDS-WC';
EXEC #Add 'W2', 'ZZDS-XA', 'DEF', NULL;
EXEC #Add 'W2', 'ZZDS-XB', 'DEF', NULL;
EXEC #Add 'W2', 'ZZDS-XC', 'DEF', NULL;
EXEC #Wave 'W2', 'ZZDS-XA', 'ZZDS-XB', 'ZZDS-XC';
DECLARE @D TABLE (CaseId VARCHAR(5), Host VARCHAR(40), [Type] VARCHAR(10), Slot VARCHAR(40), Result VARCHAR(10), Msg NVARCHAR(120), TranCount INT, XState INT);
DECLARE @W TABLE (CaseId VARCHAR(5), Host VARCHAR(40), Slot VARCHAR(40), CallerSeq INT, WaveOrderPriority INT, WaveSKUOrderSeq INT, WaveMsg VARCHAR(40));
INSERT INTO @D SELECT * FROM #D_Res; INSERT INTO @W SELECT * FROM #W_Res;
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '=== Expect: D1 D2 REJECTED | D3 ACCEPTED | D4 REJECTED | D5 D6 D7 ACCEPTED (old code: all ACCEPTED)';
SELECT * FROM @D WHERE CaseId LIKE 'D%';
PRINT '=== Expect: W1 WB (21:00) 1, WA (23:00) 2, WC (none) 3 | W2 1 / 2 / 3 as the caller (old code: W1 WA 1, WB 2, WC 3)';
SELECT * FROM @W ORDER BY CaseId, WaveOrderPriority;
SELECT CASE WHEN EXISTS (SELECT 1 FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZDS-%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback,
       ISNULL((SELECT DefaultValue FROM Common_Master_Rule WHERE RuleName = 'StoreOutDispatchSlotRequiredTypes'), '(no rule)') AS RuleAfter;
DECLARE @D1 NVARCHAR(200) = (SELECT CONCAT(Result, CASE WHEN Msg LIKE '%Dispatch slot missing or not a date-time%' THEN ' slot missing' ELSE CONCAT(' ', Msg) END) FROM @D WHERE CaseId = 'D1'),
        @D2 VARCHAR(10) = (SELECT Result FROM @D WHERE CaseId = 'D2'), @D3 VARCHAR(10) = (SELECT Result FROM @D WHERE CaseId = 'D3'),
        @D4 NVARCHAR(200) = (SELECT CONCAT(Result, CASE WHEN Msg LIKE '%One dispatch slot per order per day%' THEN ' one slot per day' ELSE CONCAT(' ', Msg) END) FROM @D WHERE CaseId = 'D4'),
        @D5 VARCHAR(10) = (SELECT Result FROM @D WHERE CaseId = 'D5'), @D6 VARCHAR(10) = (SELECT Result FROM @D WHERE CaseId = 'D6'),
        @D7 VARCHAR(10) = (SELECT Result FROM @D WHERE CaseId = 'D7'),
        @W1 VARCHAR(100) = (SELECT STRING_AGG(CONCAT(Host, ':', WaveOrderPriority), ',') WITHIN GROUP (ORDER BY Host) FROM @W WHERE CaseId = 'W1'),
        @W2 VARCHAR(100) = (SELECT STRING_AGG(CONCAT(Host, ':', WaveOrderPriority), ',') WITHIN GROUP (ORDER BY Host) FROM @W WHERE CaseId = 'W2'),
        @Left INT = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZDS-%');
EXEC #TS_Check 'D1 DEF without slot -> rejected', 'REJECTED slot missing', @D1;
EXEC #TS_Check 'D2 DEF slot tonight -> rejected', 'REJECTED', @D2;
EXEC #TS_Check 'D3 DEF slot 21:00 -> accepted', 'ACCEPTED', @D3;
EXEC #TS_Check 'D4 same order again same day, other slot -> rejected', 'REJECTED one slot per day', @D4;
EXEC #TS_Check 'D5 same order, same slot -> accepted (resend)', 'ACCEPTED', @D5;
EXEC #TS_Check 'D6 DMSR without slot -> accepted', 'ACCEPTED', @D6;
EXEC #TS_Check 'D7 rule empty, DEF without slot -> accepted', 'ACCEPTED', @D7;
EXEC #TS_Check 'W1 wave order by slot: 21:00 1, 23:00 2, none 3', 'ZZDS-WA:2,ZZDS-WB:1,ZZDS-WC:3', @W1;
EXEC #TS_Check 'W2 no slots -> caller order 1 / 2 / 3', 'ZZDS-XA:1,ZZDS-XB:2,ZZDS-XC:3', @W2;
EXEC #TS_Check 'no test orders left after rollback', 0, @Left;
GO
:r _common\_end.sql
