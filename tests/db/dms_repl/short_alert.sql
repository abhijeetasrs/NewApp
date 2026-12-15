-- Test    : DMS scheduler raises DMS_Repl_Short per SKU that 4D cannot fully supply, dedupe, CLOSE only for earlier raised SKUs
-- Area    : dms_repl
-- Type    : REAL
-- Ref     : FSD gap #15 (SQL\V3\FSD-G15_DMS_Short_Alert.sql)
-- Owner   : Abhijeet            Created: 26-11-2026
-- Was     : tests\v3\test_v3_fsd_g15_alert.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test FSD gap #15 (SQL\V3\FSD-G15_DMS_Short_Alert.sql): DMS scheduler raises an alert per SKU that 4D cannot fully supply.
   REAL RUN on the V3 test copy only; restore V3_Tests afterwards.
   Data: SKU 605 CPD 100, DMS Min x1 / Max x3 -> Min 100, Max 300; ONE pallet of 4 totes x 50 = 200 -> capped.
         BLK_SKU_B01..C04 have dummy CPD on V3 and no stock -> skipped.
     A1 run 1 -> outbox: RAISE DMS_Repl_Short for 605 (Needed 300, Ordered 200, capped) and for each skipped BLK SKU
     A2 run 2 at once -> no second RAISE (dedupe); 605 now DMS + open 200 > Min -> CLOSE row for 605 (raised before)
     A3 SKU never raised and fine -> no CLOSE traffic (only SKUs with an earlier row get a CLOSE)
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
    DECLARE @Max BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0),
            @MaxOB BIGINT = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);
    BEGIN TRY
        EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1;
    END TRY
    BEGIN CATCH
        SELECT @Label AS T, 'RAISED' AS R, ERROR_MESSAGE() AS Error;
    END CATCH
    SELECT @Label AS T, 'RUN' AS K, R.RunStatus, R.HostOrderId, LEFT(R.Message, 120) AS Message
    FROM ASRS_Replenishment_RunLog R WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS';
    SELECT @Label AS T, 'DETAIL' AS K, D.SKU, D.DMSQty, D.OpenQty, D.OrderQty, D.Result
    FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId
    WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' ORDER BY D.SKU;
    SELECT @Label AS T, 'OUTBOX' AS K, OB.[Action], OB.KeyName, OB.TriggerId, LEFT(OB.ParamsJson, 160) AS Params, OB.[Source]
    FROM ASRS_Notification_Outbox OB WHERE OB.OutboxId > @MaxOB ORDER BY OB.TriggerId, OB.OutboxId;
    SELECT @Label AS T, 'OUTBOX COUNT' AS K, COUNT(*) AS NewRows FROM ASRS_Notification_Outbox OB WHERE OB.OutboxId > @MaxOB;
END
GO

PRINT '=== SETUP: old waves closed, DMS row Min x1 / Max x3, slotting + CPD 100 for SKU 605, 1 pallet (4 totes x 50)';
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
UPDATE ASRS_Master_Replenishment SET MinLevelMultiplier = 1, MaxLevelMultiplier = 3, IsActive = 1 WHERE ReplenishmentType = 'DMS';
IF NOT EXISTS (SELECT 1 FROM ASRS_Master_Slotting WHERE SlotType = 'DMS' AND Ref_SKUId = 605)
    INSERT INTO ASRS_Master_Slotting (SlotType, Ref_SKUId, IsActive) VALUES ('DMS', 605, 1);
UPDATE ASRS_Master_SKU SET DailyConsumptionQty = 100 WHERE SKUId = 605;
EXEC #MakePallet 605, 'B-G15', '2026-01-01', 4, 50, 'TST-G15-P1', 2;
SELECT 'SETUP' T, (SELECT DefaultValue FROM Common_Master_Rule WHERE RuleName = 'NotificationEnabled') AS NotificationEnabled,
       (SELECT COUNT(*) FROM ASRS_Notification_Outbox WHERE KeyName = 'DMS_Repl_Short') AS OldAlertRows;
GO
PRINT '=== A1 expect: 605 REPLENISH (capped to stock) Order 200 -> RAISE 605 (NeededQty 300, OrderedQty 200); each SKIP SKU -> RAISE';
DECLARE @OB BIGINT = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0), @V NVARCHAR(1000), @N INT;
EXEC #Run 'A1';
SET @V = (SELECT STRING_AGG(CONCAT([Action], ' ', TriggerId), ',') WITHIN GROUP (ORDER BY OutboxId) FROM ASRS_Notification_Outbox WHERE OutboxId > @OB AND KeyName = 'DMS_Repl_Short');
EXEC #TS_Check 'A1 RAISE DMS_Repl_Short for 605 only', 'RAISE 000420360', @V, 'was: + one RAISE per skipped BLK SKU; since FSD-5.2.2 (02-12) SKUs without own DMS slotting row are not considered';
SET @V = (SELECT CONCAT(JSON_VALUE(ParamsJson, '$.NeededQty'), ' / ', JSON_VALUE(ParamsJson, '$.OrderedQty')) FROM ASRS_Notification_Outbox WHERE OutboxId > @OB AND KeyName = 'DMS_Repl_Short' AND TriggerId = '000420360');
EXEC #TS_Check 'A1 605 NeededQty 300 / OrderedQty 200 (capped)', '300 / 200', @V;
GO
PRINT '=== A2 expect: no RAISE again (dedupe); 605 above Min now (open 200) -> CLOSE 605';
DECLARE @OB BIGINT = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0), @V NVARCHAR(1000);
EXEC #Run 'A2';
SET @V = (SELECT STRING_AGG(CONCAT([Action], ' ', KeyName, ' ', TriggerId), ',') WITHIN GROUP (ORDER BY OutboxId) FROM ASRS_Notification_Outbox WHERE OutboxId > @OB);
EXEC #TS_Check 'A2 no second RAISE (dedupe), CLOSE for 605', 'CLOSE DMS_Repl_Short 000420360', @V;
GO
PRINT '=== A3 expect: run 3 -> 0 new outbox rows (skipped SKUs already raised, 605 already closed, no CLOSE for never-raised SKUs)';
DECLARE @OB BIGINT = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0), @N INT;
EXEC #Run 'A3';
SET @N = (SELECT COUNT(*) FROM ASRS_Notification_Outbox WHERE OutboxId > @OB);
EXEC #TS_Check 'A3 no new outbox rows (no CLOSE for never-raised SKUs)', 0, @N;
GO
:r _common\_end.sql
