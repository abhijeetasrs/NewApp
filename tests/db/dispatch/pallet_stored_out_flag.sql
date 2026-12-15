-- Test    : Pallet_DispatchDetail.IsStoredOut set when the pallet's store-out is complete (SO or OP), not before (ASRS_StoreOUT_Wave_Tracker)
-- Area    : dispatch
-- Type    : ROLLBACK
-- Ref     : OI-T2
-- Owner   : Abhijeet            Created: 30-11-2026
-- Was     : tests\v3\test_v3_oit2_isstoredout.sql
/* =====================================================================================
   Test OI-T2 (30-Nov-2026) - Pallet_DispatchDetail.IsStoredOut set when the pallet's store-out is complete (ASRS_StoreOUT_Wave_Tracker).
   V3 test copy only. Each case in its own transaction, ROLLED BACK (nothing kept). SKU BLK_SKU_A01 (8061), pallet with 2 totes of 10.
   Real flow: DEF order 15 -> wave + marking (ZZTEST_HM21_Cycle) -> Observer (ASRS_SO4_Run) -> TO -> SO or OP (ASRS_HU_Entry_Status_Add).
   Per step: IsStoredOut of the pallet's dispatch rows, drop time set, and "still in storage" rows as the readers count them
   (ASRS_StoreOUT_Exception_Replace / ASRS_Mark_Suspicious_Location: IsStoredOut = 0 AND PickedQty = 0).
   A  whole pallet leaves: TO -> SO      expected new: after marking / TO IsStoredOut 0 (in storage 1); after SO IsStoredOut 1 (in storage 0)
                                         old: IsStoredOut 0 after SO (in storage 1)
   B  pallet to GTP: TO -> OP            expected new: after OP IsStoredOut 1; old 0
   Run before and after the deploy and compare.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON; SET ANSI_WARNINGS ON;

DECLARE @TLog TABLE (Id INT IDENTITY, CaseId CHAR(1), Step VARCHAR(30), Info NVARCHAR(1000));
DECLARE @Cases VARCHAR(5) = 'AB', @i INT = 1, @CaseId CHAR(1);
WHILE @i <= LEN(@Cases)
BEGIN
    SET @CaseId = SUBSTRING(@Cases, @i, 1);
    DECLARE @P BIGINT, @L VARCHAR(30), @J NVARCHAR(MAX), @Out NVARCHAR(MAX), @W BIGINT, @RJ NVARCHAR(MAX), @E NVARCHAR(2000),
            @Pre VARCHAR(20) = CONCAT('ZZTOIT2', @CaseId), @Host VARCHAR(50) = CONCAT('ZZTOIT2-', @CaseId), @Step VARCHAR(30);
    SELECT @P = NULL, @W = NULL, @E = NULL;
    BEGIN TRAN;
    BEGIN TRY
        UPDATE dbo.Common_Master_Rule SET DefaultValue = 'ExecuteAvailableQty' WHERE RuleName = 'StoreOutOrderExecutionPolicy';
        UPDATE H SET IsHold = 1 FROM dbo.HU_Entry H
        WHERE H.IsClose = 0 AND H.HUBarcode NOT LIKE @Pre + '%'
          AND EXISTS (SELECT 1 FROM dbo.HU_Article A JOIN dbo.HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId
                      WHERE A.Ref_SKUId = 8061 AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
        EXEC dbo.ZZTEST_HM21_Pallet @Barcode = @Pre, @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P OUTPUT, @Loc = @L OUTPUT;
        UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.RootHUEntryId = @P;
        UPDATE dbo.HU_Entry SET Ref_Current_PhysicalZone = 1 WHERE HUEntryId = @P;
        SET @J = CONCAT('[{"HostOrderId":"', @Host, '","HostOrderDate":"2026-11-30","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":15}]}]');
        EXEC dbo.ZZTEST_HM21_Cycle @Json = @J, @Validate = 1, @Out = @Out OUTPUT, @WaveId = @W OUTPUT;
        EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;

        DECLARE @s INT = 1;
        WHILE @s <= 3
        BEGIN
            IF @s = 2 EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
            IF @s = 3 AND @CaseId = 'A' EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'SO', @Remark = 'test whole pallet out', @UserId = 1;
            IF @s = 3 AND @CaseId = 'B' EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'OP', @Remark = 'test at GTP', @UserId = 1;
            SET @Step = CASE @s WHEN 1 THEN '1 marked + observer' WHEN 2 THEN '2 TO' ELSE CASE @CaseId WHEN 'A' THEN '3 SO' ELSE '3 OP' END END;
            INSERT @TLog (CaseId, Step, Info)
            SELECT @CaseId, @Step,
                   CONCAT('unit ', (SELECT MS.[Status] FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status MS ON MS.StatusId = H.Ref_StatusId WHERE H.HUEntryId = @P),
                          ' | dispatch rows ', COUNT(*),
                          ' | IsStoredOut=1 ', SUM(CASE WHEN D.IsStoredOut = 1 THEN 1 ELSE 0 END),
                          ' | dropped ', SUM(CASE WHEN D.DropedAtSOStationOn IS NOT NULL THEN 1 ELSE 0 END),
                          ' | in storage (reader filter) ', SUM(CASE WHEN ISNULL(D.IsStoredOut, 0) = 0 AND ISNULL(D.PickedQty, 0) = 0 THEN 1 ELSE 0 END),
                          ' | order ', (SELECT MS.[Status] FROM dbo.ASRS_StoreOut_Order O JOIN dbo.ASRS_Master_Status MS ON MS.StatusId = O.Ref_StatusId WHERE O.HostOrderId = @Host))
            FROM dbo.ASRS_StoreOut_Pallet_DispatchDetail D WHERE D.Ref_HUEntryId = @P;
            SET @s += 1;
        END
    END TRY
    BEGIN CATCH
        SET @E = CONCAT('ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ':', ERROR_LINE(), ' ', ERROR_MESSAGE());
    END CATCH
    WHILE @@TRANCOUNT > 0 ROLLBACK;
    IF @E IS NOT NULL INSERT @TLog (CaseId, Step, Info) VALUES (@CaseId, '!', @E);
    SET @i += 1;
END
SELECT CaseId, Step, Info FROM @TLog ORDER BY Id;
SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZTOIT2%')
              OR EXISTS (SELECT 1 FROM dbo.ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZTOIT2%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
-- per step: "IsStoredOut=1 n | in storage n"
DECLARE @K TABLE (CaseId CHAR(1), Step VARCHAR(30), K VARCHAR(100));
INSERT @K SELECT CaseId, Step, CASE WHEN Info LIKE '%IsStoredOut=1 %' THEN CONCAT('stored out ',
           SUBSTRING(Info, CHARINDEX('IsStoredOut=1 ', Info) + 14, CHARINDEX(' |', Info, CHARINDEX('IsStoredOut=1 ', Info)) - CHARINDEX('IsStoredOut=1 ', Info) - 14),
           ', in storage ', SUBSTRING(Info, CHARINDEX('(reader filter) ', Info) + 16, CHARINDEX(' |', Info, CHARINDEX('(reader filter) ', Info)) - CHARINDEX('(reader filter) ', Info) - 16))
           ELSE Info END FROM @TLog WHERE Step <> '!';
DECLARE @A1 VARCHAR(100) = (SELECT K FROM @K WHERE CaseId = 'A' AND Step LIKE '1%'), @A2 VARCHAR(100) = (SELECT K FROM @K WHERE CaseId = 'A' AND Step LIKE '2%'),
        @A3 VARCHAR(100) = (SELECT K FROM @K WHERE CaseId = 'A' AND Step LIKE '3%'), @B3 VARCHAR(100) = (SELECT K FROM @K WHERE CaseId = 'B' AND Step LIKE '3%'),
        @EA NVARCHAR(1000) = (SELECT Info FROM @TLog WHERE CaseId = 'A' AND Step = '!'), @EB NVARCHAR(1000) = (SELECT Info FROM @TLog WHERE CaseId = 'B' AND Step = '!'),
        @Left INT = (SELECT COUNT(*) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZTOIT2%') + (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZTOIT2%');
EXEC #TS_Check 'A after marking + Observer -> not stored out', 'stored out 0, in storage 1', @A1, @EA;
EXEC #TS_Check 'A after TO -> not stored out', 'stored out 0, in storage 1', @A2;
EXEC #TS_Check 'A whole pallet SO -> stored out', 'stored out 1, in storage 0', @A3;
EXEC #TS_Check 'B pallet OP at GTP -> stored out', 'stored out 1, in storage 0', @B3, @EB;
EXEC #TS_Check 'no test data left after rollback', 0, @Left;
GO
:r _common\_end.sql
