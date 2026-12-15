-- Test    : QC station: pallet info (reasons, count list) and cycle count confirm (corrections, alert, return / stacker, refused counts)
-- Area    : gtp_qc
-- Type    : ROLLBACK
-- Ref     : FSD-6.9.3 (SQL\V3\FSD-6.9.3_QC_Station.sql)
-- Owner   : Abhijeet            Created: 03-12-2026
-- Was     : tests\v3\test_v3_fsd693_qc_station.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test FSD-6.9.3 (03-12-2026) - QC station (SQL\V3\FSD-6.9.3_QC_Station.sql)
   V3 test copy only. Each case in its own transaction, ROLLED BACK. Same real flow as test_v3_fsd692_gtp_station.sql:
   pallet (ZZTEST_HM21_Pallet, SKU BLK_SKU_A01 8061, totes of 10) -> DEF order 20 + wave + marking -> Observer -> TO -> OP at GTP.
     Q1 3 totes: T1 picked, ShortPick (no other stock) -> QC info: reason GTP_SHORT, count list T2 10, T3 10;
        count T2 10, T3 10 -> 0 corrected, reasons closed, RETURN_TO_STORAGE, no alert
     Q2 same, count T2 4, T3 0 -> 2 corrected, T2 qty 4, T3 closed, QC_COUNT rows -6 / -10, alert QC_StockDiff, RETURN_TO_STORAGE
     Q3 same, count T2 0, T3 0 -> STACKER, pallet closed (SO)
     Q4 same, refused counts (nothing changed): unknown tote; T3 missing; qty -1
     Q5 2 totes, both picked, EmptyConfirm "not empty" -> QC info shows GTP_NOT_EMPTY; count [] -> refused (register first)
   Info output (3 result sets) is printed as it comes; the checks are in the RESULT table at the end.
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
IF OBJECT_ID('tempdb..#QLog') IS NOT NULL DROP TABLE #QLog;
CREATE TABLE #QLog (Seq INT IDENTITY, CaseId VARCHAR(2), Step VARCHAR(30), Info NVARCHAR(1000));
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
CREATE OR ALTER PROCEDURE #State @C VARCHAR(2), @Step VARCHAR(30), @P BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Totes NVARCHAR(400);
    SELECT @Totes = STRING_AGG(CONCAT(Q.HUBarcode, '=', Q.Qty), ', ')
    FROM (SELECT T.HUBarcode, SUM(A.Qty) AS Qty FROM dbo.HU_Entry T JOIN dbo.HU_Article A ON A.Ref_HUEntryId = T.HUEntryId
          WHERE T.ParentHUEntryID = @P AND ISNULL(T.IsClose, 0) = 0 GROUP BY T.HUBarcode) Q;
    INSERT #QLog (CaseId, Step, Info)
    SELECT @C, @Step, CONCAT('pallet ', S.[Status], ' closed ', H.IsClose,
           ' | open totes: ', ISNULL(@Totes, '-'),
           ' | open reasons: ', ISNULL((SELECT STRING_AGG(X.Code, ', ') FROM dbo.ASRS_StoreOut_ExceptionLog X WHERE X.HUEntryId = @P AND X.ClosedOn IS NULL AND (X.Code LIKE 'GTP[_]%' OR X.Code LIKE 'QC[_]%')), '-'),
           ' | QC_COUNT: ', ISNULL((SELECT STRING_AGG(CAST(X.Qty AS VARCHAR(10)), ', ') FROM dbo.ASRS_StoreOut_ExceptionLog X WHERE X.HUEntryId = @P AND X.Code = 'QC_COUNT'), '-'),
           ' | last status row: ', ISNULL((SELECT TOP 1 CONCAT(MovementType, ' ', LEFT(Remark, 120)) FROM dbo.HU_Entry_Status WHERE Ref_HUEntryId = @P ORDER BY HUEntryStatusID DESC), '-'))
    FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId WHERE H.HUEntryId = @P;
