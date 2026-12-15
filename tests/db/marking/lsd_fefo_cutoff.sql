-- Test    : FEFO and the expired cut-off use the Last Sellable Date (HU_Article.NearByExpDate) in marking, Observer fit check and stock check
-- Area    : marking
-- Type    : ROLLBACK
-- Ref     : LSD 14-Dec (SQL\V3\LSD_FEFO_and_Cutoff.sql)
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\v3\test_v3_lsd.sql
/* Test: LSD (SQL\V3\LSD_FEFO_and_Cutoff.sql) - FEFO on the Last Sellable Date + LSD as expired cut-off.
   V3 test copy only, ALWAYS rolled back. Run before and after deploying the file (old vs new).
   Pallets SKU 605 (class A), 1 tote x 100 each, all in bulk (logical zone none), other stock excluded (#HM_CheckExclude):
     ZZLSD-A  batch LA  expiry 2027-06-01  LSD 2027-03-01   (later expiry, EARLIER LSD)
     ZZLSD-B  batch LB  expiry 2027-04-01  LSD 2027-04-01   (earlier expiry, later LSD)
     ZZLSD-C  batch LC  expiry 2027-06-01  LSD 2026-12-01   (past its LSD, not expired)
   Expected NEW (old in brackets):
   L1 DEF  100 -> A                     (old: B)
   L2 DMSR 100 -> A                     (old: B)
   L3 HAT  100 -> A                     (old: B)
   L4 DEF  300 (default freshness) -> A + B = 200, C refused, short 100  (old: B, A, C = 300)
   L5 DEF batch LC, freshness EXPIRED -> C 100           (old: 0, C not expired)
   L6 DEF batch LC, freshness FRESH   -> 0               (old: 0)
   L7 DEF batch LC, freshness NEAREXPIRY -> 0            (old: C 100)
   F1 Observer fit check (ASRS_fn_SO_UnitFitsLine) pallet C, default line -> no fit   (old: fits)
   F2 same, EXPIRED line -> fits                                                        (old: no fit)
   S1 stock check QUERY batch LC default line -> Available 0, reason EXPIRED            (old: Available 100)
   S2 stock check QUERY HU barcode ZZLSD-C (not checked for freshness) -> available     (old: same) */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #L_Pallet @Barcode VARCHAR(40), @Batch VARCHAR(20), @Expiry DATE, @Lsd DATE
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
                            PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
    VALUES (@Tote, 605, @Batch, '2026-11-01', @Expiry, @Lsd, @Expiry, 100, 1, 100, 100, 0, 0, 100, GETDATE(), 1);
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
DECLARE @R TABLE (CaseId VARCHAR(4), Pallet VARCHAR(50), AllocQty INT, AllocOrder INT);
DECLARE @F TABLE (CaseId VARCHAR(4), Fits VARCHAR(10));
DECLARE @HAT VARCHAR(25) = (SELECT TOP 1 StoreOutRequestType FROM ASRS_Master_StoreOutRequestType WHERE IsHATransfer = 1 AND IsActive = 1);
DECLARE @Item BIGINT, @HUC BIGINT, @W0 INT, @W1 INT;
CREATE TABLE #HM_CheckLines (LineKey BIGINT, SKUId INT, Batch VARCHAR(50), Qty INT, RequestType VARCHAR(25), Freshness VARCHAR(12), Seq INT);
CREATE TABLE #HM_CheckExclude (HUEntryId BIGINT);
CREATE TABLE #HM_CheckResult (LineKey BIGINT, HUEntryId BIGINT, HUBarcode VARCHAR(50), AllocQty INT, UnitQty INT, [Level] INT, AllocOrder INT);
BEGIN TRAN;
EXEC #L_Pallet 'ZZLSD-A', 'LA', '2027-06-01', '2027-03-01';
EXEC #L_Pallet 'ZZLSD-B', 'LB', '2027-04-01', '2027-04-01';
EXEC #L_Pallet 'ZZLSD-C', 'LC', '2027-06-01', '2026-12-01';
INSERT #HM_CheckExclude SELECT HUEntryId FROM HU_Entry WHERE HUBarcode NOT LIKE 'ZZLSD-%' AND ParentHUEntryId IS NULL;
SELECT @W0 = (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking) + (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking_HUAllocation);

