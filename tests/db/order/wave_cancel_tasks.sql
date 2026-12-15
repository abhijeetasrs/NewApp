-- Test    : Wave cancel with tasks: only the not-started part is cancelled (marked, untasked pallet unmarked; tasked pallet, its command and allocation kept); order OX, wave WX
-- Area    : order
-- Type    : ROLLBACK
-- Ref     : BR-IO-05 (OB_01, G2)
-- Owner   : Abhijeet            Created: 03-12-2026
-- Was     : tests\v3\test_v3_brio05_wave_cancel.sql
/* =====================================================================================
   Test BR-IO-05 (03-12-2026) - wave cancel when tasks exist: only tasks not yet started may be cancelled (OB_01 BR-IO-05, G2)
   V3 test copy only, ROLLED BACK. No code change - proves the live path:
   UI ASRS_StoreOUT_WaveCancel_HUUnMarking -> ASRS_Process_SO_Status_Upd 'WX' -> ASRS_StoreOUT_Wave_HUUnMarking (v2.1, HM21-T9).
   Setup: pallet P1 (2 totes x 10), DEF order 40 (policy ExecuteAvailableQty) -> P1 marked 20, 20 pending; Observer (ASRS_SO4_Run)
   tasks P1 (command); then pallet P2 (2 totes x 10) + retry job -> P2 marked for the pending 20, NOT tasked.
   Wave cancel -> expected: P2 unmarked, back to SI, its allocation rows closed; P1 (tasked) untouched: still RO, its command still
   there, its allocation TASKED; order OX, wave WX.
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
IF OBJECT_ID('tempdb..#WLog') IS NOT NULL DROP TABLE #WLog;
CREATE TABLE #WLog (Seq INT IDENTITY, Step VARCHAR(40), Info NVARCHAR(1000));
GO
CREATE OR ALTER PROCEDURE #Snap @Step VARCHAR(40), @P1 BIGINT, @P2 BIGINT, @W BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT #WLog (Step, Info)
    SELECT @Step, CONCAT(
        'P1 ', (SELECT S.[Status] FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId WHERE H.HUEntryId = @P1),
        ' mark act ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_HUMarking WHERE Ref_HUEntryId = @P1 AND IsActive = 1),
        ' picked-up ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_HUMarking WHERE Ref_HUEntryId = @P1 AND IsPickedup = 1),
        ' cmd ', (SELECT COUNT(*) FROM dbo.ASRS_HUCommands WHERE Ref_HU_EntryId = @P1),
        ' alloc ', ISNULL((SELECT STRING_AGG(CONCAT(CASE WHEN IsActive = 1 THEN 'active' ELSE ISNULL(CloseReason, 'closed') END, ':', QtyToPick), ',') FROM dbo.ASRS_StoreOut_HUMarking_HUAllocation WHERE Ref_HUEntryId = @P1), '-'),
        ' || P2 ', (SELECT S.[Status] FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId WHERE H.HUEntryId = @P2),
        ' mark act ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_HUMarking WHERE Ref_HUEntryId = @P2 AND IsActive = 1),
        ' cmd ', (SELECT COUNT(*) FROM dbo.ASRS_HUCommands WHERE Ref_HU_EntryId = @P2),
        ' alloc ', ISNULL((SELECT STRING_AGG(CONCAT(CASE WHEN IsActive = 1 THEN 'active' ELSE ISNULL(CloseReason, 'closed') END, ':', QtyToPick), ',') FROM dbo.ASRS_StoreOut_HUMarking_HUAllocation WHERE Ref_HUEntryId = @P2), '-'),
        ' || order ', (SELECT S.[Status] FROM dbo.ASRS_StoreOut_Order O JOIN dbo.ASRS_StoreOut_Wave_Orders WO ON WO.Ref_StoreOutOrderId = O.StoreOutOrderId JOIN dbo.ASRS_Master_Status S ON S.StatusId = O.Ref_StatusId WHERE WO.Ref_WaveId = @W),
        ' wave ', (SELECT S.[Status] FROM dbo.ASRS_StoreOut_Wave WV JOIN dbo.ASRS_Master_Status S ON S.StatusId = WV.Ref_StatusId WHERE WV.WaveId = @W));
END
GO
DECLARE @P1 BIGINT, @P2 BIGINT, @L VARCHAR(30), @J NVARCHAR(MAX), @Out NVARCHAR(MAX), @W BIGINT, @RJ NVARCHAR(MAX), @E NVARCHAR(2000);
BEGIN TRAN;
BEGIN TRY
    UPDATE dbo.Common_Master_Rule SET DefaultValue = 'ExecuteAvailableQty' WHERE RuleName = 'StoreOutOrderExecutionPolicy';
    UPDATE H SET IsHold = 1 FROM dbo.HU_Entry H
    WHERE H.IsClose = 0 AND H.HUBarcode NOT LIKE 'ZZWXC%'
      AND EXISTS (SELECT 1 FROM dbo.HU_Article A JOIN dbo.HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId
                  WHERE A.Ref_SKUId = 8061 AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
    UPDATE dbo.ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;

    EXEC dbo.ZZTEST_HM21_Pallet @Barcode = 'ZZWXCA', @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P1 OUTPUT, @Loc = @L OUTPUT;
    UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.RootHUEntryId = @P1;
    UPDATE dbo.HU_Entry SET Ref_Current_PhysicalZone = 1 WHERE HUEntryId = @P1;
    SET @J = N'[{"HostOrderId":"ZZWXC-1","HostOrderDate":"2026-12-03","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":40}]}]';
    EXEC dbo.ZZTEST_HM21_Cycle @Json = @J, @Validate = 1, @Out = @Out OUTPUT, @WaveId = @W OUTPUT;
    EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;
    EXEC dbo.ZZTEST_HM21_Pallet @Barcode = 'ZZWXCB', @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P2 OUTPUT, @Loc = @L OUTPUT;
    UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.RootHUEntryId = @P2;
    UPDATE dbo.HU_Entry SET Ref_Current_PhysicalZone = 1 WHERE HUEntryId = @P2;
    EXEC dbo.ASRS_StoreOUT_Wave_ShortStock_Retry @SKUId = 8061, @UserId = 1, @ReturnResponse = 0;
    EXEC #Snap '1 before cancel', @P1, @P2, @W;

    -- (suite 14-12-2026) #R renamed #T_CancelRes: the marking engine uses #R (same-named caller temp table breaks it)
    CREATE TABLE #T_CancelRes (Msg NVARCHAR(400), [Status] INT);
    INSERT INTO #T_CancelRes EXEC dbo.ASRS_StoreOUT_WaveCancel_HUUnMarking @WaveId = @W, @UserId = 1;
    INSERT #WLog (Step, Info) SELECT '2 cancel result', CONCAT(Msg, ' | St ', [Status]) FROM #T_CancelRes;
    EXEC #Snap '3 after cancel', @P1, @P2, @W;
END TRY
BEGIN CATCH
    SET @E = CONCAT(ERROR_MESSAGE(), ' (', ERROR_PROCEDURE(), ' ', ERROR_LINE(), ')');
END CATCH
DECLARE @Keep TABLE (Step VARCHAR(40), Info NVARCHAR(1000));
IF XACT_STATE() <> -1 INSERT @Keep SELECT Step, Info FROM #WLog;
WHILE @@TRANCOUNT > 0 ROLLBACK;
DELETE #WLog;
INSERT #WLog (Step, Info) SELECT Step, Info FROM @Keep;
IF @E IS NOT NULL INSERT #WLog (Step, Info) VALUES ('ERROR', @E);
SELECT Step, Info FROM #WLog ORDER BY Seq;
SELECT CONCAT('leftover test pallets: ', COUNT(*)) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZWXC%';
DECLARE @I1 NVARCHAR(1000) = (SELECT TOP 1 Info FROM #WLog WHERE Step = '1 before cancel'),
        @I3 NVARCHAR(1000) = (SELECT TOP 1 Info FROM #WLog WHERE Step = '3 after cancel'),
        @Err NVARCHAR(1000) = (SELECT TOP 1 Info FROM #WLog WHERE Step = 'ERROR'), @y1 NVARCHAR(1000), @y2 NVARCHAR(1000), @y3 NVARCHAR(1000),
        @x1 NVARCHAR(1000), @x2 NVARCHAR(1000), @o NVARCHAR(200), @v NVARCHAR(1000), @Left INT = (SELECT COUNT(*) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZWXC%');
SELECT @y1 = LEFT(@I1, CHARINDEX(' || P2', @I1 + ' || P2')), @y2 = SUBSTRING(@I1, CHARINDEX(' || P2', @I1 + ' || P2'), CHARINDEX(' || order', @I1 + ' || order') - CHARINDEX(' || P2', @I1 + ' || P2')),
       @x1 = LEFT(@I3, CHARINDEX(' || P2', @I3 + ' || P2')), @x2 = SUBSTRING(@I3, CHARINDEX(' || P2', @I3 + ' || P2'), CHARINDEX(' || order', @I3 + ' || order') - CHARINDEX(' || P2', @I3 + ' || P2')),
       @o = SUBSTRING(@I3, CHARINDEX(' || order', @I3 + ' || order') + 4, 200);
SET @v = CASE WHEN @y1 LIKE 'P1 RO %' AND @y1 NOT LIKE '% cmd 0 %' AND @y2 LIKE '% mark act 1 cmd 0 %' THEN 'P1 tasked, P2 marked not tasked' ELSE ISNULL(@I1, '(no row)') END;
EXEC #TS_Check 'setup: P1 tasked (RO + command), P2 marked for the pending qty, no command', 'P1 tasked, P2 marked not tasked', @v, @Err;
SET @v = CASE WHEN @x1 LIKE 'P1 RO %' AND @x1 NOT LIKE '% cmd 0 %' THEN 'RO, command kept' ELSE ISNULL(@x1, '(no row)') END;
EXEC #TS_Check 'after cancel: P1 (tasked) still RO, command still there', 'RO, command kept', @v;
SET @v = CASE WHEN @x1 LIKE '%alloc %TASKED%' THEN 'TASKED' ELSE ISNULL(@x1, '(no row)') END;
EXEC #TS_Check 'after cancel: P1 allocation TASKED', 'TASKED', @v;
SET @v = CASE WHEN @x2 LIKE ' || P2 SI mark act 0 cmd 0 alloc %' AND SUBSTRING(@x2, CHARINDEX('alloc', @x2), 400) NOT LIKE '%active%' THEN 'SI, unmarked, allocation closed' ELSE ISNULL(@x2, '(no row)') END;
EXEC #TS_Check 'after cancel: P2 unmarked, back to SI, allocation rows closed', 'SI, unmarked, allocation closed', @v;
EXEC #TS_Check 'after cancel: order OX, wave WX', 'order OX wave WX', @o;
EXEC #TS_Check 'no test data left after rollback', 0, @Left;
GO
:r _common\_end.sql
