-- Test    : ASRS_Edge_ConfirmOutBound: HU not in transit skipped + logged; SO with user / FinalDispatchStation; OP without user; positional nested call
-- Area    : dispatch
-- Type    : ROLLBACK
-- Ref     : review M10-F01
-- Owner   : Abhijeet            Created: 03-12-2026
-- Was     : tests\v3\test_v3_m10f01_confirm_outbound.sql
/* =====================================================================================
   Test M10-F01 (03-12-2026) - ASRS_Edge_ConfirmOutBound (SQL\V3\M10-F01_ASRS_Edge_ConfirmOutBound.sql)
   V3 test copy only. Each case in its own transaction, ROLLED BACK.
   Edge tables ADCI_InTransitHU / ADCI_CurrentTaskQueue / ADCI_TaskQueue are not on V3 (M09-F01): created inside the
   transaction (columns as AD_A1636_4D_Edge_Dev_V2 + Ref_TaskId used by the WCS procedures), rolled back with it.
   Real flow: pallet (ZZTEST_HM21_Pallet) -> DEF order + wave + marking (ZZTEST_HM21_Cycle) -> Observer (ASRS_SO4_Run) -> TO,
   then an in-transit row type O, then ConfirmOutBound called DIRECTLY from the batch (@@NESTLEVEL 1).
     No new result set (Edge reads a fixed set): the number of result sets per case must be the same as with the old procedure.
     C1 HU not in transit                 -> nothing returned, pallet stays TO, 1 log row 'SO_Confirm skipped' (old: 0)
     C2 SO, @UserId 7                     -> pallet SO; status row UserId 7; FinalDispatchStation = location; in-transit row deleted
     C3 OP (@IsOutForPicking 1), no user  -> pallet OP; UserId 1; FinalDispatchStation NULL (old: set)
     C4 called positionally from another procedure (as ASRS_EDGE_Intransit_Mission_Complete) -> pallet SO, as before
   Expected output text per case: lines "== Cx result:" below.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #Setup @C VARCHAR(2), @InTransit BIT, @P BIGINT OUTPUT, @Bc VARCHAR(40) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @L VARCHAR(30), @J NVARCHAR(MAX), @Out NVARCHAR(MAX), @W BIGINT, @RJ NVARCHAR(MAX);
    SET @Bc = CONCAT('ZZCOB', @C);
    UPDATE dbo.Common_Master_Rule SET DefaultValue = 'ExecuteAvailableQty' WHERE RuleName = 'StoreOutOrderExecutionPolicy';
    UPDATE H SET IsHold = 1 FROM dbo.HU_Entry H
    WHERE H.IsClose = 0 AND H.HUBarcode NOT LIKE @Bc + '%'
      AND EXISTS (SELECT 1 FROM dbo.HU_Article A JOIN dbo.HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId
                  WHERE A.Ref_SKUId = 8061 AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
    UPDATE dbo.ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    EXEC dbo.ZZTEST_HM21_Pallet @Barcode = @Bc, @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P OUTPUT, @Loc = @L OUTPUT;
    UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.RootHUEntryId = @P;
    UPDATE dbo.HU_Entry SET Ref_Current_PhysicalZone = 1 WHERE HUEntryId = @P;
    SET @J = CONCAT('[{"HostOrderId":"ZZCOB-', @C, '","HostOrderDate":"2026-12-03","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":20}]}]');
    EXEC dbo.ZZTEST_HM21_Cycle @Json = @J, @Validate = 1, @Out = @Out OUTPUT, @WaveId = @W OUTPUT;
    EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;
    EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
    -- Edge tables (not on V3)
    IF OBJECT_ID('dbo.ADCI_InTransitHU') IS NULL
        EXEC ('CREATE TABLE dbo.ADCI_InTransitHU (ID BIGINT IDENTITY PRIMARY KEY, Ref_HUId BIGINT, HUBarcode VARCHAR(50), TransactionType VARCHAR(2),
               InitialLocation VARCHAR(50), FinalLocation VARCHAR(100), CurrentLocation VARCHAR(50), StartTime DATETIME, LastLocationTime DATETIME, Contour SMALLINT)');
    IF OBJECT_ID('dbo.ADCI_CurrentTaskQueue') IS NULL
        EXEC ('CREATE TABLE dbo.ADCI_CurrentTaskQueue (Id INT IDENTITY PRIMARY KEY, MissionFor VARCHAR(50), PickLocation VARCHAR(50), DropLocation VARCHAR(50),
               HUBarcode VARCHAR(50), Ref_HUEntryId INT, Ref_TaskId INT, Ref_TaskStatus INT, IsMissionAck BIT, MissionTo VARCHAR(50), Contour SMALLINT)');
    IF OBJECT_ID('dbo.ADCI_TaskQueue') IS NULL
        EXEC ('CREATE TABLE dbo.ADCI_TaskQueue (Id INT IDENTITY PRIMARY KEY, Ref_IntransitID BIGINT, ModuleName VARCHAR(50) NOT NULL, PickLocation VARCHAR(50),
               DropLocation VARCHAR(50), HUBarcode VARCHAR(50), Ref_TaskStatus INT, Ref_HUEntryID VARCHAR(20), AddedInCurrentQueue BIT, IsPending BIT,
               RemarkForPending VARCHAR(MAX), Contour SMALLINT)');
    IF @InTransit = 1
        EXEC sp_executesql N'INSERT INTO dbo.ADCI_InTransitHU (Ref_HUId, HUBarcode, TransactionType, InitialLocation, FinalLocation, CurrentLocation, StartTime, Contour)
               SELECT HUEntryId, HUBarcode, ''O'', StorageLocation, ''DOCK'', StorageLocation, GETDATE(), 0 FROM dbo.HU_Entry WHERE HUEntryId = @P', N'@P BIGINT', @P;
END
GO
CREATE OR ALTER PROCEDURE #Check @C VARCHAR(2), @P BIGINT, @Res NVARCHAR(600) = NULL OUTPUT   -- @Res: suite 14-12-2026 (same text as the result row)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @T NVARCHAR(MAX) = N'SELECT @Cnt = COUNT(*) FROM dbo.ADCI_InTransitHU WHERE Ref_HUId = @P', @Cnt INT;
    EXEC sp_executesql @T, N'@P BIGINT, @Cnt INT OUTPUT', @P, @Cnt OUTPUT;
    SELECT @Res = CONCAT('== ', @C, ' result: pallet ', S.[Status],
                  ' | last status user ', (SELECT TOP 1 UserId FROM dbo.HU_Entry_Status WHERE Ref_HUEntryId = @P ORDER BY HUEntryStatusID DESC),
                  ' | FinalDispatchStation ', ISNULL((SELECT TOP 1 FinalDispatchStation FROM dbo.ASRS_StoreOut_Pallet_DispatchDetail WHERE Ref_HUEntryId = @P ORDER BY 1 DESC), 'NULL'),
                  ' | in-transit rows ', @Cnt,
                  ' | skip log rows ', (SELECT COUNT(*) FROM dbo.HU_Transaction_Log WHERE Ref_HUEntryId = @P AND TransactionName = 'SO_Confirm skipped'))
    FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId WHERE H.HUEntryId = @P;
    SELECT @Res AS Result;
END
GO
CREATE OR ALTER PROCEDURE #Wrap @Bc VARCHAR(40)
AS
BEGIN
    EXEC dbo.ASRS_Edge_ConfirmOutBound @Bc, 'DOCK';   -- positional, as ASRS_EDGE_Intransit_Mission_Complete
END
GO
-- ---------------- C1 not in transit
PRINT '---- C1 start'; DECLARE @P BIGINT, @Bc VARCHAR(40), @Res NVARCHAR(600), @Act NVARCHAR(600);
BEGIN TRAN;
BEGIN TRY
    EXEC #Setup 'C1', 0, @P OUTPUT, @Bc OUTPUT;
    EXEC dbo.ASRS_Edge_ConfirmOutBound @HuBarcode = @Bc, @CurrentLocation = 'DOCK', @UserId = 7;
    EXEC #Check 'C1', @P, @Res OUTPUT;
END TRY BEGIN CATCH SELECT @Res = CONCAT('== C1 ERROR: ', ERROR_MESSAGE(), ' (', ERROR_PROCEDURE(), ' ', ERROR_LINE(), ')');  END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '---- C1 end';
SELECT @Res AS Result;
SET @Act = CASE WHEN @Res LIKE '== C1 result: pallet TO |%| skip log rows 1' THEN 'pallet stays TO, 1 skip log row' ELSE ISNULL(@Res, '(no result)') END;
EXEC #TS_Check 'C1 HU not in transit -> skipped, logged', 'pallet stays TO, 1 skip log row', @Act;
GO
-- ---------------- C2 SO with user 7
PRINT '---- C2 start'; DECLARE @P BIGINT, @Bc VARCHAR(40), @Res NVARCHAR(600), @Act NVARCHAR(600);
BEGIN TRAN;
BEGIN TRY
    EXEC #Setup 'C2', 1, @P OUTPUT, @Bc OUTPUT;
    EXEC dbo.ASRS_Edge_ConfirmOutBound @HuBarcode = @Bc, @CurrentLocation = 'DOCK', @UserId = 7;
    EXEC #Check 'C2', @P, @Res OUTPUT;
END TRY BEGIN CATCH SELECT @Res = CONCAT('== C2 ERROR: ', ERROR_MESSAGE(), ' (', ERROR_PROCEDURE(), ' ', ERROR_LINE(), ')');  END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '---- C2 end';
SELECT @Res AS Result;
SET @Act = CASE WHEN @Res LIKE '== C2 result: pallet SO | last status user 7 | FinalDispatchStation DOCK | in-transit rows 0 |%' THEN 'SO, user 7, FinalDispatchStation DOCK, in-transit row deleted' ELSE ISNULL(@Res, '(no result)') END;
EXEC #TS_Check 'C2 SO with @UserId 7', 'SO, user 7, FinalDispatchStation DOCK, in-transit row deleted', @Act;
GO
-- ---------------- C3 OP, no user
PRINT '---- C3 start'; DECLARE @P BIGINT, @Bc VARCHAR(40), @Res NVARCHAR(600), @Act NVARCHAR(600);
BEGIN TRAN;
BEGIN TRY
    EXEC #Setup 'C3', 1, @P OUTPUT, @Bc OUTPUT;
    EXEC dbo.ASRS_Edge_ConfirmOutBound @HuBarcode = @Bc, @CurrentLocation = 'DOCK', @IsOutForPicking = 1;
    EXEC #Check 'C3', @P, @Res OUTPUT;
END TRY BEGIN CATCH SELECT @Res = CONCAT('== C3 ERROR: ', ERROR_MESSAGE(), ' (', ERROR_PROCEDURE(), ' ', ERROR_LINE(), ')');  END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '---- C3 end';
SELECT @Res AS Result;
SET @Act = CASE WHEN @Res LIKE '== C3 result: pallet OP | last status user 1 | FinalDispatchStation NULL |%' THEN 'OP, user 1, FinalDispatchStation NULL' ELSE ISNULL(@Res, '(no result)') END;
EXEC #TS_Check 'C3 OP (@IsOutForPicking 1), no user', 'OP, user 1, FinalDispatchStation NULL', @Act;
GO
-- ---------------- C4 nested call
PRINT '---- C4 start'; DECLARE @P BIGINT, @Bc VARCHAR(40), @Res NVARCHAR(600), @Act NVARCHAR(600);
BEGIN TRAN;
BEGIN TRY
    EXEC #Setup 'C4', 1, @P OUTPUT, @Bc OUTPUT;
    EXEC #Wrap @Bc;
    EXEC #Check 'C4', @P, @Res OUTPUT;
END TRY BEGIN CATCH SELECT @Res = CONCAT('== C4 ERROR: ', ERROR_MESSAGE(), ' (', ERROR_PROCEDURE(), ' ', ERROR_LINE(), ')');  END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '---- C4 end';
SELECT @Res AS Result;
SET @Act = CASE WHEN @Res LIKE '== C4 result: pallet SO |%' THEN 'pallet SO' ELSE ISNULL(@Res, '(no result)') END;
EXEC #TS_Check 'C4 positional call from another procedure -> SO', 'pallet SO', @Act;
GO
SELECT CONCAT('leftover ADCI tables: ', COUNT(*)) FROM sys.tables WHERE name IN ('ADCI_InTransitHU', 'ADCI_CurrentTaskQueue', 'ADCI_TaskQueue');
SELECT CONCAT('leftover test pallets: ', COUNT(*)) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZCOB%';
DECLARE @LT INT = (SELECT COUNT(*) FROM sys.tables WHERE name IN ('ADCI_InTransitHU', 'ADCI_CurrentTaskQueue', 'ADCI_TaskQueue')),
        @LP INT = (SELECT COUNT(*) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZCOB%');
EXEC #TS_Check 'no ADCI tables left (rolled back)', 0, @LT;
EXEC #TS_Check 'no test pallets left', 0, @LP;
GO
:r _common\_end.sql
