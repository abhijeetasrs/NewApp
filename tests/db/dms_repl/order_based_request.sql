-- Test    : Order-based DMS request from Wave Manager: rounding to totes, rejected / skipped lines, duplicate request refused, open qty counted by the threshold run
-- Area    : dms_repl
-- Type    : REAL
-- Ref     : FSD-5.2.3 (SQL\V3\FSD-5.2.3_DMS_Order_Based_Request.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_fsd523_dms_request.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test FSD-5.2.3 (02-12-2026) - SQL\V3\FSD-5.2.3_DMS_Order_Based_Request.sql: order-based DMS request from Wave Manager.
   REAL RUN on the V3 test copy only. Order: restore V3_Tests, 00_V3_TestData.sql, FSD-5.2.3 file, this file.
     R1 request T1: B01 70 (pallet 3 totes x 50) -> ordered 100 (rounded to totes); NOPE (unknown SKU) -> rejected; B02 qty 0 -> rejected;
        B03 50 (no stock) -> skipped + alert DMS_Repl_Short; order DMSR-WM-T1, wave priority 1, pallet marked; run log DMSWM
     R2 same RequestId again -> refused, nothing new
     R3 threshold run after (B01 SKU row Min 50 / Max 120): open DMSR qty 100 counted -> 'OK: DMS above Min', no new order for B01
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #Pallet4D @SKU VARCHAR(30), @Barcode VARCHAR(40), @Totes INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @SKUId INT = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = @SKU), @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT, @HU BIGINT;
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
        VALUES (@Tote, @SKUId, 'B-WM', '2026-01-01', 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
PRINT '=== SETUP';
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
UPDATE ASRS_Master_Replenishment SET IsActive = 1 WHERE ReplenishmentType = 'DMS';
-- suite 14-12-2026 (data drift): V3 now has 4D + DMS stock of the BLK_SKU_ test SKUs -> put it on hold, only the test pallet counts
UPDATE H SET IsHold = 1 FROM HU_Entry H
WHERE H.IsClose = 0 AND EXISTS (SELECT 1 FROM HU_Article A JOIN HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId JOIN ASRS_Master_SKU S ON S.SKUId = A.Ref_SKUId
                                WHERE S.SKU IN ('BLK_SKU_B01', 'BLK_SKU_B02', 'BLK_SKU_B03') AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
CREATE TABLE #Ctx (Outbox0 BIGINT);
INSERT #Ctx SELECT ISNULL(MAX(OutboxId), 0) FROM ASRS_Notification_Outbox;
EXEC #Pallet4D 'BLK_SKU_B01', 'ZZWM-P1', 3;
GO
PRINT '=== R1 request T1';
EXEC dbo.ASRS_DMS_Replenishment_Request N'{"RequestId":"T1","Lines":[{"SKU":"BLK_SKU_B01","Qty":70},{"SKU":"NOPE","Qty":10},{"SKU":"BLK_SKU_B02","Qty":0},{"SKU":"BLK_SKU_B03","Qty":50}]}', 1;
SELECT 'R1 ORDER' T, O.HostOrderId, O.[Priority] AS OrderPrio, WV.[Priority] AS WavePrio, S.SKU, I.ExecutionQty
FROM ASRS_StoreOut_Order O JOIN ASRS_StoreOut_OrderItem I ON I.Ref_StoreOutOrderId = O.StoreOutOrderId JOIN ASRS_Master_SKU S ON S.SKUId = I.Ref_SKUId
LEFT JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_StoreOutOrderId = O.StoreOutOrderId LEFT JOIN ASRS_StoreOut_Wave WV ON WV.WaveId = WO.Ref_WaveId
WHERE O.HostOrderId = 'DMSR-WM-T1';
SELECT 'R1 MARKED' T, HE.HUBarcode FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId WHERE HM.IsActive = 1 AND HE.HUBarcode LIKE 'ZZWM%';
SELECT 'R1 ALERT' T, KeyName, TriggerId FROM ASRS_Notification_Outbox WHERE KeyName = 'DMS_Repl_Short' AND TriggerId = 'BLK_SKU_B03';
SELECT 'R1 LOG' T, R.ReplenishmentType, R.RunStatus, R.HostOrderId, R.LinesOrdered, LEFT(R.Message, 100) Msg FROM ASRS_Replenishment_RunLog R WHERE R.ReplenishmentType = 'DMSWM';
DECLARE @V NVARCHAR(400), @N INT;
SET @V = (SELECT STRING_AGG(CONCAT(S.SKU, ':', I.ExecutionQty), ',') WITHIN GROUP (ORDER BY S.SKU) FROM ASRS_StoreOut_Order O JOIN ASRS_StoreOut_OrderItem I ON I.Ref_StoreOutOrderId = O.StoreOutOrderId
           JOIN ASRS_Master_SKU S ON S.SKUId = I.Ref_SKUId WHERE O.HostOrderId = 'DMSR-WM-T1');
EXEC #TS_Check 'R1 order DMSR-WM-T1: B01 70 -> 100 (totes), NOPE / B02 0 rejected, B03 skipped', 'BLK_SKU_B01:100', @V;
SET @V = (SELECT CONCAT(MAX(WV.[Priority]), ' ', COUNT(*)) FROM ASRS_StoreOut_Order O JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_StoreOutOrderId = O.StoreOutOrderId JOIN ASRS_StoreOut_Wave WV ON WV.WaveId = WO.Ref_WaveId WHERE O.HostOrderId = 'DMSR-WM-T1');
EXEC #TS_Check 'R1 wave priority 1', '1 1', @V;
SET @V = (SELECT STRING_AGG(HE.HUBarcode, ',') FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId WHERE HM.IsActive = 1 AND HE.HUBarcode LIKE 'ZZWM%');
EXEC #TS_Check 'R1 pallet marked', 'ZZWM-P1', @V;
SET @N = (SELECT COUNT(*) FROM ASRS_Notification_Outbox WHERE KeyName = 'DMS_Repl_Short' AND TriggerId = 'BLK_SKU_B03' AND [Action] = 'RAISE' AND OutboxId > (SELECT Outbox0 FROM #Ctx));
EXEC #TS_Check 'R1 B03 no stock -> alert DMS_Repl_Short', 1, @N;
SET @V = (SELECT CONCAT(RunStatus, ' ', LinesOrdered) FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMSWM' AND HostOrderId = 'DMSR-WM-T1');
EXEC #TS_Check 'R1 run log DMSWM', 'Completed 1', @V;
GO
PRINT '=== R2 same RequestId again -> refused';
EXEC dbo.ASRS_DMS_Replenishment_Request N'{"RequestId":"T1","Lines":[{"SKU":"BLK_SKU_B01","Qty":70}]}', 1;
SELECT 'R2 ORDERS' T, COUNT(*) AS OrdersWithThisId FROM ASRS_StoreOut_Order WHERE HostOrderId = 'DMSR-WM-T1';
DECLARE @N INT = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId = 'DMSR-WM-T1');
EXEC #TS_Check 'R2 same RequestId refused, nothing new', 1, @N;
GO
PRINT '=== R3 threshold run: B01 Min 50 / Max 120, open request qty 100 counted -> no new B01 order';
DECLARE @B01 INT = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = 'BLK_SKU_B01');
IF EXISTS (SELECT 1 FROM ASRS_Master_Slotting WHERE SlotType = 'DMS' AND Ref_SKUId = @B01)
    UPDATE ASRS_Master_Slotting SET MinQtyOverride = 50, MaxQtyOverride = 120, IsActive = 1 WHERE SlotType = 'DMS' AND Ref_SKUId = @B01;
ELSE
    INSERT INTO ASRS_Master_Slotting (SlotType, Ref_SKUId, IsActive, MinQtyOverride, MaxQtyOverride, CreatedOn, CreatedBy) VALUES ('DMS', @B01, 1, 50, 120, GETDATE(), 1);
DECLARE @Max BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0);
EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1;
SELECT 'R3 DETAIL' T, D.SKU, D.DMSQty, D.OpenQty, D.OrderQty, D.Result FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId
WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU = 'BLK_SKU_B01';
DECLARE @V NVARCHAR(400) = (SELECT CONCAT(D.OpenQty, ' ', ISNULL(CAST(D.OrderQty AS VARCHAR(10)), '-'), ' ', D.Result) FROM ASRS_Replenishment_RunLog R JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId
                             WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS' AND D.SKU = 'BLK_SKU_B01');
EXEC #TS_Check 'R3 threshold run: open request qty 100 counted, no new B01 order', '100 - OK: DMS above Min', @V;
GO
:r _common\_end.sql
