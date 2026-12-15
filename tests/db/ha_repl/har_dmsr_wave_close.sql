-- Test    : HAR orders/waves close when all pallets are back in bulk (P8 or sweep); DMSR orders/waves close only when the totes are credited at GTP
-- Area    : ha_repl
-- Type    : REAL
-- Ref     : HAR / DMSR wave close 2026-12-09; DEF-079 10-12-2026
-- Owner   : Abhijeet            Created: 09-12-2026
-- Was     : tests\v3\test_v3_har_dmsr_wave_close.sql
/* =====================================================================================
   Test: when are HAR and DMSR orders / waves closed? (2026-12-09). V3 test copy only, after tests\v3\00_V3_TestData.sql.
   REAL runs (Observer owns its transaction) -> restore the test copy afterwards. Run with sqlcmd -I.
   Edge simulated with its REAL procedures (ASRS_HUCommands_Update, ASRS_HU_Entry_Status_Add).
     R  HAR (HA -> bulk, R moves, closed by P8 ASRS_HA_Task_Sync). SKU 3 (A410124). One HAR order with 2 pallets
        that sit in HA + 2 RETURN tasks (built as P7 does: Order_Add with pallet barcodes).
        R1 pallet 1 back in bulk, P8   -> expect pallet 1 COMPLETED; order OS, wave WS (open)
        R2 pallet 2 back in bulk, P8   -> expect order OZ, wave WZ, CompletedOn
        R3 second HAR order (1 pallet), closed by the SWEEP (P8 inside ASRS_HA_Sweep) -> expect OZ / WZ
     D  DMSR (bulk -> GTP, O moves, closed by ASRS_StoreOUT_Wave_Tracker at the drop 'OP'). SKU 34 (000210020).
        One DMSR order for 200 eaches = 2 pallets of 100 (JSON as ASRS_Replenishment_Scheduler_DMS).
        D1 pallet 1 dropped at GTP (OP) -> expect line credited 100 of 200; order OS, wave WS (open)
        D2 pallet 2 dropped at GTP      -> expect line IZ, order OZ, wave WZ - before any tote is picked
        D3 totes picked at GTP          -> expect order / wave unchanged
        D4 new DMSR order, 2 pallets: pallet 1 dropped, pallet 2's command lost -> observation (what closes it?)
        SINCE DEF-079 (10-12-2026) DMSR lines are credited per tote picked at GTP: the checks expect D1 0/200, D2 still open,
        D3 100/200 still open. D4 has no check (observation; DMSR failed move: see dms_repl\failed_move_close.sql).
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
-- for the checks: tasks of the order (pallet suffix:status), Done/Exec qty, order status, wave status (+done when CompletedOn set)
CREATE OR ALTER PROCEDURE #St @Host VARCHAR(40), @Tasks NVARCHAR(400) OUTPUT, @Done VARCHAR(30) OUTPUT, @OrderSt VARCHAR(10) OUTPUT, @WaveSt VARCHAR(20) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Ord BIGINT = (SELECT StoreOutOrderId FROM ASRS_StoreOut_Order WHERE HostOrderId = @Host);
    DECLARE @Wave BIGINT = (SELECT MAX(Ref_WaveId) FROM ASRS_StoreOut_Wave_Orders WHERE Ref_StoreOutOrderId = @Ord);
    SELECT @Tasks = ISNULL(STRING_AGG(CONCAT(RIGHT(HE.HUBarcode, 2), ':', T.TaskStatus), ',') WITHIN GROUP (ORDER BY HE.HUBarcode), '(none)')
    FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId WHERE T.Ref_StoreOutOrderId = @Ord;
    SELECT @Done = CONCAT(SUM(WS.ExecutedSOQty), '/', SUM(WS.ExecutionQty)) FROM ASRS_StoreOut_Wave_SKU WS WHERE WS.Ref_StoreOutOrdertId = @Ord;
    SELECT @OrderSt = S.Status FROM ASRS_StoreOut_Order O JOIN ASRS_Master_Status S ON S.StatusId = O.Ref_StatusId WHERE O.StoreOutOrderId = @Ord;
    SELECT @WaveSt = CONCAT(S.Status, CASE WHEN W.CompletedOn IS NOT NULL THEN '+done' END)
    FROM ASRS_StoreOut_Wave W JOIN ASRS_Master_Status S ON S.StatusId = W.Ref_StatusId WHERE W.WaveId = @Wave;
END
GO
-- HAR order for a list of pallet barcodes + RETURN tasks (as P7 ASRS_HA_Return_Plan does)
CREATE OR ALTER PROCEDURE #HAROrder @Host VARCHAR(40), @Barcodes VARCHAR(400)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Lines NVARCHAR(MAX) = (SELECT STRING_AGG(CONCAT(N'{"HUBarcodes":"', LTRIM(value), N'"}'), N',') FROM STRING_SPLIT(@Barcodes, ','));
    DECLARE @Json NVARCHAR(MAX) = N'[{"HostOrderId":"' + @Host + N'","Customer":"HA test","Priority":"High","StoreOutRequestType":"HAR","LineItems":[' + @Lines + N']}]';
    EXEC dbo.ASRS_StoreOUT_Order_Add @StoreOutOrderJSON = @Json, @IsWaveExec = 1, @Station = NULL, @ISExecOnRS = 0, @UserId = 1, @IsValidateStock = 0;
    INSERT INTO ASRS_HA_Task (TaskType, Ref_StoreOutOrderId, Ref_HAWaveId, Ref_SKUId, Ref_HUEntryId, FromLocation, PalletEaches, Priority, TaskStatus, CreatedBy)
    SELECT 'RETURN', O.StoreOutOrderId, NULL, 3, H.HUEntryId, LTRIM(RTRIM(H.StorageLocation)), 100, 1, 'ORDERED', 1
    FROM ASRS_StoreOut_Order O
    CROSS JOIN STRING_SPLIT(@Barcodes, ',') B
    JOIN HU_Entry H ON H.HUBarcode = LTRIM(B.value)
    WHERE O.HostOrderId = @Host;
END
GO
-- DMSR order as the DMS scheduler builds it
CREATE OR ALTER PROCEDURE #DMSROrder @Host VARCHAR(40), @SKU VARCHAR(30), @Qty INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Json NVARCHAR(MAX) = CONCAT(N'[{"HostOrderId":"', @Host, N'","Customer":"DMS test","StoreOutRequestType":"DMSR","LineItems":[{"SKU":"',
                                         @SKU, N'","OrderQty":', @Qty, N',"Batch":"","IsHUQty":0}]}]');
    EXEC dbo.ASRS_StoreOUT_Order_Add @StoreOutOrderJSON = @Json, @IsWaveExec = 1, @Station = NULL, @ISExecOnRS = 0, @UserId = 1, @IsValidateStock = 1;
END
GO
PRINT '=== SETUP (test copy): other waves closed, markings off, leftover commands removed';
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
DELETE FROM ASRS_HUCommands;
UPDATE ASRS_Master_Replenishment SET IsActive = 1 WHERE ReplenishmentType = 'HA';
UPDATE ASRS_Master_PhysicalZone SET ReshuffleStrategy = 'RETURN_TO_ORIGINAL'
WHERE ZoneId = 1 AND ISNULL(ReshuffleStrategy, '') NOT IN ('RETURN_TO_ORIGINAL', 'RELOCATE_NEAREST_EMPTY');
GO

PRINT '=== R: HAR order with 2 pallets in HA';
EXEC #MakePallet 3, 'B-R', '2026-01-01', 2, 50, 'TST-HAR-P1', 1;
EXEC #MakePallet 3, 'B-R', '2026-01-01', 2, 50, 'TST-HAR-P2', 1;
EXEC #HAROrder 'TST-HAR-1', 'TST-HAR-P1,TST-HAR-P2';
EXEC #GetCommand 'TST-HAR-P1';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Show 'R0-released', 'TST-HAR-1';
GO
PRINT '=== R1: pallet 1 back in bulk, P8 -> expect pallet 1 COMPLETED; order OS, wave WS (open)';
EXEC #EdgeMove 'TST-HAR-P1', 'SI';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Show 'R1-1stored', 'TST-HAR-1';
DECLARE @T NVARCHAR(400), @D VARCHAR(30), @O VARCHAR(10), @W VARCHAR(20);
EXEC #St 'TST-HAR-1', @T OUTPUT, @D OUTPUT, @O OUTPUT, @W OUTPUT;
SET @T = LEFT(@T, 12);
EXEC #TS_Check 'R1 HAR pallet 1 back in bulk -> P1 COMPLETED', 'P1:COMPLETED', @T;
EXEC #TS_Check 'R1 HAR order still open (OS)', 'OS', @O;
EXEC #TS_Check 'R1 HAR wave still open (WS)', 'WS', @W;
GO
PRINT '=== R2: pallet 2 back in bulk, P8 -> expect order OZ, wave WZ';
EXEC #EdgeMove 'TST-HAR-P2', 'SI';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Show 'R2-2stored', 'TST-HAR-1';
DECLARE @T NVARCHAR(400), @D VARCHAR(30), @O VARCHAR(10), @W VARCHAR(20);
EXEC #St 'TST-HAR-1', @T OUTPUT, @D OUTPUT, @O OUTPUT, @W OUTPUT;
EXEC #TS_Check 'R2 both pallets back -> both COMPLETED', 'P1:COMPLETED,P2:COMPLETED', @T;
EXEC #TS_Check 'R2 HAR order OZ', 'OZ', @O;
EXEC #TS_Check 'R2 HAR wave WZ, CompletedOn set', 'WZ+done', @W;
GO
PRINT '=== R3: second HAR order (1 pallet), closed by the SWEEP -> expect OZ / WZ';
EXEC #MakePallet 3, 'B-R3', '2026-01-02', 2, 50, 'TST-HAR-P3', 1;
EXEC #HAROrder 'TST-HAR-2', 'TST-HAR-P3';
EXEC #EdgeMove 'TST-HAR-P3', 'SI';
EXEC #Show 'R3-before', 'TST-HAR-2';
EXEC dbo.ASRS_HA_Sweep @IsManualRun = 1;
EXEC #Show 'R3-sweep', 'TST-HAR-2';
DECLARE @T NVARCHAR(400), @D VARCHAR(30), @O VARCHAR(10), @W VARCHAR(20);
EXEC #St 'TST-HAR-2', @T OUTPUT, @D OUTPUT, @O OUTPUT, @W OUTPUT;
EXEC #TS_Check 'R3 2nd HAR order closed by the sweep (P8 inside) -> OZ', 'OZ', @O;
SET @W = LEFT(@W, 2);
EXEC #TS_Check 'R3 2nd HAR wave WZ', 'WZ', @W;
GO

PRINT '=== D: DMSR order 200 eaches of SKU 34 = 2 pallets of 100';
EXEC #MakePallet 34, 'B-D', '2026-01-01', 2, 50, 'TST-DMSR-P1';
EXEC #MakePallet 34, 'B-D', '2026-01-01', 2, 50, 'TST-DMSR-P2';
EXEC #DMSROrder 'TST-DMSR-1', '000210020', 200;
EXEC #GetCommand 'TST-DMSR-P1';
EXEC #Show 'D0-released', 'TST-DMSR-1';
GO
PRINT '=== D1: pallet 1 dropped at GTP (OP) -> expect line 100/200, order OS, wave WS (open)';
EXEC #EdgeMove 'TST-DMSR-P1', 'OP';
EXEC #Show 'D1-1dropped', 'TST-DMSR-1';
DECLARE @T NVARCHAR(400), @D VARCHAR(30), @O VARCHAR(10), @W VARCHAR(20);
EXEC #St 'TST-DMSR-1', @T OUTPUT, @D OUTPUT, @O OUTPUT, @W OUTPUT;
EXEC #TS_Check 'D1 DMSR pallet 1 dropped at GTP -> nothing credited yet', '0/200', @D, 'DEF-079 10-Dec: DMSR credited per tote picked at GTP. Was 09-Dec: 100/200 at the drop';
EXEC #TS_Check 'D1 DMSR order open (OS)', 'OS', @O;
EXEC #TS_Check 'D1 DMSR wave open (WS)', 'WS', @W;
GO
PRINT '=== D2: pallet 2 dropped at GTP -> expect line IZ 200/200, order OZ, wave WZ (no tote picked yet)';
EXEC #EdgeMove 'TST-DMSR-P2', 'OP';
EXEC #Show 'D2-2dropped', 'TST-DMSR-1';
DECLARE @T NVARCHAR(400), @D VARCHAR(30), @O VARCHAR(10), @W VARCHAR(20);
EXEC #St 'TST-DMSR-1', @T OUTPUT, @D OUTPUT, @O OUTPUT, @W OUTPUT;
EXEC #TS_Check 'D2 pallet 2 dropped, no tote picked -> still 0/200', '0/200', @D, 'DEF-079 10-Dec. Was 09-Dec: line IZ 200/200 at the drop';
EXEC #TS_Check 'D2 DMSR order still open (OS)', 'OS', @O, 'DEF-079 10-Dec. Was 09-Dec: OZ before any tote picked';
EXEC #TS_Check 'D2 DMSR wave still open (WS)', 'WS', @W, 'DEF-079 10-Dec. Was 09-Dec: WZ before any tote picked';
GO
PRINT '=== D3: totes of pallet 1 picked at GTP -> expect order / wave unchanged';
DECLARE @R TABLE (Msg NVARCHAR(500), [Status] INT, ChildHUEntryId BIGINT, ParentHUEntryId BIGINT, RemainingChildCount INT, ZoneId INT, HUStatus VARCHAR(5));
BEGIN TRY INSERT INTO @R EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = N'{"HUBarcode":"TST-DMSR-P1-T1","UserId":1,"StationId":3}'; END TRY
BEGIN CATCH SELECT 'D3 pick error' T, ERROR_MESSAGE() R; END CATCH
BEGIN TRY INSERT INTO @R EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = N'{"HUBarcode":"TST-DMSR-P1-T2","UserId":1,"StationId":3}'; END TRY
BEGIN CATCH SELECT 'D3 pick error' T, ERROR_MESSAGE() R; END CATCH
SELECT 'D3-picks' T, LEFT(Msg, 80) Msg, [Status], HUStatus FROM @R;
EXEC #Show 'D3-picked', 'TST-DMSR-1';
DECLARE @T NVARCHAR(400), @D VARCHAR(30), @O VARCHAR(10), @W VARCHAR(20);
EXEC #St 'TST-DMSR-1', @T OUTPUT, @D OUTPUT, @O OUTPUT, @W OUTPUT;
EXEC #TS_Check 'D3 2 totes of pallet 1 picked -> 100/200 credited', '100/200', @D, 'DEF-079 10-Dec. Was 09-Dec: unchanged (already closed)';
EXEC #TS_Check 'D3 DMSR order still open (pallet 2 totes not picked)', 'OS', @O, 'DEF-079 10-Dec';
EXEC #TS_Check 'D3 DMSR wave still open', 'WS', @W, 'DEF-079 10-Dec';
GO
PRINT '=== D4: new DMSR order 2 pallets; pallet 1 dropped, pallet 2 command lost -> observe';
EXEC #MakePallet 34, 'B-D4', '2026-01-02', 2, 50, 'TST-DMSR-P3';
EXEC #MakePallet 34, 'B-D4', '2026-01-02', 2, 50, 'TST-DMSR-P4';
EXEC #DMSROrder 'TST-DMSR-2', '000210020', 200;
EXEC #EdgeMove 'TST-DMSR-P3', 'OP';
EXEC #GetCommand 'TST-DMSR-P4';
DELETE FROM ASRS_HUCommands WHERE Ref_HU_EntryId = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TST-DMSR-P4');
EXEC dbo.ASRS_Job_StoreOutPalletObserver;
EXEC dbo.ASRS_HA_Sweep @IsManualRun = 1;
EXEC #Show 'D4-after', 'TST-DMSR-2';
SELECT 'D4-marking' T, HE.HUBarcode, M.IsActive, M.LastAttemptResult, (SELECT COUNT(*) FROM ASRS_HUCommands C WHERE C.Ref_HU_EntryId = HE.HUEntryId) Cmds
FROM ASRS_StoreOut_HUMarking M JOIN HU_Entry HE ON HE.HUEntryId = M.Ref_HUEntryId WHERE HE.HUBarcode = 'TST-DMSR-P4';
GO
:r _common\_end.sql
