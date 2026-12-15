-- Test    : P9 ASRS_HA_Wave_Status (FULL / PARTIAL / SHORT, alert once), P10 ASRS_HA_Readiness_Get (on-hand only), P11 sweep refusals and one-sweep done check
-- Area    : ha_repl
-- Type    : REAL
-- Ref     : 07_HA_Replenishment.sql section D (P9, P10, P11); guide T20, T22
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\test_07d_status_sweep.sql (V2-era, BlinkIt_Asrs data, HU 1 / HU 4) - ported to V3 / own test pallets
/* PART 1 (P9, P10) - one transaction, rolled back. Other open HA waves closed inside it.
   SKU 33 (000200040) on hand in HA = own test pallet TST-D-H (2 x 192 = 384; fixture HU 4 is no longer stored on V3).
   W1 (prio 1): SKU 33 300 | W2 (prio 2): SKU 33 200 + SKU 605 50 | W3 (prio 3): SKU 3 100; after P5 the ledger rows are set
   as P6 would: W2 / 605 PARTIAL CAP_REACHED, W3 / 3 SHORT NO_STOCK.
     A1 P9 -> W1 FULL, W2 PARTIAL, W3 SHORT with ShortAlertedOn set (W1 / W2 not alerted)
     A2 P9 again -> alert only once (ShortAlertedOn unchanged)
     A3 W3 covered -> W3 FULL, ShortAlertedOn stays
     B1 P10 -> IsReady = on-hand >= ahead + remaining: W1 / 33 ready; W2 / 33 not (ahead 300 + 200 > 384); 605 / 3 no HA stock -> not ready
     B2 (T22) a SKU 33 pallet on its way to HA (RELEASED mark) -> inbound 384, on-hand 384 unchanged, W2 / 33 still not ready
   PART 2 (P11) - REAL sweeps (the sweep refuses to run inside a transaction):
     S1 sweep inside a transaction -> refused (Status 0)
     S2 automatic sweep with IsAutoExec = 0 (test sets it; V3 has 1 since 14-Dec) -> skipped, no RunLog row
     S3 done check: wave received, ONE manual sweep -> 2 marks RELEASED, 2 REPLEN tasks ORDERED on one HAT order, HUMarking rows;
        RunLog Completed, LinesOrdered 2, "new tasks 2 (REPLEN 2, RETURN 0)", P6 / P7 done
   Dropped from the old test: S5 (failing step reported) - it renamed table ASRS_HU_Commands_Archive (schema change, not allowed in
   the suite); S4 (two sweeps at once) - needs two sessions, manual only. */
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
-- status of the test waves: 'W1:FULL,W2:PARTIAL,...' (+ '!' when ShortAlertedOn is set)
CREATE OR ALTER PROCEDURE #WaveSt @S NVARCHAR(400) OUTPUT
AS
SELECT @S = STRING_AGG(CONCAT(RIGHT(HostWaveId, 2), ':', PlanStatus, CASE WHEN ShortAlertedOn IS NOT NULL THEN '!' END), ',') WITHIN GROUP (ORDER BY HostWaveId)
FROM ASRS_HA_Wave WHERE HostWaveId LIKE 'TST-D-W%';
GO
/* ================================================================== PART 1: P9, P10 (rolled back) */
DECLARE @B INT = (SELECT COUNT(*) FROM ASRS_HA_Wave) + (SELECT COUNT(*) FROM ASRS_HA_WaveSKUPlan) + (SELECT COUNT(*) FROM ASRS_HA_PalletMark);
DECLARE @S NVARCHAR(1000), @Al1 DATETIME, @Al2 DATETIME;
DECLARE @R10 TABLE (HostWaveId VARCHAR(50), WaveRank INT, PlanStatus VARCHAR(20), SKU VARCHAR(50), DemandEaches INT, PickedEaches INT,
                    RemainingEaches INT, AheadEaches INT, HAOnHandEaches INT, IsReady BIT);
BEGIN TRANSACTION;
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
EXEC #MakePallet 33, 'B-DH', '2026-01-01', 2, 192, 'TST-D-H', 1;   -- 384 of SKU 33 on hand in HA
EXEC ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-D-W1","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"TST-D-O1","OrderSequence":1,"LineItems":[{"SKU":"000200040","OrderEaches":300}]}]}';
EXEC ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-D-W2","WaveSequence":2,"Priority":2,"Orders":[{"HostOrderId":"TST-D-O2","OrderSequence":1,"LineItems":[{"SKU":"000200040","OrderEaches":200},{"SKU":"000420360","OrderEaches":50}]}]}';
EXEC ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-D-W3","WaveSequence":3,"Priority":3,"Orders":[{"HostOrderId":"TST-D-O3","OrderSequence":1,"LineItems":[{"SKU":"A410124","OrderEaches":100}]}]}';
EXEC ASRS_HA_Plan_Ledger;
-- what P6 would write: W2 SKU 605 skipped at its cap, W3 SKU 3 without stock
UPDATE P SET SkipReason = 'CAP_REACHED', PlanStatus = 'PARTIAL'
FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId = 'TST-D-W2' AND P.Ref_SKUId = 605;
UPDATE P SET SkipReason = 'NO_STOCK', PlanStatus = 'SHORT'
FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId = 'TST-D-W3';

