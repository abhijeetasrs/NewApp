-- Test    : P6 plans HA pallets only for the first 1 + LookaheadWaves waves until that window is covered; stale PLANNED marks beyond it are dropped
-- Area    : ha_repl
-- Type    : ROLLBACK
-- Ref     : FSD-6.5 (SQL\V3\FSD-6.5_HA_Three_Wave_Window.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_fsd65_ha_window.sql
/* =====================================================================================
   Test FSD-6.5 (02-12-2026) - HA planning for the first three waves (SQL\V3\FSD-6.5_HA_Three_Wave_Window.sql)
   V3 test copy only, every case rolled back. SKU 605 (000420360, class A), pallets of 2 totes x 50 on level 1.
   4 HA waves of SKU 605: W1 50, W2 50, W3 50, W4 100 -> ledger net W1 50, W2 100, W3 150, W4 250. LookaheadWaves 2 -> window 3 waves.
     H1 window not covered          -> pallets only for W1..W3 (net 150 -> 2 pallets); W4 waits, message names it
                                       (old: W4 planned too, 3 pallets)
     H2 window covered (W1..W3 COVERED in the ledger) -> W4 planned (as old)
     H3 LookaheadWaves NULL          -> no limit, same as old (3 pallets)
     H4 PLANNED mark of W4 from before, window not covered -> DROPPED (old: kept)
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
CREATE OR ALTER PROCEDURE #Setup
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    EXEC #MakePallet 605, 'B1', '2025-01-01', 2, 50, 'TSTW-P1', 1;
    EXEC #MakePallet 605, 'B1', '2025-01-02', 2, 50, 'TSTW-P2', 1;
    EXEC #MakePallet 605, 'B1', '2025-01-03', 2, 50, 'TSTW-P3', 1;
    EXEC #MakePallet 605, 'B1', '2025-01-04', 2, 50, 'TSTW-P4', 1;
    EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TSTW-W1","WaveSequence":11,"Priority":1,"Orders":[{"HostOrderId":"TSTW-O1","LineItems":[{"SKU":"000420360","OrderEaches":50}]}]}';
    EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TSTW-W2","WaveSequence":12,"Priority":1,"Orders":[{"HostOrderId":"TSTW-O2","LineItems":[{"SKU":"000420360","OrderEaches":50}]}]}';
    EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TSTW-W3","WaveSequence":13,"Priority":1,"Orders":[{"HostOrderId":"TSTW-O3","LineItems":[{"SKU":"000420360","OrderEaches":50}]}]}';
    EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TSTW-W4","WaveSequence":14,"Priority":1,"Orders":[{"HostOrderId":"TSTW-O4","LineItems":[{"SKU":"000420360","OrderEaches":100}]}]}';
    EXEC ASRS_HA_Plan_Ledger;
END
GO
CREATE OR ALTER PROCEDURE #Show @T VARCHAR(5)
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO #Res
    SELECT @T, W.HostWaveId, P.NetEaches, P.PlanStatus,
           (SELECT COUNT(*) FROM ASRS_HA_PalletMark M WHERE M.Ref_HAWaveId = W.HAWaveId AND M.MarkStatus IN ('PLANNED', 'RELEASED')),
           (SELECT STRING_AGG(CONCAT(M.HUBarcode, ':', M.MarkStatus), ' ') FROM ASRS_HA_PalletMark M WHERE M.Ref_HAWaveId = W.HAWaveId)
    FROM ASRS_HA_Wave W LEFT JOIN ASRS_HA_WaveSKUPlan P ON P.Ref_HAWaveId = W.HAWaveId
    WHERE W.HostWaveId LIKE 'TSTW-%';
END
GO
CREATE TABLE #Res (T VARCHAR(5), Wave VARCHAR(20), Net INT, PlanStatus VARCHAR(10), LivePallets INT, Marks VARCHAR(300));
CREATE TABLE #P6 (Msg NVARCHAR(1000), [Status] INT, Marked INT, Dropped INT, Batches INT, Released INT);
DECLARE @M NVARCHAR(1000);
DECLARE @Keep TABLE (T VARCHAR(5), Wave VARCHAR(20), Net INT, PlanStatus VARCHAR(10), LivePallets INT, Marks VARCHAR(300));
DECLARE @KeepMsg TABLE (Msg NVARCHAR(1000));

PRINT '=== H1 window not covered';
BEGIN TRAN;
EXEC #Setup;
EXEC ASRS_HA_Plan_Release @ResultMsg = @M OUTPUT;
INSERT INTO #P6 (Msg) VALUES (CONCAT('H1 ', @M));
EXEC #Show 'H1';
INSERT INTO @Keep SELECT * FROM #Res WHERE T = 'H1'; INSERT INTO @KeepMsg SELECT Msg FROM #P6 WHERE Msg LIKE 'H1 %';
ROLLBACK;

PRINT '=== H2 window covered';
BEGIN TRAN;
EXEC #Setup;
UPDATE P SET PlanStatus = 'COVERED' FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId IN ('TSTW-W1', 'TSTW-W2', 'TSTW-W3');
EXEC ASRS_HA_Plan_Release @ResultMsg = @M OUTPUT;
INSERT INTO #P6 (Msg) VALUES (CONCAT('H2 ', @M));
EXEC #Show 'H2';
INSERT INTO @Keep SELECT * FROM #Res WHERE T = 'H2'; INSERT INTO @KeepMsg SELECT Msg FROM #P6 WHERE Msg LIKE 'H2 %';
ROLLBACK;

PRINT '=== H3 LookaheadWaves NULL';
BEGIN TRAN;
UPDATE ASRS_Master_Replenishment SET LookaheadWaves = NULL WHERE ReplenishmentType = 'HA';
EXEC #Setup;
EXEC ASRS_HA_Plan_Release @ResultMsg = @M OUTPUT;
INSERT INTO #P6 (Msg) VALUES (CONCAT('H3 ', @M));
EXEC #Show 'H3';
INSERT INTO @Keep SELECT * FROM #Res WHERE T = 'H3'; INSERT INTO @KeepMsg SELECT Msg FROM #P6 WHERE Msg LIKE 'H3 %';
ROLLBACK;

PRINT '=== H4 PLANNED mark of W4 from before';
BEGIN TRAN;
EXEC #Setup;
UPDATE ASRS_Master_Replenishment SET BatchSize = 1, BatchWatermark = 0 WHERE ReplenishmentType = 'HA';
INSERT INTO ASRS_HA_PalletMark (Ref_HAWaveId, Ref_SKUId, Ref_HUEntryId, HUBarcode, PalletEaches, MarkStatus, BatchId)
SELECT W.HAWaveId, 605, HE.HUEntryId, HE.HUBarcode, 100, 'PLANNED', '' FROM ASRS_HA_Wave W, HU_Entry HE WHERE W.HostWaveId = 'TSTW-W4' AND HE.HUBarcode = 'TSTW-P4';
EXEC ASRS_HA_Plan_Release @ResultMsg = @M OUTPUT;
INSERT INTO #P6 (Msg) VALUES (CONCAT('H4 ', @M));
EXEC #Show 'H4';
INSERT INTO @Keep SELECT * FROM #Res WHERE T = 'H4'; INSERT INTO @KeepMsg SELECT Msg FROM #P6 WHERE Msg LIKE 'H4 %';
ROLLBACK;

PRINT '=== Expect new: H1 W1..W3 2 pallets, W4 0 + "wait" message | H2 W4 gets pallets | H3 as old (W4 planned) | H4 TSTW-P4:DROPPED';
SELECT * FROM @Keep ORDER BY T, Wave;
SELECT LEFT(Msg, 300) AS P6Msg FROM @KeepMsg;
SELECT CASE WHEN EXISTS (SELECT 1 FROM ASRS_HA_Wave WHERE HostWaveId LIKE 'TSTW-%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
DECLARE @N INT, @S NVARCHAR(300);
SELECT @N = SUM(LivePallets) FROM @Keep WHERE T = 'H1' AND Wave IN ('TSTW-W1', 'TSTW-W2', 'TSTW-W3');
EXEC #TS_Check 'H1 window not covered -> W1..W3 get 2 pallets (net 150)', 2, @N;
SELECT @N = SUM(LivePallets) FROM @Keep WHERE T = 'H1' AND Wave = 'TSTW-W4';
EXEC #TS_Check 'H1 W4 (outside the window) waits: no pallet', 0, @N;
SET @S = CASE WHEN EXISTS (SELECT 1 FROM @KeepMsg WHERE Msg LIKE 'H1 %wait%') THEN 'wait message' ELSE 'no wait message' END;
EXEC #TS_Check 'H1 P6 message says later waves wait', 'wait message', @S;
SELECT @S = CASE WHEN SUM(LivePallets) > 0 THEN 'planned' ELSE 'not planned' END FROM @Keep WHERE T = 'H2' AND Wave = 'TSTW-W4';
EXEC #TS_Check 'H2 window covered -> W4 planned', 'planned', @S;
SELECT @N = SUM(LivePallets) FROM @Keep WHERE T = 'H3';
EXEC #TS_Check 'H3 LookaheadWaves NULL -> no limit, 3 pallets (old behaviour)', 3, @N;
SELECT @S = CASE WHEN SUM(LivePallets) > 0 THEN 'planned' ELSE 'not planned' END FROM @Keep WHERE T = 'H3' AND Wave = 'TSTW-W4';
EXEC #TS_Check 'H3 W4 planned', 'planned', @S;
SELECT @S = CASE WHEN EXISTS (SELECT 1 FROM @Keep WHERE T = 'H4' AND Wave = 'TSTW-W4' AND Marks LIKE '%TSTW-P4:DROPPED%') THEN 'TSTW-P4:DROPPED'
                  ELSE (SELECT MAX(Marks) FROM @Keep WHERE T = 'H4' AND Wave = 'TSTW-W4') END;
EXEC #TS_Check 'H4 old PLANNED mark of W4, window not covered -> DROPPED', 'TSTW-P4:DROPPED', @S;
SET @N = (SELECT COUNT(*) FROM ASRS_HA_Wave WHERE HostWaveId LIKE 'TSTW-%');
EXEC #TS_Check 'nothing left after rollback', 0, @N;
GO
:r _common\_end.sql
