-- Test    : Refilled DMS tote waits for the SAP store-in confirmation like every inward type (exemption removed 30-11)
-- Area    : dms_repl
-- Type    : ROLLBACK
-- Ref     : M05-F03 (on hold; SQL\V3\M05-F03_Revert_DMS_SAP_Exempt.sql)
-- Owner   : Abhijeet            Created: 26-11-2026
-- Was     : tests\v3\test_v3_m05f03_refill_tote.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test M05-F03 (refilled DMS tote blocked until SAP confirms) - solved by the store-in team's M04-F02 (26-Nov)?
   Rule StoreOutERPPendingExemptInwardTypes = 'DMS Replenishment': HUs of that inward type do not wait for the SAP
   store-in acknowledgement (ASRS_View_SO_StockHU, ASRS_StoreOUT_Wave_HUMarking_HUBarcodes).
   V3 test copy only, one transaction ROLLED BACK (nothing kept). Engine in check mode (writes nothing).
   Unit: a stored DMS tote (zone 2) whose SI row in ASRS_HUEntry_Stagging is still unconfirmed (ERP_UpdateFlag 0/1).
     R1 normal inward type (Fresh Stock)   -> view NOT_AVAILABLE / ERP_PENDING, DEF check allocates 0 from it
     R2 inward type 'DMS Replenishment'    -> view AVAILABLE, DEF check allocates from it
   30-11-2026: rule cleared (SAP point on hold, all inward types wait) -> expected R2 also NOT_AVAILABLE / ERP_PENDING, alloc 0.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
DECLARE @DEF VARCHAR(25) = 'DEF',
        @Refill INT = (SELECT InwardTypeId FROM ASRS_Master_InwardType WHERE InwardType = 'DMS Replenishment'),
        @Fresh  INT = (SELECT InwardTypeId FROM ASRS_Master_InwardType WHERE InwardType = 'Fresh Stock'),
        @HU BIGINT, @SKU INT, @Qty INT, @OldType INT;
DECLARE @R TABLE (CaseId VARCHAR(3), InwardType VARCHAR(30), StockState VARCHAR(20), Reason VARCHAR(30), ExemptFn INT,
                  LineQty INT, AllocFromTote INT);
CREATE TABLE #HM_CheckLines (LineKey BIGINT, SKUId INT, Batch VARCHAR(50), Qty INT, RequestType VARCHAR(25), Freshness VARCHAR(12), Seq INT);
CREATE TABLE #HM_CheckExclude (HUEntryId BIGINT);
CREATE TABLE #HM_CheckResult (LineKey BIGINT, HUEntryId BIGINT, HUBarcode VARCHAR(50), AllocQty INT, UnitQty INT, [Level] INT, AllocOrder INT);

-- a stored DMS tote with an unconfirmed SAP store-in row
SELECT TOP 1 @HU = V.RootHUEntryId, @SKU = V.Ref_SKUId, @Qty = V.Qty
FROM ASRS_View_SO_StockHU V
WHERE V.PhysicalZoneId = '2' AND V.Reason = 'ERP_PENDING'
  AND EXISTS (SELECT 1 FROM ASRS_HUEntry_Stagging HS WHERE HS.HUEntryId = V.RootHUEntryId AND HS.TransactionType = 'SI' AND HS.ERP_UpdateFlag IN (0, 1))
ORDER BY V.RootHUEntryId;
-- suite: SI rows of the unit before the test (V3 has units that already wait for SAP, then nothing is added)
DECLARE @Stg0 INT = (SELECT COUNT(*) FROM ASRS_HUEntry_Stagging WHERE HUEntryId = @HU AND TransactionType = 'SI');
BEGIN TRAN;
-- 30-11-2026: none on this copy -> take a stored DMS tote and add an unconfirmed SI row (inside the rolled-back transaction)
IF @HU IS NULL
BEGIN
    SELECT TOP 1 @HU = V.RootHUEntryId, @SKU = V.Ref_SKUId, @Qty = V.Qty FROM ASRS_View_SO_StockHU V
    WHERE V.StockState = 'AVAILABLE' AND V.Qty > 0 ORDER BY CASE WHEN V.PhysicalZoneId = '2' THEN 0 ELSE 1 END, V.RootHUEntryId;   -- DMS first; SAP wait is by inward type, not zone
        SET @Stg0 = (SELECT COUNT(*) FROM ASRS_HUEntry_Stagging WHERE HUEntryId = @HU AND TransactionType = 'SI');
