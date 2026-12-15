-- Test    : Handover known issues K1 (barcode order + SKU order in one wave) and K2 (consolidated wave with short stock) re-checked on V3
-- Area    : marking
-- Type    : ROLLBACK
-- Ref     : OB_02 sec. 8 handover known issues K1 (W20) / K2 (W28)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_handover_k1_k2.sql
/* =====================================================================================
   Re-check of handover known issues (OB_02 sec. 8) on V3: K1 and K2. V3 test copy only, ALL ROLLED BACK. No code change.
     K1 (W20) one wave: order A = barcode order for pallet ZZK1-P1, order B = SKU 605 batch ZK1 qty 50; pallets P1 and P2 (ZK1, 200 each)
              known issue: B ends short (marking treats the SKU line as whole pallets). Correct: A -> P1, B -> 50 from P2.
     K2 (W28) consolidated wave (@IsConsolidateQty = 1): 2 orders x 80 of 605 batch ZK2, only 100 in stock (pallet ZZK2-P1)
              known issue: marking throws, wave not created. Correct (policy ExecuteAvailableQty + KeepPending): wave created,
              100 marked, 60 pending.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #KPallet @Batch VARCHAR(30), @Totes INT, @Qty INT, @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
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
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                                PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
        VALUES (@Tote, 605, @Batch, '2026-01-01', '2027-06-01', '2027-05-01', '2027-06-01', @Qty, 1, @Qty, @Qty, 0, 0, @Qty, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #KOrder @Json NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #K_Out (Msg NVARCHAR(4000), [Status] INT);
    BEGIN TRY INSERT INTO #K_Out EXEC ASRS_StoreOUT_Order_Add @Json, 0, NULL, 0, 1, 0; END TRY
    BEGIN CATCH INSERT INTO #K_Out VALUES (CONCAT('CALL ERROR ', ERROR_MESSAGE()), 0); END CATCH
    INSERT INTO #K_Log SELECT 'ORDER', LEFT(Msg, 200) FROM #K_Out;
END
GO
CREATE OR ALTER PROCEDURE #KWave @Hosts VARCHAR(200), @Cons BIT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @o VARCHAR(MAX) = (SELECT StoreOutOrderId, ROW_NUMBER() OVER (ORDER BY HostOrderId) AS [sequence]
                               FROM ASRS_StoreOut_Order WHERE HostOrderId IN (SELECT value FROM STRING_SPLIT(@Hosts, ',')) FOR JSON PATH);
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    CREATE TABLE #K_S (Msg NVARCHAR(4000), [Status] INT);
    BEGIN TRY
        INSERT INTO #K_S (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @o, @WaveName = NULL, @SoStation = '2', @Priority = 1,
             @IsConsolidateQty = @Cons, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
    END TRY
    BEGIN CATCH INSERT INTO #K_S VALUES (CONCAT('CALL ERROR ', ERROR_MESSAGE()), 0); END CATCH
    INSERT INTO #K_Log SELECT 'WAVE', LEFT(CONCAT(Msg, ' | status ', [Status]), 200) FROM #K_S;
    INSERT INTO #K_Log SELECT 'WAVE', LEFT(CONCAT(Msg, ' | status ', [Status], ' | wave ', WaveId), 200) FROM #WC_Response;
END
GO
CREATE TABLE #K_Log (Step VARCHAR(10), Info NVARCHAR(200));
DECLARE @Res TABLE (CaseId VARCHAR(4), Step VARCHAR(10), Info NVARCHAR(300));
DECLARE @J NVARCHAR(MAX);

/* ---------- K1 ---------- */
BEGIN TRAN;
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
EXEC #KPallet 'ZK1', 4, 50, 'ZZK1-P1';
EXEC #KPallet 'ZK1', 4, 50, 'ZZK1-P2';
SET @J = N'[{"HostOrderId":"ZZK1-A","StoreOutRequestType":"DMSR","LineItems":[{"HUBarcodes":"ZZK1-P1"}]}]'; EXEC #KOrder @J;
SET @J = N'[{"HostOrderId":"ZZK1-B","StoreOutRequestType":"DMSR","LineItems":[{"SKU":"000420360","OrderQty":"50","Batch":"ZK1","IsHUQty":0,"LineItemSequence":1}]}]'; EXEC #KOrder @J;
EXEC #KWave 'ZZK1-A,ZZK1-B', 0;
INSERT INTO @Res SELECT 'K1', Step, Info FROM #K_Log;
INSERT INTO @Res
SELECT 'K1', 'LINE', CONCAT(O.HostOrderId, ': qty ', W.ExecutionQty, ', pending ', W.PendigQty, ', short ', ISNULL(O.ShortQty, 0), ', marked pallets ',
       ISNULL((SELECT STRING_AGG(HE.HUBarcode, ',') FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId
               WHERE HM.IsActive = 1 AND EXISTS (SELECT 1 FROM ASRS_StoreOut_HUMarking_HUAllocation HA WHERE HA.Ref_HUEntryId = HM.Ref_HUEntryId AND HA.Ref_StoreOutOrderId = O.StoreOutOrderId)), '-'))
