-- Test    : DMSR pallet whose move to GTP fails is taken back (DMSR-F1); line closes when the rest is picked, new order skips failed pallets for 4 h (DMSR-F2)
-- Area    : dms_repl
-- Type    : REAL
-- Ref     : DMSR-F1 / DMSR-F2 (SQL\V3\DMSR-F1-F2_Failed_Move_Close_and_Skip.sql)
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\v3\test_v3_dmsr_failed_move.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test: DMSR-F1 / DMSR-F2 (SQL\V3\DMSR-F1-F2_Failed_Move_Close_and_Skip.sql) - DMSR pallet whose move to GTP fails.
   V3 test copy only, after tests\v3\00_V3_TestData.sql. REAL runs (Observer + scheduler own their transactions) -> restore after.
   Run with sqlcmd -I, once with the old code and once with the new code. Edge simulated with its real procedures.
   Data: SKU 34 (000210020), CPD 100, DMS slotting Min x1 / Max x3 -> Min 100, Max 300. Pallets of 2 totes x 50 = 100,
         batch dates A < B < C < D (FEFO order A, B, C, D).
     Y1 scheduler -> DMSR order 300 -> pallets A, B, C marked, commands.
     Y2 A dropped at GTP (OP); the moves of B and C are lost (command removed, as ASRS_Edge_HUCommands_Delete); tasks aged 15 min;
        scheduler. NEW: B, C taken back (SI, dispatch rows gone, log rows), line still open (A still at GTP).  OLD: B, C stay RO.
     Y3 A's totes picked at GTP (A leaves, 100 credited); scheduler.
        NEW: line IC, order OL, wave WL; new DMSR order with pallet D only (B, C skipped: failed < 4 h).
        OLD: order / wave stay open, line counted as on the way -> no new order.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
-- pallet with @Totes totes; @HA = 1 -> in an HA location (logical zone 4), else a bulk location on level 1, aisle >= 2
CREATE OR ALTER PROCEDURE #MakePallet
    @SKUId INT, @Batch VARCHAR(30), @BatchDate DATETIME, @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40), @HA BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT, @HU BIGINT;
    SELECT TOP 1 @Loc = SL.LocationId
    FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Deep > 0 AND SL.[Level] = 1
      AND ((@HA = 1 AND SL.Ref_LogicalZoneId = 4) OR (@HA = 0 AND SL.Ref_LogicalZoneId IS NULL AND SL.Ref_AisleId >= 2))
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
-- run the Observer until the pallet has its command (one move per lift at a time)
CREATE OR ALTER PROCEDURE #GetCommand @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HU BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = @Barcode), @i INT = 0;
    WHILE @i < 3 AND NOT EXISTS (SELECT 1 FROM ASRS_HUCommands WHERE Ref_HU_EntryId = @HU)
    BEGIN
        EXEC dbo.ASRS_Job_StoreOutPalletObserver;
        SET @i += 1;
    END
END
GO
-- Edge: start -> pick-up 'TO' -> @End: 'SI' at the target (R move) or 'OP' at the GTP station (O move) -> command done
CREATE OR ALTER PROCEDURE #EdgeMove @Barcode VARCHAR(40), @End VARCHAR(2)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HU BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = @Barcode), @Seq BIGINT, @To VARCHAR(25);
    DECLARE @R TABLE (Msg NVARCHAR(500), [Status] INT);
    EXEC #GetCommand @Barcode;
    SELECT TOP 1 @Seq = SequenceNo, @To = LTRIM(RTRIM(ToLocationId)) FROM ASRS_HUCommands WHERE Ref_HU_EntryId = @HU ORDER BY SequenceNo DESC;
    IF @Seq IS NULL BEGIN SELECT 'EdgeMove' T, @Barcode Pallet, 'NO COMMAND' R; RETURN; END
    INSERT INTO @R EXEC dbo.ASRS_HUCommands_Update @Sequence = @Seq, @Ref_HUEntryID = @HU, @Status = 1, @UpdateType = 'Status';
    EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @HU, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
    IF @End = 'SI'
    BEGIN
        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @HU, @Status = 'SI', @Remark = 'test store-in', @UserId = 1, @LocationId = @To;
        UPDATE ASRS_StorageLocation SET Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC') WHERE LocationId = @To AND Ref_HUEntryId = @HU;
    END
    ELSE
        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @HU, @Status = 'OP', @Remark = 'test at GTP', @UserId = 1;
    INSERT INTO @R EXEC dbo.ASRS_HUCommands_Update @Sequence = @Seq, @Ref_HUEntryID = @HU, @Status = 2, @UpdateType = 'Status';
