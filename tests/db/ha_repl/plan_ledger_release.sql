-- Test    : P4 ASRS_HA_Pick_Sync, P5 ASRS_HA_Plan_Ledger, P6 ASRS_HA_Plan_Release: ledger, FIFO marking, caps, batches, HAT order, re-plan
-- Area    : ha_repl
-- Type    : ROLLBACK
-- Ref     : 07_HA_Replenishment.sql section B (P4-P6); design guide sec 8 T4-T11, T14, T16, T18
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\test_14_plan.sql (V2-era, BlinkIt_Asrs data) - ported to V3 / fixture data
/* Every case in its own transaction, rolled back. Test pallets (TSTP-*) on level 1 of bulk (P6 plans only pallets on a level
   with an HA slot, M06-F01), 2 totes x 50 = 100 eaches unless stated. Fixture SKUs without V3 stock: 605 (000420360), 3 (A410124),
   29 (000524070), 30 (000903591); SKU 33 (000200040) has fixture pallet P0100002 (384) in HA.
   Each case first closes the other open HA waves and store-out waves of V3 (as the converted ha_repl tests do).
   "Marking only" (no release): the HA transfer type gets no default destination -> P6 skips the release (was rule HATransferStation,
   retired by M06-F09).
     T4  need 125 -> 2 pallets -> one HAT order, 2 tasks ORDERED, 2 marks RELEASED, 1 HUMarking row each, pallets RO; P5 again -> COVERED
     T5  SKU 33: HA holds 384, need 300 -> OnHand 384, Net 0, COVERED, no mark
     T6  W1 (seq 10) and W2 (seq 11), same priority, 100 each, BatchSize 1 -> W1 pallet RELEASED, W2 pallet PLANNED
     T7  W2 -> priority 1 -> W2 ranks first, W1 pallet stays RELEASED (not taken back)
     T8  order seq 2 needs SKU 605, order seq 1 needs SKU 3, BatchSize 1 -> released pallet is the SKU 3 pallet
     T9  older batch (40 eaches) vs newer (500), need 30 -> older pallet PLANNED; release skipped (no station)
     T10 SKU row MaxPallets 2, need 300 -> 2 marks, CAP_REACHED / PARTIAL; SKU 3 of the same wave still planned
     T11 MaxQtyOverride 150, need 400 -> 2 marks (one-pallet overshoot), CAP_REACHED
     T14 BatchSize 3, watermark 3, 4 SKUs (605 x 2) -> 5 marks: 3 RELEASED of 3 different SKUs, 2 PLANNED
     T16 pick log 40 + 20 for TST-O1 / SKU 605 -> P4: Picked 60, Net 200 -> 140; a higher manual value is never reduced; view source LOG
     T18 PLANNED pallet taken by a normal dispatch marking -> next run: it is DROPPED, the next pallet PLANNED
     L1  all HA locations blocked -> NO_LOCATION, PARTIAL, no mark
     L2  only pallet has a pending SI staging row -> NO_STOCK, SHORT
     T14F full-scale batching (adapted: V3 has only 5 real HA SKUs without stock, was 12 SKUs / BatchSize 8 / watermark 3):
         5 SKUs, BatchSize 3, watermark 2 -> run 1: 3 RELEASED (3 SKUs, one HAT order), 2 PLANNED; run 2: nothing new;
         2 marks STORED (1 in flight < 2) -> run 3: the 2 PLANNED released with a second HAT order
     T5 uses its own HA pallet (fixture P0100002 is not stored on V3 any more); T18 also sets the pallet RO (a real dispatch marking books it) */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MakePallet
    @SKUId INT, @Batch VARCHAR(30), @BatchDate DATETIME, @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40), @HU BIGINT = NULL OUTPUT, @HA BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT;
    SELECT TOP 1 @Loc = SL.LocationId
    FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Deep > 0 AND SL.[Level] = 1   -- @HA = 1: in an HA location (logical zone 4), else bulk aisle >= 2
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
-- other open HA waves / store-out waves of V3 out of the way (inside the case transaction)
CREATE OR ALTER PROCEDURE #Setup @NoRelease BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    IF @NoRelease = 1   -- marking only: no station -> P6 skips the release
        UPDATE ASRS_Master_StoreOutRequestType SET Ref_DefaultDestinationId = NULL WHERE IsHATransfer = 1;
