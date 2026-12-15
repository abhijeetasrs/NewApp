-- Test    : Observer V4 balanced dock feeding (round robin): two waves of the same priority on two docks each get a pallet in one cycle
-- Area    : observer
-- Type    : ROLLBACK
-- Ref     : package 11o ID11-O1 (manager case S1/S2, 04_Tests\T12_Package11o.md)
-- Owner   : Abhijeet            Created: 23-11-2026
-- Was     : tests\v3\test_v3_11o_round_robin.sql
/* =====================================================================================
   Test for package 11o ID11-O1 (Observer V4 balanced dock feeding / round robin), V3 test copy only, after
   tests\v3\00_V3_TestData.sql and SQL\V3\HM21_11o-11r_Merged (11o + 01..06).
   Like the manager's case S1/S2 (04_Tests\T12_Package11o.md), but on V3 data:
     2 test docks ZZRR-D1 / ZZRR-D2 (own conveyor ids), one INVHU wave per dock, SAME priority 2,
     wave W1 (dock 1) older than W2 (dock 2); each wave has 2 pallets: one on 4D level 1, one on level 2.
     Max4DPerLevel = 1 -> one Observer cycle can give out 2 tasks (one per level).
   Expected NEW (11o Assign): one task for each dock (D1 and D2), i.e. both waves get a pallet.
   Expected OLD (Assign before 11o, from ZBK_HM21_11o_ObjectDef): both tasks for the older wave W1 (dock 1), dock 2 gets nothing.
   Each pass runs in its own transaction that is ALWAYS rolled back (Observer with @AllowInTran = 1); nothing is kept.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #RR_Pallet @Barcode VARCHAR(40), @Level INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @HU BIGINT, @Tote BIGINT;
    SELECT TOP 1 @Loc = SL.LocationId FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= 2 AND SL.[Level] = @Level AND SL.Ref_HUEntryId IS NULL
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
    INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, TotalEachesQty, ArticleQty, Qty, InitialQTY, PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
    VALUES (@Tote, 605, 'RR', '2026-06-01', 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
CREATE OR ALTER PROCEDURE #RR_Wave @Host VARCHAR(40), @P1 VARCHAR(40), @P2 VARCHAR(40), @DockId INT, @AgeMin INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @j VARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","Customer":"Internal","Priority":"Medium","StoreOutRequestType":"INVHU","LineItems":[{"HUBarcodes":"', @P1, '"},{"HUBarcodes":"', @P2, '"}]}]');
    CREATE TABLE #RR_Sink (Msg NVARCHAR(4000), [Status] INT);
    INSERT INTO #RR_Sink EXEC ASRS_StoreOUT_Order_Add @j, 0, NULL, 0, 1, 0;     -- order only
    DECLARE @o VARCHAR(MAX) = (SELECT StoreOutOrderId, 1 AS [sequence] FROM ASRS_StoreOut_Order WHERE HostOrderId = @Host FOR JSON PATH);
    CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
    DECLARE @s VARCHAR(10) = CAST(@DockId AS VARCHAR(10));
    INSERT INTO #RR_Sink (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @o, @WaveName = NULL, @SoStation = @s, @Priority = 2,
         @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
    DECLARE @W BIGINT = (SELECT MAX(WaveId) FROM #WC_Response);
    UPDATE ASRS_StoreOut_Wave SET StartedOn = DATEADD(MINUTE, -@AgeMin, GETUTCDATE()), CreatedOn = DATEADD(MINUTE, -@AgeMin, GETUTCDATE()) WHERE WaveId = @W;
    INSERT INTO #RR_Setup SELECT @Host, @W, W.OutBoundStationId, W.[Priority], (SELECT TOP 1 LEFT(Msg, 60) FROM #WC_Response),
           (SELECT COUNT(*) FROM ASRS_StoreOut_HUMarking M WHERE M.Ref_WaveId = @W AND M.IsActive = 1)
    FROM ASRS_StoreOut_Wave W WHERE W.WaveId = @W;
END
GO
DECLARE @R TABLE (Pass VARCHAR(5), Seq INT, HUBarcode VARCHAR(40), FromLevel INT, Dock VARCHAR(50), Wave VARCHAR(40), Op VARCHAR(5))   -- pallet ZZRR-P1x belongs to W1 (dock ZZRR1), ZZRR-P2x to W2 (dock ZZRR2);
DECLARE @S TABLE (Pass VARCHAR(5), Host VARCHAR(40), WaveId BIGINT, Dock VARCHAR(50), Prio INT, Msg VARCHAR(60), Marked INT);
DECLARE @Out TABLE (Pass VARCHAR(5), Msg NVARCHAR(400));
DECLARE @Pass VARCHAR(5), @i INT = 1, @json NVARCHAR(MAX), @d NVARCHAR(MAX), @k INT;
-- (suite 14-12-2026) only the NEW pass runs in the suite: the OLD pass ALTERs ASRS_SO4_Assign (inside a rolled-back transaction) to
-- compare with the code before 11o. For that manual comparison set @Passes = 2.
DECLARE @Passes INT = 1;
WHILE @i <= @Passes
BEGIN
    SET @Pass = CASE @i WHEN 1 THEN 'NEW' ELSE 'OLD' END;
    BEGIN TRAN;
    IF @Pass = 'OLD'
    BEGIN   -- Assign as it was before 11o (backup taken by 11o_00), only inside this rolled-back transaction
        SELECT @d = Definition FROM dbo.ZBK_HM21_11o_ObjectDef WHERE ObjName = 'ASRS_SO4_Assign';
        SET @k = CHARINDEX(N'CREATE', @d);
        SET @d = STUFF(@d, @k, 6, N'ALTER');
        EXEC sp_executesql @d;
    END
    -- setup: no other open waves / markings, 2 test docks, 4 pallets, 2 waves (same priority, W1 older)
    UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
    UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
    INSERT INTO ADCI_Master_Dock (DockName, DockConvId, DockType, IsActive, CreatedOn, CreatedBy, UpdatedOn, UpdatedBy, Ref_GateID)
    VALUES ('ZZRR-D1', 'ZZRR1', 'OB', 1, GETDATE(), 1, GETDATE(), 1, 1), ('ZZRR-D2', 'ZZRR2', 'OB', 1, GETDATE(), 1, GETDATE(), 1, 1);
    DECLARE @D1 INT = (SELECT ID FROM ADCI_Master_Dock WHERE DockName = 'ZZRR-D1'), @D2 INT = (SELECT ID FROM ADCI_Master_Dock WHERE DockName = 'ZZRR-D2');
    EXEC #RR_Pallet 'ZZRR-P11', 1; EXEC #RR_Pallet 'ZZRR-P12', 2;   -- wave 1 pallets: level 1, level 2
    EXEC #RR_Pallet 'ZZRR-P21', 1; EXEC #RR_Pallet 'ZZRR-P22', 2;   -- wave 2 pallets: level 1, level 2
    CREATE TABLE #RR_Setup (Host VARCHAR(40), WaveId BIGINT, Dock VARCHAR(50), Prio INT, Msg VARCHAR(60), Marked INT);
    EXEC #RR_Wave 'ZZRR-W1', 'ZZRR-P11', 'ZZRR-P12', @D1, 40;     -- older
    EXEC #RR_Wave 'ZZRR-W2', 'ZZRR-P21', 'ZZRR-P22', @D2, 10;     -- newer
    INSERT INTO @S SELECT @Pass, * FROM #RR_Setup;
    -- one Observer cycle
    EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @json OUTPUT, @AllowInTran = 1;
    INSERT INTO @Out VALUES (@Pass, LEFT(COALESCE(JSON_VALUE(@json, '$.Msg'), JSON_VALUE(@json, '$[0].Msg'), LEFT(@json, 300)), 400));
    INSERT INTO @R
    SELECT @Pass, ROW_NUMBER() OVER (ORDER BY C.SequenceNo), H.HUBarcode, F.[Level], CASE WHEN H.HUBarcode LIKE 'ZZRR-P1%' THEN 'ZZRR1' ELSE 'ZZRR2' END, CASE WHEN H.HUBarcode LIKE 'ZZRR-P1%' THEN 'ZZRR-W1' ELSE 'ZZRR-W2' END, C.OperationType
    FROM ASRS_HUCommands C
    JOIN HU_Entry H ON H.HUEntryId = C.Ref_HU_EntryId
    LEFT JOIN ASRS_StorageLocation F ON F.LocationId = LTRIM(RTRIM(C.FromLocationId))
    WHERE H.HUBarcode LIKE 'ZZRR-P%';
    DROP TABLE #RR_Setup;
    IF @@TRANCOUNT > 0 ROLLBACK;
    SET @i += 1;
END
PRINT '=== SETUP per pass (2 waves, same priority 2, one per test dock; Marked = pallets marked)';
SELECT * FROM @S ORDER BY Pass, Host;
PRINT '=== Observer cycle message';
SELECT * FROM @Out;
PRINT '=== Commands per pass. Expect NEW: one for dock ZZRR1 (W1) and one for dock ZZRR2 (W2). OLD (before 11o): both for ZZRR1 (W1).';
SELECT * FROM @R ORDER BY Pass, Seq;
SELECT Pass, Dock, COUNT(*) AS Tasks FROM @R GROUP BY Pass, Dock ORDER BY Pass, Dock;
SELECT CASE WHEN EXISTS (SELECT 1 FROM ADCI_Master_Dock WHERE DockName LIKE 'ZZRR%') OR EXISTS (SELECT 1 FROM HU_Entry WHERE HUBarcode LIKE 'ZZRR%')
            THEN 'LEFTOVER TEST DATA' ELSE 'clean: no test data left' END AS AfterRollback;
DECLARE @NewTasks VARCHAR(100) = (SELECT STRING_AGG(CONCAT(Dock, ':', N), ',') WITHIN GROUP (ORDER BY Dock)
                                  FROM (SELECT Dock, COUNT(*) AS N FROM @R WHERE Pass = 'NEW' GROUP BY Dock) X),
        @Marked VARCHAR(50) = (SELECT STRING_AGG(CONCAT(Host, ':', Marked), ',') WITHIN GROUP (ORDER BY Host) FROM @S WHERE Pass = 'NEW'),
        @CycleMsg NVARCHAR(400) = (SELECT TOP 1 Msg FROM @Out WHERE Pass = 'NEW'),
        @Left INT = (SELECT COUNT(*) FROM ADCI_Master_Dock WHERE DockName LIKE 'ZZRR%') + (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'ZZRR%');
EXEC #TS_Check 'setup: both waves marked 2 pallets', 'ZZRR-W1:2,ZZRR-W2:2', @Marked;
EXEC #TS_Check 'one Observer cycle: one task for each dock (round robin)', 'ZZRR1:1,ZZRR2:1', @NewTasks, @CycleMsg;
EXEC #TS_Check 'no test data left after rollback', 0, @Left;
GO
:r _common\_end.sql
