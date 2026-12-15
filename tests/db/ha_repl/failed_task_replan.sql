-- Test    : After a failed HAT / HAR pallet move: order/wave closed short, re-plan picks another pallet, failed pallet not chosen again
-- Area    : ha_repl
-- Type    : REAL
-- Ref     : HA failure analysis 09-12-2026; HA-F1 / HA-F2 14-12-2026
-- Owner   : Abhijeet            Created: 09-12-2026
-- Was     : tests\v3\test_v3_ha_failure_replan.sql
/* =====================================================================================
   Test: what happens after a HAT / HAR pallet fails (2026-12-09). V3 test copy only, after tests\v3\00_V3_TestData.sql.
   REAL runs (Observer owns its transaction) -> restore the test copy afterwards. Run with sqlcmd -I.
   Edge simulated with its REAL procedures. A "failed move" = the pallet's command is deleted (Edge cancel).
     F1 HAT: HA wave needs 180 of SKU 3; pallets P1, P2 (old batch) + P3 (newer batch, spare).
        P1 stored, P2 fails -> P8: P2 FAILED, order OL, wave WL.
        F1b planner again (P5 + P6 + Observer + P8): is the short covered by a NEW HAT order? which pallet?
        FOUND: the HA slot reserved for P2 stays RI with P2 -> counted as HA stock -> no re-plan (F1b).
        F1c the RI slot freed by hand (simulated clean-up) -> planner again; F2 / F2b failures also free the slot.
     F2 loop: the re-planned pallet fails again -> planner again: same pallet chosen again?
     F3 HAR: pallet of SKU 34 in HA, HAR order, its command lost -> P8: where is the pallet?
        F3b P7 return plan again (location constraint simulated: plan row SkipReason NO_LOCATION): same pallet again?
   RESULT 09-12-2026: F1b no re-plan (RI slot counted as HA stock); F1c re-plan = NEW HAT order, SAME pallet P2;
   F2/F2b P2 chosen again every round (4 tasks, 3 failed; P3 never used). F3 (1st run): failed HAR -> pallet SI in HA,
   bulk target slot left RI; P7 chose the same pallet again at once. (2nd run F3 got no command: lift busy with P2.)
   SINCE 14-12-2026 (HA-F1 / HA-F2) the checks expect: slot freed by P8, F1b re-plan with P3, failed pallets not chosen again.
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
-- for the checks: 'P1:COMPLETED,P2:FAILED,...' (tasks of test pallets with the prefix, in task order)
CREATE OR ALTER PROCEDURE #TaskList @Prefix VARCHAR(20), @S NVARCHAR(400) OUTPUT
AS
SELECT @S = ISNULL(STRING_AGG(CONCAT(RIGHT(HE.HUBarcode, 2), ':', T.TaskStatus), ',') WITHIN GROUP (ORDER BY T.HATaskId), '(none)')
FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId WHERE HE.HUBarcode LIKE @Prefix + '%';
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

PRINT '=== F1: HA wave 180 of SKU 3; P1, P2 old batch, P3 newer batch (spare)';
EXEC #MakePallet 3, 'B-F1', '2026-01-01', 2, 50, 'TST-F-P1';
EXEC #MakePallet 3, 'B-F1', '2026-01-01', 2, 50, 'TST-F-P2';
EXEC #MakePallet 3, 'B-F3', '2026-03-01', 2, 50, 'TST-F-P3';
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-F1","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"TST-F1-O1","OrderSequence":1,"LineItems":[{"SKU":"A410124","OrderEaches":180}]}]}';
EXEC #PlannerRound;
EXEC #Tasks 'F1-released', 'TST-F-';
GO
PRINT '=== F1a: P1 stored in HA, P2 move fails -> expect P2 FAILED, order OL, wave WL';
EXEC #EdgeMove 'TST-F-P1', 'SI';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #FailMove 'TST-F-P2';
EXEC #Tasks 'F1a-failed', 'TST-F-';
EXEC dbo.ASRS_HA_Plan_Ledger;
EXEC #Plan 'F1a-plan', 'TST-F1';
DECLARE @S NVARCHAR(400), @O VARCHAR(10), @W VARCHAR(10);
EXEC #TaskList 'TST-F-', @S OUTPUT;
EXEC #TS_Check 'F1a P1 stored, P2 move lost -> P1 COMPLETED, P2 FAILED', 'P1:COMPLETED,P2:FAILED', @S;
SELECT TOP 1 @O = OS.Status, @W = WS.Status FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId AND HE.HUBarcode = 'TST-F-P2'
JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = T.Ref_StoreOutOrderId JOIN ASRS_Master_Status OS ON OS.StatusId = O.Ref_StatusId
OUTER APPLY (SELECT MAX(WO.Ref_WaveId) AS WaveId FROM ASRS_StoreOut_Wave_Orders WO WHERE WO.Ref_StoreOutOrderId = O.StoreOutOrderId) WX
LEFT JOIN ASRS_StoreOut_Wave SW ON SW.WaveId = WX.WaveId LEFT JOIN ASRS_Master_Status WS ON WS.StatusId = SW.Ref_StatusId;
EXEC #TS_Check 'F1a HAT order OL (short)', 'OL', @O;
EXEC #TS_Check 'F1a HAT wave WL', 'WL', @W;
GO
PRINT '=== F1b: planner again -> new HAT order for the short? which pallet?';
EXEC #PlannerRound;
EXEC #Tasks 'F1b-replan', 'TST-F-';
EXEC #Plan 'F1b-plan', 'TST-F1';
DECLARE @S NVARCHAR(400);
EXEC #TaskList 'TST-F-', @S OUTPUT;
SET @S = REPLACE(@S, 'P3:COMMANDED', 'P3:ORDERED');
EXEC #TS_Check 'F1b planner again -> new HAT task for P3 (P2 skipped)', 'P1:COMPLETED,P2:FAILED,P3:ORDERED', @S,
     'HA-F1/F2 14-Dec: P8 frees P2 slot, P6 skips P2 (failed < 4 h). Was 09-Dec: no re-plan (RI slot counted as HA stock)';
GO
PRINT '=== F1c: free the RI slot left for P2 (simulated clean-up), planner again -> new HAT order? which pallet?';
UPDATE ASRS_StorageLocation SET Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('EM'), Ref_HUEntryId = NULL
WHERE Ref_HUEntryId = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TST-F-P2') AND Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('RI');
EXEC #PlannerRound;
EXEC #Tasks 'F1c-replan', 'TST-F-';
EXEC #Plan 'F1c-plan', 'TST-F1';
DECLARE @S NVARCHAR(400);
EXEC #TaskList 'TST-F-', @S OUTPUT;
SET @S = REPLACE(@S, 'P3:COMMANDED', 'P3:ORDERED');
EXEC #TS_Check 'F1c planner again -> no further task (P3 still open, P2 not chosen)', 'P1:COMPLETED,P2:FAILED,P3:ORDERED', @S,
     'HA-F2 14-Dec. Was 09-Dec: NEW HAT order with the SAME pallet P2';
GO
PRINT '=== F2: the re-planned pallet fails again -> planner again: same pallet again?';
DECLARE @B VARCHAR(40) = (SELECT TOP 1 HE.HUBarcode FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
                          WHERE HE.HUBarcode LIKE 'TST-F-%' AND T.TaskStatus IN ('ORDERED', 'COMMANDED') ORDER BY T.HATaskId DESC);
SELECT 'F2' T, ISNULL(@B, 'no open task') AS FailingPallet;
IF @B IS NOT NULL EXEC #FailMove @B, 1;
EXEC #PlannerRound;
EXEC #Tasks 'F2-replan', 'TST-F-';
DECLARE @S NVARCHAR(400), @F VARCHAR(40) = ISNULL(@B, 'no open task');
EXEC #TS_Check 'F2 the re-planned pallet is P3', 'TST-F-P3', @F, 'HA-F2 14-Dec. Was 09-Dec: P2 again';
EXEC #TaskList 'TST-F-', @S OUTPUT;
EXEC #TS_Check 'F2 P3 fails -> planner: no new task (P2, P3 skipped)', 'P1:COMPLETED,P2:FAILED,P3:FAILED', @S, 'HA-F2 14-Dec. Was 09-Dec: P2 chosen again';
GO
PRINT '=== F2b: fail once more + planner -> task count per pallet';
DECLARE @B VARCHAR(40) = (SELECT TOP 1 HE.HUBarcode FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
                          WHERE HE.HUBarcode LIKE 'TST-F-%' AND T.TaskStatus IN ('ORDERED', 'COMMANDED') ORDER BY T.HATaskId DESC);
SELECT 'F2b' T, ISNULL(@B, 'no open task') AS FailingPallet;
IF @B IS NOT NULL EXEC #FailMove @B, 1;
EXEC #PlannerRound;
SELECT 'F2b-count' T, HE.HUBarcode AS Pallet, COUNT(*) AS Tasks, SUM(CASE WHEN T.TaskStatus = 'FAILED' THEN 1 ELSE 0 END) AS Failed,
       MAX(T.TaskStatus) AS LastStatusMax
FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-F-%' GROUP BY HE.HUBarcode ORDER BY HE.HUBarcode;
EXEC #Plan 'F2b-plan', 'TST-F1';
DECLARE @S NVARCHAR(400), @F VARCHAR(40) = ISNULL(@B, 'no open task');
EXEC #TS_Check 'F2b nothing left to fail', 'no open task', @F, 'HA-F2 14-Dec. Was 09-Dec: P2 again (4 tasks, 3 failed)';
EXEC #TaskList 'TST-F-', @S OUTPUT;
EXEC #TS_Check 'F2b one task per pallet, no loop', 'P1:COMPLETED,P2:FAILED,P3:FAILED', @S, 'HA-F2 14-Dec. Was 09-Dec: P2 4 tasks, P3 never used';
GO

PRINT '=== F3: HAR - pallet of SKU 34 in HA, return order, command lost';
EXEC #MakePallet 34, 'B-H', '2026-01-01', 2, 50, 'TST-R-H1', 1;
EXEC #HAROrder 'TST-R-1', 'TST-R-H1';
EXEC #FailMove 'TST-R-H1';
EXEC #Tasks 'F3-failed', 'TST-R-';
DECLARE @S NVARCHAR(400), @N INT;
EXEC #TaskList 'TST-R-', @S OUTPUT;
EXEC #TS_Check 'F3 HAR command lost -> task FAILED', 'H1:FAILED', @S;
SELECT @S = CONCAT(ST.Status, ' ', CASE WHEN SL.Ref_LogicalZoneId = 4 THEN 'HA' WHEN SL.LocationId IS NOT NULL THEN 'bulk' ELSE 'out' END)
FROM HU_Entry HE JOIN ASRS_Master_Status ST ON ST.StatusId = HE.Ref_StatusId
LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = HE.StorageLocation AND SL.Ref_HUEntryId = HE.HUEntryId WHERE HE.HUBarcode = 'TST-R-H1';
EXEC #TS_Check 'F3 failed HAR pallet stays SI in HA', 'SI HA', @S;
SELECT @N = COUNT(*) FROM ASRS_StorageLocation SL JOIN HU_Entry HE ON HE.HUEntryId = SL.Ref_HUEntryId
WHERE HE.HUBarcode = 'TST-R-H1' AND SL.Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('RI');
EXEC #TS_Check 'F3 bulk target slot freed (no RI left)', 0, @N, 'HA-F1 14-Dec. Was 09-Dec: bulk target slot left RI';
GO
PRINT '=== F3b: P7 again (location constraint simulated on the open test wave) -> same pallet again?';
UPDATE P SET SkipReason = 'NO_LOCATION'
FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave HW ON HW.HAWaveId = P.Ref_HAWaveId WHERE HW.HostWaveId = 'TST-F1';
EXEC dbo.ASRS_HA_Return_Plan;
EXEC #Tasks 'F3b-P7', 'TST-R-';
DECLARE @S NVARCHAR(400);
EXEC #TaskList 'TST-R-', @S OUTPUT;
EXEC #TS_Check 'F3b P7 again -> H1 not chosen again', 'H1:FAILED', @S, 'HA-F2 14-Dec. Was 09-Dec: P7 chose the same pallet again at once';
GO
:r _common\_end.sql
