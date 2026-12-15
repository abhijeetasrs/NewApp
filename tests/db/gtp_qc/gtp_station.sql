-- Test    : GTP station procedures: PickInfo, PickComplete (return / confirm empty / QC), EmptyConfirm, ShortPick (short alert or re-mark)
-- Area    : gtp_qc
-- Type    : ROLLBACK
-- Ref     : FSD-6.9.2 (SQL\V3\FSD-6.9.2_GTP_Station.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_fsd692_gtp_station.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test FSD-6.9.2 (02-12-2026) - GTP station procedures (SQL\V3\FSD-6.9.2_GTP_Station.sql)
   V3 test copy only. Each case in its own transaction, ROLLED BACK. SKU BLK_SKU_A01 (8061), totes of 10 eaches, batch B1.
   Real flow per case: pallet (ZZTEST_HM21_Pallet) -> DEF order + wave + marking (ZZTEST_HM21_Cycle) -> Observer (ASRS_SO4_Run)
   -> TO -> OP at GTP -> tote picks (ASRS_ChildHUPicking_Confirmation) -> the GTP procedures.
     G1 pallet 3 totes, order 20: PickInfo -> 2 totes to pick; 1 picked -> 1 to pick; PickComplete -> refused (1 left);
        2nd picked -> PickComplete -> RETURN_TO_STORAGE (1 tote left on the pallet, nothing else marked)
     G2 pallet 2 totes, order 20: both picked (pallet SO) -> PickComplete CONFIRM_EMPTY -> EmptyConfirm yes -> STACKER
     G3 same, EmptyConfirm no -> QC, ExceptionLog GTP_NOT_EMPTY, outbox GTP_PalletMismatch
     G4 pallet 2 totes, order 20: 1 picked, ShortPick (no other stock) -> 10 short, SHORT_TO_WM, outbox GTP_ShortPick,
        PickComplete -> QC
     G5 same + a 2nd pallet of batch B1 in storage: ShortPick -> 10 re-marked on the 2nd pallet (REMARKED), no alert
     G6 PickInfo of an unknown pallet -> Status 0; ShortPick before any tote is picked (pallet found empty) -> all 20 short, alert
   ===================================================================================== */
:r _common\_begin.sql
/* suite 14-12-2026: the test objects dbo.ZZTEST_HM21_Pallet / dbo.ZZTEST_HM21_Cycle (HM v2.1 test pack) are not on V3 any more
   (V3 = team DB since 14-Dec). Same helpers as temp procedures (logic copied from AD_A1636_ASRS_QA_V2: ZZTEST_HM21_Pallet +
   ZZTEST_SC_Loc + ZZTEST_SC_MkHU, ZZTEST_HM21_Cycle + ZZTEST_WC_Copy; the cycle returns only the order / wave messages in @Out). */
CREATE OR ALTER PROCEDURE #ZZ_Pallet
    @Barcode VARCHAR(30), @Totes NVARCHAR(MAX), @NoChild BIT = 0, @St VARCHAR(2) = 'SI', @Id BIGINT = NULL OUTPUT, @Loc VARCHAR(30) = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET @Loc = (SELECT LocationId FROM
           (SELECT SL.LocationId, DENSE_RANK() OVER (ORDER BY SL.Ref_AisleId DESC, SL.Side, SL.Bay, SL.[Level]) rn,
                   ROW_NUMBER() OVER (PARTITION BY SL.Ref_AisleId, SL.Side, SL.Bay, SL.[Level] ORDER BY SL.LocationId) bn
            FROM dbo.ASRS_StorageLocation SL
            WHERE SL.Ref_LocationConfigStatusId = 26 AND SL.Zone = 1 AND SL.Ref_LogicalZoneId IS NULL
              AND NOT EXISTS (SELECT 1 FROM dbo.ASRS_StorageLocation S2 WHERE S2.Ref_AisleId = SL.Ref_AisleId AND S2.Side = SL.Side AND S2.Bay = SL.Bay
                                AND S2.[Level] = SL.[Level] AND (S2.Ref_HUEntryId IS NOT NULL OR S2.Ref_InventoryStatusId <> 21))) X
            WHERE bn = 1 AND rn = 1);
    IF @Loc IS NULL BEGIN; THROW 50001, 'ZZ_Pallet: no free location', 1; END
    INSERT dbo.HU_Entry (HUBarcode, Ref_StatusId, StorageLocation, IsHold, IsClose, CreatedBy, StoreInTime) VALUES (@Barcode, dbo.ASRS_StatusId_Get(@St), @Loc, 0, 0, 1, GETDATE());
    SET @Id = SCOPE_IDENTITY();
    UPDATE dbo.ASRS_StorageLocation SET Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC'), Ref_HUEntryId = @Id WHERE LocationId = @Loc;
    DECLARE @n INT = 0, @T BIGINT, @S INT, @B VARCHAR(30), @Q INT, @D DATETIME, @E DATE, @E1 DATE, @E2 DATE;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT S, ISNULL(B, 'B1'), Q, ISNULL(D, '20260101'), E, E1, E2 FROM OPENJSON(@Totes) WITH (S INT, B VARCHAR(30), Q INT, D DATETIME, E DATE, E1 DATE, E2 DATE);
    OPEN c; FETCH c INTO @S, @B, @Q, @D, @E, @E1, @E2;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @n += 1; SET @T = CASE WHEN @NoChild = 1 THEN @Id END;
        IF @T IS NULL
        BEGIN
            INSERT INTO dbo.HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, CreatedBy, ParentHUEntryId, RootHUEntryId)
            VALUES (CONCAT(@Barcode, 'T', @n), dbo.ASRS_StatusId_Get('SI'), 0, 0, 1, @Id, @Id);
            SET @T = SCOPE_IDENTITY();
        END
        INSERT INTO dbo.HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, Qty, IsHold, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, CreatedBy)
        VALUES (@T, @S, @B, @Q, 0, @D, @E, @E1, @E2, 1);
        FETCH c INTO @S, @B, @Q, @D, @E, @E1, @E2;
    END
    CLOSE c; DEALLOCATE c;
