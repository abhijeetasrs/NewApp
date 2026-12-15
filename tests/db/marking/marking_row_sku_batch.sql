-- Test    : HU marking row gets SKU / batch / store-out qty (and IsReservedForBatch for a batch line); the archive keeps them
-- Area    : marking
-- Type    : ROLLBACK
-- Ref     : HM21-F1 (SQL\V3\HM21-F1_HUMarking_FillSKU.sql, team fix)
-- Owner   : Abhijeet            Created: 03-12-2026
-- Was     : tests\v3\test_v3_hm21f1_fillsku.sql
/* =====================================================================================
   Test HM21-F1 (03-12-2026) - SQL\V3\HM21-F1_HUMarking_FillSKU.sql (team fix): marking row gets SKU / batch / qty, archive keeps them.
   V3 test copy only, ALL ROLLED BACK.
     F1 wave for 2 orders of SKU 605 batch ZF1 (50 + 30) on one pallet (4 totes x 50) -> marking row: Ref_SKUId 605, Batch ZF1, StoreOutQty 80
        (old: all NULL)
     F2 marking row closed (IsActive 0) and deleted -> archive row has Ref_SKUId 605, Batch ZF1, StoreOutQty 80 (old: NULL)
     F3 batch-specific line -> IsReservedForBatch 1
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #FPallet @Barcode VARCHAR(40)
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
    WHILE @t <= 4
    BEGIN
        INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
        VALUES (CONCAT(@Barcode, '-T', @t), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
        SET @Tote = SCOPE_IDENTITY();
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                                PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
        VALUES (@Tote, 605, 'ZF1', '2026-01-01', '2027-06-01', '2027-05-01', '2027-06-01', 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #FOrder @Json NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #F_Out (Msg NVARCHAR(4000), [Status] INT);
    BEGIN TRY INSERT INTO #F_Out EXEC ASRS_StoreOUT_Order_Add @Json, 0, NULL, 0, 1, 0; END TRY
    BEGIN CATCH INSERT INTO #F_Out VALUES (CONCAT('CALL ERROR ', ERROR_MESSAGE()), 0); END CATCH
END
GO
CREATE OR ALTER PROCEDURE #FWave @Hosts VARCHAR(200)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @o VARCHAR(MAX) = (SELECT StoreOutOrderId, ROW_NUMBER() OVER (ORDER BY HostOrderId) AS [sequence]
                               FROM ASRS_StoreOut_Order WHERE HostOrderId IN (SELECT value FROM STRING_SPLIT(@Hosts, ',')) FOR JSON PATH);
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    CREATE TABLE #F_S (Msg NVARCHAR(4000), [Status] INT);
    BEGIN TRY
        INSERT INTO #F_S (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @o, @WaveName = NULL, @SoStation = '2', @Priority = 1,
             @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
    END TRY
    BEGIN CATCH INSERT INTO #F_S VALUES (CONCAT('CALL ERROR ', ERROR_MESSAGE()), 0); END CATCH
END
GO
DECLARE @R TABLE (CaseId VARCHAR(4), Info NVARCHAR(300));
DECLARE @J NVARCHAR(MAX), @HM BIGINT;
BEGIN TRAN;
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
EXEC #FPallet 'ZZF1-P1';
SET @J = N'[{"HostOrderId":"ZZF1-A","StoreOutRequestType":"DMSR","LineItems":[{"SKU":"000420360","OrderQty":"50","Batch":"ZF1","IsHUQty":0,"LineItemSequence":1}]}]'; EXEC #FOrder @J;
SET @J = N'[{"HostOrderId":"ZZF1-B","StoreOutRequestType":"DMSR","LineItems":[{"SKU":"000420360","OrderQty":"30","Batch":"ZF1","IsHUQty":0,"LineItemSequence":1}]}]'; EXEC #FOrder @J;
EXEC #FWave 'ZZF1-A,ZZF1-B';
INSERT INTO @R
SELECT 'F1', CONCAT('marking row: SKU ', ISNULL(CAST(M.Ref_SKUId AS VARCHAR(10)), 'NULL'), ', batch ', ISNULL(M.Batch, 'NULL'), ', qty ', ISNULL(CAST(M.StoreOutQty AS VARCHAR(10)), 'NULL'),
              ', VSKU ', ISNULL(M.VSKU, 'NULL'), ', reserved for batch ', ISNULL(CAST(M.IsReservedForBatch AS VARCHAR(1)), 'NULL'), ', active ', M.IsActive,
              ' | allocation rows ', (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking_HUAllocation A WHERE A.Ref_HUMarkingId = M.HUMarkingId AND A.IsActive = 1))
FROM ASRS_StoreOut_HUMarking M JOIN HU_Entry H ON H.HUEntryId = M.Ref_HUEntryId WHERE H.HUBarcode = 'ZZF1-P1' AND M.IsActive = 1;
SELECT @HM = M.HUMarkingId FROM ASRS_StoreOut_HUMarking M JOIN HU_Entry H ON H.HUEntryId = M.Ref_HUEntryId WHERE H.HUBarcode = 'ZZF1-P1' AND M.IsActive = 1;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE HUMarkingId = @HM;
DELETE FROM ASRS_StoreOut_HUMarking WHERE HUMarkingId = @HM;
INSERT INTO @R
SELECT 'F2', CONCAT('archive row: SKU ', ISNULL(CAST(Ref_SKUId AS VARCHAR(10)), 'NULL'), ', batch ', ISNULL(Batch, 'NULL'), ', qty ', ISNULL(CAST(StoreOutQty AS VARCHAR(10)), 'NULL'))
FROM ASRS_StoreOut_HUMarking_Archive WHERE HUMarkingId = @HM;
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '=== Expect new: F1 SKU 605, batch ZF1, qty 80, reserved for batch 1 | F2 archive SKU 605, batch ZF1, qty 80.   Old: all NULL';
SELECT * FROM @R;
SELECT CASE WHEN EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZF1%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
DECLARE @F1 NVARCHAR(300) = (SELECT MAX(Info) FROM @R WHERE CaseId = 'F1'), @F2 NVARCHAR(300) = (SELECT MAX(Info) FROM @R WHERE CaseId = 'F2');
DECLARE @F1a NVARCHAR(300) = LEFT(@F1, CHARINDEX(', VSKU', @F1 + ', VSKU') - 1),
        @F3 VARCHAR(30) = CASE WHEN @F1 LIKE '%reserved for batch 1%' THEN 'reserved for batch 1' ELSE ISNULL(SUBSTRING(@F1, CHARINDEX('reserved', @F1), 22), '(no marking row)') END,
        @Left INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZF1%');
EXEC #TS_Check 'F1 marking row: SKU, batch, qty filled', 'marking row: SKU 605, batch ZF1, qty 80', @F1a, @F1;
EXEC #TS_Check 'F3 batch line -> IsReservedForBatch 1', 'reserved for batch 1', @F3;
EXEC #TS_Check 'F2 archive keeps SKU, batch, qty', 'archive row: SKU 605, batch ZF1, qty 80', @F2;
EXEC #TS_Check 'no test data left after rollback', 0, @Left;
GO
:r _common\_end.sql