END
GO
-- marks of a test wave: 'HUBarcode:MarkStatus,...' in mark order
CREATE OR ALTER PROCEDURE #Marks @Wave VARCHAR(30), @S NVARCHAR(1000) OUTPUT
AS
SELECT @S = ISNULL(STRING_AGG(CONCAT(M.HUBarcode, ':', M.MarkStatus), ',') WITHIN GROUP (ORDER BY M.MarkId), '(none)')
FROM ASRS_HA_PalletMark M JOIN ASRS_HA_Wave W ON W.HAWaveId = M.Ref_HAWaveId WHERE W.HostWaveId = @Wave;
GO
-- ledger row of a wave + SKU: 'Picked/OnHand/Net/PlanStatus/SkipReason'
CREATE OR ALTER PROCEDURE #Row @Wave VARCHAR(30), @SKUId INT, @S NVARCHAR(400) OUTPUT
AS
SELECT @S = CONCAT('picked ', P.PickedEaches, ' onhand ', P.HAOnHandEaches, ' net ', P.NetEaches, ' ', P.PlanStatus, ISNULL(' ' + P.SkipReason, ''))
FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId = @Wave AND P.Ref_SKUId = @SKUId;
GO
DECLARE @B INT = (SELECT COUNT(*) FROM ASRS_HA_Wave) + (SELECT COUNT(*) FROM ASRS_HA_WaveSKUPlan) + (SELECT COUNT(*) FROM ASRS_HA_PalletMark)
               + (SELECT COUNT(*) FROM ASRS_HA_Task) + (SELECT COUNT(*) FROM ASRS_StoreOut_Order) + (SELECT COUNT(*) FROM HU_Entry);
CREATE TABLE #Before (N INT);
INSERT #Before VALUES (@B);
GO

PRINT '=== T4 + DONE CHECK';
BEGIN TRAN;
EXEC #Setup;
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A2';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A3';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":125}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
EXEC ASRS_HA_Plan_Ledger;
DECLARE @S NVARCHAR(1000);
EXEC #Marks 'TST-W1', @S OUTPUT;
EXEC #TS_Check 'T4 need 125 -> 2 pallets marked RELEASED (FIFO A1, A2)', 'TSTP-A1:RELEASED,TSTP-A2:RELEASED', @S;
SELECT @S = CONCAT(COUNT(*), ' tasks ', MAX(T.TaskType), ' ', MAX(T.TaskStatus), ', HAT orders ', COUNT(DISTINCT T.Ref_StoreOutOrderId), ' (', MAX(O.Ref_StoreOutRequestType), ')',
                   ', HUMarking rows ', SUM(HMC.N), ', HU status ', MAX(ST.Status))
FROM ASRS_HA_Task T JOIN ASRS_HA_Wave W ON W.HAWaveId = T.Ref_HAWaveId AND W.HostWaveId = 'TST-W1'
CROSS APPLY (SELECT COUNT(*) AS N FROM ASRS_StoreOut_HUMarking HM WHERE HM.Ref_HUEntryId = T.Ref_HUEntryId) HMC
JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = T.Ref_StoreOutOrderId
JOIN HU_Entry HE ON HE.HUEntryId = T.Ref_HUEntryId JOIN ASRS_Master_Status ST ON ST.StatusId = HE.Ref_StatusId;
EXEC #TS_Check 'T4 one HAT order with 2 REPLEN tasks ORDERED, 1 HUMarking row per pallet, pallets RO',
     '2 tasks REPLEN ORDERED, HAT orders 1 (HAT), HUMarking rows 2, HU status RO', @S;