END
GO
CREATE OR ALTER PROCEDURE #ZZ_Cycle
    @Json VARCHAR(MAX), @Consolidate INT = 0, @Validate BIT = 1, @Station VARCHAR(20) = '2', @Out NVARCHAR(MAX) OUTPUT, @WaveId BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @MaxO BIGINT = ISNULL((SELECT MAX(StoreOutOrderId) FROM dbo.ASRS_StoreOut_Order), 0),
            @MaxW BIGINT = ISNULL((SELECT MAX(WaveId) FROM dbo.ASRS_StoreOut_Wave), 0), @J VARCHAR(MAX), @OA NVARCHAR(4000), @WC NVARCHAR(4000);
    CREATE TABLE #ZZ_OA (Msg NVARCHAR(4000), [Status] INT);
    INSERT #ZZ_OA EXEC dbo.ASRS_StoreOUT_Order_Add @Json, 0, NULL, 0, 1, 0;
    SELECT @OA = STRING_AGG(CONCAT([Status], '|', Msg), ' ## ') FROM #ZZ_OA;
    SELECT @J = '[' + STRING_AGG(CONCAT('{"StoreOutOrderId":', StoreOutOrderId, '}'), ',') WITHIN GROUP (ORDER BY StoreOutOrderId) + ']'
    FROM dbo.ASRS_StoreOut_Order WHERE StoreOutOrderId > @MaxO;
    IF @J IS NOT NULL
    BEGIN
        CREATE TABLE #WC_Response (Id INT IDENTITY, Msg NVARCHAR(4000), [Status] INT, WaveId BIGINT, WaveName VARCHAR(100));
        CREATE TABLE #WC_ResponseLines (Id INT IDENTITY, SKU VARCHAR(50), OrderQty INT, Batch VARCHAR(30), IsHUQty INT, LineItemSequence INT, ReceivedQty INT, Remark VARCHAR(500),
            WaveId BIGINT, HostOrderId VARCHAR(50), WaveName VARCHAR(100), StoreOutOrderId BIGINT, StoreOutOrderItemId BIGINT, MarkedQty INT, ShortQty INT, Reason NVARCHAR(1000));
        EXEC dbo.ASRS_StoreOUT_Wave_Create_Execute @J, NULL, @Station, 1, @Consolidate, 0, 1, 0, @Validate;
        SELECT @WC = STRING_AGG(CONCAT([Status], '|', Msg), ' ## ') FROM #WC_Response;
    END
    SELECT @WaveId = MAX(WaveId) FROM dbo.ASRS_StoreOut_Wave WHERE WaveId > @MaxW;
    SET @Out = CONCAT('OA ', @OA, ' || WC ', @WC);
