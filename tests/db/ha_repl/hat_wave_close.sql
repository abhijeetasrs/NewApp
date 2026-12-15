-- Test    : HAT wave is completed (WZ) only when all its pallets are stored in HA; a lost pallet closes it short (WL)
-- Area    : ha_repl
-- Type    : REAL
-- Ref     : HAT wave close 2026-12-09 (P8 ASRS_HA_Task_Sync)
-- Owner   : Abhijeet            Created: 09-12-2026
-- Was     : tests\v3\test_v3_hat_wave_close.sql
/* =====================================================================================
   Test: a HAT wave (store-out wave of the HA transfer order) is marked complete only when ALL its pallets are
   stored in HA (2026-12-09). V3 test copy only, after tests\v3\00_V3_TestData.sql. REAL runs (Observer owns its
   transaction) -> restore the test copy afterwards.
   Edge is simulated with its REAL procedures (as tests\test_07g_order_close.sql): ASRS_HUCommands_Update status 1
   -> ASRS_HU_Entry_Status_Add 'TO' (pick-up) -> 'SI' at the target -> ASRS_HUCommands_Update status 2.
   SKU 3 (A410124, class A). HA = logical zone 4.
     W1 one HA wave needs 2 pallets -> P6 releases one HAT order / wave with both pallets
        a. pallet 1 stored in HA, P8 -> pallet 1 COMPLETED, its line IZ; order and HAT wave still OPEN
        b. pallet 2 stored in HA, P8 -> pallet 2 COMPLETED; order OZ, HAT wave WZ (complete), CompletedOn set
        c. P8 again -> nothing changes
     W2 same with 2 new pallets: pallet 1 stored, pallet 2's command lost (Edge cancel)
        P8 -> pallet 1 COMPLETED, pallet 2 FAILED; order OL, HAT wave WL (closed, short)
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MakePallet
    @SKUId INT, @Batch VARCHAR(30), @BatchDate DATETIME, @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT, @HU BIGINT;
    SELECT TOP 1 @Loc = SL.LocationId
    FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= 2 AND SL.[Level] = 1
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
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, TotalEachesQty, ArticleQty, Qty, InitialQTY, PickedQTY, IsHold, CreatedOn, CreatedBy)
        VALUES (@Tote, @SKUId, @Batch, @BatchDate, @QtyPerTote, 1, @QtyPerTote, @QtyPerTote, 0, 0, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
-- Edge with its real procedures: start -> pick-up 'TO' -> store-in 'SI' at the target -> command done
CREATE OR ALTER PROCEDURE #EdgeMove @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HU BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = @Barcode), @Seq BIGINT, @To VARCHAR(25);
    DECLARE @R TABLE (Msg NVARCHAR(500), [Status] INT);
    DECLARE @i INT = 0;
    -- the Observer gives one move per lift at a time: run it again until this pallet has its command
    WHILE @i < 3 AND NOT EXISTS (SELECT 1 FROM ASRS_HUCommands WHERE Ref_HU_EntryId = @HU)
    BEGIN
        EXEC dbo.ASRS_Job_StoreOutPalletObserver;
        SET @i += 1;
    END
    SELECT TOP 1 @Seq = SequenceNo, @To = LTRIM(RTRIM(ToLocationId)) FROM ASRS_HUCommands WHERE Ref_HU_EntryId = @HU ORDER BY SequenceNo DESC;
    IF @Seq IS NULL BEGIN SELECT 'EdgeMove' T, @Barcode Pallet, 'NO COMMAND' R; RETURN; END
    INSERT INTO @R EXEC dbo.ASRS_HUCommands_Update @Sequence = @Seq, @Ref_HUEntryID = @HU, @Status = 1, @UpdateType = 'Status';
    EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @HU, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
    EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @HU, @Status = 'SI', @Remark = 'test store-in', @UserId = 1, @LocationId = @To;
    UPDATE ASRS_StorageLocation SET Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC') WHERE LocationId = @To AND Ref_HUEntryId = @HU;
    INSERT INTO @R EXEC dbo.ASRS_HUCommands_Update @Sequence = @Seq, @Ref_HUEntryID = @HU, @Status = 2, @UpdateType = 'Status';
END
GO
-- per pallet of the HAT wave of a test HA wave + the HAT order / wave status
CREATE OR ALTER PROCEDURE #Show @T VARCHAR(12), @HostWave VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @T AS T, HE.HUBarcode AS Pallet, T.TaskStatus, M.MarkStatus, ST.Status AS HUStatus,
           CASE WHEN SL.Ref_LogicalZoneId = 4 THEN 'HA' WHEN SL.LocationId IS NULL THEN 'moving' ELSE 'bulk' END AS PalletAt,
           (SELECT COUNT(*) FROM HU_Entry C WHERE C.ParentHUEntryId = HE.HUEntryId AND EXISTS
               (SELECT 1 FROM ASRS_HUCommands X WHERE X.Ref_HU_EntryId = HE.HUEntryId)) * 0
             + (SELECT COUNT(*) FROM ASRS_HUCommands X WHERE X.Ref_HU_EntryId = HE.HUEntryId) AS Cmds,
           (SELECT STRING_AGG(S.Status, ',') FROM ASRS_StoreOut_OrderItem I JOIN ASRS_Master_Status S ON S.StatusId = I.Ref_StatusId
             WHERE I.Ref_StoreOutOrderId = T.Ref_StoreOutOrderId) AS OrderLines,
           O.HostOrderId AS HATOrder, OS.Status AS OrderSt, W.WaveId AS HATWave, WS.Status AS WaveSt,
           CONVERT(VARCHAR(19), W.CompletedOn, 120) AS WaveCompletedOn
    FROM ASRS_HA_Task T
    JOIN ASRS_HA_Wave HW ON HW.HAWaveId = T.Ref_HAWaveId AND HW.HostWaveId = @HostWave
    JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
    JOIN ASRS_Master_Status ST ON ST.StatusId = HE.Ref_StatusId
    LEFT JOIN ASRS_HA_PalletMark M ON M.Ref_HATaskId = T.HATaskId
    LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = HE.StorageLocation AND SL.Ref_HUEntryId = HE.HUEntryId
    LEFT JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = T.Ref_StoreOutOrderId
    LEFT JOIN ASRS_Master_Status OS ON OS.StatusId = O.Ref_StatusId
    OUTER APPLY (SELECT TOP 1 WO.Ref_WaveId FROM ASRS_StoreOut_Wave_Orders WO WHERE WO.Ref_StoreOutOrderId = T.Ref_StoreOutOrderId ORDER BY WO.Ref_WaveId DESC) WX
    LEFT JOIN ASRS_StoreOut_Wave W ON W.WaveId = WX.Ref_WaveId
    LEFT JOIN ASRS_Master_Status WS ON WS.StatusId = W.Ref_StatusId
    ORDER BY HE.HUBarcode;
END
GO
-- for the checks: tasks 'P1:STATUS,P2:STATUS' (pallet suffix), HAT order status, HAT wave status (+ '+done' when CompletedOn set)
CREATE OR ALTER PROCEDURE #State @HostWave VARCHAR(30), @Tasks NVARCHAR(400) OUTPUT, @OrderSt VARCHAR(10) OUTPUT, @WaveSt VARCHAR(20) OUTPUT,
                                 @Orders INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Tasks = STRING_AGG(CONCAT(RIGHT(HE.HUBarcode, 2), ':', T.TaskStatus), ',') WITHIN GROUP (ORDER BY HE.HUBarcode),
           @Orders = COUNT(DISTINCT T.Ref_StoreOutOrderId)
    FROM ASRS_HA_Task T JOIN ASRS_HA_Wave HW ON HW.HAWaveId = T.Ref_HAWaveId AND HW.HostWaveId = @HostWave
    JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId;
    SELECT TOP 1 @OrderSt = OS.Status, @WaveSt = CONCAT(WS.Status, CASE WHEN W.CompletedOn IS NOT NULL THEN '+done' END)
    FROM ASRS_HA_Task T JOIN ASRS_HA_Wave HW ON HW.HAWaveId = T.Ref_HAWaveId AND HW.HostWaveId = @HostWave
    LEFT JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = T.Ref_StoreOutOrderId
    LEFT JOIN ASRS_Master_Status OS ON OS.StatusId = O.Ref_StatusId
    OUTER APPLY (SELECT TOP 1 WO.Ref_WaveId FROM ASRS_StoreOut_Wave_Orders WO WHERE WO.Ref_StoreOutOrderId = T.Ref_StoreOutOrderId ORDER BY WO.Ref_WaveId DESC) WX
    LEFT JOIN ASRS_StoreOut_Wave W ON W.WaveId = WX.Ref_WaveId
    LEFT JOIN ASRS_Master_Status WS ON WS.StatusId = W.Ref_StatusId
    ORDER BY T.HATaskId;
END
GO
-- P6 + Observer (up to 3 runs, until every released pallet of the wave has a command)
CREATE OR ALTER PROCEDURE #ReleaseAndCommand @HostWave VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @i INT = 0;
    DECLARE @R TABLE (Msg NVARCHAR(1000), [Status] INT, LinesUpdated INT);
    EXEC dbo.ASRS_HA_Plan_Ledger;
    EXEC dbo.ASRS_HA_Plan_Release;
    WHILE @i < 3 AND EXISTS (SELECT 1 FROM ASRS_HA_Task T JOIN ASRS_HA_Wave HW ON HW.HAWaveId = T.Ref_HAWaveId AND HW.HostWaveId = @HostWave
                             WHERE NOT EXISTS (SELECT 1 FROM ASRS_HUCommands C WHERE C.Ref_HU_EntryId = T.Ref_HUEntryId))
    BEGIN
        EXEC dbo.ASRS_Job_StoreOutPalletObserver;
        SET @i += 1;
    END
    EXEC dbo.ASRS_HA_Task_Sync;
END
GO
PRINT '=== SETUP (test copy): other HA waves closed, other store-out waves closed, markings off';
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
DELETE FROM ASRS_HUCommands;   -- leftover V3 commands (e.g. 07-Dec, never started) hold the Observer's lift capacity
UPDATE ASRS_Master_PhysicalZone SET ReshuffleStrategy = 'RETURN_TO_ORIGINAL'
WHERE ZoneId = 1 AND ISNULL(ReshuffleStrategy, '') NOT IN ('RETURN_TO_ORIGINAL', 'RELOCATE_NEAREST_EMPTY');
GO

PRINT '=== W1: HA wave needs 2 pallets (180 eaches, pallets of 100) -> one HAT order / wave with 2 pallets';
EXEC #MakePallet 3, 'B-HW1', '2026-01-01', 2, 50, 'TST-HW1-P1';
EXEC #MakePallet 3, 'B-HW1', '2026-01-01', 2, 50, 'TST-HW1-P2';
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-HW1","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"TST-HW1-O1","OrderSequence":1,"LineItems":[{"SKU":"A410124","OrderEaches":180}]}]}';
EXEC #ReleaseAndCommand 'TST-HW1';
PRINT '    released: expect 2 pallets, same HAT order / wave, tasks COMMANDED, pallets RO, wave open';
EXEC #Show 'W1-released', 'TST-HW1';
DECLARE @T NVARCHAR(400), @O VARCHAR(10), @W VARCHAR(20), @N INT, @X VARCHAR(30);
EXEC #State 'TST-HW1', @T OUTPUT, @O OUTPUT, @W OUTPUT, @N OUTPUT;
SET @T = REPLACE(REPLACE(@T, 'P2:ORDERED', 'P2:released'), 'P2:COMMANDED', 'P2:released');
EXEC #TS_Check 'W1 released: P1 COMMANDED, P2 released (ORDERED or COMMANDED)', 'P1:COMMANDED,P2:released', @T, 'Observer gives one move per lift at a time: P2 may wait ORDERED until P1 is done (test pallets share an aisle)';
EXEC #TS_Check 'W1 released: one HAT order for both pallets', 1, @N;
SET @X = CASE WHEN @W LIKE 'W[ZL]%' THEN @W ELSE 'open' END;
EXEC #TS_Check 'W1 released: HAT wave open', 'open', @X;
GO
PRINT '=== W1a: pallet 1 stored in HA, P8 -> expect P1 COMPLETED, P2 COMMANDED; order and HAT wave still OPEN';
EXEC #EdgeMove 'TST-HW1-P1';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Show 'W1a-1stored', 'TST-HW1';
DECLARE @T NVARCHAR(400), @O VARCHAR(10), @W VARCHAR(20), @X VARCHAR(30);
EXEC #State 'TST-HW1', @T OUTPUT, @O OUTPUT, @W OUTPUT;
SET @T = REPLACE(REPLACE(@T, 'P2:ORDERED', 'P2:not done'), 'P2:COMMANDED', 'P2:not done');
EXEC #TS_Check 'W1a P1 stored -> P1 COMPLETED, P2 not done (ORDERED or COMMANDED)', 'P1:COMPLETED,P2:not done', @T, 'P2 gets its command only when the lift is free (one move per lift)';
SET @X = CASE WHEN @O IN ('OZ', 'OL') THEN @O ELSE 'open' END;
EXEC #TS_Check 'W1a HAT order still open', 'open', @X;
SET @X = CASE WHEN @W LIKE 'W[ZL]%' THEN @W ELSE 'open' END;
EXEC #TS_Check 'W1a HAT wave still open', 'open', @X;
GO
PRINT '=== W1b: pallet 2 stored in HA, P8 -> expect both COMPLETED; order OZ, HAT wave WZ (complete), CompletedOn set';
EXEC #EdgeMove 'TST-HW1-P2';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Show 'W1b-2stored', 'TST-HW1';
DECLARE @T NVARCHAR(400), @O VARCHAR(10), @W VARCHAR(20);
EXEC #State 'TST-HW1', @T OUTPUT, @O OUTPUT, @W OUTPUT;
EXEC #TS_Check 'W1b both stored -> both COMPLETED', 'P1:COMPLETED,P2:COMPLETED', @T;
EXEC #TS_Check 'W1b HAT order OZ', 'OZ', @O;
EXEC #TS_Check 'W1b HAT wave WZ, CompletedOn set', 'WZ+done', @W;
GO
PRINT '=== W1c: P8 again -> expect no change';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Show 'W1c-again', 'TST-HW1';
DECLARE @T NVARCHAR(400), @O VARCHAR(10), @W VARCHAR(20), @S NVARCHAR(500);
EXEC #State 'TST-HW1', @T OUTPUT, @O OUTPUT, @W OUTPUT;
SET @S = CONCAT(@T, '|', @O, '|', @W);
EXEC #TS_Check 'W1c P8 again -> no change', 'P1:COMPLETED,P2:COMPLETED|OZ|WZ+done', @S;
GO

PRINT '=== W2: 2 more pallets; pallet 1 stored, pallet 2 command lost -> expect P1 COMPLETED, P2 FAILED, order OL, wave WL';
EXEC #MakePallet 3, 'B-HW2', '2026-01-02', 2, 50, 'TST-HW2-P1';
EXEC #MakePallet 3, 'B-HW2', '2026-01-02', 2, 50, 'TST-HW2-P2';
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-HW2","WaveSequence":2,"Priority":1,"Orders":[{"HostOrderId":"TST-HW2-O1","OrderSequence":1,"LineItems":[{"SKU":"A410124","OrderEaches":180}]}]}';
EXEC #ReleaseAndCommand 'TST-HW2';
EXEC #Show 'W2-released', 'TST-HW2';
GO
EXEC #EdgeMove 'TST-HW2-P1';
DECLARE @i INT = 0;   -- pallet 2 gets its command (Observer: one move per lift at a time), P8 -> COMMANDED
WHILE @i < 3 AND NOT EXISTS (SELECT 1 FROM ASRS_HUCommands WHERE Ref_HU_EntryId = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TST-HW2-P2'))
BEGIN
    EXEC dbo.ASRS_Job_StoreOutPalletObserver;
    SET @i += 1;
END
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Show 'W2-P2cmd', 'TST-HW2';
DELETE FROM ASRS_HUCommands WHERE Ref_HU_EntryId = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TST-HW2-P2');
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Show 'W2-after', 'TST-HW2';
DECLARE @T NVARCHAR(400), @O VARCHAR(10), @W VARCHAR(20);
EXEC #State 'TST-HW2', @T OUTPUT, @O OUTPUT, @W OUTPUT;
EXEC #TS_Check 'W2 P1 stored, P2 command lost -> P1 COMPLETED, P2 FAILED', 'P1:COMPLETED,P2:FAILED', @T;
EXEC #TS_Check 'W2 HAT order OL (short)', 'OL', @O;
SET @W = LEFT(@W, 2);
EXEC #TS_Check 'W2 HAT wave WL (closed short)', 'WL', @W;
GO
:r _common\_end.sql