EXEC #Row 'TST-W1', 605, @S OUTPUT; SET @S = RIGHT(@S, 7);
EXEC #TS_Check 'T4 P5 again -> COVERED (inbound counts)', 'COVERED', @S;
ROLLBACK;
GO

PRINT '=== T5 SKU 33 already in HA';
BEGIN TRAN;
EXEC #Setup;
-- fixture pallet P0100002 is no longer stored on the V3 test copy (no location) -> own HA pallet of SKU 33, 2 totes x 192 = 384
EXEC #MakePallet 33, 'H1', '2026-01-01', 2, 192, 'TSTP-H1', NULL, 1;
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000200040","OrderEaches":300}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
DECLARE @S NVARCHAR(1000), @M NVARCHAR(1000);
EXEC #Row 'TST-W1', 33, @S OUTPUT;
EXEC #TS_Check 'T5 HA holds 384 (test pallet in HA), need 300 -> covered', 'picked 0 onhand 384 net 0 COVERED', @S;
EXEC #Marks 'TST-W1', @M OUTPUT;
EXEC #TS_Check 'T5 no mark', '(none)', @M;
ROLLBACK;
GO

PRINT '=== T6 + T7 wave order and priority change';
BEGIN TRAN;
EXEC #Setup;
UPDATE ASRS_Master_Replenishment SET BatchSize = 1, BatchWatermark = 1 WHERE ReplenishmentType = 'HA';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A2';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A3';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Priority":2,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":100}]}]}';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W2","WaveSequence":11,"Priority":2,"Orders":[{"HostOrderId":"TST-O2","LineItems":[{"SKU":"000420360","OrderEaches":100}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
DECLARE @S1 NVARCHAR(1000), @S2 NVARCHAR(1000), @S NVARCHAR(2000);
EXEC #Marks 'TST-W1', @S1 OUTPUT; EXEC #Marks 'TST-W2', @S2 OUTPUT; SET @S = CONCAT('W1 ', @S1, ' | W2 ', @S2);
EXEC #TS_Check 'T6 same priority: W1 (seq 10) first -> W1 pallet RELEASED, W2 pallet PLANNED (BatchSize 1)', 'W1 TSTP-A1:RELEASED | W2 TSTP-A2:PLANNED', @S;
EXEC #Row 'TST-W2', 605, @S1 OUTPUT;
EXEC ASRS_HA_Wave_SetPriority 'TST-W2', 1;
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
SELECT @S = STRING_AGG(HostWaveId, ',') WITHIN GROUP (ORDER BY WaveRank) FROM ASRS_View_HA_WaveRank WHERE HostWaveId LIKE 'TST-%';
EXEC #TS_Check 'T7 W2 raised to priority 1 -> ranks first', 'TST-W2,TST-W1', @S;
SELECT @S1 = MarkStatus FROM ASRS_HA_PalletMark WHERE HUBarcode = 'TSTP-A1' AND MarkStatus <> 'DROPPED';
EXEC #TS_Check 'T7 W1 pallet A1 stays RELEASED (not taken back)', 'RELEASED', @S1;
ROLLBACK;
GO

PRINT '=== T8 lower order sequence first';
BEGIN TRAN;
EXEC #Setup;
UPDATE ASRS_Master_Replenishment SET BatchSize = 1, BatchWatermark = 1 WHERE ReplenishmentType = 'HA';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1';
EXEC #MakePallet 3,   'C1', '2026-01-01', 2, 50, 'TSTP-C1';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","OrderSequence":2,"LineItems":[{"SKU":"000420360","OrderEaches":50}]},{"HostOrderId":"TST-O2","OrderSequence":1,"LineItems":[{"SKU":"A410124","OrderEaches":50}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
DECLARE @S NVARCHAR(1000);
SELECT @S = STRING_AGG(HUBarcode, ',') FROM ASRS_HA_PalletMark M JOIN ASRS_HA_Wave W ON W.HAWaveId = M.Ref_HAWaveId WHERE W.HostWaveId = 'TST-W1' AND M.MarkStatus = 'RELEASED';
EXEC #TS_Check 'T8 BatchSize 1: released pallet is SKU 3 (order sequence 1)', 'TSTP-C1', @S;
ROLLBACK;
GO

