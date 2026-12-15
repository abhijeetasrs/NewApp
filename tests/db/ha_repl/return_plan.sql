-- Test    : P7 ASRS_HA_Return_Plan gate (IsReturnAutoExec, NO_LOCATION condition), return-mode location search, return of unneeded HA pallets (HAR) to bulk
-- Area    : ha_repl
-- Type    : REAL
-- Ref     : 07_HA_Replenishment.sql C/E (P7, P8, zone location search return mode PATCH-LZR-02), 08 (HAR, rule HAReturnPhysicalZone); guide T15
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\test_07c_return_sync.sql (V2-era, BlinkIt_Asrs data, HU 1 / HU 4) - ported to V3 / own test pallets
/* PART 1 - one transaction, rolled back:
     L1  return-mode location search (target NULL) for a pallet in HA -> result 1, a physical zone 1 location WITHOUT a logical zone
     L1b HA-mode search (target 4) for a bulk pallet -> result 1, a location of logical zone 4
     L1c return mode without the rule HAReturnPhysicalZone and without a single 4D zone -> NO_RETURN_ZONE
     G1  P7 with IsReturnAutoExec = 0 -> "off"
     G2  P7 without any NO_LOCATION skip -> "no location constraint"
   PART 2 - REAL (the Observer owns its transaction; the runner restores the DB). Edge simulated with its real procedures.
     R2a (guide T15) HA "full" (free HA locations XX): wave needs SKU 605 (bulk pallet) and SKU 33 -> P6 skips 605 NO_LOCATION;
         P7: TST-RT-K (SKU 33, still needed) stays; TST-RT-R1 (SKU 3, not needed) -> HAR order + RETURN task ORDERED
     R2b Observer -> command 'R' for TST-RT-R1 to a physical zone 1 location without logical zone, IsLogicalZoneReshuffle 1,
         TargetLogicalZoneId NULL; P8 COMMANDED; Edge done -> P8 COMPLETED, pallet out of HA
     R2c SKU 33 no longer needed (line picked) -> P7 returns TST-RT-K too
   V3 has its own pallets in HA (BLK_SKU_A0x, not needed by the test wave): PART 2 puts their articles on hold, so P7 does not
   return them and the lift is free for the test pallet (rows restored by the runner).
   Dropped from the old test (covered by other ha_repl tests or not portable):
     R1 T12/T13 (no HA location before the Observer -> task stays ORDERED; then COMMANDED / COMPLETED) - task_sync_level_check T3, hat_wave_close;
     R3 marking removed -> P8 FAILED - task_sync_level_check T5 / failed_task_*; R4 sweep runs P7 and P8 - time_window W1;
     old setup on fixture HU 1 / HU 4 (no longer stored on V3: no location) replaced by own pallets. */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
-- pallet with @Totes totes; @HA = 1 -> in an HA location (logical zone 4), else a bulk location on level 1, aisle >= 2
CREATE OR ALTER PROCEDURE #MakePallet
    @SKUId INT, @Batch VARCHAR(30), @BatchDate DATETIME, @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40), @HA BIT = 0, @HU BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT;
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
-- return / HA location search for a pallet: '<result> <msg> zone <physical> lz <logical zone or NULL>'
CREATE OR ALTER PROCEDURE #Find @Barcode VARCHAR(40), @Target INT, @S NVARCHAR(200) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HU BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = @Barcode);
    DECLARE @r INT, @m VARCHAR(100), @l VARCHAR(25), @rk INT, @z INT, @a INT, @sd VARCHAR(5), @b INT, @lv INT, @d INT, @ra INT, @p INT, @ai INT;
    EXEC dbo.ASRS_StoreIN_FindLocation_Zone @HUEntryId = @HU, @TargetLogicalZoneId = @Target,
         @LocationResult = @r OUTPUT, @LocationMsg = @m OUTPUT, @LocationId = @l OUTPUT, @Rank = @rk OUTPUT, @Zone = @z OUTPUT,
         @Aisle = @a OUTPUT, @Side = @sd OUTPUT, @Bay = @b OUTPUT, @Level = @lv OUTPUT, @Deep = @d OUTPUT, @Raster = @ra OUTPUT,
         @Position = @p OUTPUT, @Ref_AisleId = @ai OUTPUT;
    SELECT @S = CONCAT(@r, ' ', @m, CASE WHEN ISNULL(@l, '') <> '' THEN CONCAT(' zone ', (SELECT [Zone] FROM ASRS_StorageLocation WHERE LocationId = @l),
                                                                         ' lz ', ISNULL(CAST((SELECT Ref_LogicalZoneId FROM ASRS_StorageLocation WHERE LocationId = @l) AS VARCHAR(5)), 'NULL')) END);
    SELECT 'FIND' AS T, @Barcode AS Pallet, @Target AS Target, @r AS Result, @m AS Msg, @l AS LocationId;
