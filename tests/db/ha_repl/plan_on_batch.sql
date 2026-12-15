-- Test    : HA planning (P5/P6) plans on the batch when a wave line has one; no batch = FIFO as before
-- Area    : ha_repl
-- Type    : ROLLBACK
-- Ref     : M06-F03 step 2 (SQL\V3\M06-F03_Step2_HA_Batch.sql)
-- Owner   : Abhijeet            Created: 25-11-2026
-- Was     : tests\v3\test_v3_m06f03_step2.sql
/* Test M06-F03 step 2 (SQL\V3\M06-F03_Step2_HA_Batch.sql): HA plans on the batch when a line has one.
   V3 test copy only; every case in its own transaction, ALWAYS rolled back.
   3 pallets of SKU 605 (000420360, fixture HA SKU; was BLK_SKU_A01 - V3 now has its own BLK_SKU_A01 stock in HA and bulk), 2 totes x 50 each: ZZB-P1 batch K1 (2026-03-01), ZZB-P2 K2 (04-01), ZZB-P3 K3 (05-01).
   S1 line 150, no batch      -> one ledger row (batch ''), marks P1 + P2 (FIFO)               = old behaviour
   S2 line 150, batch K2      -> ledger row K2, mark P2 only (100), row SHORT (no more K2)
   S3 O1 100 batch K3 + O2 100 no batch -> rows K3 and '', K3 row -> P3, any row -> P1 (P3 not used twice)
   S4 line 100, batch K9 (no stock) -> row K9 SHORT, no mark */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #B_Pallet @Barcode VARCHAR(40), @SKUId INT, @Batch VARCHAR(20), @BatchDate DATETIME
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @HU BIGINT, @Tote BIGINT, @t INT = 1, @Exp DATE = DATEADD(YEAR, 1, @BatchDate);
    SELECT TOP 1 @Loc = SL.LocationId FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= 2 AND SL.[Level] = 1 AND SL.Ref_HUEntryId IS NULL
      AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay
                      AND X.Side = SL.Side AND X.[Zone] = SL.[Zone]
                      AND (X.Ref_HUEntryId IS NOT NULL OR X.Ref_InventoryStatusId <> 21 OR X.Ref_LocationConfigStatusId <> 26))
      AND NOT EXISTS (SELECT 1 FROM ASRS_Bay B WHERE B.IsLocked = 1 AND B.Ref_AisleId = SL.Ref_AisleId AND B.Bay = SL.Bay AND B.Side = SL.Side)
      AND NOT EXISTS (SELECT 1 FROM ASRS_Aisle A WHERE A.AisleId = SL.Ref_AisleId AND (A.IsHault = 1 OR A.Mode = 'RS'))
    ORDER BY SL.Ref_AisleId, SL.Bay, SL.Side, SL.Deep DESC;
    INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, CreatedOn, CreatedBy)
    VALUES (@Barcode, @Loc, 7, 0, 0, GETDATE(), 1, 1, GETDATE(), 1);
    SET @HU = SCOPE_IDENTITY(); UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
    WHILE @t <= 2
    BEGIN
        INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
        VALUES (CONCAT(@Barcode, '-T', @t), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
        SET @Tote = SCOPE_IDENTITY();
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                                PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
        VALUES (@Tote, @SKUId, @Batch, @BatchDate, @Exp, DATEADD(MONTH, -1, @Exp), @Exp, 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #B_Case @Case VARCHAR(4), @Json NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SKUId INT = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = '000420360');
    UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    UPDATE ASRS_Master_StoreOutRequestType SET Ref_DefaultDestinationId = NULL WHERE IsHATransfer = 1;   -- plan only: no station -> P6 skips the release
    EXEC #B_Pallet 'ZZB-P3', @SKUId, 'K3', '2026-05-01';
    EXEC #B_Pallet 'ZZB-P1', @SKUId, 'K1', '2026-03-01';
    EXEC #B_Pallet 'ZZB-P2', @SKUId, 'K2', '2026-04-01';
    CREATE TABLE #Sink1 (Msg NVARCHAR(4000), [Status] INT, HAWaveId BIGINT, OA INT, LA INT, LR INT);
    EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = @Json, @UserId = 1;
    CREATE TABLE #Sink5 (Msg NVARCHAR(4000), [Status] INT, N INT);
    INSERT INTO #Sink5 EXEC dbo.ASRS_HA_Plan_Ledger;
    EXEC dbo.ASRS_HA_Plan_Release;
    INSERT INTO #BR (CaseId, Kind, BatchId, Info)
    SELECT @Case, 'ROW', P.BatchId, CONCAT('net ', P.NetEaches, ', ', P.PlanStatus, ISNULL(' ' + P.SkipReason, ''), ', pallets ', P.PlannedPallets)
    FROM ASRS_HA_WaveSKUPlan P JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId = 'ZZB-W'
    UNION ALL
    SELECT @Case, 'MARK', M.BatchId, CONCAT(M.HUBarcode, ' ', M.PalletEaches, ' ', M.MarkStatus)
    FROM ASRS_HA_PalletMark M JOIN ASRS_HA_Wave W ON W.HAWaveId = M.Ref_HAWaveId WHERE W.HostWaveId = 'ZZB-W';
END
GO
CREATE TABLE #BR (CaseId VARCHAR(4), Kind VARCHAR(4), BatchId VARCHAR(50), Info VARCHAR(200));
DECLARE @R TABLE (CaseId VARCHAR(4), Kind VARCHAR(4), BatchId VARCHAR(50), Info VARCHAR(200));
DECLARE @c INT = 1, @j NVARCHAR(MAX);
WHILE @c <= 4
BEGIN
    SET @j = CASE @c
        WHEN 1 THEN N'{"HostWaveId":"ZZB-W","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"ZZB-O1","LineItems":[{"SKU":"000420360","OrderEaches":150}]}]}'
        WHEN 2 THEN N'{"HostWaveId":"ZZB-W","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"ZZB-O1","LineItems":[{"SKU":"000420360","OrderEaches":150,"Batch":"K2"}]}]}'
        WHEN 3 THEN N'{"HostWaveId":"ZZB-W","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"ZZB-O1","LineItems":[{"SKU":"000420360","OrderEaches":100,"Batch":"K3"}]},
                                                                                     {"HostOrderId":"ZZB-O2","LineItems":[{"SKU":"000420360","OrderEaches":100}]}]}'
        ELSE N'{"HostWaveId":"ZZB-W","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"ZZB-O1","LineItems":[{"SKU":"000420360","OrderEaches":100,"Batch":"K9"}]}]}' END;
    BEGIN TRAN;
    DECLARE @cs VARCHAR(4) = CONCAT('S', @c); EXEC #B_Case @cs, @j;
    INSERT INTO @R SELECT * FROM #BR; DELETE FROM #BR;
    IF @@TRANCOUNT > 0 ROLLBACK;
    SET @c += 1;