PRINT '=== T9 FIFO: older batch with less quantity chosen';
BEGIN TRAN;
EXEC #Setup 1;
EXEC #MakePallet 605, 'NEW', '2026-01-01', 2, 250, 'TSTP-NEW';
EXEC #MakePallet 605, 'OLD', '2025-01-01', 2, 20,  'TSTP-OLD';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":30}]}]}';
EXEC ASRS_HA_Plan_Ledger;
DECLARE @Msg NVARCHAR(1000), @S NVARCHAR(1000);
EXEC ASRS_HA_Plan_Release @ResultMsg = @Msg OUTPUT;
EXEC #Marks 'TST-W1', @S OUTPUT;
EXEC #TS_Check 'T9 need 30: older batch (40) chosen over newer (500)', 'TSTP-OLD:PLANNED', @S;
SET @S = CASE WHEN @Msg LIKE '%release skipped%' THEN 'release skipped' ELSE LEFT(@Msg, 200) END;
EXEC #TS_Check 'T9 no station -> P6 message "release skipped"', 'release skipped', @S;
ROLLBACK;
GO

PRINT '=== T10 MaxPallets of the SKU row';
BEGIN TRAN;
EXEC #Setup 1;
INSERT INTO ASRS_Master_Slotting (SlotType, Ref_SKUId, IsActive, MaxPallets, CreatedOn, CreatedBy) VALUES ('HA', 605, 1, 2, GETDATE(), 1);
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A2';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A3';
EXEC #MakePallet 3,   'C1', '2026-01-01', 2, 50, 'TSTP-C1';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":300},{"SKU":"A410124","OrderEaches":50}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
EXEC ASRS_HA_Plan_Ledger;
DECLARE @S NVARCHAR(1000), @N INT;
SELECT @N = COUNT(*) FROM ASRS_HA_PalletMark M JOIN ASRS_HA_Wave W ON W.HAWaveId = M.Ref_HAWaveId WHERE W.HostWaveId = 'TST-W1' AND M.Ref_SKUId = 605 AND M.MarkStatus = 'PLANNED';
EXEC #TS_Check 'T10 SKU row MaxPallets 2, need 300 -> 2 marks', 2, @N;
EXEC #Row 'TST-W1', 605, @S OUTPUT; SET @S = RIGHT(@S, 19);
EXEC #TS_Check 'T10 SKU 605 PARTIAL CAP_REACHED', 'PARTIAL CAP_REACHED', @S;
SELECT @N = COUNT(*) FROM ASRS_HA_PalletMark M JOIN ASRS_HA_Wave W ON W.HAWaveId = M.Ref_HAWaveId WHERE W.HostWaveId = 'TST-W1' AND M.Ref_SKUId = 3 AND M.MarkStatus = 'PLANNED';
EXEC #TS_Check 'T10 SKU 3 of the same wave still planned (1 mark)', 1, @N;
ROLLBACK;
GO

PRINT '=== T11 eaches cap with one-pallet overshoot';
BEGIN TRAN;
EXEC #Setup 1;
INSERT INTO ASRS_Master_Slotting (SlotType, Ref_SKUId, IsActive, MaxPallets, MaxQtyOverride, CreatedOn, CreatedBy) VALUES ('HA', 605, 1, 10, 150, GETDATE(), 1);
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A2';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A3';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A4';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":400}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
EXEC ASRS_HA_Plan_Ledger;
DECLARE @S NVARCHAR(1000), @N INT;
SELECT @N = COUNT(*) FROM ASRS_HA_PalletMark M JOIN ASRS_HA_Wave W ON W.HAWaveId = M.Ref_HAWaveId WHERE W.HostWaveId = 'TST-W1' AND M.MarkStatus = 'PLANNED';
EXEC #TS_Check 'T11 MaxQtyOverride 150 -> 100 (<150) +1 pallet = 200, stop: 2 marks', 2, @N;
EXEC #Row 'TST-W1', 605, @S OUTPUT; SET @S = RIGHT(@S, 11);
EXEC #TS_Check 'T11 CAP_REACHED', 'CAP_REACHED', @S;
ROLLBACK;
GO

