-- Test    : HA sweep releases new pallets (P6) only inside the HA time window; manual run and empty window ignore it
-- Area    : ha_repl
-- Type    : REAL
-- Ref     : FSD gap #10 (SQL\V3\FSD-G10_HA_TimeWindow.sql)
-- Owner   : Abhijeet            Created: 26-11-2026
-- Was     : tests\v3\test_v3_fsd_g10_window.sql
/* =====================================================================================
   Test FSD gap #10 (SQL\V3\FSD-G10_HA_TimeWindow.sql): HA sweep releases new pallets to HA (P6) only inside the HA window.
   REAL sweeps (the sweep refuses to run inside a transaction) on the V3 test copy only; restore V3_Tests afterwards.
   Data: SKU 605, 6 pallets of 2 totes x 50 in 4D bulk; HA waves of 100 eaches (= 1 pallet each).
     W1 automatic run, window NOT covering now  -> no new marks / tasks, message "P6 skipped: outside HA window", P4 P5 P7 P8 P9 ran
     W2 automatic run, window covering now      -> 1 mark RELEASED, 1 REPLEN task (1 pallet = 100), message "P6 done"
     W3 new wave, window NOT covering now, MANUAL run -> window ignored: 1 more mark, "P6 done"
     W4 new wave, window empty (NULL), automatic run -> as before the change: marks created, "P6 done"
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
-- window relative to the server clock: @Cover = 1 -> now-1h .. now+1h, 0 -> now+2h .. now+3h, NULL -> empty window
CREATE OR ALTER PROCEDURE #Win @Cover BIT
AS
BEGIN
    DECLARE @n TIME(0) = CAST(GETDATE() AS TIME(0));
    UPDATE ASRS_Master_Replenishment
    SET TimeSlotFrom = CASE WHEN @Cover = 1 THEN DATEADD(HOUR, -1, @n) WHEN @Cover = 0 THEN DATEADD(HOUR, 2, @n) END,
        TimeSlotTo   = CASE WHEN @Cover = 1 THEN DATEADD(HOUR, 1, @n)  WHEN @Cover = 0 THEN DATEADD(HOUR, 3, @n) END
    WHERE ReplenishmentType = 'HA';
END
GO
CREATE OR ALTER PROCEDURE #Sweep @Label VARCHAR(10), @Manual BIT, @NewMarks INT = NULL OUTPUT, @NewTasks INT = NULL OUTPUT, @Msg NVARCHAR(1000) = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @M BIGINT = ISNULL((SELECT MAX(MarkId) FROM ASRS_HA_PalletMark), 0), @T BIGINT = ISNULL((SELECT MAX(HATaskId) FROM ASRS_HA_Task), 0),
            @R BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0);
    EXEC dbo.ASRS_HA_Sweep @IsManualRun = @Manual;
    SELECT @Label AS T, @Manual AS Manual,
           (SELECT CONCAT(CONVERT(VARCHAR(5), TimeSlotFrom, 108), '-', CONVERT(VARCHAR(5), TimeSlotTo, 108)) FROM ASRS_Master_Replenishment WHERE ReplenishmentType = 'HA') AS HAWindow,
           CONVERT(VARCHAR(5), GETDATE(), 108) AS NowTime,
           (SELECT COUNT(*) FROM ASRS_HA_PalletMark WHERE MarkId > @M) AS NewMarks,
           (SELECT COUNT(*) FROM ASRS_HA_Task WHERE HATaskId > @T) AS NewTasks,
           (SELECT TOP 1 RunStatus FROM ASRS_Replenishment_RunLog WHERE RunId > @R AND ReplenishmentType = 'HA' ORDER BY RunId DESC) AS RunStatus,
           (SELECT TOP 1 LEFT(Message, 300) FROM ASRS_Replenishment_RunLog WHERE RunId > @R AND ReplenishmentType = 'HA' ORDER BY RunId DESC) AS Message;
    SELECT @NewMarks = (SELECT COUNT(*) FROM ASRS_HA_PalletMark WHERE MarkId > @M), @NewTasks = (SELECT COUNT(*) FROM ASRS_HA_Task WHERE HATaskId > @T),
           @Msg = (SELECT TOP 1 Message FROM ASRS_Replenishment_RunLog WHERE RunId > @R AND ReplenishmentType = 'HA' ORDER BY RunId DESC);
END
GO
PRINT '=== SETUP: other HA waves closed, old store-out waves closed, HA IsAutoExec 1, 4 pallets SKU 605, wave TST-G10-W1 (100)';
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
UPDATE ASRS_Master_Replenishment SET IsAutoExec = 1, IsActive = 1 WHERE ReplenishmentType = 'HA';
EXEC #MakePallet 605, 'B-G10', '2026-01-01', 2, 50, 'TST-G10-P1', 2;
EXEC #MakePallet 605, 'B-G10', '2026-01-01', 2, 50, 'TST-G10-P2', 3;
EXEC #MakePallet 605, 'B-G10', '2026-01-01', 2, 50, 'TST-G10-P3', 4;
EXEC #MakePallet 605, 'B-G10', '2026-01-01', 2, 50, 'TST-G10-P4', 5;
EXEC #MakePallet 605, 'B-G10', '2026-01-01', 2, 50, 'TST-G10-P5', 6;
EXEC #MakePallet 605, 'B-G10', '2026-01-01', 2, 50, 'TST-G10-P6', 7;
EXEC ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-G10-W1","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"TST-G10-O1","OrderSequence":1,"LineItems":[{"SKU":"000420360","OrderEaches":100}]}]}';
GO
PRINT '=== W1 automatic, window NOT covering now -> expect NewMarks 0, NewTasks 0, "P6 skipped: outside HA window", P4 P5 P7 P8 P9 in message';
EXEC #Win 0;
DECLARE @NM INT, @NT INT, @Msg NVARCHAR(1000), @X NVARCHAR(100);
EXEC #Sweep 'W1', 0, @NM OUTPUT, @NT OUTPUT, @Msg OUTPUT;
EXEC #TS_Check 'W1 auto run outside window -> no new marks', 0, @NM;
EXEC #TS_Check 'W1 no new tasks', 0, @NT;
SET @X = CASE WHEN @Msg LIKE '%P6 skipped: outside HA window%' THEN 'P6 skipped: outside HA window' ELSE LEFT(@Msg, 100) END;
EXEC #TS_Check 'W1 message: P6 skipped outside HA window', 'P6 skipped: outside HA window', @X;
SET @X = CASE WHEN @Msg LIKE '%P4%' AND @Msg LIKE '%P5%' AND @Msg LIKE '%P7%' AND @Msg LIKE '%P8%' AND @Msg LIKE '%P9%' THEN 'P4 P5 P7 P8 P9 ran' ELSE LEFT(@Msg, 100) END;
EXEC #TS_Check 'W1 other steps ran (P4 P5 P7 P8 P9 in message)', 'P4 P5 P7 P8 P9 ran', @X;
GO
PRINT '=== W2 automatic, window covering now -> expect NewMarks 1, NewTasks 1 (1 pallet = 100), "P6 done"';
EXEC #Win 1;
DECLARE @NM INT, @NT INT, @Msg NVARCHAR(1000), @X NVARCHAR(100);
EXEC #Sweep 'W2', 0, @NM OUTPUT, @NT OUTPUT, @Msg OUTPUT;
EXEC #TS_Check 'W2 auto run inside window -> 1 new mark', 1, @NM;
EXEC #TS_Check 'W2 1 REPLEN task (1 pallet = 100)', 1, @NT;
SET @X = CASE WHEN @Msg LIKE '%P6 done%' THEN 'P6 done' ELSE LEFT(@Msg, 100) END;
EXEC #TS_Check 'W2 message P6 done', 'P6 done', @X;
GO
PRINT '=== W3 new wave, window NOT covering now, MANUAL run -> expect window ignored: NewMarks 1, "P6 done"';
EXEC ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-G10-W3","WaveSequence":2,"Priority":1,"Orders":[{"HostOrderId":"TST-G10-O3","OrderSequence":1,"LineItems":[{"SKU":"000420360","OrderEaches":100}]}]}';
EXEC #Win 0;
DECLARE @NM INT, @NT INT, @Msg NVARCHAR(1000), @X NVARCHAR(100);
EXEC #Sweep 'W3', 1, @NM OUTPUT, @NT OUTPUT, @Msg OUTPUT;
EXEC #TS_Check 'W3 manual run outside window -> window ignored, 1 new mark', 1, @NM;
SET @X = CASE WHEN @Msg LIKE '%P6 done%' THEN 'P6 done' ELSE LEFT(@Msg, 100) END;
EXEC #TS_Check 'W3 message P6 done', 'P6 done', @X;
GO
PRINT '=== W4 new wave, window empty, automatic run -> expect as before the change: NewMarks 1, "P6 done"';
EXEC ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-G10-W4","WaveSequence":3,"Priority":1,"Orders":[{"HostOrderId":"TST-G10-O4","OrderSequence":1,"LineItems":[{"SKU":"000420360","OrderEaches":100}]}]}';
EXEC #Win NULL;
DECLARE @NM INT, @NT INT, @Msg NVARCHAR(1000), @X NVARCHAR(100);
EXEC #Sweep 'W4', 0, @NM OUTPUT, @NT OUTPUT, @Msg OUTPUT;
EXEC #TS_Check 'W4 empty window, auto run -> 1 new mark (as before)', 1, @NM;
SET @X = CASE WHEN @Msg LIKE '%P6 done%' THEN 'P6 done' ELSE LEFT(@Msg, 100) END;
EXEC #TS_Check 'W4 message P6 done', 'P6 done', @X;
GO
:r _common\_end.sql
