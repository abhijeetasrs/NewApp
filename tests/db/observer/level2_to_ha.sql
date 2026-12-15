-- Test    : Observer V4 with a HAT order for a pallet on level 2 (HA is on level 1): R command to an HA location on level 1, or no command with a reason
-- Area    : observer
-- Type    : REAL
-- Ref     : open point O4 (V3 / Observer V4 version of test_04_o4_same_resource.sql)
-- Owner   : Abhijeet            Created: 18-11-2026
-- Was     : tests\v3\test_v3_o4_level2.sql
/* =====================================================================================
   V3 / Observer V4 version of test_04_o4_same_resource.sql (2026-11-18): V4 has no ASRS_StoreOut_ObserverConfig, so the
   test only checks what V4 does with a HAT order for a pallet on LEVEL 2 (HA is on level 1 only). Run after 00_V3_TestData.sql.
   REAL Observer runs: only on a database whose name contains "Test". Restore the test copy afterwards.
     Expected if V4 handles it: an R command from level 2 to an HA location on level 1 (open point O4). Otherwise: no
     command and the reason in LastAttemptResult.
   SKU 3 (A410124) of BlinkIt_Asrs - change for another database.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
PRINT '=== SETUP: old waves closed, markings off; test pallet (SKU 3) on LEVEL 2, aisle 2+';
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;

DECLARE @Loc VARCHAR(25), @HU BIGINT, @Tote BIGINT, @t INT = 1;
SELECT TOP 1 @Loc = SL.LocationId
FROM ASRS_StorageLocation SL
WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= 2 AND SL.[Level] = 2
  AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay
                  AND X.Side = SL.Side AND X.[Zone] = SL.[Zone]
                  AND (X.Ref_HUEntryId IS NOT NULL OR X.Ref_InventoryStatusId <> 21 OR X.Ref_LocationConfigStatusId <> 26))
  AND NOT EXISTS (SELECT 1 FROM ASRS_Bay B WHERE B.IsLocked = 1 AND B.Ref_AisleId = SL.Ref_AisleId AND B.Bay = SL.Bay AND B.Side = SL.Side)
  AND NOT EXISTS (SELECT 1 FROM ASRS_Aisle A WHERE A.AisleId = SL.Ref_AisleId AND (A.IsHault = 1 OR A.Mode = 'RS'))
ORDER BY SL.Ref_AisleId, SL.Bay, SL.Side, SL.Deep DESC;
INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, CreatedOn, CreatedBy)
VALUES ('TST-O4-L2', @Loc, 7, 0, 0, GETDATE(), 1, 1, GETDATE(), 1);
SET @HU = SCOPE_IDENTITY();
UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
WHILE @t <= 2
BEGIN
    INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
    VALUES (CONCAT('TST-O4-L2-T', @t), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
    SET @Tote = SCOPE_IDENTITY();
    INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, TotalEachesQty, ArticleQty, Qty, InitialQTY, PickedQTY, IsHold, CreatedOn, CreatedBy)
    VALUES (@Tote, 3, 'B-O4', '2025-12-01', 50, 1, 50, 50, 0, 0, GETDATE(), 1);
    SET @t += 1;
END
UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
SELECT 'SETUP' AS T, @HU AS HU, @Loc AS PalletAt, (SELECT [Level] FROM ASRS_StorageLocation WHERE LocationId = @Loc) AS PalletLevel,
       (SELECT STRING_AGG(CONCAT('aisle ', Ref_AisleId, ' level ', [Level]), ', ')
          FROM (SELECT DISTINCT Ref_AisleId, [Level] FROM ASRS_StorageLocation
                WHERE Ref_LogicalZoneId = (SELECT LogicalZoneId FROM ASRS_Master_StorageLogicalZone WHERE ZoneName = 'HA')) H) AS HAZone;
GO

PRINT '=== V4 run 1: HAT for the level-2 pallet -> R command to HA on level 1, or no command (LastAttemptResult)';
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = N'{"HostWaveId":"TST-O4-W1","WaveSequence":1,"Priority":1,"Orders":[{"HostOrderId":"TST-O4-O1","OrderSequence":1,"LineItems":[{"SKU":"A410124","OrderEaches":80}]}]}';
EXEC dbo.ASRS_HA_Plan_Ledger;
EXEC dbo.ASRS_HA_Plan_Release;
EXEC dbo.ASRS_Job_StoreOutPalletObserver;
SELECT 'RUN1' AS T, 
       (SELECT TOP 1 M.LastAttemptResult FROM ASRS_StoreOut_HUMarking M JOIN HU_Entry H ON H.HUEntryId = M.Ref_HUEntryId
         WHERE H.HUBarcode = 'TST-O4-L2' ORDER BY M.Ref_WaveId DESC) AS LastAttemptResult,
       (SELECT COUNT(*) FROM ASRS_HUCommands C JOIN HU_Entry H ON H.HUEntryId = C.Ref_HU_EntryId WHERE H.HUBarcode = 'TST-O4-L2') AS Commands;
-- (suite 14-12-2026) since M06-F01 (19-11-2026) the HA plan release looks for a free HA location on the pallet's OWN level
-- (the Observer V4 moves a pallet only on its level): the level-2 pallet is not marked, the SKU plan row gets SkipReason NO_LOCATION.
DECLARE @Skip VARCHAR(30) = (SELECT TOP 1 ISNULL(P.SkipReason, CONCAT('(none) ', P.PlanStatus)) FROM ASRS_HA_WaveSKUPlan P
                             JOIN ASRS_HA_Wave W ON W.HAWaveId = P.Ref_HAWaveId WHERE W.HostWaveId = 'TST-O4-W1'),
        @Marked INT = (SELECT COUNT(*) FROM ASRS_HA_PalletMark M JOIN HU_Entry H ON H.HUEntryId = M.Ref_HUEntryId WHERE H.HUBarcode = 'TST-O4-L2');
EXEC #TS_Check 'RUN1 level-2 pallet not marked for HA (no HA slot on its level)', 0, @Marked, 'M06-F01 19-11-2026: HA location searched on the pallet level only';
EXEC #TS_Check 'RUN1 HA plan reason for the SKU', 'NO_LOCATION', @Skip, 'was: R command to HA level 1, or reason in LastAttemptResult; since M06-F01 the reason is on the HA plan';
GO

PRINT '=== V4 run 2: next Observer run -> command list for the pallet';
EXEC dbo.ASRS_Job_StoreOutPalletObserver;
SELECT 'RUN2' AS T, 
       C.OperationType, C.FromLocationId, C.ToLocationId, F.[Level] AS FromLevel, SL.[Level] AS ToLevel, SL.Ref_LogicalZoneId AS ToLogicalZone,
       C.IsLogicalZoneReshuffle, C.TargetLogicalZoneId
FROM ASRS_HUCommands C
JOIN HU_Entry H ON H.HUEntryId = C.Ref_HU_EntryId
LEFT JOIN ASRS_StorageLocation SL ON SL.LocationId = LTRIM(RTRIM(C.ToLocationId))
LEFT JOIN ASRS_StorageLocation F  ON F.LocationId  = LTRIM(RTRIM(C.FromLocationId))
WHERE H.HUBarcode = 'TST-O4-L2';
DECLARE @Cmd INT = (SELECT COUNT(*) FROM ASRS_HUCommands C JOIN HU_Entry H ON H.HUEntryId = C.Ref_HU_EntryId WHERE H.HUBarcode = 'TST-O4-L2');
EXEC #TS_Check 'RUN2 no command for the level-2 pallet', 0, @Cmd;
GO
:r _common\_end.sql
