/* =====================================================================================
   Test helper procedures (team HM v2.1 test objects, ZZTEST_*) - created in the TEST database only.
   The runner loads this file after 00_TestData.sql, before the snapshot. Never run it on V3 or production.
   Source: the team's test objects as found in their DB copy (Blinkit_Mgr_18Nov, 12-16 Nov 2026); unchanged.
     ZZTEST_SC_Loc       free location in an empty bay (class B = bulk, H = HA, D = DMS)
     ZZTEST_SC_MkHU      one HU (root or child) with an article
     ZZTEST_HM21_Pallet  root HU in a free bay with child totes from JSON
     ZZTEST_11_Place     move a stored HU to another free location
     ZZTEST_WC_Copy      runs the REAL ASRS_StoreOUT_Wave_Create_Execute, response into #ZZMsg / #ZZLines
     ZZTEST_HM21_Cycle   order -> wave -> marking cycle used by several tests
   ===================================================================================== */
IF DB_NAME() NOT LIKE '%[_]Tests' OR DB_NAME() = 'AD_A1636_ASRS_Dev_V3'
BEGIN RAISERROR('Test helpers: test database only (name ending in _Tests).', 16, 1); SET NOEXEC ON; END
GO
CREATE OR ALTER PROCEDURE dbo.ZZTEST_SC_Loc @Cls char(1), @Loc varchar(30) OUTPUT, @n int = 1
AS
BEGIN
    SET NOCOUNT ON;
    SET @Loc = (SELECT LocationId FROM
           (SELECT SL.LocationId,
                   DENSE_RANK() OVER (ORDER BY SL.Ref_AisleId DESC, SL.Side, SL.Bay, SL.[Level]) rn,
                   ROW_NUMBER() OVER (PARTITION BY SL.Ref_AisleId, SL.Side, SL.Bay, SL.[Level] ORDER BY SL.LocationId) bn
            FROM dbo.ASRS_StorageLocation SL
            WHERE SL.Ref_LocationConfigStatusId = 26
              AND ((@Cls = 'B' AND SL.Zone = 1 AND SL.Ref_LogicalZoneId IS NULL)
                OR (@Cls = 'H' AND SL.Zone = 1 AND SL.Ref_LogicalZoneId = 4)
                OR (@Cls = 'D' AND SL.Zone = 2))
              AND NOT EXISTS (SELECT 1 FROM dbo.ASRS_StorageLocation S2      -- bay still empty
                              WHERE S2.Ref_AisleId = SL.Ref_AisleId AND S2.Side = SL.Side AND S2.Bay = SL.Bay AND S2.[Level] = SL.[Level]
                                AND (S2.Ref_HUEntryId IS NOT NULL OR S2.Ref_InventoryStatusId <> 21))) X
            WHERE bn = 1 AND rn = @n);
    IF @Loc IS NULL BEGIN; THROW 50001, 'ZZTEST: no free location', 1; END
END

GO
CREATE OR ALTER PROCEDURE dbo.ZZTEST_SC_MkHU
    @Barcode varchar(30), @SKUId int, @Qty int, @Batch varchar(30) = 'B1', @Loc varchar(30) = NULL, @St varchar(2) = 'SI',
    @BatchDate datetime = '20261001', @Exp date = NULL, @Exp1 date = NULL, @Exp2 date = NULL,
    @IsHold tinyint = 0, @HoldType int = NULL, @HoldId bigint = NULL, @HUHold tinyint = 0, @ParentId bigint = NULL,
    @Id bigint = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Id IS NULL
    BEGIN
        INSERT INTO dbo.HU_Entry (HUBarcode, Ref_StatusId, StorageLocation, IsHold, IsClose, CreatedBy, ParentHUEntryId, RootHUEntryId)
        VALUES (@Barcode, dbo.ASRS_StatusId_Get(@St), CASE WHEN @ParentId IS NULL THEN @Loc END, @HUHold, 0, 1, @ParentId, @ParentId);
        SET @Id = SCOPE_IDENTITY();
        IF @Loc IS NOT NULL AND @ParentId IS NULL
            UPDATE dbo.ASRS_StorageLocation SET Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC'), Ref_HUEntryId = @Id WHERE LocationId = @Loc;
    END
    INSERT INTO dbo.HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, Qty, IsHold, Ref_Inventory_Material_HoldTypeId, Ref_MaterialHoldId,
                                BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, CreatedBy)
    VALUES (@Id, @SKUId, @Batch, @Qty, @IsHold, @HoldType, @HoldId, @BatchDate, @Exp, @Exp1, @Exp2, 1);