END
PRINT '=== Expect: S1 row '''' -> P1 + P2 | S2 row K2 SHORT, mark P2 | S3 row K3 -> P3, row '''' -> P1 | S4 row K9 SHORT, no mark';
SELECT * FROM @R ORDER BY CaseId, Kind DESC, BatchId, Info;
DECLARE @Rows NVARCHAR(400), @Marks NVARCHAR(400), @i INT = 1, @cn NVARCHAR(200);
DECLARE @ExpRows TABLE (n INT, R NVARCHAR(200), M NVARCHAR(200), D NVARCHAR(100));
INSERT @ExpRows VALUES (1, '[]', '[]ZZB-P1 100,[]ZZB-P2 100', 'no batch 150 -> FIFO P1 + P2'), (2, '[K2] SHORT', '[K2]ZZB-P2 100', 'batch K2 150 -> P2 only, SHORT'),
                       (3, '[],[K3]', '[]ZZB-P1 100,[K3]ZZB-P3 100', 'K3 100 + no batch 100 -> P3 + P1'), (4, '[K9] SHORT', '(none)', 'batch K9 no stock -> SHORT, no mark');
WHILE @i <= 4
BEGIN
    SELECT @Rows = STRING_AGG(CONCAT('[', BatchId, ']', CASE WHEN Info LIKE '%SHORT%' THEN ' SHORT' END), ',') WITHIN GROUP (ORDER BY BatchId)
    FROM @R WHERE CaseId = CONCAT('S', @i) AND Kind = 'ROW';
    SELECT @Marks = ISNULL(STRING_AGG(CONCAT('[', BatchId, ']', LEFT(Info, LEN(Info) - CHARINDEX(' ', REVERSE(Info)))), ',') WITHIN GROUP (ORDER BY BatchId, Info), '(none)')
    FROM @R WHERE CaseId = CONCAT('S', @i) AND Kind = 'MARK';
    DECLARE @ER NVARCHAR(200) = (SELECT R FROM @ExpRows WHERE n = @i), @EM NVARCHAR(200) = (SELECT M FROM @ExpRows WHERE n = @i);
    SET @cn = CONCAT('S', @i, ' ', (SELECT D FROM @ExpRows WHERE n = @i), ': ledger rows');  EXEC #TS_Check @cn, @ER, @Rows;
    SET @cn = CONCAT('S', @i, ' ', (SELECT D FROM @ExpRows WHERE n = @i), ': pallet marks'); EXEC #TS_Check @cn, @EM, @Marks;
    SET @i += 1;
END
DECLARE @Left INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZB-%') + (SELECT COUNT(*) FROM ASRS_HA_Wave WHERE HostWaveId = 'ZZB-W');
EXEC #TS_Check 'nothing left after rollback', 0, @Left;
SELECT CASE WHEN EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZB-%') OR EXISTS (SELECT 1 FROM ASRS_HA_Wave WHERE HostWaveId = 'ZZB-W')
            THEN 'LEFTOVER TEST DATA' ELSE 'clean: nothing left' END AS AfterRollback;
GO
:r _common\_end.sql
