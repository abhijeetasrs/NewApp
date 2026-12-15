-- Test    : Store-out VSKU without BatchId: marking matches by VSKU (any batch allowed), batch line only its batch, held stock never
-- Area    : marking
-- Type    : ROLLBACK
-- Ref     : package 11q / ID11-P14 (rule SKUVirtualIdForStoreOut)
-- Owner   : Abhijeet            Created: 23-11-2026
-- Was     : tests\v3\test_v3_vsku_nobatch.sql
/* =====================================================================================
   Test for package 11q (ID11-P14): store-out VSKU without BatchId (rule SKUVirtualIdForStoreOut = Ref_SKUId~IsHold~Ref_HoldId~HoldTypeId),
   HU marking matches by VSKU, batch checked separately. V3 test copy only, after tests\v3\00_V3_TestData.sql and
   SQL\V3\HM21_11o-11r_Merged. Every case runs in its own transaction and is ALWAYS rolled back.
   SKU 605 (000420360), request type DEF, FEFO, pallets of 50 created by the test.
     V1 order without batch, qty 100; pallets batch BA + BB     -> both pallets marked (any batch allowed)
     V2 order with batch BB, qty 50; pallets batch BA + BB      -> only the BB pallet (although BA expires first)
     V3 order without batch, qty 50; held pallet (expires first) + normal pallet -> only the normal pallet
     V4 order without batch, qty 50; only a held pallet         -> nothing marked
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #V_Pallet @Barcode VARCHAR(40), @Batch VARCHAR(30), @Exp DATE, @Hold BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @HU BIGINT, @Tote BIGINT;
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
    INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
    VALUES (CONCAT(@Barcode, '-T1'), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
    SET @Tote = SCOPE_IDENTITY();
    INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                            PickedQTY, IsHold, Ref_Inventory_Material_HoldTypeId, Ref_MaterialHoldId, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
    VALUES (@Tote, 605, @Batch, '2026-06-01', @Exp, DATEADD(MONTH, -1, @Exp), @Exp, 50, 1, 50, 50,
            0, @Hold, CASE WHEN @Hold = 1 THEN 1 END, CASE WHEN @Hold = 1 THEN 1 END, 50, GETDATE(), 1);
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #V_Run @Case VARCHAR(5), @Qty INT, @Batch VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Host VARCHAR(40) = CONCAT('ZZV-', @Case);
    DECLARE @j VARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","Customer":"Internal","Priority":"High","StoreOutRequestType":"DEF","LineItems":[{"SKU":"000420360","OrderQty":"', @Qty, '","Batch":"', @Batch, '","IsHUQty":0,"LineItemSequence":1}]}]');
    CREATE TABLE #V_Sink (Msg NVARCHAR(4000), [Status] INT);
    INSERT INTO #V_Sink EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0;     -- order only
    DECLARE @o VARCHAR(MAX) = (SELECT StoreOutOrderId, 1 AS [sequence] FROM ASRS_StoreOut_Order WHERE HostOrderId = @Host FOR JSON PATH);
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    INSERT INTO #V_Sink (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @o, @WaveName = NULL, @SoStation = '2', @Priority = 1,
         @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
    INSERT INTO #V_Res
    SELECT @Case, I.VSKUValue, I.BatchId,
           (SELECT TOP 1 LEFT(Msg, 70) FROM #WC_Response),
           ISNULL((SELECT STRING_AGG(H.HUBarcode, ', ') WITHIN GROUP (ORDER BY H.HUBarcode)
                   FROM (SELECT DISTINCT A.Ref_HUEntryId FROM ASRS_StoreOut_HUMarking_HUAllocation A
                         WHERE A.Ref_StoreOutOrderItemId = I.StoreOutOrderItemId AND A.IsActive = 1) M JOIN HU_Entry H ON H.HUEntryId = M.Ref_HUEntryId), '(none)'),
           ISNULL((SELECT SUM(A.QtyToPick) FROM ASRS_StoreOut_HUMarking_HUAllocation A WHERE A.Ref_StoreOutOrderItemId = I.StoreOutOrderItemId AND A.IsActive = 1), 0)
    FROM ASRS_StoreOut_OrderItem I JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId WHERE O.HostOrderId = @Host;
END
GO
CREATE TABLE #V_Res (CaseId VARCHAR(5), LineVSKU VARCHAR(200), LineBatch VARCHAR(30), WaveMsg VARCHAR(70), MarkedPallets VARCHAR(400), AllocQty INT);
DECLARE @R TABLE (CaseId VARCHAR(5), LineVSKU VARCHAR(200), LineBatch VARCHAR(30), WaveMsg VARCHAR(70), MarkedPallets VARCHAR(400), AllocQty INT);
DECLARE @c INT = 1;
WHILE @c <= 4
BEGIN
    BEGIN TRAN;
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
    IF @c IN (1, 2) BEGIN EXEC #V_Pallet 'ZZV-BA', 'BA', '2027-06-01'; EXEC #V_Pallet 'ZZV-BB', 'BB', '2027-09-01'; END
    IF @c = 3 BEGIN EXEC #V_Pallet 'ZZV-HOLD', 'BA', '2027-03-01', 1; EXEC #V_Pallet 'ZZV-NORM', 'BB', '2027-09-01'; END
    IF @c = 4 EXEC #V_Pallet 'ZZV-HOLD', 'BA', '2027-03-01', 1;
    IF @c = 1 EXEC #V_Run 'V1', 100, '';
    IF @c = 2 EXEC #V_Run 'V2', 50, 'BB';
    IF @c = 3 EXEC #V_Run 'V3', 50, '';
    IF @c = 4 EXEC #V_Run 'V4', 50, '';
    INSERT INTO @R SELECT * FROM #V_Res; DELETE FROM #V_Res;
    IF @@TRANCOUNT > 0 ROLLBACK;
    SET @c += 1;
END
PRINT '=== Expect: V1 ZZV-BA, ZZV-BB / 100 | V2 ZZV-BB / 50 | V3 ZZV-NORM / 50 | V4 (none) / 0. Line VSKU without batch (605~0~NA~NA).';
SELECT * FROM @R ORDER BY CaseId;
SELECT (SELECT DefaultValue FROM Common_Master_Rule WHERE RuleName = 'SKUVirtualIdForStoreOut') AS VSKURule,
       CASE WHEN EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZV-%') OR EXISTS (SELECT 1 FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZV-%')
            THEN 'LEFTOVER TEST DATA' ELSE 'clean: no test data left' END AS AfterRollback;
DECLARE @V1 VARCHAR(400) = (SELECT CONCAT(MarkedPallets, ' / ', AllocQty) FROM @R WHERE CaseId = 'V1'),
        @V2 VARCHAR(400) = (SELECT CONCAT(MarkedPallets, ' / ', AllocQty) FROM @R WHERE CaseId = 'V2'),
        @V3 VARCHAR(400) = (SELECT CONCAT(MarkedPallets, ' / ', AllocQty) FROM @R WHERE CaseId = 'V3'),
        @V4 VARCHAR(400) = (SELECT CONCAT(MarkedPallets, ' / ', AllocQty) FROM @R WHERE CaseId = 'V4'),
        @VS VARCHAR(200) = (SELECT MAX(LineVSKU) FROM @R WHERE CaseId = 'V1'),
        @Left INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZV-%') + (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZV-%');
EXEC #TS_Check 'V1 no batch, 100 -> both pallets (any batch)', 'ZZV-BA, ZZV-BB / 100', @V1;
EXEC #TS_Check 'V2 batch BB, 50 -> only the BB pallet', 'ZZV-BB / 50', @V2;
EXEC #TS_Check 'V3 no batch, held pallet first -> only the normal pallet', 'ZZV-NORM / 50', @V3;
EXEC #TS_Check 'V4 only a held pallet -> nothing marked', '(none) / 0', @V4;
EXEC #TS_Check 'line VSKU without batch', '605~0~NA~NA', @VS;
EXEC #TS_Check 'no test data left after rollback', 0, @Left;
GO
:r _common\_end.sql
