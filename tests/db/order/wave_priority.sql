-- Test    : Order and wave priority in ASRS_StoreOUT_Order_Add (default 3, text/number values, wave priority = best order priority)
-- Area    : order
-- Type    : ROLLBACK
-- Ref     : P1 / bug B07 / FSD 6.2 (SQL\V3\P1_Order_Wave_Priority.sql)
-- Owner   : Abhijeet            Created: 01-12-2026
-- Was     : tests\v3\test_v3_p1_priority.sql
/* =====================================================================================
   Test P1 (01-12-2026, bug B07 / FSD 6.2) - order and wave priority in ASRS_StoreOUT_Order_Add (SQL\V3\P1_Order_Wave_Priority.sql)
   V3 test copy only, ALL ROLLED BACK. Order priority stored in ASRS_StoreOut_Order.Priority, wave priority in ASRS_StoreOut_Wave.Priority.
     O1 DEF no priority        -> order 3        (old 1)
     O2 'medium'               -> order 2        (old 2)
     O3 '1' / '3'              -> order 1 / 3    (old 1 / 1)
     O4 'urgent' (unknown)     -> order 3        (old 1)
     W1 auto wave: 2 DEF orders Low + Medium -> wave 2   (old 1: DEF has no default -> 1)
     W2 auto wave: DEF, no priority          -> wave 3   (old 1)
     W3 auto wave: DMSR, no priority         -> wave 3   (old 3: DMSR default)
     W4 auto wave: DMSR 'High'               -> wave 1   (old 3)
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #Add @Case VARCHAR(5), @Hosts VARCHAR(200), @Type VARCHAR(10), @Prio VARCHAR(20), @Prio2 VARCHAR(20) = NULL, @Wave BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @j NVARCHAR(MAX) = (
        SELECT '[' + STRING_AGG(CAST(CONCAT('{"HostOrderId":"', LTRIM(S.value), '","StoreOutRequestType":"', @Type, '"',
               CASE WHEN (CASE WHEN S.ordinal = 1 THEN @Prio ELSE @Prio2 END) IS NOT NULL
                    THEN CONCAT(',"Priority":"', CASE WHEN S.ordinal = 1 THEN @Prio ELSE @Prio2 END, '"') ELSE '' END,
               ',"LineItems":[{"SKU":"000420360","OrderQty":"5","Batch":"","IsHUQty":0,"LineItemSequence":1}]}') AS NVARCHAR(MAX)), ',') + ']'
        FROM STRING_SPLIT(@Hosts, ',', 1) S);
    -- (suite 14-12-2026) was #A: same name as a temp table of the marking engine (Invalid column name LId)
    CREATE TABLE #T_Ack (Msg NVARCHAR(4000), [Status] INT);
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    CREATE TABLE #WC_ResponseLines (Id INT IDENTITY, SKU VARCHAR(50), OrderQty INT, Batch VARCHAR(30), IsHUQty INT, LineItemSequence INT, ReceivedQty INT,
        Remark VARCHAR(500), WaveId BIGINT, HostOrderId VARCHAR(50), WaveName VARCHAR(100), StoreOutOrderId BIGINT, StoreOutOrderItemId BIGINT,
        MarkedQty INT, ShortQty INT, Reason NVARCHAR(1000));
    -- the auto-wave path uses INSERT ... EXEC itself (cannot be nested) -> called directly, its result sets go to the output
    BEGIN TRY
        IF @Wave = 1 BEGIN EXEC ASRS_StoreOUT_Order_Add @j, 1, NULL, 0, 1, 0; INSERT INTO #T_Ack VALUES ('(wave call)', NULL); END
        ELSE INSERT INTO #T_Ack (Msg, [Status]) EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0;
    END TRY
    BEGIN CATCH INSERT INTO #T_Ack VALUES (CONCAT('CALL ERROR ', ERROR_MESSAGE()), 0); END CATCH
    INSERT INTO #P_Res
    SELECT @Case, O.HostOrderId, ISNULL(@Prio, '(none)') + CASE WHEN @Prio2 IS NOT NULL THEN ' / ' + @Prio2 ELSE '' END, O.[Priority],
           W.[Priority], LEFT((SELECT TOP 1 Msg FROM #T_Ack), 40)
    FROM ASRS_StoreOut_Order O
    LEFT JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_StoreOutOrderId = O.StoreOutOrderId
    LEFT JOIN ASRS_StoreOut_Wave W ON W.WaveId = WO.Ref_WaveId
    WHERE O.HostOrderId IN (SELECT LTRIM(value) FROM STRING_SPLIT(@Hosts, ','));
END
GO
CREATE TABLE #P_Res (CaseId VARCHAR(5), Host VARCHAR(40), Sent VARCHAR(50), OrderPriority INT, WavePriority INT, Msg NVARCHAR(40));
BEGIN TRAN;
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
EXEC #Add 'O1', 'ZZP-1', 'DEF', NULL;
EXEC #Add 'O2', 'ZZP-2', 'DEF', 'medium';
EXEC #Add 'O3', 'ZZP-3A', 'DEF', '1';
EXEC #Add 'O3', 'ZZP-3B', 'DEF', '3';
EXEC #Add 'O4', 'ZZP-4', 'DEF', 'urgent';
EXEC #Add 'W1', 'ZZP-W1A,ZZP-W1B', 'DEF', 'Low', 'Medium', 1;
EXEC #Add 'W2', 'ZZP-W2', 'DEF', NULL, NULL, 1;
EXEC #Add 'W3', 'ZZP-W3', 'DMSR', NULL, NULL, 1;
EXEC #Add 'W4', 'ZZP-W4', 'DMSR', 'High', NULL, 1;
DECLARE @R TABLE (CaseId VARCHAR(5), Host VARCHAR(40), Sent VARCHAR(50), OrderPriority INT, WavePriority INT, Msg NVARCHAR(40));
INSERT INTO @R SELECT * FROM #P_Res;
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '=== Expect new: O1 3 | O2 2 | O3 1, 3 | O4 3 | W1 orders 3, 2 wave 2 | W2 wave 3 | W3 wave 3 | W4 wave 1';
PRINT '=== Old code:   O1 1 | O2 2 | O3 1, 1 | O4 1 | W1 orders 3, 2 wave 1 | W2 wave 1 | W3 wave 3 | W4 wave 3';
SELECT * FROM @R ORDER BY CaseId, Host;
SELECT CASE WHEN EXISTS (SELECT 1 FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZP-%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
DECLARE @O1 VARCHAR(50) = (SELECT STRING_AGG(CONCAT(OrderPriority, ''), ',') WITHIN GROUP (ORDER BY Host) FROM @R WHERE CaseId = 'O1'),
        @O2 VARCHAR(50) = (SELECT STRING_AGG(CONCAT(OrderPriority, ''), ',') WITHIN GROUP (ORDER BY Host) FROM @R WHERE CaseId = 'O2'),
        @O3 VARCHAR(50) = (SELECT STRING_AGG(CONCAT(OrderPriority, ''), ',') WITHIN GROUP (ORDER BY Host) FROM @R WHERE CaseId = 'O3'),
        @O4 VARCHAR(50) = (SELECT STRING_AGG(CONCAT(OrderPriority, ''), ',') WITHIN GROUP (ORDER BY Host) FROM @R WHERE CaseId = 'O4'),
        @W1o VARCHAR(50) = (SELECT STRING_AGG(CONCAT(OrderPriority, ''), ',') WITHIN GROUP (ORDER BY Host) FROM @R WHERE CaseId = 'W1'),
        @W1 VARCHAR(50) = (SELECT STRING_AGG(CONCAT(WavePriority, ''), ',') WITHIN GROUP (ORDER BY Host) FROM @R WHERE CaseId = 'W1'),
        @W2 VARCHAR(50) = (SELECT STRING_AGG(CONCAT(WavePriority, ''), ',') WITHIN GROUP (ORDER BY Host) FROM @R WHERE CaseId = 'W2'),
        @W3 VARCHAR(50) = (SELECT STRING_AGG(CONCAT(WavePriority, ''), ',') WITHIN GROUP (ORDER BY Host) FROM @R WHERE CaseId = 'W3'),
        @W4 VARCHAR(50) = (SELECT STRING_AGG(CONCAT(WavePriority, ''), ',') WITHIN GROUP (ORDER BY Host) FROM @R WHERE CaseId = 'W4'),
        @Left INT = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZP-%');
EXEC #TS_Check 'O1 DEF no priority -> order 3', '3', @O1;
EXEC #TS_Check 'O2 medium -> order 2', '2', @O2;
EXEC #TS_Check 'O3 1 / 3 -> order 1 / 3', '1,3', @O3;
EXEC #TS_Check 'O4 urgent (unknown) -> order 3', '3', @O4;
EXEC #TS_Check 'W1 orders Low + Medium -> 3, 2', '3,2', @W1o;
EXEC #TS_Check 'W1 wave priority -> 2 (both orders)', '2,2', @W1;
EXEC #TS_Check 'W2 auto wave DEF no priority -> wave 3', '3', @W2;
EXEC #TS_Check 'W3 auto wave DMSR no priority -> wave 3', '3', @W3;
EXEC #TS_Check 'W4 auto wave DMSR High -> wave 1', '1', @W4;
EXEC #TS_Check 'no test orders left after rollback', 0, @Left;
GO
:r _common\_end.sql
