-- Test    : GTP tote pick fills StoreOutOrderId / SKUId in ASRS_ChildHUPicking_Log (one order, two orders sharing a pallet, no marking)
-- Area    : gtp_qc
-- Type    : ROLLBACK
-- Ref     : M06-F06 (SQL\V3\M06-F06_ASRS_ChildHUPicking_Confirmation.sql)
-- Owner   : Abhijeet            Created: 23-11-2026
-- Was     : tests\v3\test_v3_m06f06_picklog.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test for review M06-F06 (SQL\V3\M06-F06_ASRS_ChildHUPicking_Confirmation.sql): GTP tote pick fills StoreOutOrderId / SKUId
   in ASRS_ChildHUPicking_Log. V3 test copy only, after tests\v3\00_V3_TestData.sql. Every case is ALWAYS rolled back.
   Without the fix file the same script shows the "before" values (both NULL).
     P1 one DEF order (100) takes a pallet of 2 totes x 50 -> picked tote logged with that order and SKU 605
     P2 two DEF orders A 50 + B 50 in one wave share one pallet -> tote 1 logged for A, tote 2 for B
     P3 pallet with no marking, tote picked -> order NULL, SKU 605, pick still confirmed (Status 1)
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #K_Pallet @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @HU BIGINT, @Tote BIGINT, @t INT = 1;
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
        VALUES (@Tote, 605, 'K1', '2026-06-01', '2027-09-01', '2027-08-01', '2027-09-01', 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #K_Wave @Hosts VARCHAR(200), @Qty INT
AS
BEGIN   -- one DEF order per host id (comma list), all in one wave at dock 2
    SET NOCOUNT ON;
    CREATE TABLE #K_Sink (Msg NVARCHAR(4000), [Status] INT);
    DECLARE @h VARCHAR(40), @j VARCHAR(MAX);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT LTRIM(value) FROM STRING_SPLIT(@Hosts, ',');
    OPEN c; FETCH c INTO @h;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @j = CONCAT('[{"HostOrderId":"', @h, '","Customer":"Internal","Priority":"High","StoreOutRequestType":"DEF","LineItems":[{"SKU":"000420360","OrderQty":"', @Qty, '","Batch":"","IsHUQty":0,"LineItemSequence":1}]}]');
        INSERT INTO #K_Sink EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0;
        FETCH c INTO @h;
    END
    CLOSE c; DEALLOCATE c;
    DECLARE @o VARCHAR(MAX) = (SELECT StoreOutOrderId, ROW_NUMBER() OVER (ORDER BY StoreOutOrderId) AS [sequence] FROM ASRS_StoreOut_Order
                               WHERE HostOrderId IN (SELECT LTRIM(value) FROM STRING_SPLIT(@Hosts, ',')) FOR JSON PATH);
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    INSERT INTO #K_Sink (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @o, @WaveName = NULL, @SoStation = '2', @Priority = 1,
         @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
END
GO
CREATE OR ALTER PROCEDURE #K_Pick @Tote VARCHAR(40), @Case VARCHAR(5)
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #K_Ret (Msg NVARCHAR(4000), [Status] INT, ChildHUEntryId BIGINT NULL, ParentHUEntryId BIGINT NULL, RemainingChildCount INT NULL, ZoneId INT NULL, HUStatus VARCHAR(10) NULL);   -- 01-12-2026: 7 result columns since M10-F02
    DECLARE @j NVARCHAR(200) = CONCAT('{"HUBarcode":"', @Tote, '"}');
    BEGIN TRY INSERT INTO #K_Ret EXEC dbo.ASRS_ChildHUPicking_Confirmation @j; END TRY
    BEGIN CATCH INSERT INTO #K_Ret (Msg, [Status]) VALUES (ERROR_MESSAGE(), 0); END CATCH
    INSERT INTO #K_Res
    SELECT @Case, @Tote, (SELECT TOP 1 LEFT(Msg, 40) FROM #K_Ret), (SELECT TOP 1 [Status] FROM #K_Ret),
           O.HostOrderId, L.SKUId, L.HUEachesQty
    FROM ASRS_ChildHUPicking_Log L
    JOIN HU_Entry H ON H.HUEntryId = L.ChildHUEntryId
    LEFT JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = L.StoreOutOrderId
    WHERE H.HUBarcode = @Tote;
END
GO
CREATE TABLE #K_Res (CaseId VARCHAR(5), Tote VARCHAR(40), Msg VARCHAR(40), [Status] INT, LoggedOrder VARCHAR(40), LoggedSKUId INT, Eaches DECIMAL(18,3));
DECLARE @R TABLE (CaseId VARCHAR(5), Tote VARCHAR(40), Msg VARCHAR(40), [Status] INT, LoggedOrder VARCHAR(40), LoggedSKUId INT, Eaches DECIMAL(18,3));
DECLARE @c INT = 1;
WHILE @c <= 3
BEGIN
    BEGIN TRAN;
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
    UPDATE ASRS_StoreOut_HUMarking_HUAllocation SET IsActive = 0 WHERE IsActive = 1;
    EXEC #K_Pallet 'ZZK-P';
    IF @c = 1 BEGIN EXEC #K_Wave 'ZZK-O1', 100; EXEC #K_Pick 'ZZK-P-T1', 'P1'; END
    IF @c = 2 BEGIN EXEC #K_Wave 'ZZK-A,ZZK-B', 50; EXEC #K_Pick 'ZZK-P-T1', 'P2'; EXEC #K_Pick 'ZZK-P-T2', 'P2'; END
    IF @c = 3 EXEC #K_Pick 'ZZK-P-T1', 'P3';
    INSERT INTO @R SELECT * FROM #K_Res; DELETE FROM #K_Res;
    IF @@TRANCOUNT > 0 ROLLBACK;
    SET @c += 1;
END
PRINT '=== Expect: P1 ZZK-P-T1 -> ZZK-O1 / 605 | P2 T1 -> ZZK-A, T2 -> ZZK-B / 605 | P3 -> NULL / 605, Status 1. Before the fix: order and SKU NULL.';
SELECT * FROM @R ORDER BY CaseId, Tote;
SELECT CASE WHEN EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZK-%') OR EXISTS (SELECT 1 FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZK-%')
            THEN 'LEFTOVER TEST DATA' ELSE 'clean: no test data left' END AS AfterRollback;
DECLARE @V NVARCHAR(400), @N INT;
SET @V = (SELECT CONCAT([Status], ' ', ISNULL(LoggedOrder, 'NULL'), '/', LoggedSKUId) FROM @R WHERE CaseId = 'P1' AND Tote = 'ZZK-P-T1');
EXEC #TS_Check 'P1 one order: tote logged with order + SKU', '1 ZZK-O1/605', @V;
SET @V = (SELECT STRING_AGG(CONCAT(Tote, ' ', ISNULL(LoggedOrder, 'NULL'), '/', LoggedSKUId), ',') WITHIN GROUP (ORDER BY Tote) FROM @R WHERE CaseId = 'P2');
EXEC #TS_Check 'P2 two orders share a pallet: T1 -> A, T2 -> B', 'ZZK-P-T1 ZZK-A/605,ZZK-P-T2 ZZK-B/605', @V;
SET @V = (SELECT CONCAT([Status], ' ', ISNULL(LoggedOrder, 'NULL'), '/', LoggedSKUId) FROM @R WHERE CaseId = 'P3');
EXEC #TS_Check 'P3 no marking: order NULL, SKU 605, Status 1', '1 NULL/605', @V;
SET @N = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZK-%') + (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZK-%');
EXEC #TS_Check 'no test data left after rollback', 0, @N;
GO
:r _common\_end.sql
