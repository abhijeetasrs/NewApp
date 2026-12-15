-- Test    : Tote pick at GTP checked against the plan (ASRS_ChildHUPicking_Confirmation): accept / refuse by rule, pallet empty, cancelled plan
-- Area    : gtp_qc
-- Type    : ROLLBACK
-- Ref     : M05-F04 / M08-F03, M10-F02/F03/F05/F06, M10-B01, M11-B03/B04
-- Owner   : Abhijeet            Created: 23-11-2026
-- Was     : tests\v3\test_v3_m10_totepick.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test of the tote pick ASRS_ChildHUPicking_Confirmation as changed on V3 23-Nov 18:19 (colleague: M10-F02/F03/F05/F06, M10-B01)
   = review points M05-F04 / M08-F03 (tote checked against the plan). V3 test copy only, after tests\v3\00_V3_TestData.sql.
   Every case is ALWAYS rolled back. Pallets: 2 totes x 50; SKU 605 (000420360), second SKU 33 where needed; orders DEF, dock 2.
     C1 planned tote (order 100)                          -> Status 1, tote SO in zone 4 (DEF dispatch tote since 30-Nov), log order + SKU
     C2 tote of a SKU not on the plan (rule Y)            -> refused; same with rule N -> accepted
     C3 order 50 = 1 tote planned, 2nd tote picked        -> 1st accepted, 2nd refused (planned totes already picked)
     C4 pallet with no allocation: rule Y / rule STRICT   -> accepted / refused
     C5 refusal inside a caller transaction (M10-F02)     -> refused, caller transaction still open and usable
     C6 both totes of a 100 order picked (M10-F05)        -> pallet SO + closed, status row SO_PICKED_EMPTY, user 7 from JSON
     C7 (B04, 01-12-2026) allocation CANCELLED (order open) / C8 order cancelled (OX), rule N -> accepted, tote RG, no order in the log
        (before B04: logged to the cancelled order, tote SO + credit).  C2 / C3 / C4S / C5 refusals: caller transaction
        stays usable (B03; before: uncommittable when the test reads the result with INSERT ... EXEC)
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #T_Pallet @Barcode VARCHAR(40), @Sku2 INT = 605
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @HU BIGINT, @Tote BIGINT, @t INT = 1, @S INT;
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
        SET @S = CASE WHEN @t = 2 THEN @Sku2 ELSE 605 END;
        INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
        VALUES (CONCAT(@Barcode, '-T', @t), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
        SET @Tote = SCOPE_IDENTITY();
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                                PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
        VALUES (@Tote, @S, 'K1', '2026-06-01', '2027-09-01', '2027-08-01', '2027-09-01', 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #T_Wave @Host VARCHAR(40), @Qty INT
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #T_Sink (Msg NVARCHAR(4000), [Status] INT);
    DECLARE @j VARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","Customer":"Internal","Priority":"High","StoreOutRequestType":"DEF","LineItems":[{"SKU":"000420360","OrderQty":"', @Qty, '","Batch":"","IsHUQty":0,"LineItemSequence":1}]}]');
    INSERT INTO #T_Sink EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0;
    DECLARE @o VARCHAR(MAX) = (SELECT StoreOutOrderId, 1 AS [sequence] FROM ASRS_StoreOut_Order WHERE HostOrderId = @Host FOR JSON PATH);
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    INSERT INTO #T_Sink (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @o, @WaveName = NULL, @SoStation = '2', @Priority = 1,
         @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
    INSERT INTO #T_Res (CaseId, Step, Msg)
    SELECT '', CONCAT('wave ', @Host), CONCAT((SELECT TOP 1 LEFT(Msg, 30) FROM #WC_Response), ' alloc totes ',
           (SELECT SUM(A.ChildHUCount) FROM ASRS_StoreOut_HUMarking_HUAllocation A JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = A.Ref_StoreOutOrderId WHERE O.HostOrderId = @Host AND A.IsActive = 1));
END
GO
CREATE OR ALTER PROCEDURE #T_Pick @Case VARCHAR(5), @Tote VARCHAR(40), @User INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #T_Ret (Msg NVARCHAR(4000), [Status] INT, ChildHUEntryId BIGINT, ParentHUEntryId BIGINT, RemainingChildCount INT, ZoneId INT, HUStatus VARCHAR(10));
    DECLARE @j NVARCHAR(300) = CONCAT('{"HUBarcode":"', @Tote, '"', CASE WHEN @User IS NOT NULL THEN CONCAT(',"UserId":', @User, ',"StationId":3') ELSE '' END, '}');
    BEGIN TRY INSERT INTO #T_Ret EXEC dbo.ASRS_ChildHUPicking_Confirmation @j; END TRY
    BEGIN CATCH INSERT INTO #T_Ret (Msg, [Status]) VALUES (CONCAT('CALL ERROR ', ERROR_MESSAGE()), 0); END CATCH
    INSERT INTO #T_Res (CaseId, Step, Msg, [Status], ToteZone, ToteStatus, LogOrder, LogSKU, TranCount, XState)
    SELECT @Case, CONCAT('pick ', @Tote), LEFT(R.Msg, 110), R.[Status], R.ZoneId, R.HUStatus,
           (SELECT TOP 1 O.HostOrderId FROM ASRS_ChildHUPicking_Log L JOIN HU_Entry H ON H.HUEntryId = L.ChildHUEntryId LEFT JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = L.StoreOutOrderId WHERE H.HUBarcode = @Tote),
           (SELECT TOP 1 L.SKUId FROM ASRS_ChildHUPicking_Log L JOIN HU_Entry H ON H.HUEntryId = L.ChildHUEntryId WHERE H.HUBarcode = @Tote),
           @@TRANCOUNT, XACT_STATE()
    FROM #T_Ret R;
END
GO
CREATE TABLE #T_Res (Id INT IDENTITY, CaseId VARCHAR(5), Step VARCHAR(60), Msg NVARCHAR(200), [Status] INT, ToteZone INT, ToteStatus VARCHAR(10),
                     LogOrder VARCHAR(40), LogSKU INT, TranCount INT, XState INT);
DECLARE @R TABLE (Id INT, CaseId VARCHAR(5), Step VARCHAR(60), Msg NVARCHAR(200), [Status] INT, ToteZone INT, ToteStatus VARCHAR(10),
                  LogOrder VARCHAR(40), LogSKU INT, TranCount INT, XState INT);
DECLARE @c INT = 1;
WHILE @c <= 9
BEGIN
    BEGIN TRAN;
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
    UPDATE ASRS_StoreOut_HUMarking_HUAllocation SET IsActive = 0 WHERE IsActive = 1;
    IF @c = 1 BEGIN EXEC #T_Pallet 'ZZM-P'; EXEC #T_Wave 'ZZM-O1', 100; EXEC #T_Pick 'C1', 'ZZM-P-T1'; END
    IF @c = 2 BEGIN EXEC #T_Pallet 'ZZM-P', 33; EXEC #T_Wave 'ZZM-O2', 50; EXEC #T_Pick 'C2', 'ZZM-P-T2';
                    UPDATE Common_Master_Rule SET DefaultValue = 'N' WHERE RuleName = 'TotePickPlanCheck'; EXEC #T_Pick 'C2N', 'ZZM-P-T2'; END
    IF @c = 3 BEGIN EXEC #T_Pallet 'ZZM-P'; EXEC #T_Wave 'ZZM-O3', 50; EXEC #T_Pick 'C3', 'ZZM-P-T1'; EXEC #T_Pick 'C3', 'ZZM-P-T2'; END
    IF @c = 4 BEGIN EXEC #T_Pallet 'ZZM-P'; EXEC #T_Pick 'C4Y', 'ZZM-P-T1'; END
    IF @c = 5 BEGIN EXEC #T_Pallet 'ZZM-P'; UPDATE Common_Master_Rule SET DefaultValue = 'STRICT' WHERE RuleName = 'TotePickPlanCheck'; EXEC #T_Pick 'C4S', 'ZZM-P-T1'; END
    IF @c = 6 BEGIN EXEC #T_Pallet 'ZZM-P', 33; EXEC #T_Wave 'ZZM-O5', 50; EXEC #T_Pick 'C5', 'ZZM-P-T2';   -- refusal inside this (caller) transaction
                    INSERT INTO #T_Res (CaseId, Step, Msg, TranCount, XState) VALUES ('C5', 'caller tran after refusal', 'caller can still write: ' +
                        CASE WHEN XACT_STATE() = 1 THEN 'yes' ELSE 'NO' END, @@TRANCOUNT, XACT_STATE()); END
    IF @c = 7 BEGIN EXEC #T_Pallet 'ZZM-P'; EXEC #T_Wave 'ZZM-O6', 100; EXEC #T_Pick 'C6', 'ZZM-P-T1', 7; EXEC #T_Pick 'C6', 'ZZM-P-T2', 7;
                    INSERT INTO #T_Res (CaseId, Step, Msg)
                    SELECT 'C6', 'pallet after last tote', CONCAT('status ', S.[Status], ', closed ', H.IsClose, ', status row ',
                           (SELECT TOP 1 CONCAT(MovementType, ' user ', UserId) FROM HU_Entry_Status WHERE Ref_HUEntryId = H.HUEntryId ORDER BY 1 DESC))
                    FROM HU_Entry H JOIN ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId WHERE H.HUBarcode = 'ZZM-P'; END
    IF @c = 8 BEGIN EXEC #T_Pallet 'ZZM-P'; EXEC #T_Wave 'ZZM-O7', 100;   -- B04
                    UPDATE A SET CloseReason = 'CANCELLED', IsActive = 0, ClosedOn = GETUTCDATE() FROM ASRS_StoreOut_HUMarking_HUAllocation A JOIN ASRS_StoreOut_Order O ON O.StoreOutOrderId = A.Ref_StoreOutOrderId WHERE O.HostOrderId = 'ZZM-O7';
                    UPDATE Common_Master_Rule SET DefaultValue = 'N' WHERE RuleName = 'TotePickPlanCheck'; EXEC #T_Pick 'C7', 'ZZM-P-T1'; END
    IF @c = 9 BEGIN EXEC #T_Pallet 'ZZM-P'; EXEC #T_Wave 'ZZM-O8', 100;   -- B04: order cancelled, allocation untouched
                    UPDATE ASRS_StoreOut_Order SET Ref_StatusId = dbo.ASRS_StatusId_Get('OX') WHERE HostOrderId = 'ZZM-O8';
                    UPDATE Common_Master_Rule SET DefaultValue = 'N' WHERE RuleName = 'TotePickPlanCheck'; EXEC #T_Pick 'C8', 'ZZM-P-T1'; END
    INSERT INTO @R SELECT * FROM #T_Res; DELETE FROM #T_Res;
    IF @@TRANCOUNT > 0 ROLLBACK;
    SET @c += 1;
END
PRINT '=== Expect: C1 1 zone 4 SO ZZM-O1/605 | C2 0 (SKU 33 not allocated), C2N 1 | C3 T1 1, T2 0 | C4Y 1 | C4S 0 | C5 0 + caller yes | C6 1,1 + pallet SO closed SO_PICKED_EMPTY user 7 | C7, C8 1 RG, LogOrder NULL; all XState 1';
SELECT CaseId, Step, Msg, [Status], ToteZone, ToteStatus, LogOrder, LogSKU, TranCount, XState FROM @R ORDER BY Id;
SELECT (SELECT DefaultValue FROM Common_Master_Rule WHERE RuleName = 'TotePickPlanCheck') AS RuleAfter,
       CASE WHEN EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZM-%') OR EXISTS (SELECT 1 FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZM-%')
            THEN 'LEFTOVER TEST DATA' ELSE 'clean: no test data left' END AS AfterRollback;
