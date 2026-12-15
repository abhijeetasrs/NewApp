-- Test    : HU marking engine in check mode proposes pallets (FIFO/FEFO, exclude list, batch line) and writes nothing
-- Area    : marking
-- Type    : ROLLBACK
-- Ref     : HM_Engine_CheckProposal (SQL\V3\HM_Engine_CheckProposal.sql)
-- Owner   : Abhijeet            Created: 25-11-2026
-- Was     : tests\test_engine_checkproposal.sql
/* Test: HU marking engine check proposal (SQL\V3\HM_Engine_CheckProposal.sql) - V3 test copy only, ALWAYS rolled back.
   3 pallets SKU 605 (2 totes x 50 each) with batch dates P1 2026-03-01, P2 2026-04-01, P3 2026-05-01 (FIFO / FEFO order P1, P2, P3).
   E1 line HAT 150 -> P1 and P2 proposed (AllocQty 100 + 50, UnitQty 100 each), AllocOrder P1 first; nothing written
   E2 same with P1 excluded -> P2 and P3
   E3 two lines (150 + 100) -> no pallet in both lines
   E4 batch line: Batch 'K2' (P2 only) qty 150 -> P2 only (100), short 50
   E5 #SO_StockCheck and #HM_CheckLines together -> error 50001 */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #E_Pallet @Barcode VARCHAR(40), @Batch VARCHAR(20), @BatchDate DATETIME, @Expiry DATE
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
        VALUES (@Tote, 605, @Batch, @BatchDate, @Expiry, DATEADD(MONTH, -1, @Expiry), @Expiry, 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
DECLARE @HAT VARCHAR(25) = (SELECT TOP 1 StoreOutRequestType FROM ASRS_Master_StoreOutRequestType WHERE IsHATransfer = 1 AND IsActive = 1);
DECLARE @R TABLE (CaseId VARCHAR(4), LineKey BIGINT, Pallet VARCHAR(50), AllocQty INT, UnitQty INT, AllocOrder INT);
DECLARE @W0 INT, @W1 INT, @Err NVARCHAR(400);
CREATE TABLE #HM_CheckLines (LineKey BIGINT, SKUId INT, Batch VARCHAR(50), Qty INT, RequestType VARCHAR(25), Freshness VARCHAR(12), Seq INT);
CREATE TABLE #HM_CheckExclude (HUEntryId BIGINT);
CREATE TABLE #HM_CheckResult (LineKey BIGINT, HUEntryId BIGINT, HUBarcode VARCHAR(50), AllocQty INT, UnitQty INT, [Level] INT, AllocOrder INT);
BEGIN TRAN;
EXEC #E_Pallet 'ZZCP-P3', 'K3', '2026-05-01', '2027-05-01';
EXEC #E_Pallet 'ZZCP-P1', 'K1', '2026-03-01', '2027-03-01';
EXEC #E_Pallet 'ZZCP-P2', 'K2', '2026-04-01', '2027-04-01';
SELECT @W0 = (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking) + (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking_HUAllocation) + (SELECT COUNT(*) FROM ASRS_StoreOutOrder_HUReserved);
-- E1
INSERT #HM_CheckLines VALUES (1, 605, NULL, 150, @HAT, NULL, 1);
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'E1', LineKey, HUBarcode, AllocQty, UnitQty, AllocOrder FROM #HM_CheckResult;
-- E2
DELETE #HM_CheckResult; INSERT #HM_CheckExclude SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'ZZCP-P1';
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'E2', LineKey, HUBarcode, AllocQty, UnitQty, AllocOrder FROM #HM_CheckResult;
-- E3
DELETE #HM_CheckResult; DELETE #HM_CheckExclude; INSERT #HM_CheckLines VALUES (2, 605, NULL, 100, @HAT, NULL, 2);
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'E3', LineKey, HUBarcode, AllocQty, UnitQty, AllocOrder FROM #HM_CheckResult;
-- E4
DELETE #HM_CheckResult; DELETE #HM_CheckLines; INSERT #HM_CheckLines VALUES (4, 605, 'K2', 150, @HAT, NULL, 1);
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'E4', LineKey, HUBarcode, AllocQty, UnitQty, AllocOrder FROM #HM_CheckResult;
SELECT @W1 = (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking) + (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking_HUAllocation) + (SELECT COUNT(*) FROM ASRS_StoreOutOrder_HUReserved);
-- E5
CREATE TABLE #SO_StockCheck (X INT);
BEGIN TRY EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1; SET @Err = 'no error'; END TRY
BEGIN CATCH SET @Err = CONCAT(ERROR_NUMBER(), ' ', ERROR_MESSAGE()); END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;
DECLARE @Leftover INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZCP-%');
DECLARE @E1 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'E1');
DECLARE @E2 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'E2');
DECLARE @E3a NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'E3' AND LineKey = 1);
DECLARE @E3b NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'E3' AND LineKey = 2);
DECLARE @E3s INT = (SELECT COUNT(*) FROM (SELECT Pallet FROM @R WHERE CaseId = 'E3' GROUP BY Pallet HAVING COUNT(DISTINCT LineKey) > 1) x);
DECLARE @E5 VARCHAR(5) = LEFT(@Err, 5), @Written INT = @W1 - @W0;
DECLARE @E4 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'E4');
EXEC #TS_Check 'E1 HAT 150 -> P1 first, then P2', 'ZZCP-P1:100,ZZCP-P2:50', @E1;
EXEC #TS_Check 'E2 P1 excluded -> P2, P3', 'ZZCP-P2:100,ZZCP-P3:50', @E2;
EXEC #TS_Check 'E3 line 1 (150)', 'ZZCP-P1:100,ZZCP-P2:50', @E3a;
EXEC #TS_Check 'E3 line 2 (100) gets the next pallet', 'ZZCP-P3:100', @E3b;
EXEC #TS_Check 'E3 no pallet in both lines', 0, @E3s;
EXEC #TS_Check 'E4 batch K2 150 -> P2 only (short 50)', 'ZZCP-P2:100', @E4;
EXEC #TS_Check 'E5 both input tables -> error 50001', '50001', @E5;
EXEC #TS_Check 'check mode writes no marking rows', 0, @Written;
EXEC #TS_Check 'no test data left after rollback', 0, @Leftover;
SELECT * FROM @R ORDER BY CaseId, LineKey, AllocOrder;
GO
:r _common\_end.sql
