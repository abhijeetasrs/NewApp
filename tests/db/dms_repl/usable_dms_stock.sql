-- Test    : DMS stock for replenishment counts usable totes only (not on hold, not marked, not in a blocked location)
-- Area    : dms_repl
-- Type    : REAL
-- Ref     : HO-REP2 (SQL\V3\HO-REP2_DMS_Usable_Stock.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_horep2_dms_stock.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test HO-REP2 (02-12-2026) - SQL\V3\HO-REP2_DMS_Usable_Stock.sql: DMS stock for replenishment = usable stock only.
   REAL RUN on the V3 test copy only. Order: restore V3_Tests, 00_V3_TestData.sql, (HO-REP2 file), this file.
   SKU BLK_SKU_B01, own DMS slotting row Min 200 / Max 400. DMS zone (2) totes of 50 each:
     T1 SI available | T2 SI on hold | T3 RO (marked for an order) | T4 SI in a blocked location (BL) | T5 SI waiting for SAP (ERP_PENDING)
     T6 TI (store-in on the way, has its DMS location)
   4D pallet ZZRP2-P (6 totes x 50) as source.
     old: DMS = 300 (all six) -> above Min 200 -> nothing ordered
     new: DMS = 150 (T1 + T5 + T6) -> 150 <= 200 -> order 400 - 150 = 250 (5 totes x 50)
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #DmsTote @Barcode VARCHAR(40), @Status VARCHAR(5), @Hold BIT, @LocConfig VARCHAR(5), @ErpPending BIT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SKUId INT = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = 'BLK_SKU_B01'), @HU BIGINT, @Loc VARCHAR(25);
    SELECT TOP 1 @Loc = LocationId FROM ASRS_StorageLocation WHERE [Zone] = 2 AND Ref_HUEntryId IS NULL AND Ref_InventoryStatusId = 21 AND Ref_LocationConfigStatusId = 26
    ORDER BY LocationId;
    INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, CreatedOn, CreatedBy)
    VALUES (@Barcode, @Loc, dbo.ASRS_StatusId_Get(@Status), @Hold, 0, GETDATE(), 2, 0, GETDATE(), 1);
    SET @HU = SCOPE_IDENTITY();
    UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
    INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                            PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
    VALUES (@HU, @SKUId, 'B-RP2', '2026-01-01', '2027-06-01', '2027-05-01', '2027-06-01', 50, 1, 50, 50, 0, @Hold, 50, GETDATE(), 1);
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC'),
           Ref_LocationConfigStatusId = CASE WHEN @LocConfig IS NULL THEN Ref_LocationConfigStatusId ELSE dbo.ASRS_StatusId_Get(@LocConfig) END
    WHERE LocationId = @Loc;
    IF @ErpPending = 1 INSERT INTO ASRS_HUEntry_Stagging (HUEntryId, TransactionType, ERP_UpdateFlag) VALUES (@HU, 'SI', 0);
END
GO
CREATE OR ALTER PROCEDURE #Pallet4D @Barcode VARCHAR(40), @Totes INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SKUId INT = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = 'BLK_SKU_B01'), @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT, @HU BIGINT;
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
        VALUES (@Tote, @SKUId, 'B-RP2P', '2026-01-01', 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO

PRINT '=== SETUP';
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
UPDATE ASRS_Master_Replenishment SET IsActive = 1 WHERE ReplenishmentType = 'DMS';
DECLARE @B01 INT = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = 'BLK_SKU_B01');
IF EXISTS (SELECT 1 FROM ASRS_Master_Slotting WHERE SlotType = 'DMS' AND Ref_SKUId = @B01)
    UPDATE ASRS_Master_Slotting SET MinQtyOverride = 200, MaxQtyOverride = 400, IsActive = 1 WHERE SlotType = 'DMS' AND Ref_SKUId = @B01;
ELSE
    INSERT INTO ASRS_Master_Slotting (SlotType, Ref_SKUId, IsActive, MinQtyOverride, MaxQtyOverride, CreatedOn, CreatedBy) VALUES ('DMS', @B01, 1, 200, 400, GETDATE(), 1);
-- suite 14-12-2026 (data drift): V3 now has 4D + DMS stock of BLK_SKU_B01 -> put it on hold, only the test totes / pallet count
UPDATE H SET IsHold = 1 FROM HU_Entry H
WHERE H.IsClose = 0 AND EXISTS (SELECT 1 FROM HU_Article A JOIN HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId
                                WHERE A.Ref_SKUId = @B01 AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
EXEC #DmsTote 'ZZRP2-T1', 'SI', 0, NULL, 0;
EXEC #DmsTote 'ZZRP2-T2', 'SI', 1, NULL, 0;
EXEC #DmsTote 'ZZRP2-T3', 'RO', 0, NULL, 0;
EXEC #DmsTote 'ZZRP2-T4', 'SI', 0, 'BL', 0;
EXEC #DmsTote 'ZZRP2-T5', 'SI', 0, NULL, 1;
EXEC #DmsTote 'ZZRP2-T6', 'TI', 0, NULL, 0;
EXEC #Pallet4D 'ZZRP2-P', 6;
SELECT 'STOCK VIEW' T, V.HUBarcode, V.StockState, V.Reason, V.Qty FROM ASRS_View_SO_StockHU V WHERE V.HUBarcode LIKE 'ZZRP2-T%' ORDER BY V.HUBarcode;
DECLARE @V NVARCHAR(1000) = (SELECT STRING_AGG(CONCAT(RIGHT(V.HUBarcode, 2), ':', V.StockState, '/', ISNULL(V.Reason, '-')), ',') WITHIN GROUP (ORDER BY V.HUBarcode) FROM ASRS_View_SO_StockHU V WHERE V.HUBarcode LIKE 'ZZRP2-T%');
EXEC #TS_Check 'setup: stock view states of T1..T6', 'T1:AVAILABLE/-,T2:NOT_AVAILABLE/ON_HOLD,T3:BOOKED/MARKED,T4:NOT_AVAILABLE/BLOCKED_LOCATION,T5:NOT_AVAILABLE/ERP_PENDING,T6:INCOMING/IN_TRANSIT_STORE_IN', @V, 'for humans: the case under test is the run below';
GO

PRINT '=== RUN -> new: DMS 150, order 250 | old: DMS 300, OK: DMS above Min, nothing ordered';
DECLARE @Max BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0);
CREATE TABLE #sink (x INT);
BEGIN TRY EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1; END TRY
BEGIN CATCH SELECT 'RAISED' AS R, ERROR_MESSAGE() AS Error; END CATCH
SELECT 'RESULT' T, D.SKU, D.MinQty, D.MaxQty, D.DMSQty, D.OpenQty, D.OrderQty, D.Result
FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId
WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU = 'BLK_SKU_B01';
SELECT 'RUN' T, R.RunStatus, R.HostOrderId, LEFT(R.Message, 120) AS Message FROM ASRS_Replenishment_RunLog R WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS';
DECLARE @DMS INT, @OrdQ INT;
SELECT @DMS = D.DMSQty, @OrdQ = D.OrderQty FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId
WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU = 'BLK_SKU_B01';
EXEC #TS_Check 'DMS stock = usable totes only (T1 + T5 + T6)', 150, @DMS;
EXEC #TS_Check '150 <= Min 200 -> order 400 - 150 = 250', 250, @OrdQ;
GO
:r _common\_end.sql
