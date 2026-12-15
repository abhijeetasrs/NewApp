-- Test    : Order / store / slot closure with ASRS_StoreOUT_Order_Close (close, short close, finishing lines, messages)
-- Area    : order
-- Type    : ROLLBACK
-- Ref     : FSD-6.9.11 (SQL\V3\FSD-6.9.11_Order_Slot_Close.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_fsd6911_order_close.sql
/* =====================================================================================
   Test FSD-6.9.11 (02-12-2026) - order / store / slot closure, ASRS_StoreOUT_Order_Close (SQL\V3\FSD-6.9.11_Order_Slot_Close.sql)
   V3 test copy only, ALL ROLLED BACK.
     C1 by HostOrderId, order not in a wave (ON), 2 lines        -> both CLOSED (IC), order OL, OrderClosureFlag 1
     C2 by StoreCode, order in a wave: line A qty not marked yet -> SHORT_CLOSED (IC);
                                       line B fully marked       -> FINISHING (line unchanged); order stays open, flag 0
     C3 by DispatchSlot written differently ('2026-12-02 22:00') -> 2 orders of 2 stores with slot 2026-12-02T22:00:00 closed,
                                                                   order of another slot untouched
     C4 no filter                                                -> Status 0 "Nothing to close"
     C5 unknown order / order already closed                     -> Status 0 "No open order found"
     C6 reason stored in ASRS_StoreOut_Order.ShortCloseReason
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #Add @Host VARCHAR(40), @Store VARCHAR(20), @Slot VARCHAR(40), @Wave BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @j NVARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","StoreOutRequestType":"DEF","StoreCode":"', @Store, '","DispatchSlot":"', @Slot, '",',
        '"LineItems":[{"SKU":"000420360","OrderQty":"5","Batch":"","IsHUQty":0,"LineItemSequence":1},',
                     '{"SKU":"000200040","OrderQty":"7","Batch":"","IsHUQty":0,"LineItemSequence":2}]}]');
    -- (suite 14-12-2026) was #A: same name as a temp table of the marking engine (Invalid column name LId)
    CREATE TABLE #T_Ack (Msg NVARCHAR(4000), [Status] INT);
    IF @Wave = 1 EXEC ASRS_StoreOUT_Order_Add @j, 1, NULL, 0, 1, 0;          -- auto wave uses INSERT ... EXEC itself
    ELSE INSERT INTO #T_Ack EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0;
END
GO
CREATE OR ALTER PROCEDURE #Snap @Case VARCHAR(5), @Like VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO #OCX_Res
    SELECT @Case, O.HostOrderId, O.StoreCode, O.DispatchSlot, SO.[Status], I.SKU, SI.[Status],
           (SELECT SUM(W.PendigQty) FROM ASRS_StoreOut_Wave_SKU W WHERE W.Ref_StoreOutOrderItemId = I.StoreOutOrderItemId), O.ShortCloseReason
    FROM ASRS_StoreOut_Order O
    JOIN ASRS_StoreOut_OrderItem I ON I.Ref_StoreOutOrderId = O.StoreOutOrderId
    LEFT JOIN ASRS_Master_Status SO ON SO.StatusId = O.Ref_StatusId
    LEFT JOIN ASRS_Master_Status SI ON SI.StatusId = I.Ref_StatusId
    WHERE O.HostOrderId LIKE @Like;
END
GO
CREATE TABLE #OCX_Res (CaseId VARCHAR(5), Host VARCHAR(40), Store VARCHAR(20), Slot VARCHAR(30), OrderSt VARCHAR(2), SKU VARCHAR(30), LineSt VARCHAR(2), Pending INT, Reason VARCHAR(50));
BEGIN TRAN;
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
EXEC #Add 'ZZC-1', 'S-A', '2026-12-02T21:00:00';
EXEC #Add 'ZZC-2', 'S-B', '2026-12-02T21:00:00', 1;
-- C2 setup: line B of ZZC-2 counts as fully marked (nothing pending)
UPDATE W SET PendigQty = 0 FROM ASRS_StoreOut_Wave_SKU W JOIN ASRS_StoreOut_OrderItem I ON I.StoreOutOrderItemId = W.Ref_StoreOutOrderItemId
JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId WHERE O.HostOrderId = 'ZZC-2' AND I.SKU = '000200040';
UPDATE W SET PendigQty = 5 FROM ASRS_StoreOut_Wave_SKU W JOIN ASRS_StoreOut_OrderItem I ON I.StoreOutOrderItemId = W.Ref_StoreOutOrderItemId
JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId WHERE O.HostOrderId = 'ZZC-2' AND I.SKU = '000420360' AND W.PendigQty = 0;
EXEC #Add 'ZZC-3A', 'S-C', '2026-12-02T22:00:00';
EXEC #Add 'ZZC-3B', 'S-D', '2026-12-02T22:00:00';
EXEC #Add 'ZZC-3X', 'S-D', '2026-12-02T23:00:00';
EXEC #Snap 'B', 'ZZC-%';

PRINT '=== C1 by HostOrderId (order not in a wave)';
EXEC ASRS_StoreOUT_Order_Close @HostOrderId = 'ZZC-1', @Reason = 'store closed', @UserId = 1;
EXEC #Snap 'C1', 'ZZC-1';
PRINT '=== C2 by StoreCode S-B (order in a wave)';
EXEC ASRS_StoreOUT_Order_Close @StoreCode = 'S-B', @Reason = 'slot over', @UserId = 1;
EXEC #Snap 'C2', 'ZZC-2';
PRINT '=== C3 by DispatchSlot 2026-12-02 22:00';
EXEC ASRS_StoreOUT_Order_Close @DispatchSlot = '2026-12-02 22:00', @UserId = 1;
EXEC #Snap 'C3', 'ZZC-3%';
PRINT '=== C4 no filter';
-- (suite) C4 / C5 results captured (these early-return paths do not use INSERT ... EXEC inside, so they can be captured)
DECLARE @Msg TABLE (CaseId VARCHAR(5), Msg NVARCHAR(4000), [Status] INT, Orders INT, LinesClosed INT, LinesFinishing INT);
INSERT INTO @Msg (Msg, [Status], Orders, LinesClosed, LinesFinishing) EXEC ASRS_StoreOUT_Order_Close;
UPDATE @Msg SET CaseId = 'C4' WHERE CaseId IS NULL;
PRINT '=== C5 unknown order / already closed order';
INSERT INTO @Msg (Msg, [Status], Orders, LinesClosed, LinesFinishing) EXEC ASRS_StoreOUT_Order_Close @HostOrderId = 'ZZC-NONE';
UPDATE @Msg SET CaseId = 'C5a' WHERE CaseId IS NULL;
INSERT INTO @Msg (Msg, [Status], Orders, LinesClosed, LinesFinishing) EXEC ASRS_StoreOUT_Order_Close @HostOrderId = 'ZZC-1';
UPDATE @Msg SET CaseId = 'C5b' WHERE CaseId IS NULL;
SELECT * FROM @Msg;

DECLARE @Out TABLE (CaseId VARCHAR(5), Host VARCHAR(40), Store VARCHAR(20), Slot VARCHAR(30), OrderSt VARCHAR(2), SKU VARCHAR(30), LineSt VARCHAR(2), Pending INT, Reason VARCHAR(50));
INSERT INTO @Out SELECT * FROM #OCX_Res;
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '=== Expect: C1 OL, both lines IC, reason "store closed" | C2 line 000420360 IC (short closed), 000200040 unchanged, order open, reason "slot over"';
PRINT '            C3 ZZC-3A / 3B OL lines IC, ZZC-3X unchanged';
SELECT * FROM @Out ORDER BY CaseId, Host, SKU;
SELECT CASE WHEN EXISTS (SELECT 1 FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZC-%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;

DECLARE @C1 VARCHAR(100) = (SELECT CONCAT(MAX(OrderSt), ' ', STRING_AGG(LineSt, ',') WITHIN GROUP (ORDER BY SKU)) FROM @Out WHERE CaseId = 'C1'),
        @C1r VARCHAR(50) = (SELECT MAX(Reason) FROM @Out WHERE CaseId = 'C1'),
        @C2a VARCHAR(10) = (SELECT LineSt FROM @Out WHERE CaseId = 'C2' AND SKU = '000420360'),
        @C2b VARCHAR(20) = (SELECT CASE WHEN A.LineSt = B.LineSt THEN 'unchanged' ELSE CONCAT(B.LineSt, '->', A.LineSt) END
                            FROM @Out A JOIN @Out B ON B.CaseId = 'B' AND B.Host = A.Host AND B.SKU = A.SKU WHERE A.CaseId = 'C2' AND A.SKU = '000200040'),
        @C2o VARCHAR(20) = (SELECT TOP 1 CASE WHEN A.OrderSt IN ('OL', 'OZ', 'OX') THEN CONCAT('closed ', A.OrderSt) ELSE 'open' END FROM @Out A WHERE A.CaseId = 'C2'),
        @C2r VARCHAR(50) = (SELECT MAX(Reason) FROM @Out WHERE CaseId = 'C2'),
        @C3 VARCHAR(100) = (SELECT STRING_AGG(CONCAT(Host, ' ', OrderSt, ' ', LineSt), ',') WITHIN GROUP (ORDER BY Host, SKU) FROM @Out WHERE CaseId = 'C3' AND Host IN ('ZZC-3A', 'ZZC-3B')),
        @C3x VARCHAR(20) = (SELECT CASE WHEN COUNT(*) > 0 AND SUM(CASE WHEN A.LineSt = B.LineSt AND A.OrderSt = B.OrderSt THEN 0 ELSE 1 END) = 0 THEN 'unchanged' ELSE 'changed' END
                            FROM @Out A JOIN @Out B ON B.CaseId = 'B' AND B.Host = A.Host AND B.SKU = A.SKU WHERE A.CaseId = 'C3' AND A.Host = 'ZZC-3X'),
        @C4 NVARCHAR(100) = (SELECT CONCAT([Status], ' ', LEFT(Msg, 16)) FROM @Msg WHERE CaseId = 'C4'),
        @C5a NVARCHAR(100) = (SELECT CONCAT([Status], ' ', LEFT(Msg, 19)) FROM @Msg WHERE CaseId = 'C5a'),
        @C5b NVARCHAR(100) = (SELECT CONCAT([Status], ' ', LEFT(Msg, 19)) FROM @Msg WHERE CaseId = 'C5b'),
        @Left INT = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZC-%');
EXEC #TS_Check 'C1 by HostOrderId, not in wave -> order OL, both lines IC', 'OL IC,IC', @C1;
EXEC #TS_Check 'C6 reason stored (C1)', 'store closed', @C1r;
EXEC #TS_Check 'C2 in wave: line A not marked -> short closed IC', 'IC', @C2a;
EXEC #TS_Check 'C2 in wave: line B fully marked -> unchanged (finishing)', 'unchanged', @C2b;
EXEC #TS_Check 'C2 order stays open', 'open', @C2o;
EXEC #TS_Check 'C6 reason stored (C2)', 'slot over', @C2r;
EXEC #TS_Check 'C3 slot written differently -> 3A / 3B OL, lines IC', 'ZZC-3A OL IC,ZZC-3A OL IC,ZZC-3B OL IC,ZZC-3B OL IC', @C3;
EXEC #TS_Check 'C3 order of another slot untouched', 'unchanged', @C3x;
EXEC #TS_Check 'C4 no filter -> Status 0 Nothing to close', '0 Nothing to close', @C4;
EXEC #TS_Check 'C5 unknown order -> Status 0 No open order found', '0 No open order found', @C5a;
EXEC #TS_Check 'C5 order already closed -> Status 0 No open order found', '0 No open order found', @C5b;
EXEC #TS_Check 'no test orders left after rollback', 0, @Left;
GO
:r _common\_end.sql