PRINT '=== T14 batch: BatchSize 3, one pallet per SKU per round';
BEGIN TRAN;
EXEC #Setup;
UPDATE ASRS_Master_Replenishment SET BatchSize = 3, BatchWatermark = 3 WHERE ReplenishmentType = 'HA';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1';
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A2';
EXEC #MakePallet 3,   'C1', '2026-01-01', 2, 50, 'TSTP-C1';
EXEC #MakePallet 29,  'D1', '2026-01-01', 2, 50, 'TSTP-D1';
EXEC #MakePallet 30,  'E1', '2026-01-01', 2, 50, 'TSTP-E1';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":200},{"SKU":"A410124","OrderEaches":100},{"SKU":"000524070","OrderEaches":100},{"SKU":"000903591","OrderEaches":100}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
DECLARE @S NVARCHAR(1000);
SELECT @S = STRING_AGG(CONCAT(M.MarkStatus, ' ', X.N, CASE WHEN M.MarkStatus = 'RELEASED' THEN CONCAT(' (', X.SKUs, ' SKUs, ', X.Ord, ' orders)') END), ', ') WITHIN GROUP (ORDER BY M.MarkStatus DESC)
FROM (SELECT DISTINCT MarkStatus FROM ASRS_HA_PalletMark WHERE HUBarcode LIKE 'TSTP-%') M
CROSS APPLY (SELECT COUNT(*) N, COUNT(DISTINCT M2.Ref_SKUId) SKUs, COUNT(DISTINCT T.Ref_StoreOutOrderId) Ord
             FROM ASRS_HA_PalletMark M2 LEFT JOIN ASRS_HA_Task T ON T.HATaskId = M2.Ref_HATaskId
             WHERE M2.HUBarcode LIKE 'TSTP-%' AND M2.MarkStatus = M.MarkStatus) X;
EXEC #TS_Check 'T14 5 marks: 3 RELEASED (3 SKUs, 1 HAT order), 2 PLANNED', 'RELEASED 3 (3 SKUs, 1 orders), PLANNED 2', @S;
ROLLBACK;
GO