END
GO
/* ================================================================== PART 1 (rolled back) */
BEGIN TRANSACTION;
DECLARE @S NVARCHAR(400), @M NVARCHAR(1000), @St INT;
EXEC #MakePallet 34, 'B-L1', '2026-01-01', 2, 50, 'TST-RT-L1H', 1;   -- in HA
EXEC #MakePallet 3,  'B-L1', '2026-01-01', 2, 50, 'TST-RT-L1B', 0;   -- in bulk

PRINT '=== L1 return mode (target NULL) for a pallet in HA';
EXEC #Find 'TST-RT-L1H', NULL, @S OUTPUT;
SET @S = CASE WHEN @S LIKE '1 % zone 1 lz NULL' THEN '1 zone 1 lz NULL' ELSE @S END;
EXEC #TS_Check 'L1 return mode -> result 1, physical zone 1 location without logical zone', '1 zone 1 lz NULL', @S;

PRINT '=== L1b HA mode (target 4) for a bulk pallet';
EXEC #Find 'TST-RT-L1B', 4, @S OUTPUT;
SET @S = CASE WHEN @S LIKE '1 % lz 4' THEN '1 lz 4' ELSE @S END;
EXEC #TS_Check 'L1b HA mode -> result 1, location of logical zone 4 (unchanged)', '1 lz 4', @S;

PRINT '=== L1c return mode without the rule and without a single 4D zone';
UPDATE Common_Master_Rule SET IsActive = 0 WHERE RuleName = 'HAReturnPhysicalZone';
UPDATE ASRS_Master_PhysicalZone SET VehicleType = 'X4D' WHERE VehicleType = '4D';
EXEC #Find 'TST-RT-L1H', NULL, @S OUTPUT;
EXEC #TS_Check 'L1c no return zone -> NO_RETURN_ZONE', '0 NO_RETURN_ZONE', @S;
UPDATE ASRS_Master_PhysicalZone SET VehicleType = '4D' WHERE VehicleType = 'X4D';
UPDATE Common_Master_Rule SET IsActive = 1 WHERE RuleName = 'HAReturnPhysicalZone';

PRINT '=== G1 P7 with IsReturnAutoExec = 0';
UPDATE ASRS_Master_Replenishment SET IsReturnAutoExec = 0 WHERE ReplenishmentType = 'HA';
EXEC dbo.ASRS_HA_Return_Plan @ResultStatus = @St OUTPUT, @ResultMsg = @M OUTPUT;
SET @S = CASE WHEN @M LIKE 'Return plan: off%' THEN 'off' ELSE @M END;
EXEC #TS_Check 'G1 IsReturnAutoExec 0 -> P7 off', 'off', @S;
UPDATE ASRS_Master_Replenishment SET IsReturnAutoExec = 1 WHERE ReplenishmentType = 'HA';

PRINT '=== G2 P7 without any NO_LOCATION skip';
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
EXEC dbo.ASRS_HA_Return_Plan @ResultStatus = @St OUTPUT, @ResultMsg = @M OUTPUT;
SET @S = CASE WHEN @M LIKE '%no location constraint%' THEN 'no location constraint' ELSE @M END;
EXEC #TS_Check 'G2 no NO_LOCATION skip -> nothing returned (no location constraint)', 'no location constraint', @S;
ROLLBACK TRANSACTION;
SET @S = CONCAT((SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'TST-RT-L1%'), ' ', (SELECT COUNT(*) FROM ASRS_Master_PhysicalZone WHERE VehicleType = '4D'));
EXEC #TS_Check 'PART 1 rolled back (no test pallet left, 4D zone back)', '0 1', @S;
GO

