-- Test    : A deleted HU marking row keeps the Observer's LastAttemptOn / LastAttemptResult in ASRS_StoreOut_HUMarking_Archive
-- Area    : observer
-- Type    : ROLLBACK
-- Ref     : audit fix F2 of 03-11-2026 (trigger TR_AfterHUMarkingDelete, guide S9)
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\test_audit_fixes.sql (F2; V2-era test rewritten for V3)
/* Cases (expected result):
     A0 trigger TR_AfterHUMarkingDelete exists and is enabled on ASRS_StoreOut_HUMarking (checked on V3 14-12-2026: yes)
     A1 a real marking row (pallet TST-AD-MA-P1 marked by a DMSR wave), LastAttemptOn 2026-11-03 10:00 / LastAttemptResult NO_LOCATION,
        closed and deleted -> archive row of the same HU / wave with LastAttemptOn 2026-11-03 10:00 and LastAttemptResult NO_LOCATION
   Test data: SKU 605 (fixture), pallet TST-AD-MA-P1 (2 totes x 50), order TST-AD-MA-1. Everything rolled back. */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #MA_Pallet @Barcode VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Loc VARCHAR(25), @t INT = 1, @Tote BIGINT, @HU BIGINT;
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
    WHILE @t <= 2
    BEGIN
        INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
        VALUES (CONCAT(@Barcode, '-T', @t), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
        SET @Tote = SCOPE_IDENTITY();
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty, InitialQTY,
                                PickedQTY, IsHold, EachesPerCaseSnapshot, CreatedOn, CreatedBy)
        VALUES (@Tote, 605, 'MA1', '2026-06-01', '2028-06-01', '2028-05-01', '2028-06-01', 50, 1, 50, 50, 0, 0, 50, GETDATE(), 1);
        SET @t += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = 24 WHERE LocationId = @Loc;
END
GO
DECLARE @Trg VARCHAR(20) = (SELECT TOP 1 CASE WHEN is_disabled = 0 THEN 'enabled' ELSE 'disabled' END FROM sys.triggers
                            WHERE name = 'TR_AfterHUMarkingDelete' AND parent_id = OBJECT_ID('dbo.ASRS_StoreOut_HUMarking'));
DECLARE @HU BIGINT, @Wave BIGINT, @HM BIGINT, @Marked VARCHAR(20), @A1 VARCHAR(100), @Left INT, @o VARCHAR(MAX);
BEGIN TRAN;
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
EXEC #MA_Pallet 'TST-AD-MA-P1';
CREATE TABLE #MA_Sink (Msg NVARCHAR(4000), [Status] INT);
INSERT INTO #MA_Sink EXEC ASRS_StoreOUT_Order_Add
    N'[{"HostOrderId":"TST-AD-MA-1","StoreOutRequestType":"DMSR","LineItems":[{"SKU":"000420360","OrderQty":"50","Batch":"MA1","IsHUQty":0,"LineItemSequence":1}]}]', 0, NULL, 0, 1, 0;
SET @o = (SELECT StoreOutOrderId, 1 AS [sequence] FROM ASRS_StoreOut_Order WHERE HostOrderId = 'TST-AD-MA-1' FOR JSON PATH);
CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
INSERT INTO #MA_Sink (Msg, [Status]) EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @StoreOutOrders = @o, @WaveName = NULL, @SoStation = '2', @Priority = 1,
     @IsConsolidateQty = 0, @IsAllowExceShortQty = 0, @UserId = 1, @ISExecOnRS = 0, @IsValidateStock = 0;
SELECT @HM = M.HUMarkingId, @HU = M.Ref_HUEntryId, @Wave = M.Ref_WaveId
FROM ASRS_StoreOut_HUMarking M JOIN HU_Entry H ON H.HUEntryId = M.Ref_HUEntryId WHERE H.HUBarcode = 'TST-AD-MA-P1' AND M.IsActive = 1;
SET @Marked = CASE WHEN @HM IS NULL THEN 'not marked' ELSE 'marked' END;
-- the Observer's last attempt on the marking, then the marking is closed and deleted (the trigger archives it)
UPDATE ASRS_StoreOut_HUMarking SET LastAttemptOn = '2026-11-03 10:00', LastAttemptResult = 'NO_LOCATION' WHERE HUMarkingId = @HM;
UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE HUMarkingId = @HM;
DELETE FROM ASRS_StoreOut_HUMarking WHERE HUMarkingId = @HM;
SELECT TOP 1 @A1 = CONCAT(CONVERT(VARCHAR(16), LastAttemptOn, 120), ' ', ISNULL(LastAttemptResult, 'NULL'))
FROM ASRS_StoreOut_HUMarking_Archive WHERE Ref_HUEntryId = @HU AND Ref_WaveId = @Wave ORDER BY CreatedOn DESC;
SELECT TOP 1 'A1' T, Ref_HUEntryId, Ref_WaveId, LastAttemptOn, LastAttemptResult FROM ASRS_StoreOut_HUMarking_Archive
WHERE Ref_HUEntryId = @HU AND Ref_WaveId = @Wave ORDER BY CreatedOn DESC;
IF @@TRANCOUNT > 0 ROLLBACK;
SET @Left = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'TST-AD-MA-%') + (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'TST-AD-MA-%');
EXEC #TS_Check 'A0 trigger TR_AfterHUMarkingDelete exists and is enabled', 'enabled', @Trg;
EXEC #TS_Check 'A1 setup: test pallet marked by the wave', 'marked', @Marked;
EXEC #TS_Check 'A1 deleted marking -> archive keeps LastAttemptOn / LastAttemptResult', '2026-11-03 10:00 NO_LOCATION', @A1;
EXEC #TS_Check 'no test data left after rollback', 0, @Left;
GO
:r _common\_end.sql
