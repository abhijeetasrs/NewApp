-- Test    : DMS scheduler re-orders the qty of a replenishment tote rejected at the DMS profile check, one alert per tote
-- Area    : dms_repl
-- Type    : REAL
-- Ref     : FSD-G16 / FSD 5.4 failure handling (SQL\V3\FSD-G16_DMS_Rejected_Tote_Reorder.sql)
-- Owner   : Abhijeet            Created: 01-12-2026
-- Was     : tests\v3\test_v3_fsdg16_rejected_tote.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test FSD-G16 (01-12-2026) - DMS scheduler re-orders the qty of a REJECTED replenishment tote (FSD 5.4 failure handling)
   (SQL\V3\FSD-G16_DMS_Rejected_Tote_Reorder.sql). REAL RUN on the V3 test copy only; restore V3_Tests afterwards.
   Order: restore V3_Tests, tests\v3\00_V3_TestData.sql, (FSD-G16 file for "after"), this file.
   Data: SKU 605, CPD 100, DMS slotting Min x1 / Max x3 -> Min 100, Max 300; 4 pallets of 4 totes x 50.
     R1  first run                                  -> DMSR-1 300
     G1  DMSR-1 line done, totes T1 + T2 picked (RG) -> Open 100 (2 totes in transit), no alert
     G2  T2 rejected at the DMS profile check (PR)   -> new: Open 50, run message "1 rejected ... tote", 1 alert DMS_Repl_ToteReject
                                                       old: Open 100, no alert (rejected tote counted as in transit for ever)
     G3  next run, T2 still rejected                  -> new: Open 50, still 1 alert (raised once per tote)
   Each run's own DMSR order is cancelled after the run, so only the two totes matter.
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
    DECLARE @Max BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0);
    BEGIN TRY
        EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1;
    END TRY
    BEGIN CATCH
        SELECT @Label AS T, 'RAISED' AS R, ERROR_MESSAGE() AS Error;
    END CATCH
    SELECT @Label AS T, R.RunStatus, R.HostOrderId, D.DMSQty, D.OpenQty, D.OrderQty, D.Result, LEFT(R.Message, 220) AS Message,
           (SELECT COUNT(*) FROM ASRS_Notification_Outbox WHERE KeyName = 'DMS_Repl_ToteReject') AS RejectAlerts
    FROM ASRS_Replenishment_RunLog R LEFT JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId AND D.Ref_SKUId = 605
    WHERE R.RunId > @Max AND R.ReplenishmentType = 'DMS';
    -- cancel the order of this run so the next run sees only DMSR-1 and its totes
    UPDATE I SET Ref_StatusId = dbo.ASRS_StatusId_Get('IX') FROM ASRS_StoreOut_OrderItem I JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId
    WHERE O.Ref_StoreOutRequestType = 'DMSR' AND O.HostOrderId <> (SELECT R1Host FROM #Ctx);   -- was 'DMSR-1'
    UPDATE ASRS_StoreOut_Order SET Ref_StatusId = dbo.ASRS_StatusId_Get('OX') WHERE Ref_StoreOutRequestType = 'DMSR' AND HostOrderId <> (SELECT R1Host FROM #Ctx);   -- was 'DMSR-1'
END
GO

PRINT '=== SETUP';
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
IF NOT EXISTS (SELECT 1 FROM ASRS_Master_Replenishment WHERE ReplenishmentType = 'DMS')
    INSERT INTO ASRS_Master_Replenishment (ReplenishmentType, Description, MinLevelMultiplier, MaxLevelMultiplier, IsAutoExec, IsActive)
    VALUES ('DMS', 'DMS replenishment (TEST)', 1, 3, 0, 1);
ELSE
    UPDATE ASRS_Master_Replenishment SET MinLevelMultiplier = 1, MaxLevelMultiplier = 3, IsActive = 1 WHERE ReplenishmentType = 'DMS';
IF NOT EXISTS (SELECT 1 FROM ASRS_Master_Slotting WHERE SlotType = 'DMS' AND Ref_SKUId = 605)
    INSERT INTO ASRS_Master_Slotting (SlotType, Ref_SKUId, IsActive) VALUES ('DMS', 605, 1);
UPDATE ASRS_Master_SKU SET DailyConsumptionQty = 100 WHERE SKUId = 605;
EXEC #MakePallet 605, 'B-DMS', '2026-01-01', 4, 50, 'TST-G16-P1', 2;
EXEC #MakePallet 605, 'B-DMS', '2026-01-01', 4, 50, 'TST-G16-P2', 3;
EXEC #MakePallet 605, 'B-DMS', '2026-02-01', 4, 50, 'TST-G16-P3', 4;
EXEC #MakePallet 605, 'B-DMS', '2026-02-01', 4, 50, 'TST-G16-P4', 5;
-- suite 14-12-2026: the DMSR order sequence is no longer at 0 on V3 (data drift) -> first order DMSR-<sequence + 1>, kept in #Ctx;
-- new reject alerts counted from here (V3 may have older rows)
CREATE TABLE #Ctx (SeqBefore INT, R1Host VARCHAR(60), Outbox0 BIGINT);
INSERT #Ctx (SeqBefore, Outbox0) SELECT (SELECT CAST(current_value AS INT) FROM sys.sequences WHERE name = 'ASRS_Seq_DMSR_OrderNo'), ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);
GO
-- suite: last DMS run (SKU 605) and new reject alerts, for the checks
CREATE OR ALTER PROCEDURE #Last @St VARCHAR(40) OUTPUT, @Host VARCHAR(60) OUTPUT, @Open INT OUTPUT, @OrdQ INT OUTPUT, @Msg NVARCHAR(400) OUTPUT, @Alerts INT OUTPUT
AS
    SELECT TOP 1 @St = R.RunStatus, @Host = R.HostOrderId, @Open = D.OpenQty, @OrdQ = D.OrderQty, @Msg = LEFT(R.Message, 400),
           @Alerts = (SELECT COUNT(*) FROM ASRS_Notification_Outbox WHERE KeyName = 'DMS_Repl_ToteReject' AND OutboxId > (SELECT Outbox0 FROM #Ctx))
    FROM ASRS_Replenishment_RunLog R LEFT JOIN ASRS_Replenishment_RunLogDetail D ON D.Ref_RunId = R.RunId AND D.Ref_SKUId = 605
    WHERE R.ReplenishmentType = 'DMS' ORDER BY R.RunId DESC;
GO
PRINT '=== R1 first run -> DMSR-1 300';
DECLARE @Max BIGINT = ISNULL((SELECT MAX(RunId) FROM ASRS_Replenishment_RunLog), 0);
EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1;
SELECT 'R1' T, RunStatus, HostOrderId, LEFT(Message, 120) AS Message FROM ASRS_Replenishment_RunLog WHERE RunId > @Max AND ReplenishmentType = 'DMS';
DECLARE @St VARCHAR(40), @Host VARCHAR(60), @Open INT, @OrdQ INT, @Msg NVARCHAR(400), @Alerts INT, @Exp VARCHAR(60);
EXEC #Last @St OUTPUT, @Host OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Msg OUTPUT, @Alerts OUTPUT;
UPDATE #Ctx SET R1Host = @Host;
SELECT @Exp = CONCAT('DMSR-', SeqBefore + 1) FROM #Ctx;
EXEC #TS_Check 'R1 first run completed', 'Completed', @St;
EXEC #TS_Check 'R1 first DMSR order (sequence)', @Exp, @Host, 'DMSR-1 on a fresh sequence; V3 sequence already used';
EXEC #TS_Check 'R1 order qty 300', 300, @OrdQ;
GO
PRINT '=== G1 DMSR-1 line done, totes T1 + T2 of the first marked pallet picked (RG, no location) -> expect Open 100, alerts 0';
DECLARE @Ord BIGINT = (SELECT StoreOutOrderId FROM ASRS_StoreOut_Order WHERE HostOrderId = (SELECT R1Host FROM #Ctx));   -- was 'DMSR-1'
DECLARE @P VARCHAR(40) = (SELECT TOP 1 HE.HUBarcode FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId
                          WHERE HE.HUBarcode LIKE 'TST-G16-P_' AND HM.IsActive = 1 ORDER BY HE.HUBarcode);
UPDATE ASRS_StoreOut_OrderItem SET Ref_StatusId = dbo.ASRS_StatusId_Get('IZ') WHERE Ref_StoreOutOrderId = @Ord;
DECLARE @j1 NVARCHAR(200) = CONCAT('{"HUBarcode":"', @P, '-T1"}'), @j2 NVARCHAR(200) = CONCAT('{"HUBarcode":"', @P, '-T2"}');
CREATE TABLE #pk (Msg NVARCHAR(400), [Status] INT, C BIGINT, P BIGINT, R INT, Z INT, S VARCHAR(10));
INSERT INTO #pk EXEC dbo.ASRS_ChildHUPicking_Confirmation @j1;
INSERT INTO #pk EXEC dbo.ASRS_ChildHUPicking_Confirmation @j2;
SELECT 'G1 picks' T, LEFT(Msg, 40) Msg, [Status], S AS ToteStatus FROM #pk;
SELECT 'G1 pallet' T, @P AS Pallet;
EXEC #Run 'G1';
DECLARE @St VARCHAR(40), @Host VARCHAR(60), @Open INT, @OrdQ INT, @Msg NVARCHAR(400), @Alerts INT;
EXEC #Last @St OUTPUT, @Host OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Msg OUTPUT, @Alerts OUTPUT;
EXEC #TS_Check 'G1 open qty = 2 totes in transit', 100, @Open;
EXEC #TS_Check 'G1 no reject alert', 0, @Alerts;
GO
PRINT '=== G2 T2 rejected at the DMS profile check (status PR, as ADCI_Edge_ConfirmRejection) -> new: Open 50, 1 alert; old: Open 100, 0 alerts';
DECLARE @T2 VARCHAR(50) = (SELECT TOP 1 HE.HUBarcode FROM ASRS_ChildHUPicking_Log L JOIN HU_Entry HE ON HE.HUEntryId = L.ChildHUEntryId
                           WHERE HE.HUBarcode LIKE 'TST-G16-P_-T2');
EXEC dbo.ASRS_HU_Entry_Status_Add NULL, 'PR', 'test: rejected at DMS profile check', 1, NULL, @T2, NULL;
SELECT 'G2 tote' T, HE.HUBarcode, S.[Status], HE.IsClose FROM HU_Entry HE JOIN ASRS_Master_Status S ON S.StatusId = HE.Ref_StatusId WHERE HE.HUBarcode = @T2;
EXEC #Run 'G2';
SELECT 'G2 alert' T, [Action], KeyName, TriggerId, LEFT(ParamsJson, 200) AS Params FROM ASRS_Notification_Outbox WHERE KeyName = 'DMS_Repl_ToteReject';
DECLARE @St VARCHAR(40), @Host VARCHAR(60), @Open INT, @OrdQ INT, @Msg NVARCHAR(400), @Alerts INT, @YN VARCHAR(3);
EXEC #Last @St OUTPUT, @Host OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Msg OUTPUT, @Alerts OUTPUT;
SET @YN = CASE WHEN @Msg LIKE '%1 rejected%tote%' THEN 'yes' ELSE 'no' END;
EXEC #TS_Check 'G2 rejected tote no longer in transit: open 50', 50, @Open;
EXEC #TS_Check 'G2 run message "1 rejected ... tote"', 'yes', @YN, @Msg;
EXEC #TS_Check 'G2 one alert DMS_Repl_ToteReject', 1, @Alerts;
GO
PRINT '=== G3 next run, T2 still rejected -> new: Open 50, still 1 alert';
EXEC #Run 'G3';
DECLARE @St VARCHAR(40), @Host VARCHAR(60), @Open INT, @OrdQ INT, @Msg NVARCHAR(400), @Alerts INT;
EXEC #Last @St OUTPUT, @Host OUTPUT, @Open OUTPUT, @OrdQ OUTPUT, @Msg OUTPUT, @Alerts OUTPUT;
EXEC #TS_Check 'G3 next run: open 50', 50, @Open;
EXEC #TS_Check 'G3 still 1 alert (raised once per tote)', 1, @Alerts;
GO
:r _common\_end.sql