END
GO
-- per pallet of an order: pallet / task state + line, order, wave state
CREATE OR ALTER PROCEDURE #Show @T VARCHAR(14), @Host VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Ord BIGINT = (SELECT StoreOutOrderId FROM ASRS_StoreOut_Order WHERE HostOrderId = @Host);
    DECLARE @Wave BIGINT = (SELECT MAX(Ref_WaveId) FROM ASRS_StoreOut_Wave_Orders WHERE Ref_StoreOutOrderId = @Ord);
    SELECT @T AS T, HE.HUBarcode AS Pallet, ST.Status AS HUStatus,
           CASE WHEN SL.Ref_LogicalZoneId = 4 THEN 'HA' WHEN SL.LocationId IS NOT NULL THEN 'bulk' ELSE 'out' END AS PalletAt,
           (SELECT MAX(TaskStatus) FROM ASRS_HA_Task T WHERE T.Ref_HUEntryId = HE.HUEntryId AND T.Ref_StoreOutOrderId = @Ord) AS Task,
           CASE WHEN D.DropedAtSOStationOn IS NOT NULL THEN 'delivered' WHEN D.PickedUpforSOOn IS NOT NULL THEN 'picked up' ELSE 'open' END AS Dispatch,
           (SELECT STRING_AGG(S.Status, ',') FROM ASRS_StoreOut_OrderItem I JOIN ASRS_Master_Status S ON S.StatusId = I.Ref_StatusId
             WHERE I.Ref_StoreOutOrderId = @Ord) AS Lines,
           (SELECT CONCAT(SUM(WS.ExecutedSOQty), '/', SUM(WS.ExecutionQty)) FROM ASRS_StoreOut_Wave_SKU WS WHERE WS.Ref_StoreOutOrdertId = @Ord) AS [Done/Exec],
           (SELECT S.Status FROM ASRS_StoreOut_Order O JOIN ASRS_Master_Status S ON S.StatusId = O.Ref_StatusId WHERE O.StoreOutOrderId = @Ord) AS OrderSt,
           @Wave AS Wave,
           (SELECT S.Status FROM ASRS_StoreOut_Wave W JOIN ASRS_Master_Status S ON S.StatusId = W.Ref_StatusId WHERE W.WaveId = @Wave) AS WaveSt,
           (SELECT CONVERT(VARCHAR(19), CompletedOn, 120) FROM ASRS_StoreOut_Wave WHERE WaveId = @Wave) AS WaveCompletedOn
    FROM ASRS_StoreOut_Pallet_DispatchDetail D
    JOIN HU_Entry HE ON HE.HUEntryId = D.Ref_HUEntryId
    JOIN ASRS_Master_Status ST ON ST.StatusId = HE.Ref_StatusId
    LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = HE.StorageLocation AND SL.Ref_HUEntryId = HE.HUEntryId
    WHERE D.Ref_StoreOutOrdertId = @Ord
    ORDER BY HE.HUBarcode;
    IF @@ROWCOUNT = 0
        SELECT @T AS T, 'no dispatch rows' AS Pallet,
               (SELECT S.Status FROM ASRS_StoreOut_Order O JOIN ASRS_Master_Status S ON S.StatusId = O.Ref_StatusId WHERE O.StoreOutOrderId = @Ord) AS OrderSt,
               @Wave AS Wave,
               (SELECT S.Status FROM ASRS_StoreOut_Wave W JOIN ASRS_Master_Status S ON S.StatusId = W.Ref_StatusId WHERE W.WaveId = @Wave) AS WaveSt;
