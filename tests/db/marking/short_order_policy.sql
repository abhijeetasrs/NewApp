-- Test    : Short order policy (StoreOutOrderExecutionPolicy): reject vs execute available, short-stock retry, partial remainder max wait
-- Area    : marking
-- Type    : ROLLBACK
-- Ref     : M07-F02 / FSD 6.9 (rules StoreOutOrderExecutionPolicy, StoreOutPartialRemainderMaxWaitMinutes)
-- Owner   : Abhijeet            Created: 20-11-2026
-- Was     : tests\v3\test_v3_m07f02_short.sql
/* Test: M07-F02 short order as FSD 6.9 (rule StoreOutOrderExecutionPolicy) - V3 test copy only, every case ALWAYS rolled back.
   Real order + wave (Order_Add, Wave_Create_Execute with stock check), DEF, SKU 605 (000420360, class A in the test),
   second SKU BLK_SKU_A02 without stock. Pallets of 50 in 4D bulk created by the test.
     S1 RejectOrderIfShort  : order 605 x 50 + A02 x 20 (A02 no stock) -> wave not created, order stays ON, nothing marked
     S2 ExecuteAvailableQty : same order -> wave created, 605 line marked 50, A02 line pending (order IsShortStock 1, ShortQty 20)
     S3 ExecuteAvailableQty : order 605 x 120, 1 pallet -> 50 marked, 70 pending; 2 more pallets arrive, retry job
                              (ASRS_StoreOUT_Wave_ShortStock_Retry) -> 120 marked, nothing pending
     S4 / S5 (M07-F02 #3, rule StoreOutPartialRemainderMaxWaitMinutes): order 605 x 120, 1 pallet (50), pallet picked, no stock coming, retry:
       S4 MaxWait 10 -> remainder 70 short-closed by WCS itself (closed items 1, short 0)
       S5 MaxWait 0  -> remainder 70 stays pending (closed items 0, short 70) until an operator / Wave Manager closes it */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #S_Pallet @Barcode VARCHAR(40), @Exp DATE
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
    INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, InitialQTY, CreatedOn, CreatedBy)
    VALUES (@Barcode, @Loc, 7, 0, 0, GETDATE(), 1, 1, 50, GETDATE(), 1);
    SET @HU = SCOPE_IDENTITY(); UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
    INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
    VALUES (CONCAT(@Barcode, '-T1'), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
    SET @Tote = SCOPE_IDENTITY();
    INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                            PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
    VALUES (@Tote, 605, 'SB', '2026-06-01', @Exp, DATEADD(MONTH, -1, @Exp), @Exp, 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #S_Order @Host VARCHAR(40), @Qty605 INT, @QtyA02 INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @j VARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","Customer":"Internal","Priority":"High","StoreOutRequestType":"DEF","LineItems":[',
        '{"SKU":"000420360","OrderQty":"', @Qty605, '","Batch":"","IsHUQty":0,"LineItemSequence":1}',
        CASE WHEN @QtyA02 > 0 THEN CONCAT(',{"SKU":"BLK_SKU_A02","OrderQty":"', @QtyA02, '","Batch":"","IsHUQty":0,"LineItemSequence":2}') ELSE '' END, ']}]');
    CREATE TABLE #S_Sink (Msg NVARCHAR(4000), [Status] INT);
    INSERT INTO #S_Sink EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0;     -- order only
    DECLARE @o VARCHAR(MAX) = (SELECT StoreOutOrderId, 1 AS [sequence] FROM ASRS_StoreOut_Order WHERE HostOrderId = @Host FOR JSON PATH);
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    DELETE #S_Sink;
    INSERT INTO #S_Sink (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @o, @WaveName = NULL, @SoStation = '2', @Priority = 1,
         @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 1;
    INSERT INTO #S_Msg SELECT @Host, LEFT(COALESCE((SELECT TOP 1 Msg FROM #WC_Response ORDER BY Id), (SELECT TOP 1 Msg FROM #S_Sink)), 150);
END
GO
CREATE TABLE #S_Msg (Host VARCHAR(40), WaveMsg VARCHAR(150));
DECLARE @R TABLE (CaseId VARCHAR(5), Step VARCHAR(12), Policy VARCHAR(30), OrderStatus VARCHAR(5), InWave INT, OrderShort INT, OrderShortQty INT,
                  Line605Marked INT, LineA02Marked INT, WaveMsg VARCHAR(150));
DECLARE @c INT = 1, @Host VARCHAR(40), @Pol VARCHAR(30);
WHILE @c <= 5
BEGIN
    BEGIN TRAN;
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
    UPDATE ASRS_Master_SKU SET Ref_SKUMovingCategoryId = (SELECT SKUMovingCategoryId FROM ASRS_Master_SKUMovingCategory WHERE MovingCategory = 'A') WHERE SKUId = 605;
    -- other 605 stock out of the way: put it on hold inside the transaction
    UPDATE HA SET IsHold = 1 FROM HU_Article HA WHERE HA.Ref_SKUId = 605;
    -- (suite 14-12-2026) data drift: the fixture now has BLK_SKU_A02 stock; the test needs A02 without stock -> on hold too
    UPDATE HA SET IsHold = 1 FROM HU_Article HA WHERE HA.Ref_SKUId = (SELECT SKUId FROM ASRS_Master_SKU WHERE SKU = 'BLK_SKU_A02');
    SET @Pol = CASE WHEN @c = 1 THEN 'RejectOrderIfShort' ELSE 'ExecuteAvailableQty' END;
    UPDATE Common_Master_Rule SET DefaultValue = @Pol WHERE RuleName = 'StoreOutOrderExecutionPolicy';
    UPDATE Common_Master_Rule SET DefaultValue = 'KeepPending' WHERE RuleName = 'StoreOutPartialRemainderAction';
    EXEC #S_Pallet 'ZZS-P1', '2027-03-01';
    SET @Host = CONCAT('ZZS-', @c);
    IF @c IN (1, 2) EXEC #S_Order @Host, 50, 20;
    IF @c IN (4, 5)
    BEGIN
        UPDATE Common_Master_Rule SET DefaultValue = CASE WHEN @c = 4 THEN '10' ELSE '0' END WHERE RuleName = 'StoreOutPartialRemainderMaxWaitMinutes';
        SET @Pol = CASE WHEN @c = 4 THEN 'ExecuteAvailableQty W=10' ELSE 'ExecuteAvailableQty W=0' END;
    END
    IF @c >= 3 EXEC #S_Order @Host, 120, 0;
    INSERT @R SELECT CONCAT('S', @c), 'wave', @Pol, (SELECT MS9.[Status] FROM ASRS_Master_Status MS9 WHERE MS9.StatusId = O.Ref_StatusId),
           (SELECT COUNT(*) FROM ASRS_StoreOut_Wave_Orders WO WHERE WO.Ref_StoreOutOrderId = O.StoreOutOrderId), ISNULL(CAST(O.IsShortStock AS INT), 0), ISNULL(O.ShortQty, 0),
           ISNULL((SELECT SUM(A.QtyToPick) FROM ASRS_StoreOut_HUMarking_HUAllocation A JOIN ASRS_StoreOut_OrderItem I ON I.StoreOutOrderItemId = A.Ref_StoreOutOrderItemId
                   WHERE I.Ref_StoreOutOrderId = O.StoreOutOrderId AND I.Ref_SKUId = 605 AND A.IsActive = 1), 0),
           ISNULL((SELECT SUM(A.QtyToPick) FROM ASRS_StoreOut_HUMarking_HUAllocation A JOIN ASRS_StoreOut_OrderItem I ON I.StoreOutOrderItemId = A.Ref_StoreOutOrderItemId
                   WHERE I.Ref_StoreOutOrderId = O.StoreOutOrderId AND I.Ref_SKUId <> 605 AND A.IsActive = 1), 0),
           (SELECT TOP 1 WaveMsg FROM #S_Msg WHERE Host = @Host)
    FROM ASRS_StoreOut_Order O WHERE O.HostOrderId = @Host;
    IF @c = 3
    BEGIN
        EXEC #S_Pallet 'ZZS-P2', '2027-04-01';
        EXEC #S_Pallet 'ZZS-P3', '2027-05-01';
        CREATE TABLE #S_Retry (WaveId BIGINT, Result VARCHAR(20), PendingItemsBefore INT, PendingItemsAfter INT, ShortClosedItems INT, [Message] NVARCHAR(2000));
        INSERT INTO #S_Retry EXEC dbo.ASRS_StoreOUT_Wave_ShortStock_Retry @SKUId = 605, @UserId = 1;
        INSERT @R SELECT 'S3', 'after retry', @Pol, (SELECT MS9.[Status] FROM ASRS_Master_Status MS9 WHERE MS9.StatusId = O.Ref_StatusId),
               (SELECT COUNT(*) FROM ASRS_StoreOut_Wave_Orders WO WHERE WO.Ref_StoreOutOrderId = O.StoreOutOrderId), ISNULL(CAST(O.IsShortStock AS INT), 0), ISNULL(O.ShortQty, 0),
               ISNULL((SELECT SUM(A.QtyToPick) FROM ASRS_StoreOut_HUMarking_HUAllocation A JOIN ASRS_StoreOut_OrderItem I ON I.StoreOutOrderItemId = A.Ref_StoreOutOrderItemId
                       WHERE I.Ref_StoreOutOrderId = O.StoreOutOrderId AND I.Ref_SKUId = 605 AND A.IsActive = 1), 0), 0,
               (SELECT TOP 1 LEFT(CONCAT(Result, ' ', [Message]), 150) FROM #S_Retry)
        FROM ASRS_StoreOut_Order O WHERE O.HostOrderId = @Host;
        DROP TABLE #S_Retry;
    END
    IF @c IN (4, 5)
    BEGIN
        -- the marked pallet was picked (wave retrieval finished), no other 605 stock exists or is coming
        UPDATE HM SET IsPickedup = 1 FROM ASRS_StoreOut_HUMarking HM
        WHERE HM.IsActive = 1 AND HM.Ref_WaveId IN (SELECT WO.Ref_WaveId FROM ASRS_StoreOut_Wave_Orders WO JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = WO.Ref_StoreOutOrderId
                                                    WHERE O.HostOrderId = @Host);
        CREATE TABLE #S_Retry2 (WaveId BIGINT, Result VARCHAR(20), PendingItemsBefore INT, PendingItemsAfter INT, ShortClosedItems INT, [Message] NVARCHAR(2000));
        INSERT INTO #S_Retry2 EXEC dbo.ASRS_StoreOUT_Wave_ShortStock_Retry @SKUId = 605, @UserId = 1;
        INSERT @R SELECT CONCAT('S', @c), 'after retry', @Pol, (SELECT MS9.[Status] FROM ASRS_Master_Status MS9 WHERE MS9.StatusId = O.Ref_StatusId),
               (SELECT COUNT(*) FROM ASRS_StoreOut_Wave_Orders WO WHERE WO.Ref_StoreOutOrderId = O.StoreOutOrderId), ISNULL(CAST(O.IsShortStock AS INT), 0), ISNULL(O.ShortQty, 0),
               ISNULL((SELECT SUM(A.QtyToPick) FROM ASRS_StoreOut_HUMarking_HUAllocation A JOIN ASRS_StoreOut_OrderItem I ON I.StoreOutOrderItemId = A.Ref_StoreOutOrderItemId
                       WHERE I.Ref_StoreOutOrderId = O.StoreOutOrderId AND I.Ref_SKUId = 605 AND A.IsActive = 1), 0), 0,
               (SELECT TOP 1 LEFT(CONCAT('item ', (SELECT TOP 1 MS8.[Status] FROM ASRS_StoreOut_OrderItem I8 JOIN ASRS_Master_Status MS8 ON MS8.StatusId = I8.Ref_StatusId
                                                    WHERE I8.Ref_StoreOutOrderId = O.StoreOutOrderId), ' | closed items ', ShortClosedItems, ' | ', Result, ' ', [Message]), 150) FROM #S_Retry2)
        FROM ASRS_StoreOut_Order O WHERE O.HostOrderId = @Host;
        DROP TABLE #S_Retry2;
    END
    DELETE #S_Msg;
    IF @@TRANCOUNT > 0 ROLLBACK;
    SET @c += 1;
END
PRINT '=== Expect: S1 not in wave, ON, 0 marked | S2 in wave, 605 marked 50, A02 0, order short 20 | S3 wave 50 marked short 70; after retry 120 marked, short 0'
    + ' | S4 (W=10) after retry: closed items 1, order short 0 | S5 (W=0) after retry: closed items 0, order short 70 (still pending)';
SELECT * FROM @R ORDER BY CaseId, Step DESC;
SELECT (SELECT DefaultValue FROM Common_Master_Rule WHERE RuleName = 'StoreOutOrderExecutionPolicy') AS PolicyAfterRollback,
       CASE WHEN EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZS-%') OR EXISTS (SELECT 1 FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZS-%')
            THEN 'LEFTOVER TEST DATA' ELSE 'clean: no test data left' END AS AfterRollback;
DECLARE @S1 VARCHAR(100) = (SELECT CONCAT(OrderStatus, ' inwave ', InWave, ' marked ', Line605Marked + LineA02Marked) FROM @R WHERE CaseId = 'S1' AND Step = 'wave'),
        @S2 VARCHAR(100) = (SELECT CONCAT('inwave ', InWave, ' 605 ', Line605Marked, ' A02 ', LineA02Marked, ' short ', OrderShort, '/', OrderShortQty) FROM @R WHERE CaseId = 'S2' AND Step = 'wave'),
        @S3w VARCHAR(100) = (SELECT CONCAT('marked ', Line605Marked, ' short ', OrderShortQty) FROM @R WHERE CaseId = 'S3' AND Step = 'wave'),
        @S3r VARCHAR(100) = (SELECT CONCAT('marked ', Line605Marked, ' short ', OrderShortQty) FROM @R WHERE CaseId = 'S3' AND Step = 'after retry'),
        @S4r VARCHAR(100) = (SELECT CONCAT('closed items ', SUBSTRING(WaveMsg, CHARINDEX('closed items ', WaveMsg) + 13, 1), ' short ', OrderShortQty) FROM @R WHERE CaseId = 'S4' AND Step = 'after retry'),
        @S5r VARCHAR(100) = (SELECT CONCAT('closed items ', SUBSTRING(WaveMsg, CHARINDEX('closed items ', WaveMsg) + 13, 1), ' short ', OrderShortQty) FROM @R WHERE CaseId = 'S5' AND Step = 'after retry'),
        @S4n VARCHAR(150) = (SELECT WaveMsg FROM @R WHERE CaseId = 'S4' AND Step = 'after retry'),
        @S5n VARCHAR(150) = (SELECT WaveMsg FROM @R WHERE CaseId = 'S5' AND Step = 'after retry'),
        @Left INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZS-%') + (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZS-%');
EXEC #TS_Check 'S1 RejectOrderIfShort -> no wave, order ON, nothing marked', 'ON inwave 0 marked 0', @S1;
EXEC #TS_Check 'S2 ExecuteAvailableQty -> wave, 605 marked 50, A02 pending, order short 20', 'inwave 1 605 50 A02 0 short 1/20', @S2;
EXEC #TS_Check 'S3 wave: 50 marked, 70 short', 'marked 50 short 70', @S3w;
EXEC #TS_Check 'S3 after retry with 2 more pallets: 120 marked, nothing short', 'marked 120 short 0', @S3r;
EXEC #TS_Check 'S4 MaxWait 10 -> remainder short-closed by WCS', 'closed items 1 short 0', @S4r, @S4n;
EXEC #TS_Check 'S5 MaxWait 0 -> remainder stays pending', 'closed items 0 short 70', @S5r, @S5n;
EXEC #TS_Check 'no test data left after rollback', 0, @Left;
GO
:r _common\_end.sql