END

GO
CREATE OR ALTER PROCEDURE dbo.ZZTEST_HM21_Pallet
    @Barcode VARCHAR(30), @Totes NVARCHAR(MAX), @Cls CHAR(1) = 'B', @NoChild BIT = 0, @St VARCHAR(2) = 'SI', @Id BIGINT = NULL OUTPUT, @Loc VARCHAR(30) = NULL OUTPUT
AS
/* HU Marking v2.1 - G4 test helper (test object): root HU in a free bay (class B / H / D) with child totes from JSON
   [{"S":sku,"B":batch,"Q":qty,"I":initialQty,"D":batchDate,"E":expiry,"E1":nearExpiry,"E2":expiring,"H":isHold,"HT":holdType,"HI":holdId}].
   @NoChild = 1: articles directly on the root (DMS tote / plain pallet). */
BEGIN
    SET NOCOUNT ON;
    DECLARE @SI INT = dbo.ASRS_StatusId_Get(@St), @n INT = 0, @T BIGINT, @S INT, @B VARCHAR(30), @Q INT, @I INT, @D DATETIME, @E DATE, @E1 DATE, @E2 DATE,
            @H TINYINT, @HT INT, @HI BIGINT, @TB VARCHAR(40), @Par BIGINT;
    EXEC dbo.ZZTEST_SC_Loc @Cls, @Loc OUTPUT, 1;
    INSERT dbo.HU_Entry (HUBarcode, Ref_StatusId, StorageLocation, IsHold, IsClose, CreatedBy, StoreInTime) VALUES (@Barcode, @SI, @Loc, 0, 0, 1, GETDATE());
    SET @Id = SCOPE_IDENTITY();
    UPDATE dbo.ASRS_StorageLocation SET Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC'), Ref_HUEntryId = @Id WHERE LocationId = @Loc;
    SET @Par = CASE WHEN @NoChild = 1 THEN NULL ELSE @Id END;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT S, ISNULL(B, 'B1'), Q, I, ISNULL(D, '20260101'), E, E1, E2, ISNULL(H, 0), HT, HI
        FROM OPENJSON(@Totes) WITH (S INT, B VARCHAR(30), Q INT, I INT, D DATETIME, E DATE, E1 DATE, E2 DATE, H TINYINT, HT INT, HI BIGINT);
    OPEN c; FETCH c INTO @S, @B, @Q, @I, @D, @E, @E1, @E2, @H, @HT, @HI;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @n += 1; SET @T = CASE WHEN @NoChild = 1 THEN @Id ELSE NULL END; SET @TB = CONCAT(@Barcode, 'T', @n);
        EXEC dbo.ZZTEST_SC_MkHU @Barcode = @TB, @SKUId = @S, @Qty = @Q, @Batch = @B, @BatchDate = @D, @Exp = @E, @Exp1 = @E1, @Exp2 = @E2,
                                @IsHold = @H, @HoldType = @HT, @HoldId = @HI, @ParentId = @Par, @Id = @T OUTPUT;
        IF @I IS NOT NULL UPDATE dbo.HU_Article SET InitialQTY = @I WHERE HUArticleId = (SELECT MAX(HUArticleId) FROM dbo.HU_Article WHERE Ref_HUEntryId = @T);
        FETCH c INTO @S, @B, @Q, @I, @D, @E, @E1, @E2, @H, @HT, @HI;
    END
    CLOSE c; DEALLOCATE c;
END

GO
CREATE OR ALTER PROCEDURE dbo.ZZTEST_11_Place @HU BIGINT, @Loc VARCHAR(50) AS
BEGIN
    -- test helper: move a stored HU to another (free) location
    UPDATE dbo.ASRS_StorageLocation SET Ref_HUEntryId = NULL, Ref_InventoryStatusId = 21 WHERE Ref_HUEntryId = @HU;
    UPDATE dbo.ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC') WHERE LocationId = @Loc;
    UPDATE dbo.HU_Entry SET StorageLocation = @Loc WHERE HUEntryId = @HU;
END

GO
CREATE OR ALTER PROCEDURE dbo.ZZTEST_WC_Copy
    @StoreOutOrders VARCHAR(MAX), @WaveName VARCHAR(100) = NULL, @SoStation VARCHAR(150) = NULL, @Priority INT = 1, @IsConsolidateQty INT = 0,
    @IsAllowExceShortQty INT = 0, @UserId INT = 1, @ISExecOnRS BIT = 0, @IsValidateStock BIT = 1