DECLARE @V NVARCHAR(400), @N INT;
SELECT @V = CONCAT([Status], ' zone ', ToteZone, ' ', ToteStatus, ' ', LogOrder, '/', LogSKU) FROM @R WHERE CaseId = 'C1' AND Step LIKE 'pick%';
EXEC #TS_Check 'C1 planned tote accepted, SO in zone 4, logged with order + SKU', '1 zone 4 SO ZZM-O1/605', @V, 'DEF PickedToteStatus SO since 30-11 (M11-SO); OP = setting on V3 not SO';
SET @V = (SELECT [Status] FROM @R WHERE CaseId = 'C2');
EXEC #TS_Check 'C2 SKU not on the plan, rule Y -> refused', 0, @V;
SET @V = (SELECT [Status] FROM @R WHERE CaseId = 'C2N');
EXEC #TS_Check 'C2N same with rule N -> accepted', 1, @V;
SET @V = (SELECT STRING_AGG([Status], ',') WITHIN GROUP (ORDER BY Id) FROM @R WHERE CaseId = 'C3');
EXEC #TS_Check 'C3 order 50: 1st tote accepted, 2nd refused', '1,0', @V;
SET @V = (SELECT [Status] FROM @R WHERE CaseId = 'C4Y');
EXEC #TS_Check 'C4Y no allocation, rule Y -> accepted', 1, @V;
SET @V = (SELECT [Status] FROM @R WHERE CaseId = 'C4S');
EXEC #TS_Check 'C4S no allocation, rule STRICT -> refused', 0, @V;
SET @V = (SELECT [Status] FROM @R WHERE CaseId = 'C5' AND Step LIKE 'pick%');
EXEC #TS_Check 'C5 refused inside a caller transaction', 0, @V;
SET @V = (SELECT Msg FROM @R WHERE CaseId = 'C5' AND Step = 'caller tran after refusal');
EXEC #TS_Check 'C5 caller transaction still usable', 'caller can still write: yes', @V;
SET @V = (SELECT STRING_AGG([Status], ',') WITHIN GROUP (ORDER BY Id) FROM @R WHERE CaseId = 'C6' AND Step LIKE 'pick%');
EXEC #TS_Check 'C6 both totes of a 100 order accepted', '1,1', @V;
SET @V = (SELECT Msg FROM @R WHERE CaseId = 'C6' AND Step = 'pallet after last tote');
EXEC #TS_Check 'C6 pallet SO + closed, status row SO_PICKED_EMPTY user 7', 'status SO, closed 1, status row SO_PICKED_EMPTY user 7', @V;
SET @V = (SELECT CONCAT([Status], ' ', ToteStatus, ' ', ISNULL(LogOrder, 'no order')) FROM @R WHERE CaseId = 'C7');
EXEC #TS_Check 'C7 allocation cancelled, rule N -> accepted, tote RG, no order in the log', '1 RG no order', @V;
SET @V = (SELECT CONCAT([Status], ' ', ToteStatus, ' ', ISNULL(LogOrder, 'no order')) FROM @R WHERE CaseId = 'C8');
EXEC #TS_Check 'C8 order cancelled, rule N -> accepted, tote RG, no order in the log', '1 RG no order', @V;
SET @N = (SELECT COUNT(*) FROM @R WHERE (Step LIKE 'pick%' OR Step = 'caller tran after refusal') AND ISNULL(XState, 0) <> 1);
EXEC #TS_Check 'all picks: transaction still committable (XState 1)', 0, @N;
SET @N = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZM-%') + (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZM-%');
EXEC #TS_Check 'no test data left after rollback', 0, @N;
GO
:r _common\_end.sql
