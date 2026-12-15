-- Test    : DMS scheduler M05 fixes: DMS stock by zone rule, picked totes in transit counted as open qty, DMSR order number from a sequence
-- Area    : dms_repl
-- Type    : REAL
-- Ref     : M05-F05, M05-F02, M05-F06 (SQL\V3\M05_ASRS_Replenishment_Scheduler_DMS.sql)
-- Owner   : Abhijeet            Created: 19-11-2026
-- Was     : tests\v3\test_v3_m05_scheduler.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test for review M05 fixes in the DMS scheduler (SQL\V3\M05_ASRS_Replenishment_Scheduler_DMS.sql):
     M05-F05 DMS stock by zone id (rule DMSReplenishmentZoneId)
     M05-F02 totes picked for a DMSR order and not yet in DMS stock counted as open qty
     M05-F06 DMSR order number from a sequence (survives deleted RunLog rows)
   REAL RUN on the V3 test copy only (name with "Test", never AD_A1636_ASRS_Dev_V3).
   Order: restore V3_Tests, tests\v3\00_V3_TestData.sql, SQL\V3\M05-F01_..., SQL\V3\M05_... , this file.
   Without the M05 file (old scheduler) the same script shows the "before" values.
   Data: SKU 605, CPD 100, DMS slotting Min x1 / Max x3 -> Min 100, Max 300; 4 pallets of 4 totes x 50.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MakePallet
    @SKUId INT, @Batch VARCHAR(30), @BatchDate DATETIME, @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40), @MinAisle INT = 2
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT, @HU BIGINT;
    SELECT TOP 1 @Loc = SL.LocationId
    FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= @MinAisle AND SL.[Level] = 1
      AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay
                      AND X.Side = SL.Side AND X.[Zone] = SL.[Zone]
                      AND (X.Ref_HUEntryId IS NOT NULL OR X.Ref_InventoryStatusId <> 21 OR X.Ref_LocationConfigStatusId <> 26))
      AND NOT EXISTS (SELECT 1 FROM ASRS_Bay B WHERE B.IsLocked = 1 AND B.Ref_AisleId = SL.Ref_AisleId AND B.Bay = SL.Bay AND B.Side = SL.Side)
      AND NOT EXISTS (SELECT 1 FROM ASRS_Aisle A WHERE A.AisleId = SL.Ref_AisleId AND (A.IsHault = 1 OR A.Mode = 'RS'))
    ORDER BY SL.Ref_AisleId, SL.[Level], SL.Bay, SL.Side, SL.Deep DESC;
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
CREATE OR ALTER PROCEDURE #Run @Label VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Max BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0);
    CREATE TABLE #sink1 (x INT);   -- result sets of the run are not needed
    BEGIN TRY
        EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1;
    END TRY
    BEGIN CATCH
        SELECT @Label AS T, 'RAISED' AS R, ERROR_MESSAGE() AS Error;
    END CATCH
    SELECT @Label AS T, R.RunStatus, R.HostOrderId, D.DMSQty, D.OpenQty, D.OrderQty, D.Result, LEFT(R.Message, 120) AS Message
    FROM ASRS_Replenishment_RunLog R LEFT JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId AND D.Ref_SKUId = 605
    WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS';
END
GO
-- suite: last DMS run (status, order, detail of SKU 605) for the checks
CREATE OR ALTER PROCEDURE #Last @St VARCHAR(40) OUTPUT, @Host VARCHAR(60) OUTPUT, @DMS INT OUTPUT, @Open INT OUTPUT, @OrdQ INT OUTPUT, @Res VARCHAR(100) OUTPUT, @Msg NVARCHAR(400) OUTPUT
AS
    SELECT TOP 1 @St = R.RunStatus, @Host = R.HostOrderId, @DMS = D.DMSQty, @Open = D.OpenQty, @OrdQ = D.OrderQty, @Res = D.Result, @Msg = LEFT(R.Message, 400)
    FROM ASRS_Replenishment_RunLog R LEFT JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId AND D.Ref_SKUId = 605
    WHERE R.ReplenishmentType = 'DMS' ORDER BY R.RunId DESC;
GO