PRINT '=== T16 pick sync';
BEGIN TRAN;
EXEC #Setup;
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":200}]}]}';
EXEC ASRS_StoreOUT_Order_Add N'[{"HostOrderId":"TST-O1","Customer":"Internal","Priority":"High","StoreOutRequestType":"DEF","LineItems":[{"SKU":"000420360","OrderQty":"1","Batch":"","IsHUQty":0,"LineItemSequence":1}]}]', 0, NULL, 0, 1, 0;
DECLARE @Ord BIGINT = (SELECT StoreOutOrderId FROM ASRS_StoreOut_Order WHERE HostOrderId = 'TST-O1');
DECLARE @Pal BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'TSTP-A1');
DECLARE @Tote BIGINT = (SELECT MIN(HUEntryId) FROM HU_Entry WHERE ParentHUEntryId = @Pal);
DECLARE @S NVARCHAR(1000), @N INT;
SET @S = CASE WHEN @Ord IS NULL THEN 'missing' ELSE 'created' END;
EXEC #TS_Check 'T16 setup: store-out order TST-O1 created', 'created', @S;
INSERT INTO ASRS_ChildHUPicking_Log (ParentHUEntryId, ChildHUEntryId, PickedOn, HUCaseQty, HUEachesQty, StoreOutOrderId, SKUId)
VALUES (@Pal, @Tote, SYSDATETIME(), 1, 40, @Ord, 605), (@Pal, @Tote, SYSDATETIME(), 1, 20, @Ord, 605);
EXEC ASRS_HA_Plan_Ledger;
EXEC #Row 'TST-W1', 605, @S OUTPUT; SET @S = LEFT(@S, CHARINDEX(' net ', @S) + 7);
EXEC #TS_Check 'T16 before pick sync: picked 0, net 200', 'picked 0 onhand 0 net 200', @S;
EXEC ASRS_HA_Pick_Sync;
EXEC ASRS_HA_Plan_Ledger;
EXEC #Row 'TST-W1', 605, @S OUTPUT; SET @S = LEFT(@S, CHARINDEX(' net ', @S) + 7);
EXEC #TS_Check 'T16 after pick sync: picked 60, net 140', 'picked 60 onhand 0 net 140', @S;
UPDATE I SET PickedEaches = 999 FROM ASRS_HA_WaveOrderItem I JOIN ASRS_HA_WaveOrder O ON O.HAWaveOrderId = I.Ref_HAWaveOrderId WHERE O.HostOrderId = 'TST-O1';
EXEC ASRS_HA_Pick_Sync;
SELECT @N = I.PickedEaches FROM ASRS_HA_WaveOrderItem I JOIN ASRS_HA_WaveOrder O ON O.HAWaveOrderId = I.Ref_HAWaveOrderId WHERE O.HostOrderId = 'TST-O1';
EXEC #TS_Check 'T16 P4 never reduces PickedEaches (999 kept)', 999, @N;
SELECT @S = CONCAT(COUNT(*), ' rows, ', SUM(Eaches), ' eaches, source ', MAX(OrderSource)) FROM ASRS_View_HA_PickLog WHERE HostOrderId = 'TST-O1' AND SKUId = 605;
EXEC #TS_Check 'T16 pick log view: 2 rows TST-O1 / 605 from the log', '2 rows, 60 eaches, source LOG', @S;
ROLLBACK;
GO

PRINT '=== T18 PLANNED pallet taken by normal dispatch marking';
BEGIN TRAN;
EXEC #Setup 1;
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1';
EXEC #MakePallet 605, 'B1', '2026-02-01', 2, 50, 'TSTP-A2';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":80}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
DECLARE @S NVARCHAR(1000);
EXEC #Marks 'TST-W1', @S OUTPUT;
EXEC #TS_Check 'T18 first run: older pallet A1 PLANNED', 'TSTP-A1:PLANNED', @S;
INSERT INTO ASRS_StoreOut_HUMarking (Ref_WaveId, Ref_SKUId, Batch, IsReservedForBatch, Ref_HUEntryId, [Level], [Zone], AisleId, StoreOutQty, IsPickedup, IsReshuffleRequired, IsActive, VSKU)
SELECT 999999, 605, 'B1', 0, HUEntryId, 1, 1, 1, 1, 0, 0, 1, '605~B1~0~0~0' FROM HU_Entry WHERE HUBarcode = 'TSTP-A1';
-- V3: a real dispatch marking also books the pallet (HU status RO); the marking engine skips only BOOKED pallets
UPDATE HU_Entry SET Ref_StatusId = dbo.ASRS_StatusId_Get('RO') WHERE HUBarcode = 'TSTP-A1';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
EXEC #Marks 'TST-W1', @S OUTPUT;
EXEC #TS_Check 'T18 A1 taken by dispatch marking -> A1 DROPPED, A2 PLANNED', 'TSTP-A1:DROPPED,TSTP-A2:PLANNED', @S;
ROLLBACK;
GO