END
GO
CREATE OR ALTER PROCEDURE #Count @C VARCHAR(2), @Step VARCHAR(30), @Pal VARCHAR(40), @Json NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #Q1 (Msg NVARCHAR(1000), [Status] INT, HUEntryId BIGINT, NextAction VARCHAR(20), TotesCounted INT, TotesChanged INT, QtyBefore INT, QtyAfter INT);
    INSERT INTO #Q1 EXEC dbo.ASRS_QC_CycleCount_Confirm @HUBarcode = @Pal, @CountJson = @Json, @UserId = 1, @StationId = 7;
    INSERT #QLog (CaseId, Step, Info) SELECT @C, @Step, CONCAT(Msg, ' | St ', [Status], ' | Next ', ISNULL(NextAction, '-'), ' | counted ', TotesCounted, ' changed ', TotesChanged, ' qty ', QtyBefore, ' -> ', QtyAfter) FROM #Q1;
END
GO
CREATE OR ALTER PROCEDURE #Case @C VARCHAR(2)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @P BIGINT, @L VARCHAR(30), @J NVARCHAR(MAX), @Out NVARCHAR(MAX), @W BIGINT, @RJ NVARCHAR(MAX), @E NVARCHAR(2000),
            @Pre VARCHAR(20) = CONCAT('ZZQCS', @C), @Host VARCHAR(50) = CONCAT('ZZQCS-', @C),
            @Totes NVARCHAR(200) = CASE WHEN @C = 'Q5' THEN '[{"S":8061,"Q":10},{"S":8061,"Q":10}]' ELSE '[{"S":8061,"Q":10},{"S":8061,"Q":10},{"S":8061,"Q":10}]' END,
            @Ob BIGINT = ISNULL((SELECT MAX(OutboxId) FROM dbo.ASRS_Notification_Outbox), 0);
    DECLARE @T1 VARCHAR(40) = CONCAT(@Pre, 'T1'), @T2 VARCHAR(40) = CONCAT(@Pre, 'T2'), @T3 VARCHAR(40) = CONCAT(@Pre, 'T3');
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
        SET @J = CONCAT('[{"HostOrderId":"', @Host, '","HostOrderDate":"2026-12-03","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":20}]}]');
        EXEC #ZZ_Cycle @Json = @J, @Validate = 1, @Out = @Out OUTPUT, @WaveId = @W OUTPUT;
        EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;
        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'OP', @Remark = 'test at GTP', @UserId = 1;

        IF @C IN ('Q1', 'Q2', 'Q3', 'Q4')
        BEGIN
            EXEC #Pick @T1;
            EXEC dbo.ASRS_GTP_ShortPick @HUBarcode = @Pre, @Reason = 'SHORT', @UserId = 1, @StationId = 3;
            EXEC #State @C, '1 at QC', @P;
            PRINT CONCAT('--- ', @C, ' QC info');
            EXEC dbo.ASRS_QC_Pallet_Info @HUBarcode = @Pre, @StationId = 7;
            IF @C = 'Q1' SET @J = CONCAT('[{"Tote":"', @T2, '","Qty":10},{"Tote":"', @T3, '","Qty":10}]');
            IF @C = 'Q2' SET @J = CONCAT('[{"Tote":"', @T2, '","Qty":4},{"Tote":"', @T3, '","Qty":0}]');
            IF @C = 'Q3' SET @J = CONCAT('[{"Tote":"', @T2, '","Qty":0},{"Tote":"', @T3, '","Qty":0}]');
            IF @C = 'Q4'
            BEGIN
                SET @J = CONCAT('[{"Tote":"', @T2, '","Qty":10},{"Tote":"', @T3, '","Qty":10},{"Tote":"ZZQCS-UNKNOWN","Qty":5}]');
                EXEC #Count @C, '2a unknown tote', @Pre, @J;
                SET @J = CONCAT('[{"Tote":"', @T2, '","Qty":10}]');
                EXEC #Count @C, '2b T3 missing', @Pre, @J;
                SET @J = CONCAT('[{"Tote":"', @T2, '","Qty":-1},{"Tote":"', @T3, '","Qty":10}]');
                EXEC #Count @C, '2c qty -1', @Pre, @J;
            END
            ELSE EXEC #Count @C, '2 count', @Pre, @J;
            EXEC #State @C, '3 after count', @P;
        END
        IF @C = 'Q5'
        BEGIN
            EXEC #Pick @T1; EXEC #Pick @T2;
            EXEC dbo.ASRS_GTP_Pallet_EmptyConfirm @HUBarcode = @Pre, @IsEmpty = 0, @UserId = 1, @StationId = 3;
            EXEC #State @C, '1 at QC', @P;
            PRINT CONCAT('--- ', @C, ' QC info');
            EXEC dbo.ASRS_QC_Pallet_Info @HUBarcode = @Pre, @StationId = 7;
            EXEC #Count @C, '2 count (no totes)', @Pre, N'[]';
            EXEC #State @C, '3 after count', @P;
        END
        INSERT #QLog (CaseId, Step, Info)
        SELECT @C, 'outbox', CONCAT([Action], ' ', KeyName, ' ', TriggerId, ' ', LEFT(ParamsJson, 200)) FROM dbo.ASRS_Notification_Outbox WHERE OutboxId > @Ob AND KeyName LIKE 'QC%';
    END TRY
    BEGIN CATCH
        SET @E = CONCAT('ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ':', ERROR_LINE(), ' ', ERROR_MESSAGE());
    END CATCH
    DECLARE @Keep TABLE (CaseId VARCHAR(2), Step VARCHAR(30), Info NVARCHAR(1000));
    IF XACT_STATE() <> -1 INSERT @Keep SELECT CaseId, Step, Info FROM #QLog WHERE CaseId = @C;
    WHILE @@TRANCOUNT > 0 ROLLBACK;
    DELETE #QLog WHERE CaseId = @C;
    INSERT #QLog (CaseId, Step, Info) SELECT CaseId, Step, Info FROM @Keep;
    IF @E IS NOT NULL INSERT #QLog (CaseId, Step, Info) VALUES (@C, 'ERROR', @E);
END
GO
EXEC #Case 'Q1';
EXEC #Case 'Q2';
EXEC #Case 'Q3';
EXEC #Case 'Q4';
EXEC #Case 'Q5';
PRINT '=== RESULT';
SELECT CaseId, Step, Info FROM #QLog ORDER BY Seq;
SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZQCS%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
GO
-- suite: segment of a #QLog line after @Key (up to the next " | ")
CREATE OR ALTER PROCEDURE #QSeg @C VARCHAR(2), @Step VARCHAR(30), @Key NVARCHAR(40), @V NVARCHAR(400) OUTPUT
AS
BEGIN
    DECLARE @I NVARCHAR(1000) = (SELECT TOP 1 Info FROM #QLog WHERE CaseId = @C AND Step = @Step ORDER BY Seq), @s INT;
    SET @s = CHARINDEX(@Key, @I);
    SET @V = CASE WHEN @I IS NULL THEN '<no line>' WHEN @s = 0 THEN '<no ' + @Key + '>'
                  ELSE LTRIM(SUBSTRING(@I, @s + LEN(@Key), CHARINDEX(' |', @I + ' |', @s) - @s - LEN(@Key))) END;
END
GO
DECLARE @V NVARCHAR(400), @N INT;
SET @V = (SELECT STRING_AGG(CONCAT(CaseId, ' ', Info), '; ') FROM #QLog WHERE Step = 'ERROR');
EXEC #TS_Check 'no case ended in an error', NULL, @V;
EXEC #QSeg 'Q1', '1 at QC', 'open reasons:', @V OUTPUT;   EXEC #TS_Check 'Q1 QC info: reason GTP_SHORT', 'GTP_SHORT', @V;
EXEC #QSeg 'Q1', '1 at QC', 'open totes:', @V OUTPUT;     EXEC #TS_Check 'Q1 count list T2 10, T3 10', 'ZZQCSQ1T2=10, ZZQCSQ1T3=10', @V;
EXEC #QSeg 'Q1', '2 count', '| counted', @V OUTPUT;           EXEC #TS_Check 'Q1 count 10 + 10 -> 0 corrected', '2 changed 0 qty 20 -> 20', @V;
EXEC #QSeg 'Q1', '2 count', 'Next', @V OUTPUT;              EXEC #TS_Check 'Q1 -> RETURN_TO_STORAGE', 'RETURN_TO_STORAGE', @V;
EXEC #QSeg 'Q1', '3 after count', 'open reasons:', @V OUTPUT; EXEC #TS_Check 'Q1 reasons closed', '-', @V;
SET @N = (SELECT COUNT(*) FROM #QLog WHERE CaseId = 'Q1' AND Step = 'outbox');
EXEC #TS_Check 'Q1 no alert', 0, @N;
EXEC #QSeg 'Q2', '2 count', '| counted', @V OUTPUT;           EXEC #TS_Check 'Q2 count 4 + 0 -> 2 corrected', '2 changed 2 qty 20 -> 4', @V;
EXEC #QSeg 'Q2', '2 count', 'Next', @V OUTPUT;              EXEC #TS_Check 'Q2 -> RETURN_TO_STORAGE', 'RETURN_TO_STORAGE', @V;
EXEC #QSeg 'Q2', '3 after count', 'open totes:', @V OUTPUT;   EXEC #TS_Check 'Q2 T2 qty 4, T3 closed', 'ZZQCSQ2T2=4', @V;
EXEC #QSeg 'Q2', '3 after count', 'QC_COUNT:', @V OUTPUT;     EXEC #TS_Check 'Q2 QC_COUNT rows -6 / -10', '-6, -10', @V;
SET @V = (SELECT STRING_AGG(LEFT(Info, CHARINDEX(' ', Info, 7) - 1), ',') FROM #QLog WHERE CaseId = 'Q2' AND Step = 'outbox');
EXEC #TS_Check 'Q2 alert QC_StockDiff', 'RAISE QC_StockDiff', @V;
EXEC #QSeg 'Q3', '2 count', 'Next', @V OUTPUT;              EXEC #TS_Check 'Q3 count 0 + 0 -> STACKER', 'STACKER', @V;
EXEC #QSeg 'Q3', '3 after count', 'pallet', @V OUTPUT;        EXEC #TS_Check 'Q3 pallet closed (SO)', 'SO closed 1', @V;
SET @V = (SELECT STRING_AGG(SUBSTRING(Info, CHARINDEX('| St ', Info) + 5, 1), ',') WITHIN GROUP (ORDER BY Seq) FROM #QLog WHERE CaseId = 'Q4' AND Step LIKE '2_ %');
EXEC #TS_Check 'Q4 unknown tote / T3 missing / qty -1 -> all refused', '0,0,0', @V;
EXEC #QSeg 'Q4', '3 after count', 'open totes:', @V OUTPUT;   EXEC #TS_Check 'Q4 nothing changed', 'ZZQCSQ4T2=10, ZZQCSQ4T3=10', @V;
EXEC #QSeg 'Q5', '1 at QC', 'open reasons:', @V OUTPUT;   EXEC #TS_Check 'Q5 QC info shows GTP_NOT_EMPTY', 'GTP_NOT_EMPTY', @V;
SET @V = (SELECT CASE WHEN Info LIKE 'Count refused: no open tote%| St 0 |%' THEN 'refused' ELSE Info END FROM #QLog WHERE CaseId = 'Q5' AND Step = '2 count (no totes)');
EXEC #TS_Check 'Q5 count [] -> refused (register first)', 'refused', @V;
SET @N = (SELECT COUNT(*) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZQCS%');
EXEC #TS_Check 'no test data left after rollback', 0, @N;
GO
:r _common\_end.sql