END
GO
SET NOCOUNT ON;
IF OBJECT_ID('tempdb..#GLog') IS NOT NULL DROP TABLE #GLog;
CREATE TABLE #GLog (Seq INT IDENTITY, CaseId VARCHAR(2), Step VARCHAR(30), Info NVARCHAR(1000));
GO
CREATE OR ALTER PROCEDURE #Pick @Tote VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Json NVARCHAR(200) = CONCAT(N'{"HUBarcode":"', @Tote, N'","UserId":1,"StationId":3}');
    CREATE TABLE #TP (Msg NVARCHAR(400), [Status] INT, ChildHUEntryId BIGINT, ParentHUEntryId BIGINT, RemainingChildCount INT, ZoneId INT, HUStatus VARCHAR(5));
    EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = @Json;
END
GO
CREATE OR ALTER PROCEDURE #Info @C VARCHAR(2), @Step VARCHAR(30), @Pal VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #I1 (Msg NVARCHAR(400), [Status] INT, HUEntryId BIGINT, PalletStatus VARCHAR(5), TotesOnPallet INT, TotesPlanned INT, TotesPicked INT, TotesToPick INT);
    INSERT INTO #I1 EXEC dbo.ASRS_GTP_Pallet_PickInfo @HUBarcode = @Pal, @StationId = 3, @WithLines = 0;
    INSERT #GLog (CaseId, Step, Info) SELECT @C, @Step, CONCAT(Msg, ' | St ', [Status], ' | pallet ', PalletStatus, ' on pallet ', TotesOnPallet, ' planned ', TotesPlanned, ' picked ', TotesPicked, ' to pick ', TotesToPick) FROM #I1;
END
GO
CREATE OR ALTER PROCEDURE #Done @C VARCHAR(2), @Step VARCHAR(30), @Pal VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #D1 (Msg NVARCHAR(400), [Status] INT, HUEntryId BIGINT, NextAction VARCHAR(20), TotesToPick INT);
    INSERT INTO #D1 EXEC dbo.ASRS_GTP_Pallet_PickComplete @HUBarcode = @Pal, @UserId = 1, @StationId = 3;
    INSERT #GLog (CaseId, Step, Info) SELECT @C, @Step, CONCAT(Msg, ' | St ', [Status], ' | Next ', ISNULL(NextAction, '-')) FROM #D1;
END
GO
CREATE OR ALTER PROCEDURE #Empty @C VARCHAR(2), @Pal VARCHAR(40), @IsEmpty BIT
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #E1 (Msg NVARCHAR(400), [Status] INT, HUEntryId BIGINT, NextAction VARCHAR(20));
    EXEC dbo.ASRS_GTP_Pallet_EmptyConfirm @HUBarcode = @Pal, @IsEmpty = @IsEmpty, @UserId = 1, @StationId = 3;
    INSERT INTO #E1 (Msg, [Status], NextAction) SELECT TOP 1 CONCAT(MovementType, ' ', Remark), 1, NULL FROM dbo.HU_Entry_Status S JOIN dbo.HU_Entry H ON H.HUEntryId = S.Ref_HUEntryId WHERE H.HUBarcode = @Pal ORDER BY S.HUEntryStatusID DESC;
    INSERT #GLog (CaseId, Step, Info) SELECT @C, CONCAT('EmptyConfirm ', @IsEmpty), CONCAT(Msg, ' | St ', [Status], ' | Next ', ISNULL(NextAction, '-')) FROM #E1;