PRINT '=== L1 NO_LOCATION: all HA locations blocked';
BEGIN TRAN;
EXEC #Setup 1;
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1';
UPDATE SL SET Ref_LocationConfigStatusId = dbo.ASRS_StatusId_Get('BL') FROM ASRS_StorageLocation SL JOIN ASRS_View_HA_Zone Z ON Z.LogicalZoneId = SL.Ref_LogicalZoneId;
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":50}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
EXEC ASRS_HA_Plan_Ledger;
DECLARE @S NVARCHAR(1000), @M NVARCHAR(1000);
EXEC #Row 'TST-W1', 605, @S OUTPUT; SET @S = RIGHT(@S, 19);
EXEC #TS_Check 'L1 no free HA location -> PARTIAL NO_LOCATION', 'PARTIAL NO_LOCATION', @S;
EXEC #Marks 'TST-W1', @M OUTPUT;
EXEC #TS_Check 'L1 no mark', '(none)', @M;
ROLLBACK;
GO

PRINT '=== L2 pending ERP staging row -> pallet not chosen';
BEGIN TRAN;
EXEC #Setup 1;
DECLARE @HU BIGINT;
EXEC #MakePallet 605, 'B1', '2026-01-01', 2, 50, 'TSTP-A1', @HU OUTPUT;
INSERT INTO ASRS_HUEntry_Stagging (HUEntryId, TransactionType, ERP_UpdateFlag, CreatedOn) VALUES (@HU, 'SI', 0, GETDATE());
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[{"HostOrderId":"TST-O1","LineItems":[{"SKU":"000420360","OrderEaches":50}]}]}';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
EXEC ASRS_HA_Plan_Ledger;
DECLARE @S NVARCHAR(1000), @M NVARCHAR(1000);
EXEC #Row 'TST-W1', 605, @S OUTPUT; SET @S = RIGHT(@S, 14);
EXEC #TS_Check 'L2 only pallet has a pending SI staging row -> SHORT NO_STOCK', 'SHORT NO_STOCK', @S;
EXEC #Marks 'TST-W1', @M OUTPUT;
EXEC #TS_Check 'L2 no mark', '(none)', @M;
ROLLBACK;
GO

PRINT '=== T14F full-scale batching (5 SKUs, BatchSize 3, watermark 2; HA zone made bigger: aisle 1 bays 6-15, level 1)';
BEGIN TRAN;
EXEC #Setup;
UPDATE ASRS_Master_Replenishment SET BatchSize = 3, BatchWatermark = 2 WHERE ReplenishmentType = 'HA';
UPDATE ASRS_StorageLocation SET Ref_LogicalZoneId = 4
WHERE [Zone] = 1 AND Ref_AisleId = 1 AND [Level] = 1 AND Bay BETWEEN 6 AND 15 AND Deep > 0 AND Ref_LogicalZoneId IS NULL AND Ref_HUEntryId IS NULL;
DECLARE @Sk TABLE (n INT IDENTITY, SKUId INT, SKU VARCHAR(50));
INSERT @Sk (SKUId, SKU)
SELECT TOP 5 S.SKUId, S.SKU FROM ASRS_Master_SKU S
WHERE S.Ref_SKUMovingCategoryId IN (SELECT Ref_SKUMovingCategoryId FROM ASRS_Master_Slotting WHERE SlotType = 'HA' AND IsActive = 1)
  AND NOT EXISTS (SELECT 1 FROM HU_Article A WHERE A.Ref_SKUId = S.SKUId)
  AND ISNULL(S.SKU, '') NOT LIKE '%"%' AND LEN(S.SKU) BETWEEN 1 AND 40 AND S.SKU NOT IN ('EMPTY_PALLET', 'DUMMY_SKU')   -- internal SKUs (F08)
ORDER BY S.SKUId;
DECLARE @i INT = 1, @SkId INT, @Bc VARCHAR(40), @J NVARCHAR(MAX), @S NVARCHAR(1000), @N INT;
SET @N = (SELECT COUNT(*) FROM @Sk);
EXEC #TS_Check 'T14F setup: 5 HA SKUs without stock found', 5, @N;
WHILE @i <= 5
BEGIN
    SELECT @SkId = SKUId FROM @Sk WHERE n = @i;
    SET @Bc = CONCAT('TSTP-F', @i);
    EXEC #MakePallet @SkId, 'BF', '2026-01-01', 2, 50, @Bc;
    SET @i += 1;