/* ================================================================== PART 2 (REAL) */
-- Edge with its real procedures: start -> pick-up 'TO' -> 'SI' at the command target -> command done
CREATE OR ALTER PROCEDURE #EdgeMove @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HU BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = @Barcode), @Seq BIGINT, @To VARCHAR(25);
    DECLARE @R TABLE (Msg NVARCHAR(500), [Status] INT);
    SELECT TOP 1 @Seq = SequenceNo, @To = LTRIM(RTRIM(ToLocationId)) FROM ASRS_HUCommands WHERE Ref_HU_EntryId = @HU ORDER BY SequenceNo DESC;
    IF @Seq IS NULL BEGIN SELECT 'EdgeMove' T, @Barcode Pallet, 'NO COMMAND' R; RETURN; END
    INSERT INTO @R EXEC dbo.ASRS_HUCommands_Update @Sequence = @Seq, @Ref_HUEntryID = @HU, @Status = 1, @UpdateType = 'Status';
    EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @HU, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
    EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @HU, @Status = 'SI', @Remark = 'test store-in', @UserId = 1, @LocationId = @To;
    UPDATE ASRS_StorageLocation SET Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC') WHERE LocationId = @To AND Ref_HUEntryId = @HU;
    INSERT INTO @R EXEC dbo.ASRS_HUCommands_Update @Sequence = @Seq, @Ref_HUEntryID = @HU, @Status = 2, @UpdateType = 'Status';
END
GO
-- latest HA task of a pallet: 'TaskType TaskStatus OrderType'
CREATE OR ALTER PROCEDURE #Task @Barcode VARCHAR(40), @S NVARCHAR(200) OUTPUT
AS
SELECT @S = ISNULL((SELECT TOP 1 CONCAT(T.TaskType, ' ', T.TaskStatus, ' ', SO.Ref_StoreOutRequestType)
                    FROM ASRS_HA_Task T JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId
                    LEFT JOIN ASRS_StoreOut_Order SO ON SO.StoreOutOrderId = T.Ref_StoreOutOrderId
                    WHERE HE.HUBarcode = @Barcode ORDER BY T.HATaskId DESC), '(no task)');
GO
PRINT '=== SETUP (REAL): other waves closed, markings off, leftover commands removed, return on; V3 HA pallets on hold';
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
DELETE FROM ASRS_HUCommands;
UPDATE ASRS_Master_Replenishment SET IsActive = 1, IsReturnAutoExec = 1 WHERE ReplenishmentType = 'HA';
UPDATE ASRS_Master_PhysicalZone SET ReshuffleStrategy = 'RETURN_TO_ORIGINAL'
WHERE ZoneId = 1 AND ISNULL(ReshuffleStrategy, '') NOT IN ('RETURN_TO_ORIGINAL', 'RELOCATE_NEAREST_EMPTY');
UPDATE A SET IsHold = 1
FROM HU_Article A JOIN HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId
JOIN ASRS_StorageLocation SL ON SL.Ref_HUEntryId = C.RootHUEntryId JOIN ASRS_View_HA_Zone Z ON Z.LogicalZoneId = SL.Ref_LogicalZoneId;
GO
PRINT '=== R2a HA full, wave needs 605 + 33 -> 605 NO_LOCATION; P7 returns the unneeded SKU 3 pallet, keeps SKU 33';
EXEC #MakePallet 3,   'B-R1', '2026-01-01', 2, 50,  'TST-RT-R1', 1;   -- SKU 3 in HA, not needed
EXEC #MakePallet 33,  'B-K',  '2026-01-01', 2, 192, 'TST-RT-K',  1;   -- SKU 33 in HA, needed
EXEC #MakePallet 605, 'B-R2', '2026-01-01', 2, 50,  'TST-RT-R2', 0;   -- SKU 605 in bulk
CREATE TABLE ##RT_Blocked (LocationId VARCHAR(25));
UPDATE ASRS_StorageLocation SET Ref_LocationConfigStatusId = dbo.ASRS_StatusId_Get('XX')
OUTPUT inserted.LocationId INTO ##RT_Blocked
WHERE Ref_LogicalZoneId = 4 AND Ref_HUEntryId IS NULL AND Ref_LocationConfigStatusId = dbo.ASRS_StatusId_Get('AV');
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-RT-W2","WaveSequence":2,"Priority":1,"Orders":[{"HostOrderId":"TST-RT-O2","OrderSequence":1,"LineItems":[{"SKU":"000420360","OrderEaches":80},{"SKU":"000200040","OrderEaches":500}]}]}';
EXEC dbo.ASRS_HA_Plan_Ledger;
EXEC dbo.ASRS_HA_Plan_Release;
DECLARE @S NVARCHAR(400), @M NVARCHAR(1000), @St INT;
SELECT @S = CONCAT(P.PlanStatus, ' ', P.SkipReason) FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId = 'TST-RT-W2' AND P.Ref_SKUId = 605;
EXEC #TS_Check 'R2a HA full -> SKU 605 skipped PARTIAL NO_LOCATION', 'PARTIAL NO_LOCATION', @S;
EXEC dbo.ASRS_HA_Return_Plan @ResultStatus = @St OUTPUT, @ResultMsg = @M OUTPUT;
EXEC #Task 'TST-RT-R1', @S OUTPUT;
EXEC #TS_Check 'R2a unneeded SKU 3 HA pallet -> RETURN task ORDERED on a HAR order', 'RETURN ORDERED HAR', @S;
EXEC #Task 'TST-RT-K', @S OUTPUT;
EXEC #TS_Check 'R2a SKU 33 still needed -> its HA pallet stays (no task)', '(no task)', @S;
GO
PRINT '=== R2b Observer -> R command to a zone 1 location without logical zone; P8 COMMANDED; Edge done -> COMPLETED';
DECLARE @HU BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TST-RT-R1'), @i INT = 0, @S NVARCHAR(400);
WHILE @i < 3 AND NOT EXISTS (SELECT 1 FROM ASRS_HUCommands WHERE Ref_HU_EntryId = @HU)
BEGIN
    EXEC dbo.ASRS_Job_StoreOutPalletObserver;
    SET @i += 1;