IF @HU IS NOT NULL INSERT INTO ASRS_HUEntry_Stagging (HUEntryId, TransactionType, ERP_UpdateFlag) VALUES (@HU, 'SI', 0);
END
IF @HU IS NULL BEGIN ROLLBACK; RAISERROR('No stored unit found on this copy.', 16, 1); RETURN; END
SELECT @OldType = Ref_InwardTypeId FROM HU_Entry WHERE HUEntryId = @HU;
PRINT CONCAT('Unit HU ', @HU, ', SKU ', @SKU, ', qty ', @Qty, ', inward type now ', @OldType);

-- R1 normal tote (Fresh Stock)
UPDATE HU_Entry SET Ref_InwardTypeId = @Fresh WHERE HUEntryId = @HU;
DELETE #HM_CheckLines; DELETE #HM_CheckResult;
INSERT #HM_CheckLines VALUES (1, @SKU, NULL, @Qty, @DEF, NULL, 1);
INSERT #HM_CheckExclude SELECT V.RootHUEntryId FROM ASRS_View_SO_StockHU V WHERE V.Ref_SKUId = @SKU AND V.RootHUEntryId <> @HU;  -- only this tote counts
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'R1', 'Fresh Stock', V.StockState, V.Reason, dbo.ASRS_fn_HU_InwardTypeInRule(@HU, 'StoreOutERPPendingExemptInwardTypes'),
                 @Qty, ISNULL((SELECT SUM(AllocQty) FROM #HM_CheckResult WHERE HUEntryId = @HU), 0)
FROM ASRS_View_SO_StockHU V WHERE V.RootHUEntryId = @HU;

-- R2 refill tote (DMS Replenishment)
UPDATE HU_Entry SET Ref_InwardTypeId = @Refill WHERE HUEntryId = @HU;
DELETE #HM_CheckResult;
EXEC dbo.ASRS_StoreOUT_Wave_HUMarking_SetBased @UserId = 1, @CheckOnly = 1;
INSERT @R SELECT 'R2', 'DMS Replenishment', V.StockState, V.Reason, dbo.ASRS_fn_HU_InwardTypeInRule(@HU, 'StoreOutERPPendingExemptInwardTypes'),
                 @Qty, ISNULL((SELECT SUM(AllocQty) FROM #HM_CheckResult WHERE HUEntryId = @HU), 0)
FROM ASRS_View_SO_StockHU V WHERE V.RootHUEntryId = @HU;
IF @@TRANCOUNT > 0 ROLLBACK;

SELECT * FROM @R ORDER BY CaseId;
SELECT CASE WHEN ISNULL((SELECT Ref_InwardTypeId FROM HU_Entry WHERE HUEntryId = @HU), -1) = ISNULL(@OldType, -1) AND NOT EXISTS (SELECT 1 FROM ASRS_HUEntry_Stagging WHERE HUEntryId = @HU AND TransactionType = 'SI' AND ERP_UpdateFlag = 0) THEN 'clean: inward type back as before' ELSE 'NOT ROLLED BACK' END AS AfterRollback;
DECLARE @V NVARCHAR(400), @N INT;
SET @V = (SELECT CONCAT(StockState, '/', Reason, ' alloc ', AllocFromTote) FROM @R WHERE CaseId = 'R1');
EXEC #TS_Check 'R1 Fresh Stock tote waiting for SAP -> not available, DEF allocates 0', 'NOT_AVAILABLE/ERP_PENDING alloc 0', @V;
SET @V = (SELECT CONCAT(StockState, '/', Reason, ' alloc ', AllocFromTote, ' exempt ', ExemptFn) FROM @R WHERE CaseId = 'R2');
EXEC #TS_Check 'R2 DMS Replenishment tote also waits for SAP (rule cleared 30-11)', 'NOT_AVAILABLE/ERP_PENDING alloc 0 exempt 0', @V;
SET @N = CASE WHEN ISNULL((SELECT Ref_InwardTypeId FROM HU_Entry WHERE HUEntryId = @HU), -1) = ISNULL(@OldType, -1)
               AND (SELECT COUNT(*) FROM ASRS_HUEntry_Stagging WHERE HUEntryId = @HU AND TransactionType = 'SI') = @Stg0 THEN 0 ELSE 1 END;
EXEC #TS_Check 'rolled back: inward type and SI rows as before', 0, @N, 'the AfterRollback SELECT above says NOT ROLLED BACK when the unit had its own unconfirmed SI row before the test';
GO
:r _common\_end.sql