END
GO
-- DMSR orders of the test SKU: lines, pallets
CREATE OR ALTER PROCEDURE #Orders @T VARCHAR(14)
AS
SELECT @T AS T, O.HostOrderId, S.[Status] AS OrderSt, SI.[Status] AS LineSt, I.ExecutionQty,
       (SELECT STRING_AGG(HE.HUBarcode, ',') WITHIN GROUP (ORDER BY HE.HUBarcode) FROM ASRS_StoreOut_HUMarking_HUAllocation A
         JOIN HU_Entry HE ON HE.HUEntryId = A.Ref_HUEntryId WHERE A.Ref_StoreOutOrderItemId = I.StoreOutOrderItemId) AS Pallets,
       (SELECT S2.[Status] FROM ASRS_StoreOut_Wave_Orders WO JOIN ASRS_StoreOut_Wave W ON W.WaveId = WO.Ref_WaveId
         JOIN ASRS_Master_Status S2 ON S2.StatusId = W.Ref_StatusId WHERE WO.Ref_StoreOutOrderId = O.StoreOutOrderId) AS WaveSt
FROM ASRS_StoreOut_Order O
JOIN ASRS_StoreOut_OrderItem I ON I.Ref_StoreOutOrderId = O.StoreOutOrderId
JOIN ASRS_Master_Status S ON S.StatusId = O.Ref_StatusId
JOIN ASRS_Master_Status SI ON SI.StatusId = I.Ref_StatusId
WHERE O.Ref_StoreOutRequestType = 'DMSR' AND I.Ref_SKUId = 34 AND EXISTS (SELECT 1 FROM ASRS_StoreOut_HUMarking_HUAllocation A JOIN HU_Entry HE ON HE.HUEntryId = A.Ref_HUEntryId WHERE A.Ref_StoreOutOrderItemId = I.StoreOutOrderItemId AND HE.HUBarcode LIKE 'TST-DF-%')
ORDER BY O.StoreOutOrderId;
GO
CREATE OR ALTER PROCEDURE #Pallets @T VARCHAR(14)
AS
SELECT @T AS T, HE.HUBarcode AS Pallet, ST.[Status] AS HUStatus,
       (SELECT COUNT(*) FROM ASRS_StoreOut_Pallet_DispatchDetail D WHERE D.Ref_HUEntryId = HE.HUEntryId AND D.DropedAtSOStationOn IS NULL) AS OpenDispatch,
       (SELECT COUNT(*) FROM ASRS_HUCommands C WHERE C.Ref_HU_EntryId = HE.HUEntryId) AS Cmds,
       (SELECT STRING_AGG(CONCAT(E.ItemType, ':', E.Decision, CASE WHEN E.ClosedOn IS NULL THEN ' open' ELSE ' closed' END), ', ')
          FROM ASRS_StoreOut_ExceptionLog E WHERE E.HUEntryId = HE.HUEntryId) AS ExcLog,
       (SELECT COUNT(*) FROM HU_Transaction_Log L WHERE L.Ref_HUEntryId = HE.HUEntryId AND L.TransactionName = 'DMSR move failed') AS LogRows
FROM HU_Entry HE JOIN ASRS_Master_Status ST ON ST.StatusId = HE.Ref_StatusId
WHERE HE.HUBarcode IN ('TST-DF-A', 'TST-DF-B', 'TST-DF-C', 'TST-DF-D') ORDER BY HE.HUBarcode;
GO
CREATE OR ALTER PROCEDURE #LoseMove @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    EXEC #GetCommand @Barcode;
    DELETE FROM ASRS_HUCommands WHERE Ref_HU_EntryId = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = @Barcode);