END
SELECT @J = CONCAT(N'{"HostWaveId":"TST-WF","WaveSequence":10,"Orders":[{"HostOrderId":"TST-OF","LineItems":[',
                   STRING_AGG(CONCAT(N'{"SKU":"', SKU, N'","OrderEaches":100}'), N','), N']}]}') FROM @Sk;
EXEC ASRS_HA_Wave_Receive @J;
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
SELECT @S = CONCAT('released ', SUM(CASE WHEN M.MarkStatus = 'RELEASED' THEN 1 ELSE 0 END),
                   ' (', COUNT(DISTINCT CASE WHEN M.MarkStatus = 'RELEASED' THEN M.Ref_SKUId END), ' SKUs, ', COUNT(DISTINCT T.Ref_StoreOutOrderId), ' orders), planned ',
                   SUM(CASE WHEN M.MarkStatus = 'PLANNED' THEN 1 ELSE 0 END))
FROM ASRS_HA_PalletMark M LEFT JOIN ASRS_HA_Task T ON T.HATaskId = M.Ref_HATaskId WHERE M.HUBarcode LIKE 'TSTP-F%';
EXEC #TS_Check 'T14F run 1: 3 released (3 SKUs, one HAT order), 2 planned', 'released 3 (3 SKUs, 1 orders), planned 2', @S;
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
SELECT @S = CONCAT('released ', SUM(CASE WHEN MarkStatus = 'RELEASED' THEN 1 ELSE 0 END), ', planned ', SUM(CASE WHEN MarkStatus = 'PLANNED' THEN 1 ELSE 0 END))
FROM ASRS_HA_PalletMark WHERE HUBarcode LIKE 'TSTP-F%';
EXEC #TS_Check 'T14F run 2: nothing new while 3 in flight (>= watermark 2)', 'released 3, planned 2', @S;
UPDATE TOP (2) ASRS_HA_PalletMark SET MarkStatus = 'STORED' WHERE HUBarcode LIKE 'TSTP-F%' AND MarkStatus = 'RELEASED';
EXEC ASRS_HA_Plan_Ledger;
EXEC ASRS_HA_Plan_Release;
SELECT @S = CONCAT('stored ', SUM(CASE WHEN M.MarkStatus = 'STORED' THEN 1 ELSE 0 END), ', released ', SUM(CASE WHEN M.MarkStatus = 'RELEASED' THEN 1 ELSE 0 END),
                   ', planned ', SUM(CASE WHEN M.MarkStatus = 'PLANNED' THEN 1 ELSE 0 END), ', HAT orders ', COUNT(DISTINCT T.Ref_StoreOutOrderId))
FROM ASRS_HA_PalletMark M LEFT JOIN ASRS_HA_Task T ON T.HATaskId = M.Ref_HATaskId WHERE M.HUBarcode LIKE 'TSTP-F%';
EXEC #TS_Check 'T14F run 3: 2 stored (1 in flight < 2) -> the 2 planned released with a 2nd HAT order', 'stored 2, released 3, planned 0, HAT orders 2', @S;
ROLLBACK;
GO

DECLARE @A INT = (SELECT COUNT(*) FROM ASRS_HA_Wave) + (SELECT COUNT(*) FROM ASRS_HA_WaveSKUPlan) + (SELECT COUNT(*) FROM ASRS_HA_PalletMark)
               + (SELECT COUNT(*) FROM ASRS_HA_Task) + (SELECT COUNT(*) FROM ASRS_StoreOut_Order) + (SELECT COUNT(*) FROM HU_Entry);
DECLARE @D INT = @A - (SELECT N FROM #Before);
EXEC #TS_Check 'nothing left after the rolled-back cases (HA / order / HU row counts)', 0, @D;
GO
:r _common\_end.sql
