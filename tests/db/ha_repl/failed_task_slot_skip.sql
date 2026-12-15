-- Test    : HA-F1/HA-F2: failed HAT/HAR task frees its reserved slot (P8); P6/P7 skip a pallet whose HA task failed in the last 4 hours
-- Area    : ha_repl
-- Type    : REAL
-- Ref     : HA-F1 / HA-F2 (SQL\V3\HA-F1-F2_Failed_Task_Slot_and_Skip.sql)
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\v3\test_v3_ha_failure_fix.sql
/* =====================================================================================
   Test: HA-F1 / HA-F2 (SQL\V3\HA-F1-F2_Failed_Task_Slot_and_Skip.sql) - HAT / HAR pallet failure, no manual clean-up.
   V3 test copy only, after tests\v3\00_V3_TestData.sql. REAL runs (Observer owns its transaction) -> restore afterwards.
   Run with sqlcmd -I, once with the old code and once with the new code. Helpers as tests\v3\test_v3_ha_failure_replan.sql.
     X1 HAT: wave 180 of SKU 3; P1, P2 (old batch), P3 (newer batch). P1 stored, P2 move fails -> P8.
        NEW: P2 FAILED, its HA slot freed (no RI left for P2), P8 message "freed 1 reserved slot(s)".  OLD: RI slot left.
     X2 planner again. NEW: new HAT order with P3 (P2 skipped, failed < 4 h).  OLD: no new order (RI slot counted as HA stock).
     X3 P3 fails too -> planner again. NEW: P2 and P3 both skipped -> no new HAT order (SKU short until 4 h pass).
     X4 HAR: H1 and H2 (SKU 34) in HA; HAR order for H1, command lost -> P8. NEW: H1 bulk slot freed.  OLD: RI left.
     X5 P7 again (location constraint simulated). NEW: H2 returned, H1 skipped.  OLD: H1 chosen again.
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
-- all HA tasks of test pallets (barcode prefix): task, mark, pallet state, order / wave state
CREATE OR ALTER PROCEDURE #Tasks @T VARCHAR(14), @Prefix VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @T AS T, HE.HUBarcode AS Pallet, ST.Status AS HUStatus,
           CASE WHEN SL.Ref_LogicalZoneId = 4 THEN 'HA' WHEN SL.LocationId IS NOT NULL THEN 'bulk' ELSE 'out' END AS PalletAt,
           (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking HM WHERE HM.Ref_HUEntryId = HE.HUEntryId AND HM.IsActive = 1) AS ActiveMarks,
           T.HATaskId AS Task, T.TaskType, T.TaskStatus, M.MarkStatus, O.HostOrderId AS HAOrder, OS.Status AS OrderSt,
           W.WaveId AS Wave, WS.Status AS WaveSt, LEFT(T.ResultText, 60) AS ResultText
    FROM HU_Entry HE
    JOIN ASRS_Master_Status ST ON ST.StatusId = HE.Ref_StatusId
    LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = HE.StorageLocation AND SL.Ref_HUEntryId = HE.HUEntryId
    LEFT JOIN ASRS_HA_Task T ON T.Ref_HUEntryId = HE.HUEntryId
    LEFT JOIN ASRS_HA_PalletMark M ON M.Ref_HATaskId = T.HATaskId
    LEFT JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = T.Ref_StoreOutOrderId
    LEFT JOIN ASRS_Master_Status OS ON OS.StatusId = O.Ref_StatusId
    OUTER APPLY (SELECT MAX(WO.Ref_WaveId) AS Ref_WaveId FROM ASRS_StoreOut_Wave_Orders WO WHERE WO.Ref_StoreOutOrderId = T.Ref_StoreOutOrderId) WX
    LEFT JOIN ASRS_StoreOut_Wave W ON W.WaveId = WX.Ref_WaveId
    LEFT JOIN ASRS_Master_Status WS ON WS.StatusId = W.Ref_StatusId
    WHERE HE.HUBarcode LIKE @Prefix + '%' AND HE.ParentHUEntryId IS NULL
    ORDER BY HE.HUBarcode, T.HATaskId;
END
GO
CREATE OR ALTER PROCEDURE #Plan @T VARCHAR(14), @HostWave VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @T AS T, HW.HostWaveId, HW.PlanStatus AS WavePlan, P.DemandEaches, P.PickedEaches, P.HAOnHandEaches, P.HAInboundEaches,
           P.NetEaches, P.PlannedPallets, P.PlanStatus, P.SkipReason,
           (SELECT STRING_AGG(CONCAT(M.HUBarcode, ':', M.MarkStatus), ', ') FROM ASRS_HA_PalletMark M WHERE M.Ref_HAWaveId = HW.HAWaveId) AS Marks
    FROM ASRS_HA_Wave HW LEFT JOIN ASRS_HA_WaveSKUPlan P ON P.Ref_HAWaveId = HW.HAWaveId
    WHERE HW.HostWaveId = @HostWave;
END
GO
-- planner round as the sweep does it: P5 + P6, Observer until released pallets have a command, P8
CREATE OR ALTER PROCEDURE #PlannerRound
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @i INT = 0;
    EXEC dbo.ASRS_HA_Plan_Ledger;
    EXEC dbo.ASRS_HA_Plan_Release;
    WHILE @i < 3 AND EXISTS (SELECT 1 FROM ASRS_HA_Task T WHERE T.TaskStatus = 'ORDERED'
                             AND NOT EXISTS (SELECT 1 FROM ASRS_HUCommands C WHERE C.Ref_HU_EntryId = T.Ref_HUEntryId))
    BEGIN
        EXEC dbo.ASRS_Job_StoreOutPalletObserver;
        SET @i += 1;
    END
    EXEC dbo.ASRS_HA_Task_Sync;
END
GO
-- the move of a pallet fails: command given, then lost (Edge cancel) -> P8
CREATE OR ALTER PROCEDURE #FailMove @Barcode VARCHAR(40), @FreeSlot BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC #GetCommand @Barcode;
    EXEC dbo.ASRS_HA_Task_Sync;                     -- task COMMANDED
    DELETE FROM ASRS_HUCommands WHERE Ref_HU_EntryId = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = @Barcode);
    EXEC dbo.ASRS_HA_Task_Sync;                     -- task FAILED
    IF @FreeSlot = 1   -- simulate the missing clean-up: target slot reserved for the pallet (RI) freed
        UPDATE ASRS_StorageLocation SET Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('EM'), Ref_HUEntryId = NULL
        WHERE Ref_HUEntryId = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = @Barcode) AND Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('RI');
END
GO
-- slots still reserved (RI) for test pallets, outside their own location
CREATE OR ALTER PROCEDURE #Slots @T VARCHAR(20), @Prefix VARCHAR(20)
AS
SELECT @T AS T, HE.HUBarcode AS Pallet, HE.StorageLocation AS PalletAt, SL.LocationId AS ReservedSlot
FROM ASRS_StorageLocation SL JOIN HU_Entry HE ON HE.HUEntryId = SL.Ref_HUEntryId
WHERE HE.HUBarcode LIKE @Prefix + '%' AND SL.Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('RI')
UNION ALL SELECT @T, '(no RI slot left)', NULL, NULL
WHERE NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation SL JOIN HU_Entry HE ON HE.HUEntryId = SL.Ref_HUEntryId
                  WHERE HE.HUBarcode LIKE @Prefix + '%' AND SL.Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('RI'));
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
PRINT '=== X1: P1 stored, P2 fails -> P2 FAILED; slot reserved for P2 freed?';
EXEC #MakePallet 3, 'B-F1', '2026-01-01', 2, 50, 'TST-F-P1';
EXEC #MakePallet 3, 'B-F1', '2026-01-01', 2, 50, 'TST-F-P2';
EXEC #MakePallet 3, 'B-F3', '2026-03-01', 2, 50, 'TST-F-P3';
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-F1","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"TST-F1-O1","OrderSequence":1,"LineItems":[{"SKU":"A410124","OrderEaches":180}]}]}';
EXEC #PlannerRound;
EXEC #Tasks 'X1-released', 'TST-F-';
EXEC #EdgeMove 'TST-F-P1', 'SI';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #GetCommand 'TST-F-P2';
EXEC dbo.ASRS_HA_Task_Sync;
DELETE FROM ASRS_HUCommands WHERE Ref_HU_EntryId = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TST-F-P2');
PRINT '--- P8 after the lost command:';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Tasks 'X1-failed', 'TST-F-';
EXEC #Slots 'X1-slots', 'TST-F-';
SELECT 'X1-log' T, HE.HUBarcode, L.TransactionName, L.TransactionDetails FROM HU_Transaction_Log L JOIN HU_Entry HE ON HE.HUEntryId = L.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-F-%' AND L.TransactionName = 'HA slot freed';
DECLARE @S NVARCHAR(400), @N INT;
SELECT @S = STRING_AGG(CONCAT(RIGHT(HE.HUBarcode, 2), ':', T.TaskStatus), ',') WITHIN GROUP (ORDER BY HE.HUBarcode)
FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId WHERE HE.HUBarcode LIKE 'TST-F-%';
EXEC #TS_Check 'X1 P1 stored, P2 move lost -> P1 COMPLETED, P2 FAILED', 'P1:COMPLETED,P2:FAILED', @S;
SELECT @N = COUNT(*) FROM ASRS_StorageLocation SL JOIN HU_Entry HE ON HE.HUEntryId = SL.Ref_HUEntryId
WHERE HE.HUBarcode = 'TST-F-P2' AND SL.Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('RI');
EXEC #TS_Check 'X1 HA-F1: no RI slot left for failed P2', 0, @N;
SELECT @N = COUNT(*) FROM HU_Transaction_Log L JOIN HU_Entry HE ON HE.HUEntryId = L.Ref_HUEntryId
WHERE HE.HUBarcode = 'TST-F-P2' AND L.TransactionName = 'HA slot freed';
EXEC #TS_Check 'X1 HA-F1: P2 log "HA slot freed"', 1, @N;
GO
PRINT '=== X2: planner again -> new HAT order? which pallet?';
EXEC #PlannerRound;
EXEC #Tasks 'X2-replan', 'TST-F-';
EXEC #Plan 'X2-plan', 'TST-F1';
DECLARE @S NVARCHAR(400), @N INT;
SELECT @S = STRING_AGG(RIGHT(HE.HUBarcode, 2), ',') FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-F-%' AND T.TaskStatus IN ('ORDERED', 'COMMANDED');
EXEC #TS_Check 'X2 HA-F2: re-plan releases P3 (P2 failed < 4 h skipped)', 'P3', @S;
SELECT @N = COUNT(*) FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId WHERE HE.HUBarcode = 'TST-F-P2';
EXEC #TS_Check 'X2 P2 not given a new task', 1, @N;
GO
PRINT '=== X3: the re-planned pallet fails too -> planner again';
DECLARE @B VARCHAR(40) = (SELECT TOP 1 HE.HUBarcode FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
                          WHERE HE.HUBarcode LIKE 'TST-F-%' AND T.TaskStatus IN ('ORDERED', 'COMMANDED') ORDER BY T.HATaskId DESC);
SELECT 'X3' T, ISNULL(@B, 'no open task') AS FailingPallet;
IF @B IS NOT NULL EXEC #FailMove @B, 0;
EXEC #PlannerRound;
SELECT 'X3-count' T, HE.HUBarcode AS Pallet, COUNT(*) AS Tasks, SUM(CASE WHEN T.TaskStatus = 'FAILED' THEN 1 ELSE 0 END) AS Failed
FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-F-%' GROUP BY HE.HUBarcode ORDER BY HE.HUBarcode;
EXEC #Slots 'X3-slots', 'TST-F-';
EXEC #Plan 'X3-plan', 'TST-F1';
DECLARE @S NVARCHAR(400), @N INT;
SET @S = ISNULL(@B, 'no open task');
EXEC #TS_Check 'X3 the re-planned pallet (P3) fails', 'TST-F-P3', @S;
SELECT @N = COUNT(*) FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-F-%' AND T.TaskStatus IN ('ORDERED', 'COMMANDED');
EXEC #TS_Check 'X3 P2 and P3 skipped -> no new HAT task', 0, @N;
SELECT @N = COUNT(*) FROM ASRS_StorageLocation SL JOIN HU_Entry HE ON HE.HUEntryId = SL.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-F-%' AND SL.Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('RI');
EXEC #TS_Check 'X3 no RI slot left for failed pallets', 0, @N;
GO
PRINT '=== X4: HAR - H1, H2 (SKU 34) in HA; HAR order for H1, command lost';
EXEC #MakePallet 34, 'B-H', '2026-01-01', 2, 50, 'TST-R-H1', 1;
EXEC #MakePallet 34, 'B-H', '2026-01-01', 2, 50, 'TST-R-H2', 1;
-- data drift (V3 since 14-Dec has its own pallets in HA level 1): after X1-X3 no fully empty HA bay side is left for H2 ->
-- put H2 in the deepest free HA slot of another bay side with nothing in front of it
IF NOT EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode = 'TST-R-H2' AND StorageLocation IS NOT NULL)
BEGIN
    DECLARE @H2 BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TST-R-H2'), @L2 VARCHAR(25);
    SELECT TOP 1 @L2 = SL.LocationId FROM ASRS_StorageLocation SL
    WHERE SL.Ref_LogicalZoneId = 4 AND SL.[Zone] = 1 AND SL.Deep > 0 AND SL.Ref_HUEntryId IS NULL
      AND SL.Ref_InventoryStatusId = 21 AND SL.Ref_LocationConfigStatusId = 26
      AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay
                      AND X.Side = SL.Side AND X.[Zone] = SL.[Zone] AND X.Deep < SL.Deep AND (X.Ref_HUEntryId IS NOT NULL OR X.Ref_InventoryStatusId <> 21))
      AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X JOIN HU_Entry H1 ON H1.HUEntryId = X.Ref_HUEntryId AND H1.HUBarcode = 'TST-R-H1'
                      WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay AND X.Side = SL.Side)
    ORDER BY SL.[Level], SL.Ref_AisleId, SL.Bay, SL.Side, SL.Deep DESC;
    UPDATE HU_Entry SET StorageLocation = @L2 WHERE HUEntryId = @H2;
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @H2, Ref_InventoryStatusId = 24 WHERE LocationId = @L2;
END
EXEC #HAROrder 'TST-R-1', 'TST-R-H1';
EXEC #FailMove 'TST-R-H1', 0;
EXEC #Tasks 'X4-failed', 'TST-R-';
EXEC #Slots 'X4-slots', 'TST-R-';
DECLARE @S NVARCHAR(400), @N INT;
SELECT @S = STRING_AGG(CONCAT(RIGHT(HE.HUBarcode, 2), ':', T.TaskStatus), ',') FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-R-%';
EXEC #TS_Check 'X4 HAR H1 command lost -> FAILED', 'H1:FAILED', @S;
SELECT @N = COUNT(*) FROM ASRS_StorageLocation SL JOIN HU_Entry HE ON HE.HUEntryId = SL.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-R-%' AND SL.Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('RI');
EXEC #TS_Check 'X4 HA-F1: H1 bulk slot freed (no RI left)', 0, @N;
GO
PRINT '=== X5: P7 again (location constraint simulated) -> H1 again or H2?';
UPDATE P SET SkipReason = 'NO_LOCATION'
FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave HW ON HW.HAWaveId = P.Ref_HAWaveId WHERE HW.HostWaveId = 'TST-F1';
EXEC dbo.ASRS_HA_Return_Plan;
EXEC #Tasks 'X5-P7', 'TST-R-';
DECLARE @S NVARCHAR(400);
SELECT @S = STRING_AGG(RIGHT(HE.HUBarcode, 2), ',') FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-R-%' AND T.TaskType = 'RETURN' AND T.TaskStatus NOT IN ('FAILED', 'COMPLETED', 'CANCELLED');
EXEC #TS_Check 'X5 HA-F2: P7 returns H2, H1 skipped (failed < 4 h)', 'H2', @S;
GO
:r _common\_end.sql
