-- Test    : DMS replenishment only for SKUs with their own DMS slotting row (Excel upload makes a SKU eligible)
-- Area    : dms_repl
-- Type    : REAL
-- Ref     : FSD-5.2.2 (SQL\V3\FSD-5.2.2_DMS_SKU_Slotting_Only.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_fsd522_sku_slotting_only.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test FSD-5.2.2 (SQL\V3\FSD-5.2.2_DMS_SKU_Slotting_Only.sql): DMS replenishment only for SKUs with their own slotting row.
   REAL RUN on the V3 test copy only. Order: restore V3_Tests, 00_V3_TestData.sql, (FSD-5.2.2 file), this file.
     S1 SKUs eligible in ASRS_View_DMS_SKUSlotting           -> old: all B/C SKUs with CPD | new: 0
     S2 Excel upload of BLK_SKU_B01 (Min 10 / Max 100)        -> eligible: B01 only (new) | B01 + the others (old)
     S3 pallets for B01 and B02, manual scheduler run          -> new: order line only for B01 | old: B01 and B02
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MakePallet @SKU VARCHAR(30), @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SKUId INT = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = @SKU);
    DECLARE @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT, @HU BIGINT;
    SELECT TOP 1 @Loc = SL.LocationId
    FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= 2 AND SL.[Level] = 1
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
        VALUES (@Tote, @SKUId, 'B-522', '2026-01-01', @QtyPerTote, 1, @QtyPerTote, @QtyPerTote, 0, 0, @QtyPerTote, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO

PRINT '=== S1 eligible SKUs (old: B/C SKUs with CPD | new: none)';
SELECT 'S1' T, COUNT(*) AS Eligible, STRING_AGG(SKU, ',') WITHIN GROUP (ORDER BY SKU) AS SKUs FROM ASRS_View_DMS_SKUSlotting WHERE IsValid = 1;
SELECT 'S1' T, SlottingId, Ref_SKUMovingCategoryId, IsActive FROM ASRS_Master_Slotting WHERE SlotType = 'DMS' AND Ref_SKUId IS NULL;
DECLARE @N INT = (SELECT COUNT(*) FROM ASRS_View_DMS_SKUSlotting WHERE IsValid = 1);
EXEC #TS_Check 'S1 no SKU eligible without its own slotting row', 0, @N;
GO

PRINT '=== S2 Excel upload BLK_SKU_B01 Min 10 / Max 100 -> new: only B01 eligible';
EXEC dbo.ASRS_Replenishment_Slotting_Upload @Json = N'[{"SKU":"BLK_SKU_B01","MinQty":10,"MaxQty":100,"Active":"Y"}]', @UserId = 1, @ResultMode = 1;
SELECT 'S2' T, COUNT(*) AS Eligible, STRING_AGG(CONCAT(SKU, ' ', MinQty, '/', MaxQty, ' ', Source), ', ') WITHIN GROUP (ORDER BY SKU) AS SKUs
FROM ASRS_View_DMS_SKUSlotting WHERE IsValid = 1;
DECLARE @V NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(SKU, ' ', MinQty, '/', MaxQty, ' ', Source), ', ') WITHIN GROUP (ORDER BY SKU) FROM ASRS_View_DMS_SKUSlotting WHERE IsValid = 1);
EXEC #TS_Check 'S2 after upload only B01 eligible', 'BLK_SKU_B01 10/100 OVERRIDE', @V;
GO

PRINT '=== S3 pallets for B01 and B02, manual run -> new: order line only for B01 (100) | old: B01 100 and B02 600 capped to 200';
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
-- suite 14-12-2026: DMS replenishment row inactive on V3 since 14-Dec -> active for the test; V3 now has 4D + DMS stock of B01 / B02 (data drift) -> on hold
UPDATE ASRS_Master_Replenishment SET IsActive = 1 WHERE ReplenishmentType = 'DMS';
UPDATE H SET IsHold = 1 FROM HU_Entry H
WHERE H.IsClose = 0 AND EXISTS (SELECT 1 FROM HU_Article A JOIN HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId JOIN ASRS_Master_SKU S ON S.SKUId = A.Ref_SKUId
                                WHERE S.SKU IN ('BLK_SKU_B01', 'BLK_SKU_B02') AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
EXEC #MakePallet 'BLK_SKU_B01', 4, 50, 'ZZ522-B01';
EXEC #MakePallet 'BLK_SKU_B02', 4, 50, 'ZZ522-B02';
DECLARE @Max BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0);
CREATE TABLE #sink (x INT);
BEGIN TRY EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1; END TRY
BEGIN CATCH SELECT 'RAISED' AS R, ERROR_MESSAGE() AS Error; END CATCH
SELECT 'S3' T, R.RunStatus, R.HostOrderId, LEFT(R.Message, 150) AS Message FROM ASRS_Replenishment_RunLog R WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS';
SELECT 'S3' T, D.SKU, D.MinQty, D.MaxQty, D.OrderQty, D.Result, D.Source
FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId
WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' ORDER BY D.SKU;
DECLARE @St VARCHAR(40) = (SELECT TOP 1 RunStatus FROM ASRS_Replenishment_RunLog WHERE RunId > @Max AND ReplenishmentType = 'DMS' ORDER BY RunId);
DECLARE @V NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(D.SKU, ':', D.OrderQty), ',') WITHIN GROUP (ORDER BY D.SKU) FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId
                             WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.OrderQty > 0);
EXEC #TS_Check 'S3 run completed', 'Completed', @St;
EXEC #TS_Check 'S3 order line only for B01 (100), none for B02', 'BLK_SKU_B01:100', @V;
GO
:r _common\_end.sql
