-- Test    : Store-in never returns a location of a restricted logical zone (HA / IsMandatory = 1), also on the fallback paths (SMART and SMART_VSKU)
-- Area    : storein
-- Type    : ROLLBACK
-- Ref     : audit fix F3 of 03-11-2026 (guide 6.5; 03_StoreIn_FindLocation_Restrict_Zone.sql, IsMandatory = 1 guard 04-11-2026)
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\test_audit_fixes.sql (F3a-F3c; V2-era test rewritten for V3)
/* The guard in ASRS_StoreIn_FindLocation_SMART / ASRS_StoreIN_FindLocation_SMART_VSKU excludes logical zones with
   ASRS_Master_StorageLogicalZone.IsMandatory = 1 from the "free for any material" fallback pools. HA must be such a zone.
   Cases (expected result):
     R0 config: HA logical zone (ZoneName 'HA') has IsMandatory = 1 (restricted)
     R1 SMART function, HU 1 / SKU 33 (fixture), normal                                  -> a location, not in HA
     R2 fallback: SKU 33 gets a LogicalZone rule to zone 2 (made not restricted, active, no free location),
        all other non-HA zone-1 locations unavailable (XX)                                -> no HA location (no location at all)
     R3 the same with SMART_VSKU (real store-in path; HU 1 made a received pallet, status RG, no location) -> no HA location
   Test data: HU 1 (P0100001) and SKU 33 (000200040, batch XY84948) from the fixture. Everything rolled back. */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
DECLARE @HAZ INT = (SELECT TOP 1 LogicalZoneId FROM ASRS_Master_StorageLogicalZone WHERE ZoneName = 'HA');
DECLARE @R0 VARCHAR(20) = (SELECT CONCAT('IsMandatory ', CAST(ISNULL(IsMandatory, 0) AS INT)) FROM ASRS_Master_StorageLogicalZone WHERE LogicalZoneId = @HAZ);
DECLARE @Crit INT, @R1 VARCHAR(100), @R2 VARCHAR(100), @R3 VARCHAR(100), @R1n NVARCHAR(200), @R2n NVARCHAR(200), @R3n NVARCHAR(200), @FreeHA INT, @Left INT;
DECLARE @Res TABLE (Result INT, Msg VARCHAR(100), LocationId VARCHAR(25));
BEGIN TRAN;
-- R1
INSERT @Res SELECT TOP 1 Result, Msg, LocationId FROM dbo.ASRS_StoreIn_FindLocation_SMART(1, 0, 0, 22, 1, 33, 'XY84948', 1, 'Init', 0, 0, NULL, 0) F;
SELECT TOP 1 @R1 = CASE WHEN R.LocationId IS NULL THEN 'no location'
                        WHEN SL.Ref_LogicalZoneId = @HAZ THEN 'HA location' ELSE 'location, not HA' END,
             @R1n = CONCAT(R.Result, ' ', R.Msg, ' ', R.LocationId, ' zone ', ISNULL(CAST(SL.Ref_LogicalZoneId AS VARCHAR(5)), 'NULL'))
FROM @Res R LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = R.LocationId;
DELETE @Res;
-- R2: rule SKU 33 -> zone 2 (not restricted, active, no free location); all other non-HA zone-1 locations unavailable
UPDATE ASRS_Master_StorageLogicalZone SET IsMandatory = 0, IsActive = 1 WHERE LogicalZoneId = 2;
INSERT INTO Common_Criteria_Configuration (Name, Details_Purpose, CriteriaToChcek, Condition, ConditionValue, IsActive)
VALUES ('TEST SKU 33', 'audit fix F3 test', 'SKU', '=', '33', 1);
SET @Crit = SCOPE_IDENTITY();
INSERT INTO Common_Master_Criteria_Rule_Mapping (CriteriaId, RuleName, [Value], [Priority], IsActive, CreatedOn, CreatedBy)
VALUES (CAST(@Crit AS VARCHAR(50)), 'LogicalZone', '2', 1, 1, GETDATE(), 1);
UPDATE ASRS_StorageLocation SET Ref_LocationConfigStatusId = dbo.ASRS_StatusId_Get('XX')
WHERE [Zone] = 1 AND Deep > 0 AND ISNULL(Ref_LogicalZoneId, 0) <> @HAZ AND Ref_HUEntryId IS NULL;
SET @FreeHA = (SELECT COUNT(*) FROM ASRS_StorageLocation WHERE Ref_LogicalZoneId = @HAZ AND Ref_HUEntryId IS NULL
                AND Ref_LocationConfigStatusId = dbo.ASRS_StatusId_Get('AV'));
