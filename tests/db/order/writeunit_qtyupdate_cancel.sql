-- Test    : Wave through INSERT ... EXEC without outer transaction, WriteUnit without transaction, line OW with the order, Qty_Update / OrderCancelled status 0 on bad input
-- Area    : order
-- Type    : REAL
-- Ref     : review M07-F05 / F07 / F08 (SQL\V3\M07_F05_F07_F08_StoreOut.sql)
-- Owner   : Abhijeet            Created: 19-11-2026
-- Was     : tests\v3\test_v3_m07_f05_f07_f08.sql
/* =====================================================================================
   Test for review M07-F05 / F07 / F08 (SQL\V3\M07_F05_F07_F08_StoreOut.sql). V3 test copy only, after
   tests\v3\00_V3_TestData.sql. REAL run (F05 needs INSERT ... EXEC without an outer transaction): restore V3_Tests afterwards.
   Without the fix file the same script shows the "before" behaviour.
     F05a wave created through INSERT ... EXEC (no outer transaction) -> wave + pallet marked (before: error 3918)
     F05b WriteUnit called with no transaction -> runs, leaves no open transaction (before: refused 50102)
     F08  order taken into a wave: line status OW like the order (before: line stays ON)
     F07a Qty_Update: unknown line / finished line / negative qty / below executed qty -> Status 0; valid change -> 1
     F07b OrderCancelled: unknown order and an order already in a wave -> Status 0 (before: 1); open order -> aborted, 1
   Temp tables use the prefix #T_ (the marking engine has its own #R, #L, #U, #C, #A ... - same names would clash).
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #T_MakePallet @Barcode VARCHAR(40), @Qty INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @HU BIGINT, @Tote BIGINT;
    SELECT TOP 1 @Loc = SL.LocationId FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= 2 AND SL.[Level] = 1 AND SL.Ref_HUEntryId IS NULL
      AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay
                      AND X.Side = SL.Side AND X.[Zone] = SL.[Zone]
                      AND (X.Ref_HUEntryId IS NOT NULL OR X.Ref_InventoryStatusId <> 21 OR X.Ref_LocationConfigStatusId <> 26))
    ORDER BY SL.Ref_AisleId, SL.Bay, SL.Side, SL.Deep DESC;
    INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, CreatedOn, CreatedBy)
    VALUES (@Barcode, @Loc, 7, 0, 0, GETDATE(), 1, 1, GETDATE(), 1);
    SET @HU = SCOPE_IDENTITY(); UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
    INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
    VALUES (CONCAT(@Barcode, '-T1'), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
    SET @Tote = SCOPE_IDENTITY();
    INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, TotalEachesQty, ArticleQty, Qty, InitialQTY, PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
    VALUES (@Tote, 605, 'T', '2026-06-01', @Qty, 1, @Qty, @Qty, 0, 0, @Qty, GETDATE(), 1);
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #T_Order @Host VARCHAR(40), @Qty INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @j VARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","Customer":"Internal","Priority":"High","StoreOutRequestType":"DMSR","LineItems":[{"SKU":"000420360","OrderQty":"', @Qty, '","Batch":"","IsHUQty":0,"LineItemSequence":1}]}]');
    CREATE TABLE #T_Sink (Msg NVARCHAR(4000), [Status] INT);
    INSERT INTO #T_Sink EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0;     -- order only (no wave)
END
GO
CREATE OR ALTER PROCEDURE #T_State @T VARCHAR(10), @Host VARCHAR(40)
AS
SELECT @T AS T, O.HostOrderId, OS.Status AS OrderSt, LS.Status AS LineSt,
       (SELECT COUNT(*) FROM ASRS_StoreOut_Wave_Orders WO WHERE WO.Ref_StoreOutOrderId = O.StoreOutOrderId) AS InWave,
       (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking_HUAllocation A WHERE A.Ref_StoreOutOrderId = O.StoreOutOrderId AND A.IsActive = 1) AS AllocRows
FROM ASRS_StoreOut_Order O JOIN ASRS_Master_Status OS ON OS.StatusId = O.Ref_StatusId
JOIN ASRS_StoreOut_OrderItem I ON I.Ref_StoreOutOrderId = O.StoreOutOrderId JOIN ASRS_Master_Status LS ON LS.StatusId = I.Ref_StatusId
WHERE O.HostOrderId = @Host;
GO
PRINT '=== SETUP: old waves closed, 2 pallets of SKU 605 (50 each), orders ZZ-T1 (wave via INSERT-EXEC), ZZ-T2 (open), ZZ-T3 (normal wave)';
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
EXEC #T_MakePallet 'TSTP-T1', 50;
EXEC #T_MakePallet 'TSTP-T2', 50;
EXEC #T_Order 'ZZ-T1', 20;
EXEC #T_Order 'ZZ-T2', 20;
EXEC #T_Order 'ZZ-T3', 20;
GO
PRINT '=== F05a wave through INSERT ... EXEC, no outer transaction -> expect wave + allocation, no error';
DECLARE @j VARCHAR(MAX) = (SELECT StoreOutOrderId, 1 AS [sequence] FROM ASRS_StoreOut_Order WHERE HostOrderId = 'ZZ-T1' FOR JSON PATH);
DECLARE @F05aErr NVARCHAR(200);
CREATE TABLE #T_WC (Msg NVARCHAR(4000), [Status] INT);
-- with #WC_Response present the procedure writes its answer there and returns no result set (its 2 result sets of different
-- shape cannot go through INSERT ... EXEC); the call still runs inside the INSERT ... EXEC statement transaction
CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
BEGIN TRY
    INSERT INTO #T_WC (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @j, @WaveName = NULL, @SoStation = '2', @Priority = 1,
         @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
    SELECT 'F05a' T, 'no error' R, (SELECT TOP 1 CONCAT(LEFT(Msg, 60), ' / ', WaveName) FROM #WC_Response) AS Msg;
    SET @F05aErr = 'no error';
END TRY BEGIN CATCH SELECT 'F05a' T, CONCAT('ERROR ', ERROR_NUMBER(), ' in ', ERROR_PROCEDURE(), ': ', LEFT(ERROR_MESSAGE(), 100)) R;
    SET @F05aErr = CONCAT('ERROR ', ERROR_NUMBER(), ': ', LEFT(ERROR_MESSAGE(), 100)); END CATCH
EXEC #T_State 'F05a', 'ZZ-T1';
CREATE TABLE #T_St (T VARCHAR(10), HostOrderId VARCHAR(50), OrderSt VARCHAR(5), LineSt VARCHAR(5), InWave INT, AllocRows INT);
INSERT INTO #T_St EXEC #T_State 'F05a', 'ZZ-T1';
DECLARE @F05a VARCHAR(100) = (SELECT TOP 1 CONCAT('in wave ', InWave, ', allocated ', CASE WHEN AllocRows > 0 THEN 'yes' ELSE 'no' END) FROM #T_St WHERE T = 'F05a');
EXEC #TS_Check 'F05a wave through INSERT ... EXEC -> no error', 'no error', @F05aErr;
EXEC #TS_Check 'F05a wave created and pallet marked', 'in wave 1, allocated yes', @F05a;
GO
PRINT '=== F05b WriteUnit with no transaction (empty input) -> expect no error, no open transaction';
CREATE TABLE #HM21_Write (HUEntryId BIGINT NOT NULL, WaveId BIGINT NOT NULL, OrderId BIGINT NOT NULL, OrderItemId BIGINT NOT NULL, ConsolidationId BIGINT NULL,
    SKUId INT NOT NULL, BatchId VARCHAR(50) NULL, IsHold TINYINT NULL, HoldTypeId INT NULL, HoldId BIGINT NULL, RequestedBatchId VARCHAR(50) NULL,
    ChildHUEntryId BIGINT NULL, Qty INT NOT NULL, IsCountRow BIT NOT NULL, CreatedFrom VARCHAR(20) NOT NULL);   -- same as the marking engine
DECLARE @F05b NVARCHAR(200);
BEGIN TRY EXEC dbo.ASRS_StoreOUT_HUMarking_WriteUnit @UserId = 1; SELECT 'F05b' T, CONCAT('no error, open transactions after: ', @@TRANCOUNT) R;
    SET @F05b = CONCAT('no error, open transactions after: ', @@TRANCOUNT);
END TRY BEGIN CATCH SELECT 'F05b' T, CONCAT('ERROR ', ERROR_NUMBER(), ': ', LEFT(ERROR_MESSAGE(), 100)) R;
    SET @F05b = CONCAT('ERROR ', ERROR_NUMBER(), ': ', LEFT(ERROR_MESSAGE(), 100)); END CATCH
EXEC #TS_Check 'F05b WriteUnit with no transaction -> runs, no open transaction', 'no error, open transactions after: 0', @F05b;
GO
PRINT '=== F08 normal wave (Order_Add of an existing order through Wave_Create_Execute) -> expect order OW and line OW';
DECLARE @j VARCHAR(MAX) = (SELECT StoreOutOrderId, 1 AS [sequence] FROM ASRS_StoreOut_Order WHERE HostOrderId = 'ZZ-T3' FOR JSON PATH);
EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @j, @WaveName = NULL, @SoStation = '2', @Priority = 1,   -- normal call
     @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
EXEC #T_State 'F08', 'ZZ-T3';
INSERT INTO #T_St EXEC #T_State 'F08', 'ZZ-T3';
DECLARE @F08 VARCHAR(100) = (SELECT TOP 1 CONCAT('order ', OrderSt, ', line ', LineSt) FROM #T_St WHERE T = 'F08');
EXEC #TS_Check 'F08 order taken into a wave -> line OW like the order', 'order OW, line OW', @F08;
GO
PRINT '=== F07a Qty_Update (each case rolled back) -> expect Status 0 x4, then 1';
DECLARE @Line INT = (SELECT TOP 1 I.StoreOutOrderItemId FROM ASRS_StoreOut_OrderItem I JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = I.Ref_StoreOutOrderId WHERE O.HostOrderId = 'ZZ-T2');
DECLARE @Fin INT = (SELECT TOP 1 StoreOutOrderItemId FROM ASRS_StoreOut_OrderItem WHERE Ref_StatusId = dbo.ASRS_StatusId_Get('IZ'));
DECLARE @T_Q TABLE (Msg NVARCHAR(400), [Status] INT);   -- table variable: survives the ROLLBACKs
BEGIN TRAN; INSERT INTO @T_Q EXEC ASRS_StoreOUT_Qty_Update -1, 5, 'test unknown line', 1; ROLLBACK;
BEGIN TRAN; INSERT INTO @T_Q EXEC ASRS_StoreOUT_Qty_Update @Fin, 5, 'test finished line', 1; ROLLBACK;
BEGIN TRAN; INSERT INTO @T_Q EXEC ASRS_StoreOUT_Qty_Update @Line, -3, 'test negative', 1; ROLLBACK;
BEGIN TRAN; INSERT INTO ASRS_StoreOut_Wave_SKU (WaveId, Ref_StoreOutOrdertId, Ref_StoreOutOrderItemId, Ref_OutboundStation, Ref_SKUId, SKU, ExecutionQty, ExecutedSOQty, IntransitQty)
            SELECT 0, I.Ref_StoreOutOrderId, I.StoreOutOrderItemId, 'DOCK', I.Ref_SKUId, I.SKU, 20, 10, 5 FROM ASRS_StoreOut_OrderItem I WHERE I.StoreOutOrderItemId = @Line;
            INSERT INTO @T_Q EXEC ASRS_StoreOUT_Qty_Update @Line, 12, 'test below executed 15', 1; ROLLBACK;
BEGIN TRAN; INSERT INTO @T_Q EXEC ASRS_StoreOUT_Qty_Update @Line, 15, 'test valid', 1; ROLLBACK;
SELECT 'F07a' T, LEFT(Msg, 90) Msg, [Status] FROM @T_Q;
DECLARE @F07a VARCHAR(50) = (SELECT STRING_AGG(CONCAT([Status], ''), ',') FROM @T_Q);   -- table variable keeps insert order (no key)
EXEC #TS_Check 'F07a Qty_Update unknown / finished / negative / below executed -> 0, valid -> 1', '0,0,0,0,1', @F07a;
GO
PRINT '=== F07b OrderCancelled (rolled back) -> unknown order 0, order in a wave (ZZ-T3) 0, open order (ZZ-T2) aborted 1';
DECLARE @T_C TABLE (Msg NVARCHAR(400), [Status] INT);   -- table variable: survives the ROLLBACKs
DECLARE @T3 VARCHAR(30) = (SELECT CAST(StoreOutOrderId AS VARCHAR(30)) FROM ASRS_StoreOut_Order WHERE HostOrderId = 'ZZ-T3');
DECLARE @T2 VARCHAR(30) = (SELECT CAST(StoreOutOrderId AS VARCHAR(30)) FROM ASRS_StoreOut_Order WHERE HostOrderId = 'ZZ-T2');
BEGIN TRAN; INSERT INTO @T_C EXEC ASRS_StoreOUT_OrderCancelled '999999999', 1; ROLLBACK;
BEGIN TRAN; INSERT INTO @T_C EXEC ASRS_StoreOUT_OrderCancelled @T3, 1; ROLLBACK;
BEGIN TRAN; INSERT INTO @T_C EXEC ASRS_StoreOUT_OrderCancelled @T2, 1; ROLLBACK;
SELECT 'F07b' T, LEFT(Msg, 90) Msg, [Status] FROM @T_C;
DECLARE @F07b VARCHAR(50) = (SELECT STRING_AGG(CONCAT([Status], ''), ',') FROM @T_C);
EXEC #TS_Check 'F07b OrderCancelled unknown / in a wave -> 0, open order -> 1', '0,0,1', @F07b;
GO
:r _common\_end.sql
