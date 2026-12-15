-- Test    : Qty change after the wave (ASRS_StoreOUT_Qty_Update): allowed while not marked / delivered, refused below marked or delivered, refused when wave done
-- Area    : order
-- Type    : ROLLBACK
-- Ref     : FSD-6.4 qty change after wave (SQL\V3\FSD-6.4_Qty_Change_After_Wave.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_fsd64_qty_change.sql
/* =====================================================================================
   Test FSD-6.4 (02-12-2026) - qty change after the wave, ASRS_StoreOUT_Qty_Update (SQL\V3\FSD-6.4_Qty_Change_After_Wave.sql)
   V3 test copy only, every case rolled back. DEF order, 1 line SKU 605 (000420360) qty 5; auto wave (no stock -> nothing marked).
     Q1 order not in a wave, 5 -> 8                 -> OK (as old)
     Q2 in a wave, nothing marked, 5 -> 8           -> OK, wave row 8 / pending +3, consolidation 8 / 8, short flag 1   (old: refused)
     Q3 in a wave, nothing marked, 8 -> 3           -> OK, pending 3                                                    (old: refused)
     Q4 in a wave, 4 marked: 5 -> 2                 -> refused "below the qty already marked (4)"; 5 -> 4 -> OK, pending 0, flag 0
     Q5 in a wave, 5 delivered: 5 -> 5              -> refused "not above the qty already delivered"
     Q6 wave completed (WZ): 5 -> 8                 -> refused
     Q7 in a wave, 5 -> 205, then a 4D pallet of 200 arrives + pending-marking retry -> the pallet is marked for the line
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MakePallet
    @SKUId INT, @Batch VARCHAR(30), @BatchDate DATETIME, @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40), @Level INT = 1
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT, @HU BIGINT;
    SELECT TOP 1 @Loc = SL.LocationId
    FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= 2 AND SL.[Level] = @Level
      AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay
                      AND X.Side = SL.Side AND X.[Zone] = SL.[Zone]
                      AND (X.Ref_HUEntryId IS NOT NULL OR X.Ref_InventoryStatusId <> 21 OR X.Ref_LocationConfigStatusId <> 26))
      AND NOT EXISTS (SELECT 1 FROM ASRS_Bay B WHERE B.IsLocked = 1 AND B.Ref_AisleId = SL.Ref_AisleId AND B.Bay = SL.Bay AND B.Side = SL.Side)
      AND NOT EXISTS (SELECT 1 FROM ASRS_Aisle A WHERE A.AisleId = SL.Ref_AisleId AND (A.IsHault = 1 OR A.Mode = 'RS'))
    ORDER BY SL.Ref_AisleId, SL.Bay, SL.Side, SL.Deep DESC;
    INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, CreatedOn, CreatedBy)
    VALUES (@Barcode, @Loc, 7, 0, 0, GETDATE(), 1, 1, GETDATE(), 1);
    SET @HU = SCOPE_IDENTITY();
    UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
    WHILE @t <= @Totes
    BEGIN
        INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
        VALUES (CONCAT(@Barcode, '-T', @t), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
        SET @Tote = SCOPE_IDENTITY();
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, TotalEachesQty, ArticleQty, Qty, InitialQTY, PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
        VALUES (@Tote, @SKUId, @Batch, @BatchDate, @QtyPerTote, 1, @QtyPerTote, @QtyPerTote, 0, 0, @QtyPerTote, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #Ord @Host VARCHAR(40), @Wave BIT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @j NVARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","StoreOutRequestType":"DEF",',
        '"LineItems":[{"SKU":"000420360","OrderQty":"5","Batch":"","IsHUQty":0,"LineItemSequence":1}]}]');
    CREATE TABLE #ZQ_OrdRes (Msg NVARCHAR(4000), [Status] INT);
    IF @Wave = 1 EXEC ASRS_StoreOUT_Order_Add @j, 1, NULL, 0, 1, 0;
    ELSE INSERT INTO #ZQ_OrdRes EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0;
END
GO
CREATE OR ALTER PROCEDURE #Q @Case VARCHAR(5), @Host VARCHAR(40), @Qty INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Item BIGINT = (SELECT TOP 1 I.StoreOutOrderItemId FROM ASRS_StoreOut_OrderItem I JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId WHERE O.HostOrderId = @Host);
    CREATE TABLE #QR (Msg NVARCHAR(500), [Status] INT);
    INSERT INTO #QR EXEC ASRS_StoreOUT_Qty_Update @Item, @Qty, 'test', 1;
    INSERT INTO #QX
    SELECT @Case, @Qty, (SELECT TOP 1 [Status] FROM #QR), LEFT((SELECT TOP 1 Msg FROM #QR), 110), I.ExecutionQty,
           W.ExecutionQty, W.PendigQty, W.IsShortStock, C.Wave_Qty, C.Pending_Qty, C.Mark_Qty
    FROM ASRS_StoreOut_OrderItem I
    LEFT JOIN ASRS_StoreOut_Wave_SKU W ON W.Ref_StoreOutOrderItemId = I.StoreOutOrderItemId
    LEFT JOIN ASRS_StoreOut_Wave_SKU_Consolidation C ON C.Ref_StoreOutWaveSKUID = W.StoreOutWaveSKUID
    WHERE I.StoreOutOrderItemId = @Item;
END
GO
CREATE TABLE #QX (CaseId VARCHAR(5), NewQty INT, St INT, Msg NVARCHAR(110), LineQty INT, WaveQty INT, WavePending INT, Short BIT, ConsQty INT, ConsPending INT, ConsMarked INT);
DECLARE @K TABLE (CaseId VARCHAR(5), NewQty INT, St INT, Msg NVARCHAR(110), LineQty INT, WaveQty INT, WavePending INT, Short BIT, ConsQty INT, ConsPending INT, ConsMarked INT);

BEGIN TRAN; UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
EXEC #Ord 'ZZQ-1', 0; EXEC #Q 'Q1', 'ZZQ-1', 8;
INSERT INTO @K SELECT * FROM #QX; ROLLBACK;

BEGIN TRAN; UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
EXEC #Ord 'ZZQ-2', 1; EXEC #Q 'Q2', 'ZZQ-2', 8; EXEC #Q 'Q3', 'ZZQ-2', 3;
INSERT INTO @K SELECT * FROM #QX; ROLLBACK;

BEGIN TRAN; UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
EXEC #Ord 'ZZQ-4', 1;
UPDATE C SET Pending_Qty = C.Wave_Qty - 4, Mark_Qty = 4 FROM ASRS_StoreOut_Wave_SKU_Consolidation C JOIN ASRS_StoreOut_Wave_SKU W ON W.StoreOutWaveSKUID = C.Ref_StoreOutWaveSKUID
JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = W.Ref_StoreOutOrdertId WHERE O.HostOrderId = 'ZZQ-4';
EXEC #Q 'Q4a', 'ZZQ-4', 2; EXEC #Q 'Q4b', 'ZZQ-4', 4;
INSERT INTO @K SELECT * FROM #QX; ROLLBACK;

BEGIN TRAN; UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
EXEC #Ord 'ZZQ-5', 1;
UPDATE C SET Pending_Qty = 0, Mark_Qty = 5 FROM ASRS_StoreOut_Wave_SKU_Consolidation C JOIN ASRS_StoreOut_Wave_SKU W ON W.StoreOutWaveSKUID = C.Ref_StoreOutWaveSKUID
JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = W.Ref_StoreOutOrdertId WHERE O.HostOrderId = 'ZZQ-5';
UPDATE W SET ExecutedSOQty = 5, PendigQty = 0 FROM ASRS_StoreOut_Wave_SKU W JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = W.Ref_StoreOutOrdertId WHERE O.HostOrderId = 'ZZQ-5';
EXEC #Q 'Q5', 'ZZQ-5', 5;
INSERT INTO @K SELECT * FROM #QX; ROLLBACK;

BEGIN TRAN; UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
EXEC #Ord 'ZZQ-6', 1;
UPDATE WV SET Ref_StatusId = dbo.ASRS_StatusId_Get('WZ') FROM ASRS_StoreOut_Wave WV JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_WaveId = WV.WaveId
JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = WO.Ref_StoreOutOrderId WHERE O.HostOrderId = 'ZZQ-6';
EXEC #Q 'Q6', 'ZZQ-6', 8;
INSERT INTO @K SELECT * FROM #QX; ROLLBACK;

BEGIN TRAN; UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
EXEC #Ord 'ZZQ-7', 1;
EXEC #Q 'Q7a', 'ZZQ-7', 205;
EXEC #MakePallet 605, 'Q7', '2025-06-01', 4, 50, 'ZZQ-P7', 1;
DECLARE @WS VARCHAR(10) = (SELECT TOP 1 S.[Status] FROM ASRS_StoreOut_Wave WV JOIN ASRS_Master_Status S ON S.StatusId = WV.Ref_StatusId
                           JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_WaveId = WV.WaveId JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = WO.Ref_StoreOutOrderId WHERE O.HostOrderId = 'ZZQ-7');
BEGIN TRY EXEC ASRS_StoreOUT_Wave_ShortStock_Retry @SKUId = 605, @UserId = 1, @ReturnResponse = 0; END TRY BEGIN CATCH PRINT CONCAT('Q7 retry error: ', ERROR_MESSAGE()); END CATCH
INSERT INTO #QX
SELECT 'Q7b', NULL, NULL, CONCAT('after retry, wave status ', @WS, ', marked pallets: ',
       (SELECT STRING_AGG(HE.HUBarcode, ',') FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId
        JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_WaveId = HM.Ref_WaveId JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = WO.Ref_StoreOutOrderId
        WHERE O.HostOrderId = 'ZZQ-7' AND HM.IsActive = 1)),
       I.ExecutionQty, W.ExecutionQty, W.PendigQty, W.IsShortStock, C.Wave_Qty, C.Pending_Qty, C.Mark_Qty
FROM ASRS_StoreOut_OrderItem I JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId
LEFT JOIN ASRS_StoreOut_Wave_SKU W ON W.Ref_StoreOutOrderItemId = I.StoreOutOrderItemId
LEFT JOIN ASRS_StoreOut_Wave_SKU_Consolidation C ON C.Ref_StoreOutWaveSKUID = W.StoreOutWaveSKUID
WHERE O.HostOrderId = 'ZZQ-7';
INSERT INTO @K SELECT * FROM #QX; IF @@TRANCOUNT > 0 ROLLBACK;

PRINT '=== Expect new: Q1 1 | Q2 1 wave 8 pending 8 cons 8/8 short 1 | Q3 1 pending 3 | Q4a 0 below marked (4) | Q4b 1 cons pending 0 short 0 | Q5 0 not above delivered | Q6 0 completed | Q7a 1 | Q7b ZZQ-P7 marked';
PRINT '=== Old code: Q1 1 | Q2..Q7a 0 "only before the wave is created" | Q7b nothing marked';
SELECT * FROM @K;
SELECT CASE WHEN EXISTS (SELECT 1 FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZQ-%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
DECLARE @Q1 VARCHAR(100) = (SELECT TOP 1 CONCAT(St, '') FROM @K WHERE CaseId = 'Q1'),
        @Q2 VARCHAR(100) = (SELECT TOP 1 CONCAT(St, ' wave ', WaveQty, ' pending ', WavePending, ' cons ', ConsQty, '/', ConsPending, ' short ', CAST(Short AS INT)) FROM @K WHERE CaseId = 'Q2'),
        @Q3 VARCHAR(100) = (SELECT TOP 1 CONCAT(St, ' pending ', WavePending) FROM @K WHERE CaseId = 'Q3'),
        @Q4a NVARCHAR(200) = (SELECT TOP 1 CONCAT(St, CASE WHEN Msg LIKE '%below the qty already marked%(4)%' THEN ' below marked (4)' ELSE ' ' + Msg END) FROM @K WHERE CaseId = 'Q4a'),
        @Q4b VARCHAR(100) = (SELECT TOP 1 CONCAT(St, ' cons pending ', ConsPending, ' short ', CAST(Short AS INT)) FROM @K WHERE CaseId = 'Q4b'),
        @Q5 NVARCHAR(200) = (SELECT TOP 1 CONCAT(St, CASE WHEN Msg LIKE '%not above the qty already delivered%' THEN ' not above delivered' ELSE ' ' + Msg END) FROM @K WHERE CaseId = 'Q5'),
        @Q6 VARCHAR(100) = (SELECT TOP 1 CONCAT(St, '') FROM @K WHERE CaseId = 'Q6'),
        @Q6m NVARCHAR(110) = (SELECT TOP 1 Msg FROM @K WHERE CaseId = 'Q6'),
        @Q7a VARCHAR(100) = (SELECT TOP 1 CONCAT(St, '') FROM @K WHERE CaseId = 'Q7a'),
        @Q7b NVARCHAR(200) = (SELECT TOP 1 CASE WHEN Msg LIKE '%ZZQ-P7%' THEN 'ZZQ-P7 marked' ELSE Msg END FROM @K WHERE CaseId = 'Q7b'),
        @Left INT = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZQ-%');
EXEC #TS_Check 'Q1 not in a wave 5 -> 8 -> OK', '1', @Q1;
EXEC #TS_Check 'Q2 in wave, nothing marked 5 -> 8 -> OK, wave 8, pending 8, cons 8/8, short 1', '1 wave 8 pending 8 cons 8/8 short 1', @Q2;
EXEC #TS_Check 'Q3 in wave 8 -> 3 -> OK, pending 3', '1 pending 3', @Q3;
EXEC #TS_Check 'Q4a 4 marked, 5 -> 2 -> refused below marked', '0 below marked (4)', @Q4a;
EXEC #TS_Check 'Q4b 4 marked, 5 -> 4 -> OK, cons pending 0, short 0', '1 cons pending 0 short 0', @Q4b;
EXEC #TS_Check 'Q5 5 delivered, 5 -> 5 -> refused', '0 not above delivered', @Q5;
EXEC #TS_Check 'Q6 wave completed (WZ) -> refused', '0', @Q6, @Q6m;
EXEC #TS_Check 'Q7a in wave 5 -> 205 -> OK', '1', @Q7a;
EXEC #TS_Check 'Q7b pallet arrives + retry -> pallet marked for the line', 'ZZQ-P7 marked', @Q7b;
EXEC #TS_Check 'no test orders left after rollback', 0, @Left;
GO
:r _common\_end.sql