PRINT '=== SETUP: old waves closed, DMS row Min x1 / Max x3, slotting + CPD 100 for SKU 605, 4 pallets (4 totes x 50)';
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
IF NOT EXISTS (SELECT 1 FROM ASRS_Master_Replenishment WHERE ReplenishmentType = 'DMS')
    INSERT INTO ASRS_Master_Replenishment (ReplenishmentType, Description, MinLevelMultiplier, MaxLevelMultiplier, IsAutoExec, IsActive)
    VALUES ('DMS', 'DMS replenishment (TEST)', 1, 3, 0, 1);
ELSE
    UPDATE ASRS_Master_Replenishment SET MinLevelMultiplier = 1, MaxLevelMultiplier = 3, IsActive = 1 WHERE ReplenishmentType = 'DMS';
IF NOT EXISTS (SELECT 1 FROM ASRS_Master_Slotting WHERE SlotType = 'DMS' AND Ref_SKUId = 605)
    INSERT INTO ASRS_Master_Slotting (SlotType, Ref_SKUId, IsActive) VALUES ('DMS', 605, 1);
UPDATE ASRS_Master_SKU SET DailyConsumptionQty = 100 WHERE SKUId = 605;
EXEC #MakePallet 605, 'B-DMS', '2026-01-01', 4, 50, 'TST-DMS-P1', 2;
EXEC #MakePallet 605, 'B-DMS', '2026-01-01', 4, 50, 'TST-DMS-P2', 3;
EXEC #MakePallet 605, 'B-DMS', '2026-02-01', 4, 50, 'TST-DMS-P3', 4;
EXEC #MakePallet 605, 'B-DMS', '2026-02-01', 4, 50, 'TST-DMS-P4', 5;
SELECT 'SETUP' T, (SELECT DefaultValue FROM Common_Master_Rule WHERE RuleName = 'DMSReplenishmentZoneId') AS ZoneRule,
       (SELECT CAST(current_value AS INT) FROM sys.sequences WHERE name = 'ASRS_Seq_DMSR_OrderNo') AS SeqValue,
       (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'TST-DMS-P_') AS Pallets;
-- suite: the sequence is no longer at 0 on V3 (data drift) -> the first order is DMSR-<sequence + 1>, kept in #Ctx for later batches
CREATE TABLE #Ctx (SeqBefore INT, R1Host VARCHAR(60));
INSERT #Ctx (SeqBefore) SELECT CAST(current_value AS INT) FROM sys.sequences WHERE name = 'ASRS_Seq_DMSR_OrderNo';
GO

PRINT '=== R1 first run -> expect Completed, DMSR-1 (sequence), DMS 0, Open 0, Order 300 (2 oldest pallets marked)';
EXEC #Run 'R1';
SELECT 'R1' T, HE.HUBarcode, HM.Ref_WaveId, HE.Ref_StatusId FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-DMS-P_' AND HM.IsActive = 1;
DECLARE @St VARCHAR(40), @Host VARCHAR(60), @DMS INT, @Open INT, @OrdQ INT, @Res VARCHAR(100), @Msg NVARCHAR(400), @ExpHost VARCHAR(60), @Marked NVARCHAR(400);
EXEC #Last @St OUTPUT, @Host OUTPUT, @DMS OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Res OUTPUT, @Msg OUTPUT;
UPDATE #Ctx SET R1Host = @Host;
SELECT @ExpHost = CONCAT('DMSR-', SeqBefore + 1) FROM #Ctx;
SELECT @Marked = STRING_AGG(HE.HUBarcode, ',') WITHIN GROUP (ORDER BY HE.HUBarcode) FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId
WHERE HE.HUBarcode LIKE 'TST-DMS-P_' AND HM.IsActive = 1;
EXEC #TS_Check 'R1 run status', 'Completed', @St;
EXEC #TS_Check 'R1 order number from the sequence', @ExpHost, @Host, 'DMSR-1 on a fresh sequence; V3 sequence already used -> DMSR-<sequence+1>';
EXEC #TS_Check 'R1 DMS qty', 0, @DMS;
EXEC #TS_Check 'R1 open qty', 0, @Open;
EXEC #TS_Check 'R1 order qty', 300, @OrdQ;
EXEC #TS_Check 'R1 2 oldest pallets marked', 'TST-DMS-P1,TST-DMS-P2', @Marked;
GO