END
GO
CREATE OR ALTER PROCEDURE #Short @C VARCHAR(2), @Pal VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #S1 (Msg NVARCHAR(400), [Status] INT, HUEntryId BIGINT, ShortLines INT, ShortQty INT, RemarkedQty INT, StillShortQty INT, NextAction VARCHAR(20));
    EXEC dbo.ASRS_GTP_ShortPick @HUBarcode = @Pal, @Reason = 'SHORT', @UserId = 1, @StationId = 3;
    INSERT INTO #S1 (Msg, [Status]) SELECT CONCAT('short log rows: ', COUNT(*)), 1 FROM dbo.ASRS_StoreOut_ExceptionLog X JOIN dbo.HU_Entry H ON H.HUEntryId = X.HUEntryId WHERE H.HUBarcode = @Pal AND X.Code = 'GTP_SHORT';
    INSERT #GLog (CaseId, Step, Info) SELECT @C, 'ShortPick', CONCAT(Msg, ' | St ', [Status], ' | Next ', ISNULL(NextAction, '-')) FROM #S1;
END
GO
CREATE OR ALTER PROCEDURE #Case @C VARCHAR(2)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @P BIGINT, @P2 BIGINT, @L VARCHAR(30), @J NVARCHAR(MAX), @Out NVARCHAR(MAX), @W BIGINT, @RJ NVARCHAR(MAX), @E NVARCHAR(2000),
            @Pre VARCHAR(20) = CONCAT('ZZGTP', @C), @Host VARCHAR(50) = CONCAT('ZZGTP-', @C),
            @Totes NVARCHAR(200) = CASE WHEN @C = 'G1' THEN '[{"S":8061,"Q":10},{"S":8061,"Q":10},{"S":8061,"Q":10}]' ELSE '[{"S":8061,"Q":10},{"S":8061,"Q":10}]' END,
            @Ob BIGINT = ISNULL((SELECT MAX(OutboxId) FROM dbo.ASRS_Notification_Outbox), 0);
    BEGIN TRAN;
    BEGIN TRY
        UPDATE dbo.Common_Master_Rule SET DefaultValue = 'ExecuteAvailableQty' WHERE RuleName = 'StoreOutOrderExecutionPolicy';
        UPDATE H SET IsHold = 1 FROM dbo.HU_Entry H
        WHERE H.IsClose = 0 AND H.HUBarcode NOT LIKE @Pre + '%'
          AND EXISTS (SELECT 1 FROM dbo.HU_Article A JOIN dbo.HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId
                      WHERE A.Ref_SKUId = 8061 AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
        UPDATE dbo.ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
        EXEC #ZZ_Pallet @Barcode = @Pre, @Totes = @Totes, @Id = @P OUTPUT, @Loc = @L OUTPUT;
        UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.RootHUEntryId = @P;
        UPDATE dbo.HU_Entry SET Ref_Current_PhysicalZone = 1 WHERE HUEntryId = @P;

        SET @J = CONCAT('[{"HostOrderId":"', @Host, '","HostOrderDate":"2026-12-02","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":20}]}]');
        EXEC #ZZ_Cycle @Json = @J, @Validate = 1, @Out = @Out OUTPUT, @WaveId = @W OUTPUT;
        EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;
        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'OP', @Remark = 'test at GTP', @UserId = 1;
        INSERT #GLog (CaseId, Step, Info) SELECT @C, '0 at GTP', CONCAT('wave ', @W, ' | pallet ', S.[Status], ' | commands ', (SELECT COUNT(*) FROM dbo.ASRS_HU_Commands_Archive A WHERE A.Ref_HU_EntryId = @P) + (SELECT COUNT(*) FROM dbo.ASRS_HUCommands C WHERE C.Ref_HU_EntryId = @P))
        FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId WHERE H.HUEntryId = @P;

        IF @C = 'G1'
        BEGIN
            EXEC #Info @C, '1 info', @Pre;
            EXEC #Pick 'ZZGTPG1T1';
            EXEC #Info @C, '2 info after 1 tote', @Pre;
            EXEC #Done @C, '3 complete (1 left)', @Pre;
            EXEC #Pick 'ZZGTPG1T2';
            EXEC #Done @C, '4 complete', @Pre;
        END
        IF @C IN ('G2', 'G3')
        BEGIN
            DECLARE @T1 VARCHAR(40) = CONCAT(@Pre, 'T1'), @T2 VARCHAR(40) = CONCAT(@Pre, 'T2');
            EXEC #Pick @T1; EXEC #Pick @T2;
            INSERT #GLog (CaseId, Step, Info) SELECT @C, '1 both picked', CONCAT('pallet ', S.[Status], ' closed ', H.IsClose) FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId WHERE H.HUEntryId = @P;
            EXEC #Done @C, '2 complete', @Pre;
            IF @C = 'G2' EXEC #Empty @C, @Pre, 1; ELSE EXEC #Empty @C, @Pre, 0;
            -- suite: exception log of the pallet (G3 expects GTP_NOT_EMPTY)
            INSERT #GLog (CaseId, Step, Info) SELECT @C, '3 exception log', CONCAT(Code, ' ', Decision) FROM dbo.ASRS_StoreOut_ExceptionLog WHERE HUEntryId = @P;
        END
        IF @C IN ('G4', 'G5')
        BEGIN
            IF @C = 'G5'
            BEGIN
                EXEC #ZZ_Pallet @Barcode = 'ZZGTPG5B', @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P2 OUTPUT, @Loc = @L OUTPUT;
                UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.RootHUEntryId = @P2;
                UPDATE dbo.HU_Entry SET Ref_Current_PhysicalZone = 1 WHERE HUEntryId = @P2;
            END
            DECLARE @T41 VARCHAR(40) = CONCAT(@Pre, 'T1');
            EXEC #Pick @T41;
            EXEC #Info @C, '1 info after 1 tote', @Pre;
            EXEC #Short @C, @Pre;
            EXEC #Done @C, '2 complete', @Pre;
            INSERT #GLog (CaseId, Step, Info)
            SELECT @C, '3 exception log', CONCAT(Code, ' ', Decision, ' qty ', Qty, ' still ', ShortAfter, ' | ', LEFT([Message], 150))
            FROM dbo.ASRS_StoreOut_ExceptionLog WHERE HUEntryId = @P;
            INSERT #GLog (CaseId, Step, Info)
            SELECT @C, '4 marking', CONCAT('active markings of the 2nd pallet: ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_HUMarking HM WHERE HM.Ref_HUEntryId = @P2 AND HM.IsActive = 1),
                   ' | cons pending / batch: ', (SELECT STRING_AGG(CONCAT(C.Pending_Qty, ' / ', ISNULL(NULLIF(C.BatchId, ''), 'any')), ', ') FROM dbo.ASRS_StoreOut_Wave_SKU_Consolidation C WHERE C.Ref_WaveId = @W));
        END
        IF @C = 'G6'
        BEGIN
            EXEC #Info @C, '1 unknown pallet', 'ZZGTP-NONE';
            EXEC #Short @C, @Pre;   -- nothing picked: the whole planned 20 is short
        END
        INSERT #GLog (CaseId, Step, Info)
        SELECT @C, 'outbox', CONCAT([Action], ' ', KeyName, ' ', TriggerId, ' ', LEFT(ParamsJson, 200)) FROM dbo.ASRS_Notification_Outbox WHERE OutboxId > @Ob;
        INSERT #GLog (CaseId, Step, Info)
        SELECT @C, 'status rows', STRING_AGG(MovementType, ', ') WITHIN GROUP (ORDER BY HUEntryStatusID) FROM dbo.HU_Entry_Status WHERE Ref_HUEntryId = @P AND MovementType LIKE 'GTP%';
    END TRY
    BEGIN CATCH
        SET @E = CONCAT('ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ':', ERROR_LINE(), ' ', ERROR_MESSAGE());
    END CATCH
    DECLARE @Keep TABLE (CaseId VARCHAR(2), Step VARCHAR(30), Info NVARCHAR(1000));
    IF XACT_STATE() <> -1 INSERT @Keep SELECT CaseId, Step, Info FROM #GLog WHERE CaseId = @C;
    WHILE @@TRANCOUNT > 0 ROLLBACK;
    DELETE #GLog WHERE CaseId = @C;
    INSERT #GLog (CaseId, Step, Info) SELECT CaseId, Step, Info FROM @Keep;
    IF @E IS NOT NULL INSERT #GLog (CaseId, Step, Info) VALUES (@C, 'ERROR', @E);
END
GO
EXEC #Case 'G1';
EXEC #Case 'G2';
EXEC #Case 'G3';
EXEC #Case 'G4';
EXEC #Case 'G5';
EXEC #Case 'G6';
PRINT '=== RESULT';
SELECT CaseId, Step, Info FROM #GLog ORDER BY Seq;
SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZGTP%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
DECLARE @V NVARCHAR(1000), @N INT;
SET @V = (SELECT STRING_AGG(CONCAT(CaseId, ' ', Info), '; ') FROM #GLog WHERE Step = 'ERROR');
EXEC #TS_Check 'no case ended in an error', NULL, @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('on pallet ', Info), 100) FROM #GLog WHERE CaseId = 'G1' AND Step = '1 info');
EXEC #TS_Check 'G1 PickInfo -> 2 totes to pick', 'on pallet 3 planned 2 picked 0 to pick 2', @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('on pallet ', Info), 100) FROM #GLog WHERE CaseId = 'G1' AND Step = '2 info after 1 tote');
EXEC #TS_Check 'G1 1 tote picked -> 1 to pick', 'on pallet 2 planned 2 picked 1 to pick 1', @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('| St', Info), 100) FROM #GLog WHERE CaseId = 'G1' AND Step = '3 complete (1 left)');
EXEC #TS_Check 'G1 PickComplete with 1 tote left -> refused', '| St 0 | Next -', @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('Next ', Info) + 5, 40) FROM #GLog WHERE CaseId = 'G1' AND Step = '4 complete');
EXEC #TS_Check 'G1 2nd tote picked -> PickComplete RETURN_TO_STORAGE', 'RETURN_TO_STORAGE', @V;
SET @V = (SELECT Info FROM #GLog WHERE CaseId = 'G2' AND Step = '1 both picked');
EXEC #TS_Check 'G2 both totes picked -> pallet SO, closed', 'pallet SO closed 1', @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('Next ', Info) + 5, 40) FROM #GLog WHERE CaseId = 'G2' AND Step = '2 complete');
EXEC #TS_Check 'G2 PickComplete -> CONFIRM_EMPTY', 'CONFIRM_EMPTY', @V;
SET @V = (SELECT Info FROM #GLog WHERE CaseId = 'G2' AND Step = 'status rows');
EXEC #TS_Check 'G2 EmptyConfirm yes -> GTP_EMPTY_OK (stacker)', 'GTP_PICK_DONE, GTP_EMPTY_OK', @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('Next ', Info) + 5, 40) FROM #GLog WHERE CaseId = 'G3' AND Step = '2 complete');
EXEC #TS_Check 'G3 PickComplete -> CONFIRM_EMPTY', 'CONFIRM_EMPTY', @V;
SET @V = (SELECT Info FROM #GLog WHERE CaseId = 'G3' AND Step = 'status rows');
EXEC #TS_Check 'G3 EmptyConfirm no -> GTP_NOT_EMPTY (QC)', 'GTP_PICK_DONE, GTP_NOT_EMPTY', @V;
SET @V = (SELECT STRING_AGG(Info, ',') FROM #GLog WHERE CaseId = 'G3' AND Step = '3 exception log');
SET @V = CASE WHEN @V LIKE '%GTP_NOT_EMPTY%' THEN 'yes' ELSE CONCAT('no: ', @V) END;
EXEC #TS_Check 'G3 ExceptionLog GTP_NOT_EMPTY', 'yes', @V;
SET @V = (SELECT STRING_AGG(LEFT(Info, CHARINDEX(' ', Info, 7) - 1), ',') FROM #GLog WHERE CaseId = 'G3' AND Step = 'outbox');
EXEC #TS_Check 'G3 outbox GTP_PalletMismatch', 'RAISE GTP_PalletMismatch', @V;
SET @V = (SELECT RIGHT(Info, 18) FROM #GLog WHERE CaseId = 'G4' AND Step = '1 info after 1 tote');
EXEC #TS_Check 'G4 1 tote picked -> 1 to pick', 'picked 1 to pick 1', @V;
SET @V = (SELECT LEFT(Info, CHARINDEX(' |', Info) - 1) FROM #GLog WHERE CaseId = 'G4' AND Step = '3 exception log');
EXEC #TS_Check 'G4 ShortPick, no other stock -> 10 short, SHORT_TO_WM', 'GTP_SHORT SHORT_TO_WM qty 10 still 10', @V;
SET @V = (SELECT STRING_AGG(LEFT(Info, CHARINDEX(' ', Info, 7) - 1), ',') FROM #GLog WHERE CaseId = 'G4' AND Step = 'outbox');
EXEC #TS_Check 'G4 outbox GTP_ShortPick', 'RAISE GTP_ShortPick', @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('Next ', Info) + 5, 40) FROM #GLog WHERE CaseId = 'G4' AND Step = '2 complete');
EXEC #TS_Check 'G4 PickComplete after the short -> QC', 'QC', @V;
SET @V = (SELECT LEFT(Info, CHARINDEX(' |', Info) - 1) FROM #GLog WHERE CaseId = 'G5' AND Step = '3 exception log');
EXEC #TS_Check 'G5 ShortPick with a 2nd pallet of B1 -> REMARKED', 'GTP_SHORT REMARKED qty 10 still 0', @V;
SET @V = (SELECT LEFT(Info, CHARINDEX(' |', Info) - 1) FROM #GLog WHERE CaseId = 'G5' AND Step = '4 marking');
EXEC #TS_Check 'G5 10 re-marked on the 2nd pallet', 'active markings of the 2nd pallet: 1', @V;
SET @N = (SELECT COUNT(*) FROM #GLog WHERE CaseId = 'G5' AND Step = 'outbox');
EXEC #TS_Check 'G5 no alert', 0, @N;
SET @V = (SELECT LEFT(Info, CHARINDEX(' | pallet', Info) - 1) FROM #GLog WHERE CaseId = 'G6' AND Step = '1 unknown pallet');
EXEC #TS_Check 'G6 PickInfo unknown pallet -> Status 0', 'Pallet ZZGTP-NONE not found | St 0', @V;
SET @V = (SELECT JSON_VALUE(SUBSTRING(Info, CHARINDEX('{', Info), 400), '$.ShortQty') FROM #GLog WHERE CaseId = 'G6' AND Step = 'outbox' AND Info LIKE 'RAISE GTP_ShortPick%');
EXEC #TS_Check 'G6 ShortPick before any pick -> all 20 short, alert', '20', @V;
SET @N = (SELECT COUNT(*) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZGTP%');
EXEC #TS_Check 'no test data left after rollback', 0, @N;
GO
:r _common\_end.sql
