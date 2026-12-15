-- Test    : DMS refill qty rounded up to whole totes (until Max rounded to tote capacity or stock exhausted)
-- Area    : dms_repl
-- Type    : REAL
-- Ref     : FSD-5.2 (SQL\V3\FSD-5.2_DMS_Tote_Rounding.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_fsd52_tote_rounding.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test FSD-5.2 (SQL\V3\FSD-5.2_DMS_Tote_Rounding.sql): DMS refill qty rounded up to whole totes.
   FSD 5.2: "Move inventory from ASRS to DMS until Max rounded to the tote capacity is achieved or inventory is exhausted".
   REAL RUN on the V3 test copy only (name with "Test"). Order: restore V3_Tests, tests\v3\00_V3_TestData.sql, (FSD-5.2 file), this file.
   Without the FSD-5.2 file the same script shows the "before" values.
   Data: one SKU per case (BLK_SKU_B01..C01, no other stock), DMS slotting SKU row Min 10 / Max = need, pallets made here.
     T1 B01 need 70,  pallet 4 totes x 50                       -> new 100 (old 70)
     T2 B02 need 100, pallet 4 totes x 50                       -> 100 both
     T3 B03 need 70,  pallet totes 5,15,15,15,15,15 (partial 1st) -> new 80 (5+15x5; old 70)
     T4 B04 need 400, pallet 4 totes x 50 (200 in stock)        -> 200 'REPLENISH (capped to stock)' both
     T5 C01 need 70,  older pallet 1 tote x 40 + pallet 4 x 50  -> new 90 (40 + 50; old 70)
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MakePallet
    @SKU VARCHAR(30), @BatchDate DATETIME, @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40), @MinAisle INT = 2
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SKUId INT = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = @SKU);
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
        VALUES (@Tote, @SKUId, 'B-RND', @BatchDate, @QtyPerTote, 1, @QtyPerTote, @QtyPerTote, 0, 0, @QtyPerTote, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #Slot @SKU VARCHAR(30), @Max INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SKUId INT = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = @SKU);
    IF EXISTS (SELECT 1 FROM ASRS_Master_Slotting WHERE SlotType = 'DMS' AND Ref_SKUId = @SKUId)
        UPDATE ASRS_Master_Slotting SET MinQtyOverride = 10, MaxQtyOverride = @Max, IsActive = 1 WHERE SlotType = 'DMS' AND Ref_SKUId = @SKUId;
    ELSE
        INSERT INTO ASRS_Master_Slotting (SlotType, Ref_SKUId, IsActive, MinQtyOverride, MaxQtyOverride, CreatedOn, CreatedBy) VALUES ('DMS', @SKUId, 1, 10, @Max, GETDATE(), 1);
END
GO

PRINT '=== SETUP';
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
UPDATE ASRS_Master_Replenishment SET IsActive = 1 WHERE ReplenishmentType = 'DMS';
-- suite 14-12-2026 (data drift): V3 now has 4D + DMS stock of the BLK_SKU_ test SKUs -> put it on hold, only the test pallets count
UPDATE H SET IsHold = 1 FROM HU_Entry H
WHERE H.IsClose = 0 AND EXISTS (SELECT 1 FROM HU_Article A JOIN HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId JOIN ASRS_Master_SKU S ON S.SKUId = A.Ref_SKUId
                                WHERE S.SKU IN ('BLK_SKU_B01', 'BLK_SKU_B02', 'BLK_SKU_B03', 'BLK_SKU_B04', 'BLK_SKU_C01') AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
EXEC #Slot 'BLK_SKU_B01', 70;   EXEC #MakePallet 'BLK_SKU_B01', '2026-01-01', 4, 50, 'ZZRND-B01', 2;
EXEC #Slot 'BLK_SKU_B02', 100;  EXEC #MakePallet 'BLK_SKU_B02', '2026-01-01', 4, 50, 'ZZRND-B02', 3;
EXEC #Slot 'BLK_SKU_B03', 70;   EXEC #MakePallet 'BLK_SKU_B03', '2026-01-01', 6, 15, 'ZZRND-B03', 4;
UPDATE A SET Qty = 5, InitialQTY = 15, TotalEachesQty = 5 FROM HU_Article A JOIN HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.HUBarcode = 'ZZRND-B03-T4';   -- partial tote
EXEC #Slot 'BLK_SKU_B04', 400;  EXEC #MakePallet 'BLK_SKU_B04', '2026-01-01', 4, 50, 'ZZRND-B04', 5;
EXEC #Slot 'BLK_SKU_C01', 70;   EXEC #MakePallet 'BLK_SKU_C01', '2025-06-01', 1, 40, 'ZZRND-C01A', 2;
                                EXEC #MakePallet 'BLK_SKU_C01', '2026-01-01', 4, 50, 'ZZRND-C01B', 2;
GO

PRINT '=== RUN (manual)';
DECLARE @Max BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0);
CREATE TABLE #sink (x INT);
BEGIN TRY
    EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1;
END TRY
BEGIN CATCH
    SELECT 'RAISED' AS R, ERROR_MESSAGE() AS Error;
END CATCH
PRINT '=== Expect new: B01 100 | B02 100 | B03 80 | B04 200 capped | C01 90.   Old: B01 70 | B02 100 | B03 70 | B04 200 capped | C01 70';
SELECT D.SKU, D.MinQty, D.MaxQty, D.DMSQty, D.OpenQty, D.OrderQty, D.Result
FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId
WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU IN ('BLK_SKU_B01', 'BLK_SKU_B02', 'BLK_SKU_B03', 'BLK_SKU_B04', 'BLK_SKU_C01')
ORDER BY D.SKU;
SELECT R.RunStatus, R.HostOrderId, LEFT(R.Message, 150) AS Message FROM ASRS_Replenishment_RunLog R WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS';
PRINT '=== order lines (qty sent to Order_Add) and pallets marked';
SELECT S.SKU, I.ExecutionQty, St.[Status]
FROM ASRS_StoreOut_Order O JOIN ASRS_StoreOut_OrderItem I ON I.Ref_StoreOutOrderId = O.StoreOutOrderId
JOIN ASRS_Master_SKU S ON S.SKUId = I.Ref_SKUId LEFT JOIN ASRS_Master_Status St ON St.StatusId = I.Ref_StatusId
WHERE O.HostOrderId = (SELECT TOP 1 HostOrderId FROM ASRS_Replenishment_RunLog WHERE RunId > @Max AND ReplenishmentType = 'DMS') ORDER BY S.SKU;
SELECT HE.HUBarcode, HM.IsActive FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId WHERE HE.HUBarcode LIKE 'ZZRND-%' ORDER BY HE.HUBarcode;
DECLARE @V NVARCHAR(400), @St VARCHAR(40);
SET @St = (SELECT TOP 1 RunStatus FROM ASRS_Replenishment_RunLog WHERE RunId > @Max AND ReplenishmentType = 'DMS' ORDER BY RunId);
EXEC #TS_Check 'run completed', 'Completed', @St;
SET @V = (SELECT CONCAT(D.DMSQty, ' -> ', D.OrderQty, ' ', D.Result) FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU = 'BLK_SKU_B01');
EXEC #TS_Check 'T1 B01 need 70, totes of 50 -> 100', '0 -> 100 REPLENISH', @V;
SET @V = (SELECT CONCAT(D.DMSQty, ' -> ', D.OrderQty, ' ', D.Result) FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU = 'BLK_SKU_B02');
EXEC #TS_Check 'T2 B02 need 100 -> 100', '0 -> 100 REPLENISH', @V;
SET @V = (SELECT CONCAT(D.DMSQty, ' -> ', D.OrderQty, ' ', D.Result) FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU = 'BLK_SKU_B03');
EXEC #TS_Check 'T3 B03 need 70, partial 1st tote 5 + 15s -> 80', '0 -> 80 REPLENISH', @V;
SET @V = (SELECT CONCAT(D.DMSQty, ' -> ', D.OrderQty, ' ', D.Result) FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU = 'BLK_SKU_B04');
EXEC #TS_Check 'T4 B04 need 400, 200 in stock -> 200 capped', '0 -> 200 REPLENISH (capped to stock)', @V;
SET @V = (SELECT CONCAT(D.DMSQty, ' -> ', D.OrderQty, ' ', D.Result) FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU = 'BLK_SKU_C01');
EXEC #TS_Check 'T5 C01 need 70, older tote 40 + 50 -> 90', '0 -> 90 REPLENISH', @V;
GO
:r _common\_end.sql
