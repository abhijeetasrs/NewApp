-- Test    : M06 fixes: P6 plans level-1 pallets only (NO_LOCATION otherwise), P8 keeps/completes/fails tasks by Observer V4 result, slotting view, sweep trigger in a transaction
-- Area    : ha_repl
-- Type    : REAL
-- Ref     : Review M06 F01 / F04 / F08 (SQL\V3\M06_HA_Replenishment.sql)
-- Owner   : Abhijeet            Created: 19-11-2026
-- Was     : tests\v3\test_v3_m06.sql
/* =====================================================================================
   Test for review M06 fixes (SQL\V3\M06_HA_Replenishment.sql). V3 test copy only, after tests\v3\00_V3_TestData.sql
   and SQL\V3\M05-F01_ASRS_StoreOUT_Order_Add.sql. Every case runs in its own transaction and is rolled back.
   HA = logical zone 4, aisle 1, level 1 only (V3 site setup). SKU 605 (000420360) is class A.
   Without the M06 file (old code) the same script shows the "before" behaviour.
     T1 F01 P6  older pallet on level 2, newer on level 1, need 50 -> level-1 pallet planned (before: level-2 pallet)
     T2 F01 P6  pallets only on levels 2 and 3 -> nothing planned, SkipReason NO_LOCATION (before: planned + released)
     T3 F01 P8  released task, Observer V4 result NO_ZONE_LOCATION -> task stays ORDERED (before: FAILED, mark DROPPED)
     T4 F01 P8  same, pallet already in HA -> COMPLETED, mark STORED (before: FAILED)
     T5 F01 P8  result COMMIT_ERROR -> FAILED as before
     T6 F08     ASRS_View_HA_SKUSlotting has no EMPTY_PALLET / DUMMY_SKU row (before: both listed)
     T7 F04     ASRS_HA_Sweep_Trigger inside and outside a transaction -> no error, transaction still usable
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MakePallet
    @SKUId INT, @Batch VARCHAR(30), @BatchDate DATETIME, @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40), @Level INT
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
CREATE OR ALTER PROCEDURE #Show @T VARCHAR(10)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @T AS T, 'PLAN' AS X, P.Ref_SKUId SKU, P.NetEaches Net, P.PlannedPallets Pallets, P.PlanStatus, P.SkipReason
    FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId LIKE 'TST-%';
    SELECT @T AS T, 'MARK' AS X, M.HUBarcode, SL.[Level], M.MarkStatus, T.TaskStatus, LEFT(T.ResultText, 60) AS ResultText
    FROM ASRS_HA_PalletMark M JOIN ASRS_HA_Wave W ON W.HAWaveId = M.Ref_HAWaveId
    JOIN HU_Entry HE ON HE.HUEntryId = M.Ref_HUEntryId LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = HE.StorageLocation
    LEFT JOIN ASRS_HA_Task T ON T.HATaskId = M.Ref_HATaskId
    WHERE W.HostWaveId LIKE 'TST-%' ORDER BY M.MarkId;
END
GO
-- for the checks: marks of the test wave as HUBarcode:MarkStatus:TaskStatus, and the plan row as PlanStatus/SkipReason
CREATE OR ALTER PROCEDURE #State @Marks NVARCHAR(400) OUTPUT, @PlanSt NVARCHAR(100) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Marks = ISNULL(STRING_AGG(CONCAT(M.HUBarcode, ':', M.MarkStatus, ':', T.TaskStatus), ',') WITHIN GROUP (ORDER BY M.MarkId), '(none)')
    FROM ASRS_HA_PalletMark M JOIN ASRS_HA_Wave W ON W.HAWaveId = M.Ref_HAWaveId LEFT JOIN ASRS_HA_Task T ON T.HATaskId = M.Ref_HATaskId
    WHERE W.HostWaveId LIKE 'TST-%';
    SELECT @PlanSt = STRING_AGG(CONCAT(P.PlanStatus, '/', P.SkipReason), ',')
    FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId LIKE 'TST-%';
END
GO
CREATE OR ALTER PROCEDURE #Plan
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #o1 (Msg NVARCHAR(4000), [Status] INT, HAWaveId BIGINT, OrdersAccepted INT, LinesAccepted INT, LinesRejected INT);
    EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":50}]}]}';
    EXEC ASRS_HA_Plan_Ledger;
    EXEC ASRS_HA_Plan_Release;
END
GO
-- old waves / markings out of the way (dock frontier), inside each tran below
PRINT '=== T1 F01 P6: older pallet on level 2, newer on level 1 -> expect the level-1 pallet (TSTP-L1) planned and released';
BEGIN TRAN;
EXEC #MakePallet 605, 'OLD', '2025-01-01', 2, 50, 'TSTP-L2', 2;
EXEC #MakePallet 605, 'NEW', '2026-01-01', 2, 50, 'TSTP-L1', 1;
EXEC #Plan;
EXEC #Show 'T1';
DECLARE @M NVARCHAR(400), @P NVARCHAR(100);
EXEC #State @M OUTPUT, @P OUTPUT;
EXEC #TS_Check 'T1 level-1 pallet planned and released (not the older level-2 one)', 'TSTP-L1:RELEASED:ORDERED', @M;
ROLLBACK;
GO
PRINT '=== T2 F01 P6: pallets only on levels 2 and 3 -> expect no mark, PARTIAL / NO_LOCATION';
BEGIN TRAN;
EXEC #MakePallet 605, 'OLD', '2025-01-01', 2, 50, 'TSTP-L2', 2;
EXEC #MakePallet 605, 'OLD', '2025-01-01', 2, 50, 'TSTP-L3', 3;
EXEC #Plan;
EXEC #Show 'T2';
DECLARE @M NVARCHAR(400), @P NVARCHAR(100);
EXEC #State @M OUTPUT, @P OUTPUT;
EXEC #TS_Check 'T2 pallets only on levels 2/3 -> no mark', '(none)', @M;
EXEC #TS_Check 'T2 plan PARTIAL / NO_LOCATION', 'PARTIAL/NO_LOCATION', @P;
ROLLBACK;
GO
PRINT '=== T3 F01 P8: released task, V4 result NO_ZONE_LOCATION -> expect task ORDERED, mark RELEASED';
BEGIN TRAN;
EXEC #MakePallet 605, 'NEW', '2026-01-01', 2, 50, 'TSTP-L1', 1;
EXEC #Plan;
UPDATE HM SET LastAttemptResult = 'NO_ZONE_LOCATION', LastAttemptOn = GETDATE()
FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId WHERE HE.HUBarcode = 'TSTP-L1';
EXEC ASRS_HA_Task_Sync;
EXEC #Show 'T3';
DECLARE @M NVARCHAR(400), @P NVARCHAR(100);
EXEC #State @M OUTPUT, @P OUTPUT;
EXEC #TS_Check 'T3 V4 NO_ZONE_LOCATION -> task stays ORDERED, mark RELEASED', 'TSTP-L1:RELEASED:ORDERED', @M;
ROLLBACK;
GO
PRINT '=== T4 F01 P8: same, pallet already sits in HA -> expect COMPLETED, mark STORED';
BEGIN TRAN;
EXEC #MakePallet 605, 'NEW', '2026-01-01', 2, 50, 'TSTP-L1', 1;
EXEC #Plan;
DECLARE @HU BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TSTP-L1');
DECLARE @HALoc VARCHAR(25) = (SELECT TOP 1 SL.LocationId FROM ASRS_StorageLocation SL JOIN ASRS_View_HA_Zone Z ON Z.LogicalZoneId = SL.Ref_LogicalZoneId
                              WHERE SL.Ref_HUEntryId IS NULL ORDER BY SL.LocationId);
UPDATE ASRS_StorageLocation SET Ref_HUEntryId = NULL, Ref_InventoryStatusId = 21 WHERE Ref_HUEntryId = @HU;
UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @HALoc;
UPDATE HU_Entry SET StorageLocation = @HALoc WHERE HUEntryId = @HU;
UPDATE ASRS_StoreOut_HUMarking SET LastAttemptResult = 'NO_ZONE_LOCATION', LastAttemptOn = GETDATE() WHERE Ref_HUEntryId = @HU;
EXEC ASRS_HA_Task_Sync;
EXEC #Show 'T4';
DECLARE @M NVARCHAR(400), @P NVARCHAR(100);
EXEC #State @M OUTPUT, @P OUTPUT;
EXEC #TS_Check 'T4 NO_ZONE_LOCATION, pallet already in HA -> COMPLETED, mark STORED', 'TSTP-L1:STORED:COMPLETED', @M;
ROLLBACK;
GO
PRINT '=== T5 F01 P8: V4 result COMMIT_ERROR -> expect FAILED, mark DROPPED (as before)';
BEGIN TRAN;
EXEC #MakePallet 605, 'NEW', '2026-01-01', 2, 50, 'TSTP-L1', 1;
EXEC #Plan;
UPDATE HM SET LastAttemptResult = 'COMMIT_ERROR', LastAttemptOn = GETDATE()
FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId WHERE HE.HUBarcode = 'TSTP-L1';
EXEC ASRS_HA_Task_Sync;
EXEC #Show 'T5';
DECLARE @M NVARCHAR(400), @P NVARCHAR(100);
EXEC #State @M OUTPUT, @P OUTPUT;
EXEC #TS_Check 'T5 V4 COMMIT_ERROR -> FAILED, mark DROPPED', 'TSTP-L1:DROPPED:FAILED', @M;
ROLLBACK;
GO
PRINT '=== T6 F08: internal SKUs in the HA slotting view -> expect 0 rows';
SELECT 'T6' T, SKUId, SKU FROM ASRS_View_HA_SKUSlotting WHERE SKU IN ('EMPTY_PALLET', 'DUMMY_SKU');
SELECT 'T6' T, COUNT(*) AS HA_SKUs_listed FROM ASRS_View_HA_SKUSlotting;
DECLARE @N INT = (SELECT COUNT(*) FROM ASRS_View_HA_SKUSlotting WHERE SKU IN ('EMPTY_PALLET', 'DUMMY_SKU'));
EXEC #TS_Check 'T6 no EMPTY_PALLET / DUMMY_SKU in the HA slotting view', 0, @N;
GO
PRINT '=== T7 F04: sweep trigger with IsAutoExec = 1, outside and inside a transaction -> no error, transaction usable';
DECLARE @Auto BIT = (SELECT IsAutoExec FROM ASRS_Master_Replenishment WHERE ReplenishmentType = 'HA'), @R1 NVARCHAR(400), @R2 NVARCHAR(400);
UPDATE ASRS_Master_Replenishment SET IsAutoExec = 1 WHERE ReplenishmentType = 'HA';
BEGIN TRY EXEC dbo.ASRS_HA_Sweep_Trigger; SET @R1 = 'outside: OK'; END TRY BEGIN CATCH SET @R1 = 'outside: ERROR ' + ERROR_MESSAGE(); END CATCH
BEGIN TRAN;
BEGIN TRY EXEC dbo.ASRS_HA_Sweep_Trigger; SET @R2 = CONCAT('inside: OK, tran state ', XACT_STATE()); END TRY BEGIN CATCH SET @R2 = 'inside: ERROR ' + ERROR_MESSAGE(); END CATCH
ROLLBACK;
UPDATE ASRS_Master_Replenishment SET IsAutoExec = @Auto WHERE ReplenishmentType = 'HA';   -- back to the V3 value (1 since 14-Dec)
SELECT 'T7' T, @R1 R UNION ALL SELECT 'T7', @R2;
EXEC #TS_Check 'T7 sweep trigger outside a transaction -> no error', 'outside: OK', @R1;
EXEC #TS_Check 'T7 sweep trigger inside a transaction -> no error, transaction usable', 'inside: OK, tran state 1', @R2;
GO
SELECT 'after' T, (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'TSTP-L%') TestPallets, (SELECT COUNT(*) FROM ASRS_HA_Wave WHERE HostWaveId LIKE 'TST-%') TestWaves;
DECLARE @L INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'TSTP-L%') + (SELECT COUNT(*) FROM ASRS_HA_Wave WHERE HostWaveId LIKE 'TST-%');
EXEC #TS_Check 'no test pallets / waves left (cases rolled back)', 0, @L;
GO
:r _common\_end.sql