FROM ASRS_StoreOut_Order O LEFT JOIN ASRS_StoreOut_Wave_SKU W ON W.Ref_StoreOutOrdertId = O.StoreOutOrderId
WHERE O.HostOrderId IN ('ZZK1-A', 'ZZK1-B');
IF @@TRANCOUNT > 0 ROLLBACK;
DELETE FROM #K_Log;

/* ---------- K2 ---------- */
BEGIN TRAN;
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
EXEC #KPallet 'ZK2', 2, 50, 'ZZK2-P1';
SET @J = N'[{"HostOrderId":"ZZK2-A","StoreOutRequestType":"DMSR","LineItems":[{"SKU":"000420360","OrderQty":"80","Batch":"ZK2","IsHUQty":0,"LineItemSequence":1}]}]'; EXEC #KOrder @J;
SET @J = N'[{"HostOrderId":"ZZK2-B","StoreOutRequestType":"DMSR","LineItems":[{"SKU":"000420360","OrderQty":"80","Batch":"ZK2","IsHUQty":0,"LineItemSequence":1}]}]'; EXEC #KOrder @J;
EXEC #KWave 'ZZK2-A,ZZK2-B', 1;
INSERT INTO @Res SELECT 'K2', Step, Info FROM #K_Log;
INSERT INTO @Res
SELECT 'K2', 'CONS', CONCAT('wave qty ', C.Wave_Qty, ', marked ', C.Mark_Qty, ', pending ', C.Pending_Qty, ', wave status ', S.[Status], ', short flag ', ISNULL(WV.IsShortStock, 0))
FROM ASRS_StoreOut_Wave_SKU_Consolidation C JOIN ASRS_StoreOut_Wave WV ON WV.WaveId = C.Ref_WaveId JOIN ASRS_Master_Status S ON S.StatusId = WV.Ref_StatusId
WHERE C.Ref_WaveId IN (SELECT WO.Ref_WaveId FROM ASRS_StoreOut_Wave_Orders WO JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = WO.Ref_StoreOutOrderId WHERE O.HostOrderId LIKE 'ZZK2-%');
INSERT INTO @Res
SELECT 'K2', 'ORDER', CONCAT(O.HostOrderId, ' status ', S.[Status], ', short ', ISNULL(O.ShortQty, 0))
FROM ASRS_StoreOut_Order O JOIN ASRS_Master_Status S ON S.StatusId = O.Ref_StatusId WHERE O.HostOrderId LIKE 'ZZK2-%';
INSERT INTO @Res SELECT 'K2', 'MARKED', ISNULL((SELECT STRING_AGG(HE.HUBarcode, ',') FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId WHERE HM.IsActive = 1 AND HE.HUBarcode LIKE 'ZZK2%'), '-');
IF @@TRANCOUNT > 0 ROLLBACK;

PRINT '=== K1 correct: A -> ZZK1-P1, B -> 50 from ZZK1-P2 (issue: B short)   K2 correct: wave created, marked 100, pending 60 (issue: error, no wave)';
SELECT * FROM @Res;
SELECT CASE WHEN EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZK%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
DECLARE @K1A NVARCHAR(300) = (SELECT TOP 1 SUBSTRING(Info, CHARINDEX('marked pallets ', Info) + 15, 100) FROM @Res WHERE CaseId = 'K1' AND Step = 'LINE' AND Info LIKE 'ZZK1-A:%'),
        @K1B NVARCHAR(300) = (SELECT TOP 1 REPLACE(Info, CONCAT(', pending ', SUBSTRING(Info, CHARINDEX('pending ', Info) + 8, CHARINDEX(', short', Info) - CHARINDEX('pending ', Info) - 8)), '') FROM @Res WHERE CaseId = 'K1' AND Step = 'LINE' AND Info LIKE 'ZZK1-B:%'),
        @K2 NVARCHAR(300) = (SELECT TOP 1 Info FROM @Res WHERE CaseId = 'K2' AND Step = 'CONS'),
        @K2w NVARCHAR(300) = (SELECT STRING_AGG(Info, ' ## ') FROM @Res WHERE CaseId = 'K2' AND Step = 'WAVE'),
        @Left INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZK%');
DECLARE @K2m NVARCHAR(100) = CASE WHEN @K2 IS NULL THEN '(no wave)' ELSE SUBSTRING(@K2, CHARINDEX('marked ', @K2), CHARINDEX(', wave status', @K2) - CHARINDEX('marked ', @K2)) END;
EXEC #TS_Check 'K1 barcode order A -> its pallet ZZK1-P1', 'ZZK1-P1', @K1A;
EXEC #TS_Check 'K1 SKU order B -> 50 from ZZK1-P2, not short', 'ZZK1-B: qty 50, short 0, marked pallets ZZK1-P2', @K1B, 'Wave_SKU pending = not yet picked, not checked';
EXEC #TS_Check 'K2 consolidated wave created: 100 marked, 60 pending', 'marked 100, pending 60', @K2m, @K2w;
EXEC #TS_Check 'no test data left after rollback', 0, @Left;
GO
:r _common\_end.sql