END
SELECT TOP 1 @S = CONCAT(C.OperationType, ' reshuffle ', C.IsLogicalZoneReshuffle, ' target ', ISNULL(CAST(C.TargetLogicalZoneId AS VARCHAR(5)), 'NULL'),
                         ' to zone ', SL.[Zone], ' lz ', ISNULL(CAST(SL.Ref_LogicalZoneId AS VARCHAR(5)), 'NULL'))
FROM ASRS_HUCommands C LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = LTRIM(RTRIM(C.ToLocationId))
WHERE C.Ref_HU_EntryId = @HU ORDER BY C.SequenceNo DESC;
SET @S = ISNULL(@S, 'no command');
EXEC #TS_Check 'R2b command R, IsLogicalZoneReshuffle 1, TargetLogicalZoneId NULL, to physical zone 1 without logical zone',
     'R reshuffle 1 target NULL to zone 1 lz NULL', @S;
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Task 'TST-RT-R1', @S OUTPUT;
EXEC #TS_Check 'R2b P8 -> RETURN task COMMANDED', 'RETURN COMMANDED HAR', @S;
EXEC #EdgeMove 'TST-RT-R1';
EXEC dbo.ASRS_HA_Task_Sync;
EXEC #Task 'TST-RT-R1', @S OUTPUT;
EXEC #TS_Check 'R2b Edge done -> P8 COMPLETED', 'RETURN COMPLETED HAR', @S;
SELECT @S = CONCAT(ST.Status, ' ', CASE WHEN SL.Ref_LogicalZoneId IS NULL AND SL.LocationId IS NOT NULL THEN 'bulk' WHEN SL.LocationId IS NULL THEN 'no location' ELSE 'HA' END)
FROM HU_Entry HE JOIN ASRS_Master_Status ST ON ST.StatusId = HE.Ref_StatusId
LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = HE.StorageLocation AND SL.Ref_HUEntryId = HE.HUEntryId WHERE HE.HUBarcode = 'TST-RT-R1';
EXEC #TS_Check 'R2b pallet stored in bulk (out of HA)', 'SI bulk', @S;
GO
PRINT '=== R2c SKU 33 no longer needed (line picked) -> P7 returns TST-RT-K';
UPDATE I SET PickedEaches = I.OrderEaches
FROM ASRS_HA_WaveOrderItem I JOIN ASRS_HA_WaveOrder WO ON WO.HAWaveOrderId = I.Ref_HAWaveOrderId
WHERE WO.HostOrderId = 'TST-RT-O2' AND I.Ref_SKUId = 33;
DECLARE @S NVARCHAR(400), @M NVARCHAR(1000), @St INT;
EXEC dbo.ASRS_HA_Return_Plan @ResultStatus = @St OUTPUT, @ResultMsg = @M OUTPUT;
EXEC #Task 'TST-RT-K', @S OUTPUT;
EXEC #TS_Check 'R2c SKU 33 picked -> its HA pallet gets a RETURN task', 'RETURN ORDERED HAR', @S;
UPDATE SL SET Ref_LocationConfigStatusId = dbo.ASRS_StatusId_Get('AV') FROM ASRS_StorageLocation SL JOIN ##RT_Blocked B ON B.LocationId = SL.LocationId;
DROP TABLE ##RT_Blocked;
GO
:r _common\_end.sql