END
GO
PRINT '=== SETUP (test copy): other waves closed, markings off, leftover commands removed, DMS replenishment for SKU 34 only';
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
DELETE FROM ASRS_HUCommands;
UPDATE ASRS_Master_PhysicalZone SET ReshuffleStrategy = 'RETURN_TO_ORIGINAL'
WHERE ZoneId = 1 AND ISNULL(ReshuffleStrategy, '') NOT IN ('RETURN_TO_ORIGINAL', 'RELOCATE_NEAREST_EMPTY');
UPDATE I SET Ref_StatusId = dbo.ASRS_StatusId_Get('IX') FROM ASRS_StoreOut_OrderItem I JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId
WHERE O.Ref_StoreOutRequestType = 'DMSR';
UPDATE ASRS_StoreOut_Order SET Ref_StatusId = dbo.ASRS_StatusId_Get('OX') WHERE Ref_StoreOutRequestType = 'DMSR';
UPDATE ASRS_Master_Replenishment SET MinLevelMultiplier = 1, MaxLevelMultiplier = 3, IsActive = 1 WHERE ReplenishmentType = 'DMS';
UPDATE ASRS_Master_Slotting SET IsActive = 0 WHERE SlotType = 'DMS';
IF EXISTS (SELECT 1 FROM ASRS_Master_Slotting WHERE SlotType = 'DMS' AND Ref_SKUId = 34)
    UPDATE ASRS_Master_Slotting SET IsActive = 1, MinQtyOverride = NULL, MaxQtyOverride = NULL WHERE SlotType = 'DMS' AND Ref_SKUId = 34;
ELSE
    INSERT INTO ASRS_Master_Slotting (SlotType, Ref_SKUId, IsActive) VALUES ('DMS', 34, 1);
