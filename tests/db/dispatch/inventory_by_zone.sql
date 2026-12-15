-- Test    : Inventory by zone view (ASRS_View_Inventory_Zone): storage 4D / DMS, GTP, in transit to DMS, PTL; total of the test units constant over tote picks
-- Area    : dispatch
-- Type    : ROLLBACK
-- Ref     : review M11-B06
-- Owner   : Abhijeet            Created: 27-11-2026
-- Was     : tests\v3\test_v3_m11b06_inventory_zone.sql
/* =====================================================================================
   Test M11-B06 view ASRS_View_Inventory_Zone (27-Nov-2026). V3 test copy only, one transaction ROLLED BACK.
   Test units (barcodes ZZT6B*, SKU BLK_SKU_A01, 10 eaches per tote):
     P1 4D pallet, 3 totes, stored           -> STORAGE 4D   Available 30
     P2 4D pallet, 2 totes, on hold          -> STORAGE 4D   Blocked ON_HOLD 20
     P4 4D pallet, 2 totes, marked (RO)      -> STORAGE 4D   Allocated MARKED 20
     D1 DMS tote (articles on the tote)      -> STORAGE DMS  Available 10
     P3 pallet, 3 totes, out at GTP (OP)     -> GTP Allocated 30
   Step 2: real tote pick (ASRS_ChildHUPicking_Confirmation) of P3 tote 1 -> tote RG zone 4 = IN_TRANSIT_DMS Blocked 10, GTP 20
   Step 3: tote 2 picked and set OP (= what M11-B02 will do)              -> PTL Picked 10, GTP 10
   Each step: total of the test units must stay 110.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
DECLARE @R TABLE (Step INT, Area VARCHAR(20), ZoneName VARCHAR(50), HUBarcode VARCHAR(50), HUStatus VARCHAR(5), SBXStatus VARCHAR(10), Reason VARCHAR(40), Qty INT);
DECLARE @P BIGINT, @L VARCHAR(30), @P3 BIGINT, @Loc VARCHAR(50), @E NVARCHAR(2000), @Pick NVARCHAR(400);

BEGIN TRAN;
BEGIN TRY
    EXEC dbo.ZZTEST_HM21_Pallet @Barcode = 'ZZT6B-P1', @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P OUTPUT, @Loc = @L OUTPUT;
    EXEC dbo.ZZTEST_HM21_Pallet @Barcode = 'ZZT6B-P2', @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P OUTPUT, @Loc = @L OUTPUT;
    UPDATE dbo.HU_Entry SET IsHold = 1 WHERE HUEntryId = @P;
    EXEC dbo.ZZTEST_HM21_Pallet @Barcode = 'ZZT6B-P4', @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P OUTPUT, @Loc = @L OUTPUT;
    UPDATE dbo.HU_Entry SET Ref_StatusId = dbo.ASRS_StatusId_Get('RO') WHERE HUEntryId = @P;
    EXEC dbo.ZZTEST_HM21_Pallet @Barcode = 'ZZT6B-D1', @Totes = '[{"S":8061,"Q":10}]', @NoChild = 1, @Id = @P OUTPUT, @Loc = @L OUTPUT;
    SELECT TOP 1 @Loc = SL.LocationId FROM dbo.ASRS_StorageLocation SL
    WHERE SL.[Zone] = 2 AND SL.Ref_HUEntryId IS NULL AND SL.Ref_LocationConfigStatusId = 26 ORDER BY SL.Id;
    EXEC dbo.ZZTEST_11_Place @P, @Loc;
    -- P3: pallet taken out of storage to the GTP station (OP, zone 3)
    EXEC dbo.ZZTEST_HM21_Pallet @Barcode = 'ZZT6B-P3', @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P3 OUTPUT, @Loc = @L OUTPUT;
    UPDATE dbo.ASRS_StorageLocation SET Ref_HUEntryId = NULL, Ref_InventoryStatusId = 21 WHERE Ref_HUEntryId = @P3;
    UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.RootHUEntryId = @P3;   -- tote pick needs eaches / case size (test helper does not fill them)
    UPDATE dbo.HU_Entry SET Ref_StatusId = dbo.ASRS_StatusId_Get('OP'), Ref_Current_PhysicalZone = 3, StorageLocation = NULL WHERE HUEntryId = @P3;

    INSERT @R SELECT 1, Area, ZoneName, HUBarcode, HUStatus, SBXStatus, Reason, Qty FROM dbo.ASRS_View_Inventory_Zone WHERE HUBarcode LIKE 'ZZT6B%';

    -- step 2: real tote pick of P3 tote 1
    EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = N'{"HUBarcode":"ZZT6B-P3T1","UserId":1,"StationId":3}';   -- returns its own result row
    SELECT @Pick = CONCAT('tote 1 after pick: status ', S.[Status], ', zone ', H.Ref_Current_PhysicalZone, ', parent ', ISNULL(CAST(H.ParentHUEntryId AS VARCHAR(20)), 'none'))
    FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId WHERE H.HUBarcode = 'ZZT6B-P3T1';
    INSERT @R SELECT 2, Area, ZoneName, HUBarcode, HUStatus, SBXStatus, Reason, Qty FROM dbo.ASRS_View_Inventory_Zone WHERE HUBarcode LIKE 'ZZT6B%';

    -- step 3: tote 2 picked, then OP as M11-B02 will do for a dispatch tote
    EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = N'{"HUBarcode":"ZZT6B-P3T2","UserId":1,"StationId":3}';
    UPDATE dbo.HU_Entry SET Ref_StatusId = dbo.ASRS_StatusId_Get('OP') WHERE HUBarcode = 'ZZT6B-P3T2';
    INSERT @R SELECT 3, Area, ZoneName, HUBarcode, HUStatus, SBXStatus, Reason, Qty FROM dbo.ASRS_View_Inventory_Zone WHERE HUBarcode LIKE 'ZZT6B%';
END TRY
BEGIN CATCH
    SET @E = CONCAT('ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ':', ERROR_LINE(), ' ', ERROR_MESSAGE());
END CATCH
WHILE @@TRANCOUNT > 0 ROLLBACK;

IF @E IS NOT NULL SELECT @E AS Error;
SELECT @Pick AS TotePick;
SELECT Step, Area, ZoneName, HUBarcode, HUStatus, SBXStatus, Reason, Qty FROM @R ORDER BY Step, Area, HUBarcode;
SELECT Step, Area, SBXStatus, SUM(Qty) AS Qty FROM @R GROUP BY Step, Area, SBXStatus ORDER BY Step, Area, SBXStatus;
SELECT Step, SUM(Qty) AS TotalQty, CASE WHEN SUM(Qty) = 110 THEN 'OK' ELSE 'WRONG' END AS Check110 FROM @R GROUP BY Step ORDER BY Step;
SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZT6B%') THEN 'NOT ROLLED BACK' ELSE 'clean: test data rolled back' END AS AfterRollback;
-- per step: "Area[ 4D|DMS] SBXStatus qty" summed, sorted
DECLARE @K TABLE (Step INT, K VARCHAR(60));
INSERT @K SELECT Step, CONCAT(Area, CASE WHEN Area = 'STORAGE' THEN CASE WHEN ZoneName LIKE '%DMS%' THEN ' DMS' ELSE ' 4D' END ELSE '' END, ' ', SBXStatus, ' ', SUM(Qty))
FROM @R GROUP BY Step, Area, CASE WHEN Area = 'STORAGE' THEN CASE WHEN ZoneName LIKE '%DMS%' THEN ' DMS' ELSE ' 4D' END ELSE '' END, SBXStatus;
DECLARE @S1 VARCHAR(400) = (SELECT STRING_AGG(K, ',') WITHIN GROUP (ORDER BY K) FROM @K WHERE Step = 1),
        @S2 VARCHAR(400) = (SELECT STRING_AGG(K, ',') WITHIN GROUP (ORDER BY K) FROM @K WHERE Step = 2),
        @S3 VARCHAR(400) = (SELECT STRING_AGG(K, ',') WITHIN GROUP (ORDER BY K) FROM @K WHERE Step = 3),
        @T1 INT = (SELECT SUM(Qty) FROM @R WHERE Step = 1), @T2 INT = (SELECT SUM(Qty) FROM @R WHERE Step = 2), @T3 INT = (SELECT SUM(Qty) FROM @R WHERE Step = 3),
        @Left INT = (SELECT COUNT(*) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZT6B%');
EXEC #TS_Check '1 stored / hold / marked / DMS tote / pallet at GTP', 'GTP Allocated 30,STORAGE 4D Allocated 20,STORAGE 4D Available 30,STORAGE 4D Blocked 20,STORAGE DMS Available 10', @S1, @E;
EXEC #TS_Check '2 tote 1 picked -> in transit to DMS 10, GTP 20', 'GTP Allocated 20,IN_TRANSIT_DMS Blocked 10,STORAGE 4D Allocated 20,STORAGE 4D Available 30,STORAGE 4D Blocked 20,STORAGE DMS Available 10', @S2, @Pick;
EXEC #TS_Check '3 tote 2 picked + OP -> PTL 10, GTP 10', 'GTP Allocated 10,IN_TRANSIT_DMS Blocked 10,PTL Picked 10,STORAGE 4D Allocated 20,STORAGE 4D Available 30,STORAGE 4D Blocked 20,STORAGE DMS Available 10', @S3;
EXEC #TS_Check '1 total of the test units', 110, @T1;
EXEC #TS_Check '2 total of the test units', 110, @T2;
EXEC #TS_Check '3 total of the test units', 110, @T3;
EXEC #TS_Check 'no test data left after rollback', 0, @Left;
GO
:r _common\_end.sql