AS
BEGIN
    /* test wrapper (HM v2.0 F1): runs the REAL ASRS_StoreOUT_Wave_Create_Execute with its response written to #WC_Response tables,
       then copies it to the callers' #ZZMsg / #ZZLines (no result sets) */
    SET NOCOUNT ON;
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    CREATE TABLE #WC_ResponseLines (Id INT IDENTITY, SKU VARCHAR(50), OrderQty INT, Batch VARCHAR(30), IsHUQty INT, LineItemSequence INT, ReceivedQty INT, Remark VARCHAR(500),
        WaveId BIGINT, HostOrderId VARCHAR(50), WaveName VARCHAR(100), StoreOutOrderId BIGINT, StoreOutOrderItemId BIGINT, MarkedQty INT, ShortQty INT, Reason NVARCHAR(1000));
    EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders, @WaveName, @SoStation, @Priority, @IsConsolidateQty, @IsAllowExceShortQty, @UserId, @ISExecOnRS, @IsValidateStock;
    IF OBJECT_ID('tempdb..#ZZMsg') IS NOT NULL INSERT INTO #ZZMsg (Msg, [Status]) SELECT Msg, [Status] FROM #WC_Response ORDER BY Id;
    IF OBJECT_ID('tempdb..#ZZLines') IS NOT NULL
        INSERT INTO #ZZLines (SKU, OrderQty, Batch, IsHUQty, LineItemSequence, ReceivedQty, Remark, WaveId, HostOrderId, WaveName, StoreOutOrderId, StoreOutOrderItemId, MarkedQty, ShortQty, Reason)
        SELECT SKU, OrderQty, Batch, IsHUQty, LineItemSequence, ReceivedQty, Remark, WaveId, HostOrderId, WaveName, StoreOutOrderId, StoreOutOrderItemId, MarkedQty, ShortQty, Reason
        FROM #WC_ResponseLines ORDER BY StoreOutOrderId, LineItemSequence;
END

GO
CREATE OR ALTER PROCEDURE dbo.ZZTEST_HM21_Cycle
    @Json VARCHAR(MAX), @Consolidate INT = 0, @Validate BIT = 1, @Station VARCHAR(20) = '2', @Out NVARCHAR(MAX) OUTPUT, @WaveId BIGINT = NULL OUTPUT
