-- Test    : Marking source zone order by SKU class (DEF: expiry first, then zone rank, then partial; class B/D DMS only; HAT bulk)
-- Area    : marking
-- Type    : ROLLBACK
-- Ref     : M07-F02 (SQL\V3\M07-F02_SourceZone_SKUClass.sql + M07-F02_DEF_SourceZone_SiteValues.sql)
-- Owner   : Abhijeet            Created: 20-11-2026
-- Was     : tests\v3\test_v3_m07f02.sql
/* NOTE (suite, 14-12-2026): all test unit expiry dates moved forward by one year (2027-xx -> 2028-xx, 2026-12-15 -> 2027-12-15),
   because since LSD 14-Dec units with LSD (= expiry - 1 month) in the past are refused; the order of the dates is unchanged.
   Test: M07-F02 (SQL\V3\M07-F02_SourceZone_SKUClass.sql + M07-F02_DEF_SourceZone_SiteValues.sql) - V3 test copy only, ALWAYS rolled back.
   Engine check mode (#HM_CheckLines), request type DEF, SKU 605 (class set inside the transaction). Units (eaches):
     D1  DMS tote, 30, expiry 2027-06-01 (latest)
     H1  HA pallet (logical zone 4), 2 totes x 50 = 100, expiry 2027-05-01
     B1  4D bulk pallet, full 100, expiry 2027-01-01 (earliest)
     B2  4D bulk pallet, PARTIAL (initial 100, now 1 tote = 50), expiry 2027-01-01 (= B1)
     B3  4D bulk pallet, PARTIAL (initial 100, now 50), expiry 2027-02-01 (later than B1)
   DEF = expiry first (IsExpiryBeforeZone 1), then zone rank (DMS 1, HA 2, bulk 3 for class A), then partial first.
   M1 class A, DEF 120              -> B2 50 (Jan, partial), B1 70 (Jan, full) - earliest expiry first, zone does not matter
   M2 class A, DEF 330              -> B2 50, B1 100 (Jan), B3 50 (Feb), H1 100 (May), D1 30 (Jun)
   M3 class A, DEF 50, D1+H1 out    -> B2 (partial first at equal expiry)
   M4 class A, DEF 50, D1+H1+B2 out -> B1 (earlier expiry wins over partial B3)
   M5 class B, DEF 120              -> D1 30 only (DMS only), short 90
   M6 class D, DEF 120              -> D1 30 only (DMS only; SKU class is NOT NULL in ASRS_Master_SKU, so no "no class" case)
   M7 class A, HAT 100 (IsExpiryBeforeZone 0, rows unchanged: 4D bulk) -> B2 first (partial, same expiry as B1), then B1
   M8 class A, DEF 180, + D2 DMS 30 / H2 HA full 100 / X2 bulk PARTIAL 50, all expiry 2026-12-15 (earliest)
                                    -> D2 30, H2 100, X2 50 (equal expiry: zone decides, even over partial)
   Nothing written (marking rows unchanged). */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #M_Unit @Barcode VARCHAR(40), @Zone INT, @LZ INT, @Totes INT, @Qty INT, @Initial INT, @Expiry DATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @HU BIGINT, @Tote BIGINT, @t INT = 1;
    SELECT TOP 1 @Loc = SL.LocationId FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = @Zone AND ISNULL(SL.Ref_LogicalZoneId, 0) = @LZ AND SL.Deep > 0 AND SL.Ref_HUEntryId IS NULL
      AND SL.Ref_InventoryStatusId = 21 AND SL.Ref_LocationConfigStatusId = 26
      AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay
                      AND X.Side = SL.Side AND X.[Zone] = SL.[Zone]
                      AND (X.Ref_HUEntryId IS NOT NULL OR X.Ref_InventoryStatusId <> 21 OR X.Ref_LocationConfigStatusId <> 26))
      AND NOT EXISTS (SELECT 1 FROM ASRS_Bay B WHERE B.IsLocked = 1 AND B.Ref_AisleId = SL.Ref_AisleId AND B.Bay = SL.Bay AND B.Side = SL.Side)
      AND NOT EXISTS (SELECT 1 FROM ASRS_Aisle A WHERE A.AisleId = SL.Ref_AisleId AND (A.IsHault = 1 OR A.Mode = 'RS'))
    ORDER BY SL.Ref_AisleId, SL.[Level], SL.Bay, SL.Side, SL.Deep DESC;
    IF @Loc IS NULL BEGIN RAISERROR('no free location for %s', 16, 1, @Barcode); RETURN; END
    INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, InitialQTY, CreatedOn, CreatedBy)
    VALUES (@Barcode, @Loc, 7, 0, 0, GETDATE(), CASE WHEN @Totes = 0 THEN 2 ELSE 1 END, CASE WHEN @Totes = 0 THEN 0 ELSE 1 END, @Initial, GETDATE(), 1);
    SET @HU = SCOPE_IDENTITY(); UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
    IF @Totes = 0   -- tote stored on its own (DMS)
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                                PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
        VALUES (@HU, 605, CONCAT('B', @Expiry), '2026-01-01', @Expiry, DATEADD(MONTH, -1, @Expiry), @Expiry, @Qty, 1, @Qty, @Qty, 0, 0, @Qty, GETDATE(), 1);
    WHILE @t <= @Totes
    BEGIN
        INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
        VALUES (CONCAT(@Barcode, '-T', @t), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
        SET @Tote = SCOPE_IDENTITY();
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                                PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
        VALUES (@Tote, 605, CONCAT('B', @Expiry), '2026-01-01', @Expiry, DATEADD(MONTH, -1, @Expiry), @Expiry, @Qty, 1, @Qty, @Qty, 0, 0, @Qty, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
DECLARE @HAT VARCHAR(25) = (SELECT TOP 1 StoreOutRequestType FROM ASRS_Master_StoreOutRequestType WHERE IsHATransfer = 1 AND IsActive = 1);
DECLARE @A INT = (SELECT SKUMovingCategoryId FROM ASRS_Master_SKUMovingCategory WHERE MovingCategory = 'A'),
        @B INT = (SELECT SKUMovingCategoryId FROM ASRS_Master_SKUMovingCategory WHERE MovingCategory = 'B');
DECLARE @R TABLE (CaseId VARCHAR(4), Unit VARCHAR(50), AllocQty INT, AllocOrder INT);
DECLARE @W0 INT, @W1 INT;
CREATE TABLE #HM_CheckLines (LineKey BIGINT, SKUId INT, Batch VARCHAR(50), Qty INT, RequestType VARCHAR(25), Freshness VARCHAR(12), Seq INT);
CREATE TABLE #HM_CheckExclude (HUEntryId BIGINT);
CREATE TABLE #HM_CheckResult (LineKey BIGINT, HUEntryId BIGINT, HUBarcode VARCHAR(50), AllocQty INT, UnitQty INT, [Level] INT, AllocOrder INT);
BEGIN TRAN;
-- (suite, 14-12-2026) data drift: on V3 the DEF 4D source-zone rows (HA rank 2, bulk rank 3) have Ref_SKUMovingCategoryId NULL
-- (M07-F02_DEF_SourceZone_SiteValues.sql sets them to class A). Set the site values here, inside the transaction, so the test checks the engine rule.
UPDATE ASRS_StoreOut_RequestType_SourceZone SET Ref_SKUMovingCategoryId = @A
WHERE StoreOutRequestType = 'DEF' AND PhysicalZoneId = 1 AND IsActive = 1 AND Ref_SKUMovingCategoryId IS NULL;
-- other stock of SKU 605 out of the way (fixture pallets): excluded in every case
INSERT #HM_CheckExclude SELECT DISTINCT UC.RootHUEntryId FROM ASRS_View_SO_UnitContent UC WHERE UC.Ref_SKUId = 605;
EXEC #M_Unit 'ZZF2-D1', 2, 0, 0, 30, 30, '2028-06-01';
EXEC #M_Unit 'ZZF2-H1', 1, 4, 2, 50, 100, '2028-05-01';
EXEC #M_Unit 'ZZF2-B1', 1, 0, 2, 50, 100, '2028-01-01';
EXEC #M_Unit 'ZZF2-B2', 1, 0, 1, 50, 100, '2028-01-01';
EXEC #M_Unit 'ZZF2-B3', 1, 0, 1, 50, 100, '2028-02-01';
SELECT @W0 = (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking) + (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking_HUAllocation) + (SELECT COUNT(*) FROM ASRS_StoreOutOrder_HUReserved);

UPDATE ASRS_Master_SKU SET Ref_SKUMovingCategoryId = @A WHERE SKUId = 605;
-- M1
INSERT #HM_CheckLines VALUES (1, 605, NULL, 120, 'DEF', NULL, 1);
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'M1', HUBarcode, AllocQty, AllocOrder FROM #HM_CheckResult;
-- M2
DELETE #HM_CheckResult; UPDATE #HM_CheckLines SET Qty = 330;
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'M2', HUBarcode, AllocQty, AllocOrder FROM #HM_CheckResult;
-- M3
DELETE #HM_CheckResult; UPDATE #HM_CheckLines SET Qty = 50;
INSERT #HM_CheckExclude SELECT HUEntryId FROM HU_Entry WHERE HUBarcode IN ('ZZF2-D1', 'ZZF2-H1');
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'M3', HUBarcode, AllocQty, AllocOrder FROM #HM_CheckResult;
-- M4
DELETE #HM_CheckResult; INSERT #HM_CheckExclude SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'ZZF2-B2';
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'M4', HUBarcode, AllocQty, AllocOrder FROM #HM_CheckResult;
-- M5
DELETE #HM_CheckResult; DELETE #HM_CheckExclude WHERE HUEntryId IN (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode LIKE 'ZZF2-%');
UPDATE #HM_CheckLines SET Qty = 120; UPDATE ASRS_Master_SKU SET Ref_SKUMovingCategoryId = @B WHERE SKUId = 605;
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'M5', HUBarcode, AllocQty, AllocOrder FROM #HM_CheckResult;
-- M6
DELETE #HM_CheckResult; UPDATE ASRS_Master_SKU SET Ref_SKUMovingCategoryId = (SELECT SKUMovingCategoryId FROM ASRS_Master_SKUMovingCategory WHERE MovingCategory = 'D') WHERE SKUId = 605;
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'M6', HUBarcode, AllocQty, AllocOrder FROM #HM_CheckResult;
-- M7
DELETE #HM_CheckResult; UPDATE ASRS_Master_SKU SET Ref_SKUMovingCategoryId = @A WHERE SKUId = 605;
UPDATE #HM_CheckLines SET Qty = 100, RequestType = @HAT;
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'M7', HUBarcode, AllocQty, AllocOrder FROM #HM_CheckResult;
-- M8
DELETE #HM_CheckResult; UPDATE #HM_CheckLines SET Qty = 180, RequestType = 'DEF';
EXEC #M_Unit 'ZZF2-D2', 2, 0, 0, 30, 30, '2027-12-15';
EXEC #M_Unit 'ZZF2-H2', 1, 4, 2, 50, 100, '2027-12-15';
EXEC #M_Unit 'ZZF2-X2', 1, 0, 1, 50, 100, '2027-12-15';
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'M8', HUBarcode, AllocQty, AllocOrder FROM #HM_CheckResult;

SELECT @W1 = (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking) + (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking_HUAllocation) + (SELECT COUNT(*) FROM ASRS_StoreOutOrder_HUReserved);
IF @@TRANCOUNT > 0 ROLLBACK;
PRINT '=== Expect: M1 B2 50, B1 70 | M2 B2 50, B1 100, B3 50, H1 100, D1 30 | M3 B2 50 | M4 B1 50 | M5 D1 30 | M6 D1 30 | M7 B2 50, B1 50 | M8 D2 30, H2 100, X2 50 | written 0';
SELECT * FROM @R ORDER BY CaseId, AllocOrder;
SELECT @W1 - @W0 AS MarkingRowsWritten,
       CASE WHEN EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZF2-%') THEN 'LEFTOVER TEST DATA' ELSE 'clean: nothing left' END AS AfterRollback;
DECLARE @M1 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(REPLACE(Unit, 'ZZF2-', ''), ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'M1');
DECLARE @M2 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(REPLACE(Unit, 'ZZF2-', ''), ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'M2');
DECLARE @M3 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(REPLACE(Unit, 'ZZF2-', ''), ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'M3');
DECLARE @M4 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(REPLACE(Unit, 'ZZF2-', ''), ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'M4');
DECLARE @M5 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(REPLACE(Unit, 'ZZF2-', ''), ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'M5');
DECLARE @M6 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(REPLACE(Unit, 'ZZF2-', ''), ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'M6');
DECLARE @M7 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(REPLACE(Unit, 'ZZF2-', ''), ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'M7');
DECLARE @M8 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(REPLACE(Unit, 'ZZF2-', ''), ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'M8');
DECLARE @Written INT = @W1 - @W0, @Leftover INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZF2-%');
EXEC #TS_Check 'M1 class A DEF 120 -> earliest expiry first', 'B2:50,B1:70', @M1;
EXEC #TS_Check 'M2 class A DEF 330 -> by expiry', 'B2:50,B1:100,B3:50,H1:100,D1:30', @M2;
EXEC #TS_Check 'M3 D1+H1 out -> partial first at equal expiry', 'B2:50', @M3;
EXEC #TS_Check 'M4 D1+H1+B2 out -> earlier expiry over partial', 'B1:50', @M4;
EXEC #TS_Check 'M5 class B -> DMS only (short 90)', 'D1:30', @M5;
EXEC #TS_Check 'M6 class D -> DMS only', 'D1:30', @M6;
EXEC #TS_Check 'M7 class A HAT 100 -> bulk, partial first', 'B2:50,B1:50', @M7;
EXEC #TS_Check 'M8 equal expiry -> zone decides over partial', 'D2:30,H2:100,X2:50', @M8;
EXEC #TS_Check 'check mode writes no marking rows', 0, @Written;
EXEC #TS_Check 'no test data left after rollback', 0, @Leftover;
GO
:r _common\_end.sql
