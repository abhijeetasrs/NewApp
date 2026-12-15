/* =====================================================================================
   V3 test fixture (2026-11-18) - run on the V3 TEST copy only (AD_A1636_ASRS_Dev_V3_Tests), after each restore.
   V3 (manager's DB) has his own 23 SKUs and no stock, so the HA / DMS tests in tests\ (written on V2 data) find
   nothing. This script copies the V2 test data into the test copy, so the same test files run unchanged:
     1. the 6 test SKUs (same SKUId / SKU code) from AD_A1636_ASRS_Dev_V2: 3, 29, 30, 33, 34, 605
     2. test pallets HU 1 (P0100001, aisle 2) and HU 4 (P0100002, in HA) with their totes, articles, locations and
        ERP staging rows (same HUEntryIds)
     3. bay claims of these SKUs (ASRS_StoreIn_BayStorageControl) that V3 does not have
     4. the 3 old waves 12333 / 12337 / 12353 (status WS, pallets gone) -> WZ, else Observer V4 reports them every run
   Never run on AD_A1636_ASRS_Dev_V3 itself (guard below). Re-runnable (skips what already exists).
   Needs AD_A1636_ASRS_Dev_V2 on the same server (source of the copied rows).
   ===================================================================================== */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() NOT LIKE '%Test%' OR DB_NAME() = 'AD_A1636_ASRS_Dev_V3'
BEGIN
    RAISERROR('Test copy only (database name with "Test"). Nothing was run.', 16, 1);
    SET NOEXEC ON;
END
GO
BEGIN TRAN;
DECLARE @cols NVARCHAR(MAX), @sql NVARCHAR(MAX);

/* 1. SKUs */
SELECT @cols = STRING_AGG(CAST(QUOTENAME(c.name) AS NVARCHAR(MAX)), ',') FROM sys.columns c
WHERE c.object_id = OBJECT_ID('dbo.ASRS_Master_SKU') AND c.is_computed = 0 AND c.system_type_id <> 189
  AND EXISTS (SELECT 1 FROM AD_A1636_ASRS_Dev_V2.sys.columns s
              WHERE s.object_id = OBJECT_ID('AD_A1636_ASRS_Dev_V2.dbo.ASRS_Master_SKU') AND s.name = c.name COLLATE DATABASE_DEFAULT);
SET @sql = N'SET IDENTITY_INSERT dbo.ASRS_Master_SKU ON;
INSERT INTO dbo.ASRS_Master_SKU (' + @cols + N') SELECT ' + @cols + N' FROM AD_A1636_ASRS_Dev_V2.dbo.ASRS_Master_SKU S
WHERE S.SKUId IN (3, 29, 30, 33, 34, 605) AND NOT EXISTS (SELECT 1 FROM dbo.ASRS_Master_SKU X WHERE X.SKUId = S.SKUId);
SET IDENTITY_INSERT dbo.ASRS_Master_SKU OFF;';
EXEC (@sql);

/* 2. pallets HU 1 and 4 with totes */
SELECT @cols = STRING_AGG(CAST(QUOTENAME(c.name) AS NVARCHAR(MAX)), ',') FROM sys.columns c
WHERE c.object_id = OBJECT_ID('dbo.HU_Entry') AND c.is_computed = 0 AND c.system_type_id <> 189
  AND EXISTS (SELECT 1 FROM AD_A1636_ASRS_Dev_V2.sys.columns s
              WHERE s.object_id = OBJECT_ID('AD_A1636_ASRS_Dev_V2.dbo.HU_Entry') AND s.name = c.name COLLATE DATABASE_DEFAULT);
SET @sql = N'SET IDENTITY_INSERT dbo.HU_Entry ON;
INSERT INTO dbo.HU_Entry (' + @cols + N') SELECT ' + @cols + N' FROM AD_A1636_ASRS_Dev_V2.dbo.HU_Entry H
WHERE COALESCE(H.RootHUEntryId, H.HUEntryId) IN (1, 4) AND NOT EXISTS (SELECT 1 FROM dbo.HU_Entry X WHERE X.HUEntryId = H.HUEntryId);
SET IDENTITY_INSERT dbo.HU_Entry OFF;';
EXEC (@sql);

SELECT @cols = STRING_AGG(CAST(QUOTENAME(c.name) AS NVARCHAR(MAX)), ',') FROM sys.columns c
WHERE c.object_id = OBJECT_ID('dbo.HU_Article') AND c.is_computed = 0 AND c.system_type_id <> 189 AND c.is_identity = 0
  AND EXISTS (SELECT 1 FROM AD_A1636_ASRS_Dev_V2.sys.columns s
              WHERE s.object_id = OBJECT_ID('AD_A1636_ASRS_Dev_V2.dbo.HU_Article') AND s.name = c.name COLLATE DATABASE_DEFAULT);