PRINT '=== F05a rule -> zone 1 (4D): DMS qty must now be the 4D stock of SKU 605 (proves the zone id is read)';
UPDATE Common_Master_Rule SET DefaultValue = '1' WHERE RuleName = 'DMSReplenishmentZoneId';
EXEC #Run 'F05a';
DECLARE @St VARCHAR(40), @Host VARCHAR(60), @DMS INT, @Open INT, @OrdQ INT, @Res VARCHAR(100), @Msg NVARCHAR(400), @YN VARCHAR(3);
EXEC #Last @St OUTPUT, @Host OUTPUT, @DMS OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Res OUTPUT, @Msg OUTPUT;
SET @YN = CASE WHEN @DMS > 0 THEN 'yes' ELSE 'no' END;
EXEC #TS_Check 'F05a zone rule 1 -> DMS qty is 4D stock (> 0)', 'yes', @YN, @DMS;
PRINT '=== F05b rule missing -> expect run Failed "DMS zone not configured", nothing ordered';
UPDATE Common_Master_Rule SET RuleName = 'DMSReplenishmentZoneId_TESTOFF' WHERE RuleName = 'DMSReplenishmentZoneId';
EXEC #Run 'F05b';
EXEC #Last @St OUTPUT, @Host OUTPUT, @DMS OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Res OUTPUT, @Msg OUTPUT;
SET @YN = CASE WHEN @Msg LIKE 'DMS zone not configured%' THEN 'yes' ELSE 'no' END;
EXEC #TS_Check 'F05b rule missing -> run Failed', 'Failed', @St;
EXEC #TS_Check 'F05b message "DMS zone not configured"', 'yes', @YN, @Msg;
EXEC #TS_Check 'F05b nothing ordered', NULL, @Host;
UPDATE Common_Master_Rule SET RuleName = 'DMSReplenishmentZoneId', DefaultValue = '2' WHERE RuleName = 'DMSReplenishmentZoneId_TESTOFF';
UPDATE Common_Master_Rule SET DefaultValue = '2' WHERE RuleName = 'DMSReplenishmentZoneId';
GO

