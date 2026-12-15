-- Test    : Observer V4 zone transfer to HA: blockers in front of the pallet reshuffled in the same run (both strategies), HA zone in another physical zone, SingleSKU HA bay fill
-- Area    : observer
-- Type    : REAL
-- Ref     : Developer Handover Pack sec. 8 Observer tests 4-6 (R14 Observer, 03-11-2026), Q16 (RR locations 05-11-2026); now Observer V4 (ASRS_SO4_*)
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\test_pack_observer.sql (V2-era test on the R14 Observer, rewritten for V3 / Observer V4)
/* REAL: the Observer owns its transaction; the runner reverts the DB afterwards. Edge is simulated (#EdgeDone: command status 2 +
   pallet moved). HA = logical zone 4 (aisle 1, level 1). HAT order (zone transfer, target zone 4) per pallet, through Order_Add with
   auto wave. Pallets SKU 605 (HA pallet) / SKU 3 (blockers) / SKU 29 + 30 (SingleSKU case), from the fixture SKUs.
   Cases (expected result):
     B1 RETURN_TO_ORIGINAL, 2 RR locations in the same aisle / level: HA pallet at deep 3, blockers at deep 2 and 1
        -> ONE Observer run: R commands for both blockers (to the RR locations) and an R command for the HA pallet to HA
           (IsLogicalZoneReshuffle 1, destination in logical zone 4); after Edge + next cycle the blockers go back to the lane
     B2 RELOCATE_NEAREST_EMPTY, same lane set-up -> ONE run: R for both blockers and R for the HA pallet to HA; blockers stay out of the lane
     B3 HA logical zone moved to physical zone 2 (inside the test) -> no command for the pallet, marking LastAttemptResult set
     B4 SingleSKU: SKU 29 pallet 1, then pallet 2 (Edge done in between), then SKU 30 -> 29 #1 at the deepest location of an empty HA bay,
        29 #2 in the SAME bay one deep less, SKU 30 in another bay
   Dropped from the old test (not supported / not testable on V4 without changing a database object):
     P4a (RETURN_TO_ORIGINAL with 0 extra RR locations: covered by B1), P5b ALREADY_IN_ZONE and P5c LOCATION_TAKEN (V4 has no such
     reason codes; P5c needed a wrapper that renamed ASRS_StoreIN_FindLocation_Zone), the ASRS_StoreOut_ObserverLineBlock read (R14 table). */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MakePalletAt
    @Loc VARCHAR(25), @SKUId INT, @Batch VARCHAR(30), @Totes INT, @QtyPerTote INT, @Barcode VARCHAR(40), @HU BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @t INT = 1, @Tote BIGINT;
    INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, CreatedOn, CreatedBy)
    VALUES (@Barcode, @Loc, 7, 0, 0, GETDATE(), 1, 1, GETDATE(), 1);
    SET @HU = SCOPE_IDENTITY();
    UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
    WHILE @t <= @Totes
    BEGIN
        INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
        VALUES (CONCAT(@Barcode, '-T', @t), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
        SET @Tote = SCOPE_IDENTITY();
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty,
                                InitialQTY, PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
        VALUES (@Tote, @SKUId, @Batch, '2026-01-01', '2028-06-01', '2028-05-01', '2028-06-01', @QtyPerTote, 1, @QtyPerTote, @QtyPerTote, 0, 0, @QtyPerTote, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC') WHERE LocationId = @Loc;
END
GO
-- an empty lane (bay side) on level 1 outside HA with at least @MinDeep deeps
CREATE OR ALTER PROCEDURE #FreeLane @MinAisle INT, @MinDeep INT, @Aisle INT OUTPUT, @Bay INT OUTPUT, @Side VARCHAR(5) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP 1 @Aisle = SL.Ref_AisleId, @Bay = SL.Bay, @Side = SL.Side
    FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.[Level] = 1 AND SL.Deep > 0 AND SL.Ref_AisleId >= @MinAisle
      AND NOT EXISTS (SELECT 1 FROM ASRS_Bay B WHERE B.IsLocked = 1 AND B.Ref_AisleId = SL.Ref_AisleId AND B.Bay = SL.Bay AND B.Side = SL.Side)
      AND NOT EXISTS (SELECT 1 FROM ASRS_Aisle A WHERE A.AisleId = SL.Ref_AisleId AND (A.IsHault = 1 OR A.Mode = 'RS'))
    GROUP BY SL.Ref_AisleId, SL.Bay, SL.Side
    HAVING MAX(SL.Deep) >= @MinDeep
       AND SUM(CASE WHEN SL.Ref_LogicalZoneId IS NOT NULL OR SL.Ref_HUEntryId IS NOT NULL OR SL.Ref_InventoryStatusId <> 21
                     OR SL.Ref_LocationConfigStatusId <> 26 THEN 1 ELSE 0 END) = 0
    ORDER BY SL.Ref_AisleId, SL.Bay, SL.Side;
END
GO
CREATE OR ALTER PROCEDURE #Loc @Aisle INT, @Bay INT, @Side VARCHAR(5), @Deep INT, @Loc VARCHAR(25) OUTPUT
AS
    SELECT @Loc = LocationId FROM ASRS_StorageLocation
    WHERE [Zone] = 1 AND [Level] = 1 AND Ref_AisleId = @Aisle AND Bay = @Bay AND Side = @Side AND Deep = @Deep;
GO
CREATE OR ALTER PROCEDURE #Order @Host VARCHAR(50), @Type VARCHAR(10), @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @J VARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","Customer":"Internal","Priority":"High","StoreOutRequestType":"', @Type,
                                     '","LineItems":[{"HUBarcodes":"', @Barcode, '"}]}]');
    EXEC dbo.ASRS_StoreOUT_Order_Add @StoreOutOrderJSON = @J, @IsWaveExec = 1, @Station = '2', @ISExecOnRS = 0, @UserId = 1, @IsValidateStock = 0;
END
GO
-- Edge simulated for every open command since @MaxCmd, in sequence: status 2 (trigger archives it), pallet moved
CREATE OR ALTER PROCEDURE #EdgeDone @MaxCmd BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Seq BIGINT, @HU BIGINT, @From VARCHAR(25), @To VARCHAR(25);
    WHILE 1 = 1
    BEGIN
        SET @Seq = NULL;
        SELECT TOP 1 @Seq = SequenceNo, @HU = Ref_HU_EntryId, @From = LTRIM(RTRIM(FromLocationId)), @To = LTRIM(RTRIM(ToLocationId))
        FROM ASRS_HUCommands WHERE SequenceNo > @MaxCmd AND CommandStauts IN (0, 1) ORDER BY SequenceNo;
        IF @Seq IS NULL BREAK;
        UPDATE ASRS_HUCommands SET CommandStauts = 2, UpdatedOn = GETDATE() WHERE SequenceNo = @Seq;
        UPDATE ASRS_StorageLocation SET Ref_HUEntryId = NULL, Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('EM') WHERE LocationId = @From AND Ref_HUEntryId = @HU;
        UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU,  Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC') WHERE LocationId = @To;
        UPDATE HU_Entry SET StorageLocation = @To, Ref_StatusId = dbo.ASRS_StatusId_Get('SI') WHERE HUEntryId = @HU;
    END
END
GO
CREATE OR ALTER PROCEDURE #EndCase @MaxCmd BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM ASRS_HUCommands WHERE SequenceNo > @MaxCmd;
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
END
GO
CREATE TABLE #BL_Res (CaseId VARCHAR(5), K VARCHAR(20), Info NVARCHAR(600));
GO
PRINT '=== SETUP (test copy, REAL): open waves closed, markings off, leftover V3 commands removed (they hold the Observer lift capacity)';
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
DELETE FROM ASRS_HUCommands;
SELECT 'SETUP' T, ZoneId, ReshuffleStrategy, Max4DPerLevel FROM ASRS_Master_PhysicalZone WHERE ZoneId = 1;
GO
-- B1 / B2: HA pallet (SKU 605) at deep 3, blockers (SKU 3) at deep 2 and 1 of one lane; zone 1 strategy @Strategy;
-- @RR = number of RR (reshuffle reserve) locations made in the same aisle / level
CREATE OR ALTER PROCEDURE #BlockCase @T VARCHAR(5), @Strategy VARCHAR(30), @RR INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @MaxCmd BIGINT = ISNULL((SELECT MAX(SequenceNo) FROM ASRS_HUCommands), 0), @A INT, @B INT, @S VARCHAR(5), @L VARCHAR(25),
            @HAZ INT = (SELECT TOP 1 LogicalZoneId FROM ASRS_Master_StorageLogicalZone WHERE ZoneName = 'HA');
    DECLARE @P VARCHAR(40) = CONCAT('TST-AD-BL-', @T), @X1 VARCHAR(40) = CONCAT('TST-AD-BL-', @T, 'X1'), @X2 VARCHAR(40) = CONCAT('TST-AD-BL-', @T, 'X2');
    DECLARE @Host VARCHAR(50) = CONCAT('TST-AD-BL-O', @T), @Lane VARCHAR(60);
    UPDATE ASRS_Master_PhysicalZone SET ReshuffleStrategy = @Strategy WHERE ZoneId = 1;
    EXEC #FreeLane 2, 3, @A OUTPUT, @B OUTPUT, @S OUTPUT;
    SET @Lane = CONCAT(@A, '/', @B, '/', @S);
    EXEC #Loc @A, @B, @S, 3, @L OUTPUT; EXEC #MakePalletAt @L, 605, 'B-BL', 2, 50, @P;
    EXEC #Loc @A, @B, @S, 2, @L OUTPUT; EXEC #MakePalletAt @L, 3,   'B-BLX', 2, 50, @X2;
    EXEC #Loc @A, @B, @S, 1, @L OUTPUT; EXEC #MakePalletAt @L, 3,   'B-BLX', 2, 50, @X1;
    UPDATE TOP (@RR) SL SET Ref_LocationConfigStatusId = dbo.ASRS_StatusId_Get('RR')
    FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.[Level] = 1 AND SL.Ref_AisleId = @A AND SL.Bay <> @B AND SL.Deep > 0 AND SL.Ref_HUEntryId IS NULL
      AND SL.Ref_LogicalZoneId IS NULL AND SL.Ref_LocationConfigStatusId = dbo.ASRS_StatusId_Get('AV');
    EXEC #Order @Host, 'HAT', @P;
    EXEC dbo.ASRS_Job_StoreOutPalletObserver @EmitDiagnostics = 0;
    -- run 1: commands per unit ('X1:R,X2:R,P:R>HA')
    INSERT #BL_Res (CaseId, K, Info)
    SELECT @T, 'RUN1', STRING_AGG(CONCAT(CASE HE.HUBarcode WHEN @P THEN 'P' WHEN @X1 THEN 'X1' WHEN @X2 THEN 'X2' ELSE HE.HUBarcode END, ':', HC.OperationType,
                                         CASE WHEN SL.Ref_LogicalZoneId = @HAZ THEN '>HA' ELSE '' END), ',') WITHIN GROUP (ORDER BY HE.HUBarcode)
    FROM ASRS_HUCommands HC JOIN HU_Entry HE ON HE.HUEntryId = HC.Ref_HU_EntryId
    LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = LTRIM(RTRIM(HC.ToLocationId))
    WHERE HC.SequenceNo > @MaxCmd AND HE.HUBarcode LIKE 'TST-AD-BL-' + @T + '%';
    INSERT #BL_Res (CaseId, K, Info)
    SELECT @T, 'RUN1 detail', STRING_AGG(CONCAT(HE.HUBarcode, ' ', HC.OperationType, ' ', HC.FromLocationId, '->', HC.ToLocationId, ' zr', CAST(ISNULL(HC.IsLogicalZoneReshuffle, 0) AS INT)), ' | ')
    FROM ASRS_HUCommands HC JOIN HU_Entry HE ON HE.HUEntryId = HC.Ref_HU_EntryId WHERE HC.SequenceNo > @MaxCmd;
    INSERT #BL_Res (CaseId, K, Info)
    SELECT TOP 1 @T, 'MARK', CONCAT('active ', HM.IsActive, ' picked ', HM.IsPickedup, ' last ', ISNULL(HM.LastAttemptResult, '-'))
    FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId WHERE HE.HUBarcode = @P ORDER BY HM.Ref_WaveId DESC;
    EXEC #EdgeDone @MaxCmd;
    EXEC dbo.ASRS_Job_StoreOutPalletObserver @EmitDiagnostics = 0;      -- next cycle (RETURN_TO_ORIGINAL: blockers go back)
    EXEC #EdgeDone @MaxCmd;
    -- final places: 'P:HA,X1:lane,X2:lane' (lane = the original lane, out = elsewhere)
    INSERT #BL_Res (CaseId, K, Info)
    SELECT @T, 'FINAL', STRING_AGG(CONCAT(CASE HE.HUBarcode WHEN @P THEN 'P' WHEN @X1 THEN 'X1' ELSE 'X2' END, ':',
                                          CASE WHEN SL.Ref_LogicalZoneId = @HAZ THEN 'HA' WHEN CONCAT(SL.Ref_AisleId, '/', SL.Bay, '/', SL.Side) = @Lane THEN 'lane' ELSE 'out' END), ',')
                                   WITHIN GROUP (ORDER BY HE.HUBarcode)
    FROM HU_Entry HE JOIN ASRS_StorageLocation SL ON SL.LocationId = HE.StorageLocation WHERE HE.HUBarcode IN (@P, @X1, @X2);
    EXEC #EndCase @MaxCmd;
    UPDATE ASRS_Master_PhysicalZone SET ReshuffleStrategy = 'RETURN_TO_ORIGINAL' WHERE ZoneId = 1;
END
GO
PRINT '=== B1 RETURN_TO_ORIGINAL with 2 RR locations in the same aisle / level';
EXEC #BlockCase 'B1', 'RETURN_TO_ORIGINAL', 2;
GO
PRINT '=== B2 RELOCATE_NEAREST_EMPTY';
EXEC #BlockCase 'B2', 'RELOCATE_NEAREST_EMPTY', 0;
GO
PRINT '=== B3 HA logical zone moved to physical zone 2 (inside the test) -> no command, LastAttemptResult set';
DECLARE @MaxCmd BIGINT = ISNULL((SELECT MAX(SequenceNo) FROM ASRS_HUCommands), 0), @A INT, @B INT, @S VARCHAR(5), @L VARCHAR(25);
EXEC #FreeLane 2, 1, @A OUTPUT, @B OUTPUT, @S OUTPUT;
SELECT @L = LocationId FROM ASRS_StorageLocation WHERE [Zone] = 1 AND [Level] = 1 AND Ref_AisleId = @A AND Bay = @B AND Side = @S
  AND Deep = (SELECT MAX(Deep) FROM ASRS_StorageLocation WHERE [Zone] = 1 AND [Level] = 1 AND Ref_AisleId = @A AND Bay = @B AND Side = @S);
EXEC #MakePalletAt @L, 605, 'B-B3', 2, 50, 'TST-AD-BL-B3';
UPDATE ASRS_Master_StorageLogicalZone SET Ref_PhysicalZoneId = 2 WHERE LogicalZoneId = 4;
EXEC #Order 'TST-AD-BL-OB3', 'HAT', 'TST-AD-BL-B3';
EXEC dbo.ASRS_Job_StoreOutPalletObserver @EmitDiagnostics = 0;
UPDATE ASRS_Master_StorageLogicalZone SET Ref_PhysicalZoneId = 1 WHERE LogicalZoneId = 4;
INSERT #BL_Res (CaseId, K, Info)
SELECT 'B3', 'CMD', CONCAT((SELECT COUNT(*) FROM ASRS_HUCommands HC JOIN HU_Entry HE ON HE.HUEntryId = HC.Ref_HU_EntryId
                            WHERE HC.SequenceNo > @MaxCmd AND HE.HUBarcode = 'TST-AD-BL-B3'), ' command(s)');
INSERT #BL_Res (CaseId, K, Info)
SELECT TOP 1 'B3', 'MARK', CONCAT('active ', HM.IsActive, ' last ', ISNULL(HM.LastAttemptResult, '-'))
FROM ASRS_StoreOut_HUMarking HM JOIN HU_Entry HE ON HE.HUEntryId = HM.Ref_HUEntryId WHERE HE.HUBarcode = 'TST-AD-BL-B3' ORDER BY HM.Ref_WaveId DESC;
EXEC #EndCase @MaxCmd;
GO
PRINT '=== B4 SingleSKU HA bay fill: SKU 29 #1, #2 (Edge done in between), then SKU 30';
DECLARE @MaxCmd BIGINT = ISNULL((SELECT MAX(SequenceNo) FROM ASRS_HUCommands), 0), @A INT, @B INT, @S VARCHAR(5), @L VARCHAR(25), @i INT = 1, @Bc VARCHAR(40), @Host VARCHAR(50);
WHILE @i <= 3
BEGIN
    SET @Bc = CASE @i WHEN 1 THEN 'TST-AD-BL-6A1' WHEN 2 THEN 'TST-AD-BL-6A2' ELSE 'TST-AD-BL-6B1' END;
    EXEC #FreeLane 2, 1, @A OUTPUT, @B OUTPUT, @S OUTPUT;
    SELECT @L = LocationId FROM ASRS_StorageLocation WHERE [Zone] = 1 AND [Level] = 1 AND Ref_AisleId = @A AND Bay = @B AND Side = @S
      AND Deep = (SELECT MAX(Deep) FROM ASRS_StorageLocation WHERE [Zone] = 1 AND [Level] = 1 AND Ref_AisleId = @A AND Bay = @B AND Side = @S);
    IF @i < 3 EXEC #MakePalletAt @L, 29, 'B-P6', 2, 50, @Bc; ELSE EXEC #MakePalletAt @L, 30, 'B-P6', 2, 50, @Bc;
    SET @Host = CONCAT('TST-AD-BL-O6-', @i);
    EXEC #Order @Host, 'HAT', @Bc;
    EXEC dbo.ASRS_Job_StoreOutPalletObserver @EmitDiagnostics = 0;
    EXEC #EdgeDone @MaxCmd;
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    SET @i += 1;
END
INSERT #BL_Res (CaseId, K, Info)
SELECT 'B4', 'PLACES', STRING_AGG(CONCAT(RIGHT(HE.HUBarcode, 3), ' ', CASE WHEN SL.Ref_LogicalZoneId = 4 THEN 'HA' ELSE 'not HA' END,
                                         ' bay ', SL.Ref_AisleId, '/', SL.Bay, '/', SL.Side, ' deep ', SL.Deep), ' | ') WITHIN GROUP (ORDER BY HE.HUBarcode)
FROM HU_Entry HE JOIN ASRS_StorageLocation SL ON SL.LocationId = HE.StorageLocation
WHERE HE.HUBarcode IN ('TST-AD-BL-6A1', 'TST-AD-BL-6A2', 'TST-AD-BL-6B1');
EXEC #EndCase @MaxCmd;
GO
SELECT CaseId, K, Info FROM #BL_Res ORDER BY CaseId, K;
-- run 1 as a set of distinct unit:command (V4 RETURN_TO_ORIGINAL writes the forward AND the return moves of the blockers in the same run)
DECLARE @B1r VARCHAR(200) = (SELECT STRING_AGG(V, ',') WITHIN GROUP (ORDER BY V) FROM (SELECT DISTINCT LTRIM(value) AS V FROM #BL_Res CROSS APPLY STRING_SPLIT(Info, ',') WHERE CaseId = 'B1' AND K = 'RUN1') X),
        @B2r VARCHAR(200) = (SELECT STRING_AGG(V, ',') WITHIN GROUP (ORDER BY V) FROM (SELECT DISTINCT LTRIM(value) AS V FROM #BL_Res CROSS APPLY STRING_SPLIT(Info, ',') WHERE CaseId = 'B2' AND K = 'RUN1') X),
        @B1f VARCHAR(200) = (SELECT Info FROM #BL_Res WHERE CaseId = 'B1' AND K = 'FINAL'),
        @B2f VARCHAR(200) = (SELECT Info FROM #BL_Res WHERE CaseId = 'B2' AND K = 'FINAL'),
        @B1d NVARCHAR(600) = (SELECT Info FROM #BL_Res WHERE CaseId = 'B1' AND K = 'RUN1 detail'),
        @B2d NVARCHAR(600) = (SELECT Info FROM #BL_Res WHERE CaseId = 'B2' AND K = 'RUN1 detail'),
        @B3c VARCHAR(50) = (SELECT Info FROM #BL_Res WHERE CaseId = 'B3' AND K = 'CMD'),
        @B3m VARCHAR(100) = (SELECT Info FROM #BL_Res WHERE CaseId = 'B3' AND K = 'MARK'),
        @B4 NVARCHAR(400) = (SELECT Info FROM #BL_Res WHERE CaseId = 'B4' AND K = 'PLACES');
-- B4: 29 #1 / #2 in the same HA bay side, deep 3 then 2; SKU 30 in another bay side
DECLARE @B4a VARCHAR(100) = CASE WHEN @B4 LIKE '6A1 HA bay %deep 3 | 6A2 HA bay %deep 2 | 6B1 HA bay %'
                                  AND SUBSTRING(@B4, CHARINDEX('bay ', @B4), CHARINDEX(' deep', @B4) - CHARINDEX('bay ', @B4))
                                    = SUBSTRING(@B4, CHARINDEX('6A2 HA bay ', @B4) + 7, CHARINDEX(' deep', @B4, CHARINDEX('6A2', @B4)) - CHARINDEX('6A2 HA bay ', @B4) - 7)
                                 THEN '29 #1 deep 3, #2 same bay deep 2' ELSE @B4 END,
        @B4b VARCHAR(100) = CASE WHEN SUBSTRING(@B4, CHARINDEX('6B1 HA bay ', @B4) + 7, CHARINDEX(' deep', @B4, CHARINDEX('6B1', @B4)) - CHARINDEX('6B1 HA bay ', @B4) - 7)
                                    <> SUBSTRING(@B4, CHARINDEX('bay ', @B4), CHARINDEX(' deep', @B4) - CHARINDEX('bay ', @B4))
                                 THEN 'SKU 30 in another bay' ELSE @B4 END;
EXEC #TS_Check 'B1 RETURN_TO_ORIGINAL: one run -> R for both blockers + R for the pallet to HA', 'P:R>HA,X1:R,X2:R', @B1r, @B1d;
EXEC #TS_Check 'B1 after Edge + next cycle: pallet in HA, blockers back in the lane', 'P:HA,X1:lane,X2:lane', @B1f;
EXEC #TS_Check 'B2 RELOCATE_NEAREST_EMPTY: one run -> R for both blockers + R for the pallet to HA', 'P:R>HA,X1:R,X2:R', @B2r, @B2d;
EXEC #TS_Check 'B2 after Edge: pallet in HA, blockers stay out of the lane', 'P:HA,X1:out,X2:out', @B2f;
EXEC #TS_Check 'B3 HA zone in another physical zone -> no command', '0 command(s)', @B3c;
EXEC #TS_Check 'B3 marking stays active with the reason', 'active 1 last NO_ZONE_LOCATION', @B3m, 'V4 reason NO_ZONE_LOCATION (R14 had OTHER_PHYS_ZONE)';
EXEC #TS_Check 'B4 SingleSKU: SKU 29 fills one HA bay deepest first', '29 #1 deep 3, #2 same bay deep 2', @B4a, @B4;
EXEC #TS_Check 'B4 SingleSKU: SKU 30 takes another bay', 'SKU 30 in another bay', @B4b, @B4;
GO
:r _common\_end.sql