SET @sql = N'INSERT INTO dbo.HU_Article (' + @cols + N') SELECT ' + @cols + N' FROM AD_A1636_ASRS_Dev_V2.dbo.HU_Article A
WHERE A.Ref_HUEntryId IN (SELECT HUEntryId FROM AD_A1636_ASRS_Dev_V2.dbo.HU_Entry WHERE COALESCE(RootHUEntryId, HUEntryId) IN (1, 4))
  AND NOT EXISTS (SELECT 1 FROM dbo.HU_Article X WHERE X.Ref_HUEntryId = A.Ref_HUEntryId);';
EXEC (@sql);

UPDATE L SET Ref_HUEntryId = V.Ref_HUEntryId, Ref_InventoryStatusId = V.Ref_InventoryStatusId
FROM dbo.ASRS_StorageLocation L
JOIN AD_A1636_ASRS_Dev_V2.dbo.ASRS_StorageLocation V ON V.LocationId = L.LocationId COLLATE DATABASE_DEFAULT
WHERE V.Ref_HUEntryId IN (1, 4) AND L.Ref_HUEntryId IS NULL;

INSERT INTO dbo.ASRS_HUEntry_Stagging (HUEntryId, TransactionType, ERP_UpdateFlag, CreatedOn)
SELECT V.HUEntryId, V.TransactionType, V.ERP_UpdateFlag, V.CreatedOn
FROM AD_A1636_ASRS_Dev_V2.dbo.ASRS_HUEntry_Stagging V
WHERE V.HUEntryId IN (1, 4) AND NOT EXISTS (SELECT 1 FROM dbo.ASRS_HUEntry_Stagging X WHERE X.HUEntryId = V.HUEntryId);

/* 3. bay claims of the test SKUs */
INSERT INTO dbo.ASRS_StoreIn_BayStorageControl (Ref_PhysicalZoneId, Ref_AisleId, [Level], Bay, Side, BayStorageStrategy, VSKUID, IsActive, CreatedOn, UpdatedOn)
SELECT V.Ref_PhysicalZoneId, V.Ref_AisleId, V.[Level], V.Bay, V.Side, V.BayStorageStrategy, V.VSKUID, V.IsActive, V.CreatedOn, V.UpdatedOn
FROM AD_A1636_ASRS_Dev_V2.dbo.ASRS_StoreIn_BayStorageControl V
WHERE (V.VSKUID LIKE '33~%' OR V.VSKUID LIKE '605~%' OR V.VSKUID LIKE '3~%' OR V.VSKUID LIKE '29~%')
  AND NOT EXISTS (SELECT 1 FROM dbo.ASRS_StoreIn_BayStorageControl X
                  WHERE X.Ref_PhysicalZoneId = V.Ref_PhysicalZoneId AND X.Ref_AisleId = V.Ref_AisleId AND X.[Level] = V.[Level]
                    AND X.Bay = V.Bay AND X.Side = V.Side COLLATE DATABASE_DEFAULT);

/* 4. old waves (pallets no longer exist) -> WZ */
UPDATE dbo.ASRS_StoreOut_Wave SET Ref_StatusId = dbo.ASRS_StatusId_Get('WZ')
WHERE WaveId IN (12333, 12337, 12353) AND Ref_StatusId = dbo.ASRS_StatusId_Get('WS');

COMMIT;
SELECT CONCAT('V3 test data: SKUs ', (SELECT COUNT(*) FROM dbo.ASRS_Master_SKU WHERE SKUId IN (3, 29, 30, 33, 34, 605)),
              ', HUs ', (SELECT COUNT(*) FROM dbo.HU_Entry WHERE COALESCE(RootHUEntryId, HUEntryId) IN (1, 4)),
              ', articles ', (SELECT COUNT(*) FROM dbo.HU_Article WHERE Ref_HUEntryId IN (3, 5, 6)),
              ', locations ', (SELECT COUNT(*) FROM dbo.ASRS_StorageLocation WHERE Ref_HUEntryId IN (1, 4)),
              ', bay claims ', (SELECT COUNT(*) FROM dbo.ASRS_StoreIn_BayStorageControl WHERE VSKUID LIKE '33~%' OR VSKUID LIKE '605~%' OR VSKUID LIKE '3~%' OR VSKUID LIKE '29~%'),
              ', open WS waves ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_Wave WHERE Ref_StatusId = dbo.ASRS_StatusId_Get('WS'))) AS Result;
GO
SET NOEXEC OFF;
GO