AS
/* HU Marking v2.1 - G4 test harness (test object). Real cycle Order_Add  Wave_Create_Execute  Wave_Execute  HU marking; one summary line incl. open-loop checks. */
BEGIN
    SET NOCOUNT ON;
    DECLARE @MaxO BIGINT = ISNULL((SELECT MAX(StoreOutOrderId) FROM dbo.ASRS_StoreOut_Order), 0),
            @MaxW BIGINT = ISNULL((SELECT MAX(WaveId) FROM dbo.ASRS_StoreOut_Wave), 0),
            @MaxR BIGINT = 0, @Tc0 INT = @@TRANCOUNT, @J VARCHAR(MAX), @OA NVARCHAR(4000), @WC NVARCHAR(4000), @Ln NVARCHAR(MAX),
            @St NVARCHAR(MAX), @Mk NVARCHAR(MAX), @Al NVARCHAR(MAX), @Er NVARCHAR(MAX), @Lp NVARCHAR(400), @E NVARCHAR(4000) = NULL;
    IF OBJECT_ID('dbo.ASRS_StoreOut_Wave_ExecutionResult') IS NOT NULL
        EXEC sp_executesql N'SELECT @m = ISNULL(MAX(ResultId), 0) FROM dbo.ASRS_StoreOut_Wave_ExecutionResult', N'@m BIGINT OUTPUT', @MaxR OUTPUT;

    CREATE TABLE #OA (Msg NVARCHAR(4000), [Status] INT);
    BEGIN TRY
        INSERT #OA EXEC dbo.ASRS_StoreOUT_Order_Add @Json, 0, NULL, 0, 1, 0;
    END TRY BEGIN CATCH SET @E = CONCAT('OA-ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ' L', ERROR_LINE(), ' ', ERROR_MESSAGE()); END CATCH
    IF XACT_STATE() = -1 BEGIN SET @Out = CONCAT('DOOMED after OA: ', @E); RETURN; END
    SELECT @OA = ISNULL(@E, (SELECT STRING_AGG(CONCAT(CAST(N'' AS NVARCHAR(MAX)), [Status], '|', Msg), ' ## ') FROM #OA));

    SELECT @J = '[' + STRING_AGG(CONCAT(CAST(N'' AS NVARCHAR(MAX)), '{"StoreOutOrderId":', StoreOutOrderId, '}'), ',') WITHIN GROUP (ORDER BY StoreOutOrderId) + ']'
    FROM dbo.ASRS_StoreOut_Order WHERE StoreOutOrderId > @MaxO;

    IF @J IS NOT NULL
    BEGIN
        CREATE TABLE #ZZMsg (Msg NVARCHAR(4000), [Status] INT);
        CREATE TABLE #ZZLines (SKU VARCHAR(50), OrderQty INT, Batch VARCHAR(30), IsHUQty INT, LineItemSequence INT, ReceivedQty INT, Remark VARCHAR(500),
                               WaveId BIGINT, HostOrderId VARCHAR(50), WaveName VARCHAR(100), StoreOutOrderId BIGINT, StoreOutOrderItemId BIGINT,
                               MarkedQty INT, ShortQty INT, Reason NVARCHAR(1000));
        SET @E = NULL;
        BEGIN TRY
            EXEC dbo.ZZTEST_WC_Copy @J, NULL, @Station, 1, @Consolidate, 0, 1, 0, @Validate;
        END TRY BEGIN CATCH SET @E = CONCAT('WC-ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ' L', ERROR_LINE(), ' ', ERROR_MESSAGE()); END CATCH
        IF XACT_STATE() = -1 BEGIN SET @Out = CONCAT('DOOMED after WC: ', @E); RETURN; END
        SELECT @WC = ISNULL(@E, (SELECT STRING_AGG(CONCAT(CAST(N'' AS NVARCHAR(MAX)), [Status], '|', Msg), ' ## ') FROM #ZZMsg));
        SELECT @Ln = STRING_AGG(CONCAT(CAST(N'' AS NVARCHAR(MAX)), HostOrderId, ':', ISNULL(SKU, '-'), ' m', MarkedQty, ' s', ShortQty,
                                       CASE WHEN NULLIF(Reason, '') IS NOT NULL THEN CONCAT(' (', Reason, ')') ELSE '' END), '; ')
                     WITHIN GROUP (ORDER BY HostOrderId, LineItemSequence)
        FROM #ZZLines;
    END

    SELECT @WaveId = MAX(WaveId) FROM dbo.ASRS_StoreOut_Wave WHERE WaveId > @MaxW;

    SELECT @St = STRING_AGG(CONCAT(CAST(N'' AS NVARCHAR(MAX)), O.HostOrderId, ' ', S.[Status], ' f', ISNULL(CAST(O.IsShortStock AS INT), 0), ' i:', IT.Items), '; ')
                 WITHIN GROUP (ORDER BY O.StoreOutOrderId)
    FROM dbo.ASRS_StoreOut_Order O JOIN dbo.ASRS_Master_Status S ON S.StatusId = O.Ref_StatusId
    OUTER APPLY (SELECT STRING_AGG(S2.[Status], ',') WITHIN GROUP (ORDER BY I.ItemSequenceNo) AS Items
                 FROM dbo.ASRS_StoreOut_OrderItem I JOIN dbo.ASRS_Master_Status S2 ON S2.StatusId = I.Ref_StatusId
                 WHERE I.Ref_StoreOutOrderId = O.StoreOutOrderId) IT
    WHERE O.StoreOutOrderId > @MaxO;
    SELECT @St = CONCAT(@St, ' | W:', (SELECT CONCAT(S.[Status], ' f', ISNULL(CAST(W.IsShortStock AS INT), 0), CASE WHEN W.ShortStockReason IS NOT NULL THEN ' ' + W.ShortStockReason ELSE '' END)
                                       FROM dbo.ASRS_StoreOut_Wave W JOIN dbo.ASRS_Master_Status S ON S.StatusId = W.Ref_StatusId WHERE W.WaveId = @WaveId));

    SELECT @Mk = CONCAT(COUNT(*), ' HU, tot ', SUM(ISNULL(ChildHUCountTotal, 0)))
    FROM dbo.ASRS_StoreOut_HUMarking WHERE Ref_WaveId = @WaveId AND IsActive = 1;
    SELECT @Al = STRING_AGG(CONCAT(CAST(N'' AS NVARCHAR(MAX)), H.HUBarcode, '>', K.SKU, CASE WHEN K.SKUId <> I.Ref_SKUId THEN '(line ' + I.SKU + ')' ELSE '' END, CASE WHEN A.ActualBatchId IS NOT NULL THEN '/' + A.ActualBatchId ELSE '' END,
                                   ' q', A.QtyToPick, ' c', A.ChildHUCount, ' f', A.FullChildHUCount, CASE WHEN A.IsCountRow = 1 THEN ' #' ELSE '' END,
                                   CASE WHEN A.CreatedFrom <> 'WAVE' THEN ' ' + A.CreatedFrom ELSE '' END), ', ')
                WITHIN GROUP (ORDER BY H.HUBarcode, A.HUAllocationId)
    FROM dbo.ASRS_StoreOut_HUMarking_HUAllocation A
    JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId
    JOIN dbo.ASRS_StoreOut_OrderItem I ON I.StoreOutOrderItemId = A.Ref_StoreOutOrderItemId
    JOIN dbo.ASRS_Master_SKU K ON K.SKUId = A.Ref_SKUId
    WHERE A.Ref_WaveId = @WaveId AND A.IsActive = 1;

    IF OBJECT_ID('dbo.ASRS_StoreOut_Wave_ExecutionResult') IS NOT NULL
        EXEC sp_executesql N'SELECT @e = STRING_AGG(CONCAT(CAST(N'''' AS NVARCHAR(MAX)), ISNULL(CAST(StoreOutOrderItemId AS VARCHAR(20)), ''order''), '':'', [Status], ''/'', ISNULL(Outcome, ''-'')), '', '')
                             FROM dbo.ASRS_StoreOut_Wave_ExecutionResult WHERE ResultId > @m', N'@m BIGINT, @e NVARCHAR(MAX) OUTPUT', @MaxR, @Er OUTPUT;

    DECLARE @stRO INT = dbo.ASRS_StatusId_Get('RO'), @stON INT = dbo.ASRS_StatusId_Get('ON');
    SELECT @Lp = CONCAT(
        'ro', (SELECT COUNT(*) FROM dbo.HU_Entry H WHERE H.HUBarcode LIKE 'ZZT%' AND H.Ref_StatusId = @stRO
                 AND NOT EXISTS (SELECT 1 FROM dbo.ASRS_StoreOut_HUMarking M WHERE M.Ref_HUEntryId = H.HUEntryId AND M.IsActive = 1)),
        ' chk', (SELECT COUNT(*) FROM dbo.ASRS_View_HUMarking_Check),
        ' mw', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_HUMarking M JOIN dbo.ASRS_StoreOut_Wave W ON W.WaveId = M.Ref_WaveId
                WHERE M.IsActive = 1 AND W.Ref_StatusId NOT IN (dbo.ASRS_StatusId_Get('WS'), dbo.ASRS_StatusId_Get('WP'), dbo.ASRS_StatusId_Get('WR'))),
        ' stuck', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_Wave W
                   WHERE W.WaveId > @MaxW AND W.Ref_StatusId IN (dbo.ASRS_StatusId_Get('WS'), dbo.ASRS_StatusId_Get('WR'))
                     AND ISNULL(W.IsShortStock, 0) = 0
                     AND EXISTS (SELECT 1 FROM dbo.ASRS_StoreOut_Wave_SKU WS WHERE WS.WaveId = W.WaveId AND WS.PendigQty > 0)
                     AND NOT EXISTS (SELECT 1 FROM dbo.ASRS_StoreOut_HUMarking M WHERE M.Ref_WaveId = W.WaveId AND M.IsActive = 1)),
        ' on', CASE WHEN @WaveId IS NULL THEN 0 ELSE (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_Wave_Orders WO JOIN dbo.ASRS_StoreOut_Order O ON O.StoreOutOrderId = WO.Ref_StoreOutOrderId
                                                      WHERE WO.Ref_WaveId = @WaveId AND O.Ref_StatusId = @stON) END,
        ' lock', CASE WHEN APPLOCK_MODE('public', 'ASRS_StoreOut_HUMarking', 'Session') <> 'NoLock' THEN 1 ELSE 0 END,
        ' tc', @@TRANCOUNT - @Tc0);

    SET @Out = CONCAT('OA ', @OA, ' || WC ', @WC, ' || L ', @Ln, ' || S ', @St, ' || M ', @Mk, ' || A ', @Al, ' || ER ', @Er, ' || LOOP ', @Lp);
END

GO
SET NOEXEC OFF;
GO
PRINT 'Test helpers loaded';
GO