PRINT '=== A1 P9';
EXEC ASRS_HA_Wave_Status;
EXEC #WaveSt @S OUTPUT;
EXEC #TS_Check 'A1 P9 -> W1 FULL, W2 PARTIAL, W3 SHORT + alert (only W3 alerted)', 'W1:FULL,W2:PARTIAL,W3:SHORT!', @S;
SET @Al1 = (SELECT ShortAlertedOn FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-D-W3');

PRINT '=== A2 P9 again';
WAITFOR DELAY '00:00:00.100';
EXEC ASRS_HA_Wave_Status;
SET @Al2 = (SELECT ShortAlertedOn FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-D-W3');
SET @S = CASE WHEN @Al1 = @Al2 THEN 'unchanged' ELSE CONCAT(CONVERT(VARCHAR(23), @Al1, 121), ' -> ', CONVERT(VARCHAR(23), @Al2, 121)) END;
EXEC #TS_Check 'A2 P9 again -> no second alert (ShortAlertedOn unchanged)', 'unchanged', @S;

PRINT '=== A3 W3 now covered';
UPDATE P SET SkipReason = NULL, PlanStatus = 'COVERED'
FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId = 'TST-D-W3';
EXEC ASRS_HA_Wave_Status;
EXEC #WaveSt @S OUTPUT;
EXEC #TS_Check 'A3 W3 covered -> FULL, ShortAlertedOn stays', 'W1:FULL,W2:PARTIAL,W3:FULL!', @S;

PRINT '=== B1 P10 readiness';
INSERT INTO @R10 EXEC ASRS_HA_Readiness_Get;
SELECT @S = STRING_AGG(CONCAT(RIGHT(HostWaveId, 2), ' ', SKU, ' ahead ', AheadEaches, ' rem ', RemainingEaches, ' onhand ', HAOnHandEaches, ' ready ', CAST(IsReady AS INT)), ', ')
            WITHIN GROUP (ORDER BY HostWaveId, SKU)
FROM @R10 WHERE HostWaveId LIKE 'TST-D-W%';
EXEC #TS_Check 'B1 P10: W1/33 ready, W2/33 not (ahead 300), 605 and 3 no HA stock',
     'W1 000200040 ahead 0 rem 300 onhand 384 ready 1, W2 000200040 ahead 300 rem 200 onhand 384 ready 0, W2 000420360 ahead 0 rem 50 onhand 0 ready 0, W3 A410124 ahead 0 rem 100 onhand 0 ready 0', @S;

PRINT '=== B2 (T22) SKU 33 pallet on its way to HA (RELEASED mark)';
EXEC #MakePallet 33, 'B-DB', '2026-01-01', 2, 192, 'TST-D-B', 0;
INSERT INTO ASRS_HA_PalletMark (Ref_HAWaveId, Ref_SKUId, Ref_HUEntryId, HUBarcode, PalletEaches, MarkStatus)
SELECT W.HAWaveId, 33, HE.HUEntryId, HE.HUBarcode, 384, 'RELEASED' FROM ASRS_HA_Wave W, HU_Entry HE WHERE W.HostWaveId = 'TST-D-W2' AND HE.HUBarcode = 'TST-D-B';
SELECT @S = CONCAT('onhand ', OnHandEaches, ' inbound ', InboundEaches) FROM ASRS_View_HA_Stock WHERE SKUId = 33;
EXEC #TS_Check 'B2 HA stock of SKU 33: inbound rises, on-hand unchanged', 'onhand 384 inbound 384', @S;
DELETE @R10;
INSERT INTO @R10 EXEC ASRS_HA_Readiness_Get @HostWaveId = 'TST-D-W2';
SELECT @S = CONCAT('onhand ', HAOnHandEaches, ' ready ', CAST(IsReady AS INT)) FROM @R10 WHERE SKU = '000200040';
EXEC #TS_Check 'B2 W2 / 33 still not ready (pallets on the way do not count)', 'onhand 384 ready 0', @S;
ROLLBACK TRANSACTION;
DECLARE @A INT = (SELECT COUNT(*) FROM ASRS_HA_Wave) + (SELECT COUNT(*) FROM ASRS_HA_WaveSKUPlan) + (SELECT COUNT(*) FROM ASRS_HA_PalletMark);
SET @A = @A - @B;
EXEC #TS_Check 'PART 1 rolled back (HA wave / plan / mark counts unchanged)', 0, @A;
GO

/* ================================================================== PART 2: P11 sweep (REAL) */
PRINT '=== SETUP (REAL): other open HA waves closed, old store-out waves closed, markings off, IsAutoExec 0';
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
UPDATE ASRS_Master_Replenishment SET IsActive = 1, IsAutoExec = 0 WHERE ReplenishmentType = 'HA';
GO
PRINT '=== S1 sweep inside a transaction -> refused';
DECLARE @R TABLE (Msg NVARCHAR(4000), [Status] INT, RunId BIGINT);
DECLARE @S NVARCHAR(400);
BEGIN TRANSACTION;
INSERT INTO @R EXEC ASRS_HA_Sweep @IsManualRun = 1;
ROLLBACK TRANSACTION;
SELECT @S = CONCAT([Status], ' ', Msg) FROM @R;
EXEC #TS_Check 'S1 sweep inside a transaction -> Status 0, refused', '0 ASRS_HA_Sweep must not run inside a transaction', @S;
GO
PRINT '=== S2 automatic sweep with IsAutoExec = 0 -> skipped, no RunLog row';
DECLARE @Runs INT = (SELECT COUNT(*) FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA');
EXEC ASRS_HA_Sweep @IsManualRun = 0;
SET @Runs = (SELECT COUNT(*) FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA') - @Runs;
EXEC #TS_Check 'S2 IsAutoExec 0, automatic run -> no RunLog row', 0, @Runs;
GO
PRINT '=== S3 done check: ONE sweep';
DECLARE @R0 BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0), @S NVARCHAR(1000), @Msg NVARCHAR(2000);
EXEC #MakePallet 29, 'B-S3', '2026-01-01', 2, 50, 'TST-SW-E1';
EXEC #MakePallet 29, 'B-S3', '2026-01-01', 2, 50, 'TST-SW-E2';
EXEC ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-SW-W1","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"TST-SW-O1","OrderSequence":1,"LineItems":[{"SKU":"000524070","OrderEaches":150}]}]}';
EXEC ASRS_HA_Sweep @IsManualRun = 1;
SELECT @S = CONCAT(COUNT(*), ' marks ', MIN(M.MarkStatus), '/', MAX(M.MarkStatus), ', tasks ', COUNT(T.HATaskId), ' ', MAX(T.TaskType), ' ', MAX(T.TaskStatus),
                   ', orders ', COUNT(DISTINCT T.Ref_StoreOutOrderId), ' ', MAX(SO.Ref_StoreOutRequestType), ', HUMarking ', SUM(HMC.N))