PRINT '=== F02 pallet P1 reached GTP: DMSR line completed (IZ), 2 totes picked (RG, GTP loop, no location)';
DECLARE @Ord BIGINT = (SELECT StoreOutOrderId FROM ASRS_StoreOut_Order WHERE HostOrderId = (SELECT R1Host FROM #Ctx));   -- was 'DMSR-1'
UPDATE ASRS_StoreOut_OrderItem SET Ref_StatusId = dbo.ASRS_StatusId_Get('IZ') WHERE Ref_StoreOutOrderId = @Ord;
EXEC dbo.ASRS_ChildHUPicking_Confirmation N'{"HUBarcode":"TST-DMS-P1-T1"}';
EXEC dbo.ASRS_ChildHUPicking_Confirmation N'{"HUBarcode":"TST-DMS-P1-T2"}';
SELECT 'F02' T, HE.HUBarcode, HE.Ref_StatusId, HE.Ref_Current_PhysicalZone, HE.StorageLocation, L.StoreOutOrderId, L.HUEachesQty
FROM ASRS_ChildHUPicking_Log L JOIN HU_Entry HE ON HE.HUEntryId = L.ChildHUEntryId WHERE HE.HUBarcode LIKE 'TST-DMS-P1-T%';
PRINT '=== F02a run -> expect DMS 0, Open 100 (2 totes in transit), Order 200 (before the fix: Open 0, Order 300)';
EXEC #Run 'F02a';
DECLARE @St VARCHAR(40), @Host VARCHAR(60), @DMS INT, @Open INT, @OrdQ INT, @Res VARCHAR(100), @Msg NVARCHAR(400);
EXEC #Last @St OUTPUT, @Host OUTPUT, @DMS OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Res OUTPUT, @Msg OUTPUT;
EXEC #TS_Check 'F02a DMS qty', 0, @DMS;
EXEC #TS_Check 'F02a open qty = 2 totes in transit', 100, @Open;
EXEC #TS_Check 'F02a order qty', 200, @OrdQ;
GO
PRINT '=== F02b tote T1 gets a DMS location (TI) -> it is DMS stock now: expect DMS 50, Open 50 + open qty of the R/F02a orders';
DECLARE @Loc VARCHAR(25) = (SELECT TOP 1 LocationId FROM ASRS_StorageLocation WHERE [Zone] = 2 AND Ref_HUEntryId IS NULL AND Ref_InventoryStatusId = 21 ORDER BY LocationId);
UPDATE HU_Entry SET StorageLocation = @Loc, Ref_StatusId = dbo.ASRS_StatusId_Get('TI') WHERE HUBarcode = 'TST-DMS-P1-T1';
UPDATE ASRS_StorageLocation SET Ref_HUEntryId = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TST-DMS-P1-T1') WHERE LocationId = @Loc;
-- close the F02a order so only the two totes matter
UPDATE I SET Ref_StatusId = dbo.ASRS_StatusId_Get('IX') FROM ASRS_StoreOut_OrderItem I JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId
WHERE O.Ref_StoreOutRequestType = 'DMSR' AND O.HostOrderId <> (SELECT R1Host FROM #Ctx);   -- was 'DMSR-1'
UPDATE ASRS_StoreOut_Order SET Ref_StatusId = dbo.ASRS_StatusId_Get('OX') WHERE Ref_StoreOutRequestType = 'DMSR' AND HostOrderId <> (SELECT R1Host FROM #Ctx);   -- was 'DMSR-1'
EXEC #Run 'F02b';
DECLARE @St VARCHAR(40), @Host VARCHAR(60), @DMS INT, @Open INT, @OrdQ INT, @Res VARCHAR(100), @Msg NVARCHAR(400);
EXEC #Last @St OUTPUT, @Host OUTPUT, @DMS OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Res OUTPUT, @Msg OUTPUT;
EXEC #TS_Check 'F02b tote with DMS location is DMS stock', 50, @DMS;
EXEC #TS_Check 'F02b open qty = 1 tote still in transit', 50, @Open, 'R1 line IZ, F02a order closed -> no other open qty';
GO

PRINT '=== F06 RunLog rows deleted (test only) -> next order number continues, not DMSR-1 again';
UPDATE I SET Ref_StatusId = dbo.ASRS_StatusId_Get('IX') FROM ASRS_StoreOut_OrderItem I JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId
WHERE O.Ref_StoreOutRequestType = 'DMSR' AND O.HostOrderId <> (SELECT R1Host FROM #Ctx);   -- was 'DMSR-1'
UPDATE ASRS_StoreOut_Order SET Ref_StatusId = dbo.ASRS_StatusId_Get('OX') WHERE Ref_StoreOutRequestType = 'DMSR' AND HostOrderId <> (SELECT R1Host FROM #Ctx);   -- was 'DMSR-1'
SELECT 'F06' T, STRING_AGG(HostOrderId, ', ') AS NumbersUsedSoFar FROM ASRS_Replenishment_RunLog WHERE HostOrderId LIKE 'DMSR-%';
DELETE D FROM ASRS_Replenishment_RunLogDetail D JOIN ASRS_Replenishment_RunLog R ON R.RunId = D.Ref_RunId WHERE R.ReplenishmentType = 'DMS';
DELETE FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS';
-- 2026-11-25 (DMS-CAP): the scheduler now orders only what 4D can supply; P1-P4 are used by the earlier orders -> one more pallet
EXEC #MakePallet 605, 'B-DMS', '2026-03-01', 4, 50, 'TST-DMS-P5', 6;
EXEC #Run 'F06';
SELECT 'F06' T, HostOrderId, COUNT(*) AS OrdersWithThisNumber FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'DMSR-%' GROUP BY HostOrderId ORDER BY HostOrderId;
DECLARE @St VARCHAR(40), @Host VARCHAR(60), @DMS INT, @Open INT, @OrdQ INT, @Res VARCHAR(100), @Msg NVARCHAR(400), @Dup INT, @R1 VARCHAR(60), @YN VARCHAR(3);
EXEC #Last @St OUTPUT, @Host OUTPUT, @DMS OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Res OUTPUT, @Msg OUTPUT;
SELECT @R1 = R1Host FROM #Ctx;
SET @Dup = (SELECT COUNT(*) FROM (SELECT HostOrderId FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'DMSR-%' GROUP BY HostOrderId HAVING COUNT(*) > 1) x);
SET @YN = CASE WHEN @Host IS NOT NULL AND @Host <> @R1 THEN 'yes' ELSE 'no' END;
EXEC #TS_Check 'F06 run after RunLog delete completes', 'Completed', @St;
EXEC #TS_Check 'F06 new order number, not the first one again', 'yes', @YN, @Host;
EXEC #TS_Check 'F06 no order number used twice', 0, @Dup;
GO
:r _common\_end.sql
