-- Test    : Auto wave name keeps the full WaveId (Order_Add auto wave and AutoWaveExecution InIt); FindLocation_Zone still finds an HA location
-- Area    : order
-- Type    : ROLLBACK
-- Ref     : review M07-F06 (wave name) / M03-F03 (FindLocation_Zone READ COMMITTED)
-- Owner   : Abhijeet            Created: 19-11-2026
-- Was     : tests\v3\test_v3_m07f06_m03f03.sql
/* =====================================================================================
   Test for review M07-F06 (auto wave name keeps the full WaveId) and M03-F03 (FindLocation_Zone READ COMMITTED).
   V3 test copy only, after tests\v3\00_V3_TestData.sql. Everything here is rolled back.
   Without the fix files the same script shows the "before" behaviour.
     W1 M07-F06 ASRS_StoreOUT_Order_Add with auto wave -> wave name ends with the full next WaveId (V3: 5 digits)
     W2 M07-F06 host order -> ASRS_StoreOut_AutoWaveExecution 'InIt' -> wave name with the full WaveId
     L1 M03-F03 ASRS_StoreIN_FindLocation_Zone for pallet HU 1 into HA -> same location as before the change
   The dirty-read check of M03-F03 needs two sessions: see scratchpad runner (L2).
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MakePallet @SKUId INT, @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @HU BIGINT, @Tote BIGINT;
    SELECT TOP 1 @Loc = SL.LocationId FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= 2 AND SL.[Level] = 1
      AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay
                      AND X.Side = SL.Side AND X.[Zone] = SL.[Zone]
                      AND (X.Ref_HUEntryId IS NOT NULL OR X.Ref_InventoryStatusId <> 21 OR X.Ref_LocationConfigStatusId <> 26))
      AND NOT EXISTS (SELECT 1 FROM ASRS_Bay B WHERE B.IsLocked = 1 AND B.Ref_AisleId = SL.Ref_AisleId AND B.Bay = SL.Bay AND B.Side = SL.Side)
      AND NOT EXISTS (SELECT 1 FROM ASRS_Aisle A WHERE A.AisleId = SL.Ref_AisleId AND (A.IsHault = 1 OR A.Mode = 'RS'))
    ORDER BY SL.Ref_AisleId, SL.Bay, SL.Side, SL.Deep DESC;
    INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, CreatedOn, CreatedBy)
    VALUES (@Barcode, @Loc, 7, 0, 0, GETDATE(), 1, 1, GETDATE(), 1);
    SET @HU = SCOPE_IDENTITY();
    UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
    INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
    VALUES (CONCAT(@Barcode, '-T1'), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
    SET @Tote = SCOPE_IDENTITY();
    INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, TotalEachesQty, ArticleQty, Qty, InitialQTY, PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
    VALUES (@Tote, @SKUId, 'F06', '2026-06-01', 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
PRINT '=== W1 M07-F06 Order_Add auto wave: expect wave name Wave_ddmmyy_<full next WaveId>';
BEGIN TRAN;
DECLARE @Next BIGINT = ISNULL((SELECT MAX(WaveId) FROM ASRS_StoreOut_Wave), 0) + 1;
EXEC ASRS_StoreOUT_Order_Add N'[{"HostOrderId":"ZZ-F06-1","Customer":"Internal","Priority":"High","StoreOutRequestType":"DMSR","LineItems":[{"SKU":"000420360","OrderQty":"1","Batch":"","IsHUQty":0,"LineItemSequence":1}]}]', 1, '2', 0, 1, 0;
SELECT 'W1' T, @Next AS NextWaveId, W.WaveId, W.WaveName,
       CASE WHEN W.WaveName LIKE CONCAT('%[_]', W.WaveId) THEN 'full id' ELSE 'CUT' END AS Check_
FROM ASRS_StoreOut_Order O JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_StoreOutOrderId = O.StoreOutOrderId
JOIN ASRS_StoreOut_Wave W ON W.WaveId = WO.Ref_WaveId WHERE O.HostOrderId = 'ZZ-F06-1';
DECLARE @W1 VARCHAR(100) = (SELECT TOP 1 CASE WHEN TRY_CAST(RIGHT(W.WaveName, CHARINDEX('_', REVERSE(W.WaveName)) - 1) AS BIGINT) = W.WaveId THEN 'full id' ELSE CONCAT('CUT ', W.WaveName) END
                            FROM ASRS_StoreOut_Order O JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_StoreOutOrderId = O.StoreOutOrderId
                            JOIN ASRS_StoreOut_Wave W ON W.WaveId = WO.Ref_WaveId WHERE O.HostOrderId = 'ZZ-F06-1');
ROLLBACK;
EXEC #TS_Check 'W1 Order_Add auto wave -> wave name ends with the full WaveId', 'full id', @W1, 'suffix compared as a number: the test DB has small WaveIds (zero-padded, e.g. _0004)';
GO
PRINT '=== W2 M07-F06 host order -> AutoWaveExecution InIt: expect wave name with the full WaveId';
BEGIN TRAN;
UPDATE ASRS_HostDispatched_Order SET ExecutionCount = 1 WHERE ISNULL(OrderStatus, '') = '' AND ISNULL(ExecutionCount, 0) = 0;  -- older pending host orders out of the way
EXEC #MakePallet 605, 'TSTP-F06';                                                                                            -- stock for the DEF order
EXEC ASRS_DataHandshake_StoreOutOrder_A1500 '{"HostOrderId":"ZZ-F06-2","Customer":"Internal","Priority":"High","StoreOutRequestType":"DEF","LineItems":[{"SKU":"000420360","OrderQty":"1","Batch":"","IsHUQty":0,"LineItemSequence":1}]}';
EXEC ASRS_StoreOut_AutoWaveExecution 'InIt', '';
SELECT 'W2' T, W.WaveId, W.WaveName, CASE WHEN W.WaveName LIKE CONCAT('%[_]', W.WaveId) THEN 'full id' ELSE 'CUT' END AS Check_
FROM ASRS_StoreOut_Order O JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_StoreOutOrderId = O.StoreOutOrderId
JOIN ASRS_StoreOut_Wave W ON W.WaveId = WO.Ref_WaveId WHERE O.HostOrderId = 'ZZ-F06-2';
DECLARE @W2 VARCHAR(100) = (SELECT TOP 1 CASE WHEN TRY_CAST(RIGHT(W.WaveName, CHARINDEX('_', REVERSE(W.WaveName)) - 1) AS BIGINT) = W.WaveId THEN 'full id' ELSE CONCAT('CUT ', W.WaveName) END
                            FROM ASRS_StoreOut_Order O JOIN ASRS_StoreOut_Wave_Orders WO ON WO.Ref_StoreOutOrderId = O.StoreOutOrderId
                            JOIN ASRS_StoreOut_Wave W ON W.WaveId = WO.Ref_WaveId WHERE O.HostOrderId = 'ZZ-F06-2');
ROLLBACK;
EXEC #TS_Check 'W2 host order -> AutoWaveExecution InIt -> wave name with the full WaveId', 'full id', @W2;
GO
PRINT '=== L1 M03-F03 FindLocation_Zone HU 1 -> HA zone: same result before / after';
DECLARE @HAZ INT = (SELECT TOP 1 LogicalZoneId FROM ASRS_View_HA_Zone ORDER BY LogicalZoneId);
DECLARE @r INT, @m VARCHAR(100), @loc VARCHAR(25), @rk INT, @z INT, @a INT, @s VARCHAR(5), @b INT, @l INT, @d INT, @ra INT, @p INT, @ai INT;
EXEC ASRS_StoreIN_FindLocation_Zone @HUEntryId = 1, @TargetLogicalZoneId = @HAZ, @LocationResult = @r OUTPUT, @LocationMsg = @m OUTPUT,
     @LocationId = @loc OUTPUT, @Rank = @rk OUTPUT, @Zone = @z OUTPUT, @Aisle = @a OUTPUT, @Side = @s OUTPUT, @Bay = @b OUTPUT,
     @Level = @l OUTPUT, @Deep = @d OUTPUT, @Raster = @ra OUTPUT, @Position = @p OUTPUT, @Ref_AisleId = @ai OUTPUT;
SELECT 'L1' T, @r AS Result, @m AS Msg, @loc AS LocationId, @l AS [Level];
DECLARE @L1 VARCHAR(30) = CASE WHEN @loc IS NOT NULL THEN 'location found' ELSE 'no location' END, @L1n NVARCHAR(200) = CONCAT(@r, ' ', @m, ' ', @loc);
EXEC #TS_Check 'L1 FindLocation_Zone HU 1 into HA -> a location (same as before the change)', 'location found', @L1, @L1n;
GO
SELECT 'after' T, (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZ-F06-%') LeftOver;
DECLARE @Left INT = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZ-F06-%');
EXEC #TS_Check 'no test orders left after rollback', 0, @Left;
GO
:r _common\_end.sql