FROM ASRS_HA_PalletMark M
LEFT JOIN ASRS_HA_Task T ON T.HATaskId = M.Ref_HATaskId
LEFT JOIN ASRS_StoreOut_Order SO ON SO.StoreOutOrderId = T.Ref_StoreOutOrderId
CROSS APPLY (SELECT COUNT(*) AS N FROM ASRS_StoreOut_HUMarking HM WHERE HM.Ref_HUEntryId = M.Ref_HUEntryId AND HM.IsActive = 1) HMC
WHERE M.HUBarcode LIKE 'TST-SW-E%';
EXEC #TS_Check 'S3 one sweep -> 2 marks RELEASED, 2 REPLEN tasks ORDERED, one HAT order, HUMarking rows',
     '2 marks RELEASED/RELEASED, tasks 2 REPLEN ORDERED, orders 1 HAT, HUMarking 2', @S;
SELECT TOP 1 @S = CONCAT(RunStatus, ' lines ', LinesOrdered), @Msg = Message FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA' AND RunId > @R0 ORDER BY RunId DESC;
SELECT 'S3 RunLog' T, @S AS Run, @Msg AS Message;
EXEC #TS_Check 'S3 RunLog Completed, LinesOrdered 2', 'Completed lines 2', @S;
SET @S = CONCAT(CASE WHEN @Msg LIKE '%new tasks 2 (REPLEN 2, RETURN 0)%' THEN 'new tasks 2' ELSE 'no "new tasks 2"' END,
                CASE WHEN @Msg LIKE '%P6 done%' THEN ', P6 done' ELSE ', no "P6 done"' END,
                CASE WHEN @Msg LIKE '%P7 done%' THEN ', P7 done' ELSE ', no "P7 done"' END);
EXEC #TS_Check 'S3 RunLog message: new tasks 2 (REPLEN 2, RETURN 0), P6 done, P7 done', 'new tasks 2, P6 done, P7 done', @S;
GO
:r _common\_end.sql