UPDATE ASRS_Master_SKU SET DailyConsumptionQty = 100 WHERE SKUId = 34;
EXEC #MakePallet 34, 'B-DFA', '2026-01-01', 2, 50, 'TST-DF-A';
EXEC #MakePallet 34, 'B-DFB', '2026-01-02', 2, 50, 'TST-DF-B';
EXEC #MakePallet 34, 'B-DFC', '2026-01-03', 2, 50, 'TST-DF-C';
EXEC #MakePallet 34, 'B-DFD', '2026-01-04', 2, 50, 'TST-DF-D';
SELECT 'SETUP' T, OBJECT_ID('dbo.ASRS_StoreOUT_DMSR_FailedMove_Close') AS NewProc, (SELECT COUNT(*) FROM ASRS_View_DMS_SKUSlotting) AS SlottingRows;
-- suite: tables for the checks (filled from #Orders / #Pallets)
CREATE TABLE #TS_FMC_O (T VARCHAR(14), HostOrderId VARCHAR(60), OrderSt VARCHAR(5), LineSt VARCHAR(5), ExecutionQty INT, Pallets VARCHAR(400), WaveSt VARCHAR(5));
CREATE TABLE #TS_FMC_P (T VARCHAR(14), Pallet VARCHAR(40), HUStatus VARCHAR(5), OpenDispatch INT, Cmds INT, ExcLog VARCHAR(400), LogRows INT);
GO
PRINT '=== Y1: scheduler -> DMSR order 300 -> A, B, C marked + commands';
EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1;
EXEC #GetCommand 'TST-DF-A';
EXEC #Orders 'Y1-order';
EXEC #Pallets 'Y1-pallets';
INSERT #TS_FMC_O EXEC #Orders 'Y1'; INSERT #TS_FMC_P EXEC #Pallets 'Y1';
DECLARE @V NVARCHAR(400);
SET @V = (SELECT CONCAT(COUNT(*), ' order: ', MAX(ExecutionQty), ' ', MAX(Pallets)) FROM #TS_FMC_O WHERE T = 'Y1');
EXEC #TS_Check 'Y1 one DMSR order 300 with A, B, C', '1 order: 300 TST-DF-A,TST-DF-B,TST-DF-C', @V;
SET @V = (SELECT STRING_AGG(CONCAT(Pallet, ':', HUStatus), ',') WITHIN GROUP (ORDER BY Pallet) FROM #TS_FMC_P WHERE T = 'Y1');
EXEC #TS_Check 'Y1 A, B, C marked (RO), D not', 'TST-DF-A:RO,TST-DF-B:RO,TST-DF-C:RO,TST-DF-D:SI', @V;
GO
PRINT '=== Y2: A dropped at GTP, moves of B and C lost, tasks aged 15 min, scheduler';
EXEC #EdgeMove 'TST-DF-A', 'OP';
EXEC #LoseMove 'TST-DF-B';
EXEC #LoseMove 'TST-DF-C';
UPDATE A SET ClosedOn = DATEADD(MINUTE, -15, ClosedOn)
FROM ASRS_StoreOut_HUMarking_HUAllocation A JOIN HU_Entry HE ON HE.HUEntryId = A.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-DF-%' AND A.IsTasked = 1;
EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1;
EXEC #Orders 'Y2-order';
EXEC #Pallets 'Y2-pallets';
INSERT #TS_FMC_O EXEC #Orders 'Y2'; INSERT #TS_FMC_P EXEC #Pallets 'Y2';
DECLARE @V NVARCHAR(400);
SET @V = (SELECT STRING_AGG(CONCAT(Pallet, ':', HUStatus, ' disp ', OpenDispatch, ' log ', LogRows), ',') WITHIN GROUP (ORDER BY Pallet) FROM #TS_FMC_P WHERE T = 'Y2' AND Pallet IN ('TST-DF-B', 'TST-DF-C'));
EXEC #TS_Check 'Y2 B, C taken back (SI, dispatch rows gone, 1 log row each)', 'TST-DF-B:SI disp 0 log 1,TST-DF-C:SI disp 0 log 1', @V;
SET @V = (SELECT MAX(LineSt) FROM #TS_FMC_O WHERE T = 'Y2');
EXEC #TS_Check 'Y2 line still open (A still at GTP)', 'IS', @V;
GO
PRINT '=== Y3: A totes picked at GTP (A leaves), scheduler -> order closed short? new order with which pallet?';
DECLARE @R TABLE (Msg NVARCHAR(500), [Status] INT, ChildHUEntryId BIGINT, ParentHUEntryId BIGINT, RemainingChildCount INT, ZoneId INT, HUStatus VARCHAR(5));
BEGIN TRY INSERT INTO @R EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = N'{"HUBarcode":"TST-DF-A-T1","UserId":1,"StationId":3}'; END TRY
BEGIN CATCH SELECT 'Y3 pick error' T, ERROR_MESSAGE() R; END CATCH
BEGIN TRY INSERT INTO @R EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = N'{"HUBarcode":"TST-DF-A-T2","UserId":1,"StationId":3}'; END TRY
BEGIN CATCH SELECT 'Y3 pick error' T, ERROR_MESSAGE() R; END CATCH
SELECT 'Y3-picks' T, LEFT(Msg, 60) Msg, [Status], HUStatus FROM @R;
EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1;
EXEC #Orders 'Y3-order';
EXEC #Pallets 'Y3-pallets';
SELECT TOP 3 'Y3-runlog' T, RunId, RunStatus, LEFT([Message], 230) AS Msg FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS' ORDER BY RunId DESC;
INSERT #TS_FMC_O EXEC #Orders 'Y3';
DECLARE @V NVARCHAR(400), @N INT;
SET @V = (SELECT CONCAT(LineSt, ' ', OrderSt, ' ', WaveSt) FROM #TS_FMC_O WHERE T = 'Y3' AND Pallets LIKE '%TST-DF-A%');
EXEC #TS_Check 'Y3 first order: line IC, order OL, wave WL', 'IC OL WL', @V;
SET @N = (SELECT COUNT(*) FROM #TS_FMC_O WHERE T = 'Y3');
SET @V = (SELECT MAX(Pallets) FROM #TS_FMC_O WHERE T = 'Y3' AND Pallets NOT LIKE '%TST-DF-A%');
EXEC #TS_Check 'Y3 a new DMSR order is made', 2, @N;
EXEC #TS_Check 'Y3 new order uses pallet D only (B, C skipped: failed < 4 h)', 'TST-DF-D', @V;
GO
:r _common\_end.sql