DECLARE @Cases TABLE (Id VARCHAR(4), Batch VARCHAR(10), Qty INT, RT VARCHAR(25), Fr VARCHAR(12));
INSERT @Cases VALUES ('L1', NULL, 100, 'DEF', NULL), ('L2', NULL, 100, 'DMSR', NULL), ('L3', NULL, 100, @HAT, NULL),
                     ('L4', NULL, 300, 'DEF', NULL), ('L5', 'LC', 100, 'DEF', 'EXPIRED'), ('L6', 'LC', 100, 'DEF', 'FRESH'),
                     ('L7', 'LC', 100, 'DEF', 'NEAREXPIRY');
DECLARE @Id VARCHAR(4);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Id FROM @Cases;
OPEN c; FETCH NEXT FROM c INTO @Id;
WHILE @@FETCH_STATUS = 0
BEGIN
    DELETE #HM_CheckLines; DELETE #HM_CheckResult;
    INSERT #HM_CheckLines SELECT 1, 605, Batch, Qty, RT, Fr, 1 FROM @Cases WHERE Id = @Id;
    EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
    INSERT @R SELECT @Id, HUBarcode, AllocQty, AllocOrder FROM #HM_CheckResult;
    IF NOT EXISTS (SELECT 1 FROM #HM_CheckResult) INSERT @R VALUES (@Id, '(none)', 0, NULL);
    FETCH NEXT FROM c INTO @Id;
END
CLOSE c; DEALLOCATE c;
SELECT @W1 = (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking) + (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking_HUAllocation);

-- F1 / F2: Observer fit check on an existing order line, set to SKU 605 inside this transaction
SELECT @HUC = HUEntryId FROM HU_Entry WHERE HUBarcode = 'ZZLSD-C';
SELECT TOP 1 @Item = StoreOutOrderItemId FROM ASRS_StoreOut_OrderItem ORDER BY StoreOutOrderItemId;
UPDATE ASRS_StoreOut_OrderItem SET Ref_SKUId = 605, BatchId = NULL, IsHold = 0, HoldTypeId = NULL, Ref_HoldId = NULL, MRP = NULL,
       CustomField1 = NULL, CustomField2 = NULL, CustomField3 = NULL, CustomField4 = NULL, CustomField5 = NULL, FreshnessRequirement = NULL
WHERE StoreOutOrderItemId = @Item;
INSERT @F SELECT 'F1', CASE WHEN EXISTS (SELECT 1 FROM dbo.ASRS_fn_SO_UnitFitsLine(@HUC, @Item, NULL)) THEN 'fits' ELSE 'no fit' END;
UPDATE ASRS_StoreOut_OrderItem SET FreshnessRequirement = 'EXPIRED' WHERE StoreOutOrderItemId = @Item;
INSERT @F SELECT 'F2', CASE WHEN EXISTS (SELECT 1 FROM dbo.ASRS_fn_SO_UnitFitsLine(@HUC, @Item, NULL)) THEN 'fits' ELSE 'no fit' END;

PRINT '=== Expect NEW: L1 A | L2 A | L3 A | L4 A, B (200; C refused) | L5 C | L6 none | L7 none | F1 no fit | F2 fits | written 0';
PRINT '=== (OLD: L1 B | L2 B | L3 B | L4 B, A, C | L5 none | L6 none | L7 C | F1 fits | F2 no fit)';
SELECT * FROM @R ORDER BY CaseId, AllocOrder;
SELECT * FROM @F;
SELECT @W1 - @W0 AS MarkingRowsWritten;

-- S1 / S2: stock check (QUERY, no log)
-- (suite) a caller's #SO_StockCheck (same columns as the procedure's own table) is filled by the stock check, so the result can be read
CREATE TABLE #SO_StockCheck
(
    LineId int IDENTITY(1,1) PRIMARY KEY, StoreOutOrderId bigint NULL, StoreOutOrderItemId bigint NULL, HostOrderId varchar(50) NULL,
    LineSeq int NULL, RequestType varchar(25) NULL, Ref_SKUId int NULL, SKU varchar(30) NULL, BatchId varchar(50) NULL,
    IsHUQty bit NULL, HUBarcode varchar(60) NULL, IsHold bit NULL, Ref_HoldId bigint NULL, HoldTypeId int NULL,
    Freshness varchar(12) NULL, RequiredQty int NULL,
    OnHandQty int NULL, NotAvailableQty int NULL, BookedQty int NULL, IncomingQty int NULL, AvailableQty int NULL,
    OpenOrderQty int NULL, AllocatedQty int NULL, ShortQty int NULL, LineStatus varchar(10) NULL, Reason varchar(300) NULL
);
DECLARE @S1Avail INT, @S1Reason VARCHAR(300), @S1Exp VARCHAR(300), @S2Avail INT;
PRINT '=== S1 stock check batch LC default line: NEW Available 0 / EXPIRED (OLD Available 100)';
EXEC dbo.ASRS_StoreOUT_Stock_Check @Mode = 'QUERY', @Log = 0, @LinesJson = N'[{"SKU":"000420360","Batch":"LC","Qty":100,"RequestType":"DEF"}]';
SELECT @S1Avail = AvailableQty, @S1Reason = Reason FROM #SO_StockCheck;
SELECT * FROM #SO_StockCheck;
DELETE #SO_StockCheck;
PRINT '=== S2 stock check HU barcode ZZLSD-C: available in both';
EXEC dbo.ASRS_StoreOUT_Stock_Check @Mode = 'QUERY', @Log = 0, @LinesJson = N'[{"HUBarcode":"ZZLSD-C","Qty":1,"IsHUQty":1,"RequestType":"DEF"}]';
SELECT @S2Avail = AvailableQty FROM #SO_StockCheck;
SELECT * FROM #SO_StockCheck;
SET @S1Exp = CASE WHEN @S1Reason LIKE '%EXPIRED%' THEN 'EXPIRED' ELSE ISNULL(@S1Reason, '(none)') END;