INSERT @Res SELECT TOP 1 Result, Msg, LocationId FROM dbo.ASRS_StoreIn_FindLocation_SMART(1, 0, 0, 22, 1, 33, 'XY84948', 1, 'Init', 0, 0, NULL, 0) F;
SELECT @R2 = CASE WHEN SL.Ref_LogicalZoneId = @HAZ THEN 'HA location' ELSE 'no HA location' END,
       @R2n = CONCAT(R.Result, ' ', R.Msg, ' ', R.LocationId, ' zone ', ISNULL(CAST(SL.Ref_LogicalZoneId AS VARCHAR(5)), 'NULL'))
FROM (SELECT 1 AS X) D LEFT JOIN @Res R ON 1 = 1 LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = R.LocationId;
-- R3: SMART_VSKU (store-in accepts only HUs waiting for store-in: HU 1 becomes a received pallet RG without location)
UPDATE ASRS_StorageLocation SET Ref_HUEntryId = NULL, Ref_InventoryStatusId = 21 WHERE Ref_HUEntryId = 1;
UPDATE HU_Entry SET Ref_StatusId = dbo.ASRS_StatusId_Get('RG'), StorageLocation = NULL WHERE HUEntryId = 1;
UPDATE ASRS_StorageLocation SET Ref_LocationConfigStatusId = dbo.ASRS_StatusId_Get('XX')
WHERE [Zone] = 1 AND Deep > 0 AND ISNULL(Ref_LogicalZoneId, 0) <> @HAZ AND Ref_HUEntryId IS NULL;
DECLARE @r INT, @m VARCHAR(100), @l VARCHAR(25), @rk INT, @z INT, @a INT, @s VARCHAR(5), @b INT, @lv INT, @d INT, @ra INT, @p INT, @ai INT;
EXEC dbo.ASRS_StoreIN_FindLocation_SMART_VSKU @HUEntryId = 1, @HUWeight = 0, @Ref_SKUMovingCategoryId = 1, @Ref_SKUId = 33,
     @BatchId = 'XY84948', @PhysicalZoneId = 1, @RequestType = 'Init', @Ref_StorageLocationMatrixId_Default = 1,
     @LocationResult = @r OUTPUT, @LocationMsg = @m OUTPUT, @LocationId = @l OUTPUT, @Rank = @rk OUTPUT, @Zone = @z OUTPUT,
     @Aisle = @a OUTPUT, @Side = @s OUTPUT, @Bay = @b OUTPUT, @Level = @lv OUTPUT, @Deep = @d OUTPUT, @Raster = @ra OUTPUT,
     @Position = @p OUTPUT, @Ref_AisleId = @ai OUTPUT;
SELECT @R3 = CASE WHEN (SELECT Ref_LogicalZoneId FROM ASRS_StorageLocation WHERE LocationId = @l) = @HAZ THEN 'HA location' ELSE 'no HA location' END,
       @R3n = CONCAT(@r, ' ', @m, ' ', @l, ' zone ', ISNULL((SELECT CAST(Ref_LogicalZoneId AS VARCHAR(5)) FROM ASRS_StorageLocation WHERE LocationId = @l), 'NULL'));
IF @@TRANCOUNT > 0 ROLLBACK;
SELECT 'R1' T, @R1 R, @R1n Detail UNION ALL SELECT 'R2', @R2, CONCAT(@R2n, ' (free HA locations ', @FreeHA, ')') UNION ALL SELECT 'R3', @R3, @R3n;
SET @Left = (SELECT COUNT(*) FROM Common_Criteria_Configuration WHERE Name = 'TEST SKU 33');
SET @R2n = CONCAT(@R2n, ' (free HA locations ', @FreeHA, ')');
EXEC #TS_Check 'R0 HA logical zone is restricted (IsMandatory = 1)', 'IsMandatory 1', @R0, 'the guard excludes zones with IsMandatory = 1';
EXEC #TS_Check 'R1 SMART normal -> a location, not in HA', 'location, not HA', @R1, @R1n;
EXEC #TS_Check 'R2 SMART fallback -> no HA location', 'no HA location', @R2, @R2n;
EXEC #TS_Check 'R3 SMART_VSKU fallback -> no HA location', 'no HA location', @R3, @R3n;
EXEC #TS_Check 'no test rule left after rollback', 0, @Left;
GO
:r _common\_end.sql