IF @@TRANCOUNT > 0 ROLLBACK;
SELECT CASE WHEN EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZLSD-%') THEN 'LEFTOVER TEST DATA' ELSE 'clean: nothing left' END AS AfterRollback;

DECLARE @L1 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'L1');
DECLARE @L2 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'L2');
DECLARE @L3 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'L3');
DECLARE @L4 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'L4');
DECLARE @L5 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'L5');
DECLARE @L6 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'L6');
DECLARE @L7 NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(Pallet, ':', AllocQty), ',') WITHIN GROUP (ORDER BY AllocOrder) FROM @R WHERE CaseId = 'L7');
DECLARE @F1 VARCHAR(10) = (SELECT Fits FROM @F WHERE CaseId = 'F1'), @F2 VARCHAR(10) = (SELECT Fits FROM @F WHERE CaseId = 'F2');
DECLARE @Written INT = @W1 - @W0, @Leftover INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZLSD-%');
DECLARE @S2Ok VARCHAR(20) = CASE WHEN @S2Avail >= 1 THEN 'available' ELSE CONCAT('available=', ISNULL(@S2Avail, -1)) END;
EXEC #TS_Check 'L1 DEF 100 -> A (earliest LSD)', 'ZZLSD-A:100', @L1;
EXEC #TS_Check 'L2 DMSR 100 -> A', 'ZZLSD-A:100', @L2;
EXEC #TS_Check 'L3 HAT 100 -> A', 'ZZLSD-A:100', @L3;
EXEC #TS_Check 'L4 DEF 300 -> A + B, C refused (past LSD)', 'ZZLSD-A:100,ZZLSD-B:100', @L4;
EXEC #TS_Check 'L5 batch LC EXPIRED line -> C', 'ZZLSD-C:100', @L5;
EXEC #TS_Check 'L6 batch LC FRESH line -> none', '(none):0', @L6;
EXEC #TS_Check 'L7 batch LC NEAREXPIRY line -> none', '(none):0', @L7;
EXEC #TS_Check 'F1 fit check pallet C, default line -> no fit', 'no fit', @F1;
EXEC #TS_Check 'F2 fit check pallet C, EXPIRED line -> fits', 'fits', @F2;
EXEC #TS_Check 'check mode writes no marking rows', 0, @Written;
EXEC #TS_Check 'S1 stock check batch LC -> Available 0', 0, @S1Avail;
EXEC #TS_Check 'S1 stock check batch LC -> reason EXPIRED', 'EXPIRED', @S1Exp, @S1Reason;
EXEC #TS_Check 'S2 stock check HU barcode ZZLSD-C -> available', 'available', @S2Ok;
EXEC #TS_Check 'no test data left after rollback', 0, @Leftover;
GO
:r _common\_end.sql
