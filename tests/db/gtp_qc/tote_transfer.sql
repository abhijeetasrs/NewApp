-- Test    : HU tote transfer at GTP (ASRS_HU_Tote_Transfer): tote moved between pallets, refusals
-- Area    : gtp_qc
-- Type    : ROLLBACK
-- Ref     : FSD-6.9.4 (SQL\V3\FSD-6.9.4_HU_Tote_Transfer.sql)
-- Owner   : Abhijeet            Created: 03-12-2026
-- Was     : tests\v3\test_v3_fsd694_tote_transfer.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test FSD-6.9.4 (03-12-2026) - HU-to-HU tote transfer (SQL\V3\FSD-6.9.4_HU_Tote_Transfer.sql)
   V3 test copy only. Each case in its own transaction, ROLLED BACK. SKU BLK_SKU_A01 (8061), totes of 10 eaches.
   Flow: pallet P1 (2 totes) -> DEF order 20 + wave + marking -> Observer -> TO -> OP at GTP; then pallet P2 (2 totes, stored).
     X1 transfer P2's tote T to P1: Status 1; T on P1 (parent / root / location); P1 3 totes, P2 1 tote; old plan flag 0;
        ExceptionLog HU_TRANSFER_OUT on P2 and HU_TRANSFER_IN on P1, both closed (no QC flag); status row HU_TRANSFER; then tote
        pick of T books against P1 (pick log parent = P1); P2 has no open QC reason
     X2 refusals: target pallet in storage (P2 SI); tote already on the target; unknown tote; picked tote (not on a pallet);
        a pallet barcode given as tote
     X3 P2 also planned (order 40 marks P1 + P2, both at GTP): move a P2 tote to P1 -> OldPalletPlanned 1, message says short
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
IF OBJECT_ID('tempdb..#XLog') IS NOT NULL DROP TABLE #XLog;
CREATE TABLE #XLog (Seq INT IDENTITY, CaseId VARCHAR(2), Step VARCHAR(40), Info NVARCHAR(1000));
GO
CREATE OR ALTER PROCEDURE #Tr @C VARCHAR(2), @Step VARCHAR(40), @Tote VARCHAR(40), @Pal VARCHAR(40)
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #R (Msg NVARCHAR(400), [Status] INT, ToteHUEntryId BIGINT, FromPalletId BIGINT, FromPallet VARCHAR(100), ToPalletId BIGINT,
                     ToPallet VARCHAR(100), Eaches INT, OldPalletPlanned BIT);
    INSERT INTO #R EXEC dbo.ASRS_HU_Tote_Transfer @ToteBarcode = @Tote, @ToPalletBarcode = @Pal, @UserId = 5, @StationId = 3;
    INSERT #XLog (CaseId, Step, Info) SELECT @C, @Step, CONCAT(Msg, ' | St ', [Status], ' | eaches ', Eaches, ' | old planned ', OldPalletPlanned) FROM #R;
END
GO
CREATE OR ALTER PROCEDURE #State @C VARCHAR(2), @Step VARCHAR(40), @Tote VARCHAR(40), @P1 BIGINT, @P2 BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT #XLog (CaseId, Step, Info)
    SELECT @C, @Step, CONCAT('tote parent ', CASE T.ParentHUEntryID WHEN @P1 THEN 'P1' WHEN @P2 THEN 'P2' ELSE CAST(T.ParentHUEntryID AS VARCHAR(20)) END,
           ' root ', CASE T.RootHUEntryId WHEN @P1 THEN 'P1' WHEN @P2 THEN 'P2' ELSE CAST(T.RootHUEntryId AS VARCHAR(20)) END,
           ' | P1 stock (root view) ', (SELECT CAST(SUM(A.Qty) AS INT) FROM dbo.HU_Article A JOIN dbo.HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId WHERE C.RootHUEntryId = @P1 AND C.IsClose = 0),
           ' | P2 stock ', (SELECT CAST(SUM(A.Qty) AS INT) FROM dbo.HU_Article A JOIN dbo.HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId WHERE C.RootHUEntryId = @P2 AND C.IsClose = 0),
           ' | P1 totes ', (SELECT COUNT(*) FROM dbo.HU_Entry WHERE ParentHUEntryID = @P1 AND IsClose = 0),
           ' | P2 totes ', (SELECT COUNT(*) FROM dbo.HU_Entry WHERE ParentHUEntryID = @P2 AND IsClose = 0),
           ' | P2 HU_TRANSFER_OUT closed ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_ExceptionLog WHERE HUEntryId = @P2 AND Code = 'HU_TRANSFER_OUT' AND ClosedOn IS NOT NULL),
           ' | P1 HU_TRANSFER_IN closed ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_ExceptionLog WHERE HUEntryId = @P1 AND Code = 'HU_TRANSFER_IN' AND ClosedOn IS NOT NULL),
           ' | tote status rows HU_TRANSFER ', (SELECT COUNT(*) FROM dbo.HU_Entry_Status WHERE Ref_HUEntryId = T.HUEntryId AND MovementType = 'HU_TRANSFER' AND UserId = 5),
           ' | log rows ', (SELECT COUNT(*) FROM dbo.HU_Transaction_Log WHERE TransactionName LIKE 'HU to HU transfer%' AND Ref_HUEntryId IN (T.HUEntryId, @P1, @P2)))
    FROM dbo.HU_Entry T WHERE T.HUBarcode = @Tote AND T.IsClose = 0;
END
GO
CREATE OR ALTER PROCEDURE #Case @C VARCHAR(2)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @P1 BIGINT, @P2 BIGINT, @L VARCHAR(30), @J NVARCHAR(MAX), @Out NVARCHAR(MAX), @W BIGINT, @RJ NVARCHAR(MAX), @Json NVARCHAR(200),
            @B1 VARCHAR(20) = CONCAT('ZZTRA', @C), @B2 VARCHAR(20) = CONCAT('ZZTRB', @C), @E NVARCHAR(2000);
    BEGIN TRAN;
    BEGIN TRY
        UPDATE dbo.Common_Master_Rule SET DefaultValue = 'ExecuteAvailableQty' WHERE RuleName = 'StoreOutOrderExecutionPolicy';
        UPDATE H SET IsHold = 1 FROM dbo.HU_Entry H
        WHERE H.IsClose = 0 AND H.HUBarcode NOT LIKE 'ZZTR%'
          AND EXISTS (SELECT 1 FROM dbo.HU_Article A JOIN dbo.HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId
                      WHERE A.Ref_SKUId = 8061 AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
        UPDATE dbo.ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;

        EXEC #ZZ_Pallet @Barcode = @B1, @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P1 OUTPUT, @Loc = @L OUTPUT;
        IF @C = 'X3'   -- both pallets exist before the order: order 40 marks both
            EXEC #ZZ_Pallet @Barcode = @B2, @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P2 OUTPUT, @Loc = @L OUTPUT;
        UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId
        WHERE H.RootHUEntryId IN (@P1, ISNULL(@P2, 0));
        UPDATE dbo.HU_Entry SET Ref_Current_PhysicalZone = 1 WHERE HUEntryId IN (@P1, ISNULL(@P2, 0));

        SET @J = CONCAT('[{"HostOrderId":"ZZTR-', @C, '","HostOrderDate":"2026-12-03","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":',
                        CASE WHEN @C = 'X3' THEN 40 ELSE 20 END, '}]}]');
        EXEC #ZZ_Cycle @Json = @J, @Validate = 1, @Out = @Out OUTPUT, @WaveId = @W OUTPUT;
        EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;
        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P1, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P1, @Status = 'OP', @Remark = 'test at GTP', @UserId = 1;
        IF @C = 'X3'
        BEGIN
            EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P2, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
            EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P2, @Status = 'OP', @Remark = 'test at GTP', @UserId = 1;
        END
        ELSE
        BEGIN
            EXEC #ZZ_Pallet @Barcode = @B2, @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P2 OUTPUT, @Loc = @L OUTPUT;
            UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.RootHUEntryId = @P2;
        END
        INSERT #XLog (CaseId, Step, Info) SELECT @C, '0 setup', CONCAT('P1 ', S1.[Status], ' marked ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_HUMarking M WHERE M.Ref_HUEntryId = @P1 AND M.IsActive = 1),
               ' | P2 ', S2.[Status], ' marked ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_HUMarking M WHERE M.Ref_HUEntryId = @P2 AND M.IsActive = 1))
        FROM dbo.HU_Entry H1 JOIN dbo.ASRS_Master_Status S1 ON S1.StatusId = H1.Ref_StatusId, dbo.HU_Entry H2 JOIN dbo.ASRS_Master_Status S2 ON S2.StatusId = H2.Ref_StatusId
        WHERE H1.HUEntryId = @P1 AND H2.HUEntryId = @P2;

        IF @C = 'X1'
        BEGIN
            EXEC #Tr @C, '1 transfer B T1 -> A', 'ZZTRBX1T1', 'ZZTRAX1';
            EXEC #State @C, '2 state', 'ZZTRBX1T1', @P1, @P2;
            SET @Json = N'{"HUBarcode":"ZZTRBX1T1","UserId":5,"StationId":3}';
            CREATE TABLE #TP (Msg NVARCHAR(400), [Status] INT, ChildHUEntryId BIGINT, ParentHUEntryId BIGINT, RemainingChildCount INT, ZoneId INT, HUStatus VARCHAR(5));
            INSERT INTO #TP EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = @Json;
            INSERT #XLog (CaseId, Step, Info) SELECT @C, '3 tote pick of moved tote', CONCAT(Msg, ' | St ', [Status], ' | parent ', CASE ParentHUEntryId WHEN @P1 THEN 'P1' WHEN @P2 THEN 'P2' ELSE CAST(ParentHUEntryId AS VARCHAR(20)) END) FROM #TP;
            CREATE TABLE #QI (Msg NVARCHAR(400), [Status] INT, HUEntryId BIGINT, PalletStatus VARCHAR(5), OpenReasons INT, TotesToCount INT);
            INSERT #XLog (CaseId, Step, Info)
            SELECT @C, '4 QC reasons of P2 (expect 0)', CONCAT(COUNT(*), ' open: ', STRING_AGG(Code, ',')) FROM dbo.ASRS_StoreOut_ExceptionLog
            WHERE HUEntryId = @P2 AND ClosedOn IS NULL AND (Code LIKE 'GTP[_]%' OR Code LIKE 'QC[_]%');
        END
        IF @C = 'X2'
        BEGIN
            EXEC #Tr @C, '1 target in storage', 'ZZTRAX2T1', 'ZZTRBX2';
            EXEC #Tr @C, '2 already on target', 'ZZTRAX2T1', 'ZZTRAX2';
            EXEC #Tr @C, '3 unknown tote', 'ZZNOSUCHTOTE', 'ZZTRAX2';
            SET @Json = N'{"HUBarcode":"ZZTRAX2T1","UserId":5,"StationId":3}';
            CREATE TABLE #TP2 (Msg NVARCHAR(400), [Status] INT, ChildHUEntryId BIGINT, ParentHUEntryId BIGINT, RemainingChildCount INT, ZoneId INT, HUStatus VARCHAR(5));
            INSERT INTO #TP2 EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = @Json;
            EXEC #Tr @C, '4 picked tote', 'ZZTRAX2T1', 'ZZTRAX2';
            EXEC #Tr @C, '5 pallet as tote', 'ZZTRBX2', 'ZZTRAX2';
            INSERT #XLog (CaseId, Step, Info) SELECT @C, '6 nothing written', CONCAT('ExceptionLog rows ', COUNT(*)) FROM dbo.ASRS_StoreOut_ExceptionLog WHERE HUEntryId IN (@P1, @P2) AND Code IN ('HU_TRANSFER_OUT', 'HU_TRANSFER_IN');
        END
        IF @C = 'X3'
        BEGIN
            EXEC #Tr @C, '1 planned P2 tote -> P1', 'ZZTRBX3T1', 'ZZTRAX3';
            EXEC #State @C, '2 state', 'ZZTRBX3T1', @P1, @P2;
        END
    END TRY
    BEGIN CATCH
        SET @E = CONCAT(ERROR_MESSAGE(), ' (', ERROR_PROCEDURE(), ' ', ERROR_LINE(), ')');
    END CATCH
    -- keep the log rows over the rollback (temp table rows are rolled back too)
    DECLARE @Keep TABLE (CaseId VARCHAR(2), Step VARCHAR(40), Info NVARCHAR(1000));
    IF XACT_STATE() <> -1 INSERT @Keep SELECT CaseId, Step, Info FROM #XLog WHERE CaseId = @C;
    WHILE @@TRANCOUNT > 0 ROLLBACK;
    DELETE #XLog WHERE CaseId = @C;
    INSERT #XLog (CaseId, Step, Info) SELECT CaseId, Step, Info FROM @Keep;
    IF @E IS NOT NULL INSERT #XLog (CaseId, Step, Info) VALUES (@C, 'ERROR', @E);
END
GO
EXEC #Case 'X1';
EXEC #Case 'X2';
EXEC #Case 'X3';
SELECT CaseId, Step, Info FROM #XLog ORDER BY Seq;
SELECT CONCAT('leftover test pallets: ', COUNT(*)) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZTR%';
DECLARE @V NVARCHAR(1000), @N INT;
SET @V = (SELECT STRING_AGG(CONCAT(CaseId, ' ', Info), '; ') FROM #XLog WHERE Step = 'ERROR');
EXEC #TS_Check 'no case ended in an error', NULL, @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('| St', Info), 100) FROM #XLog WHERE CaseId = 'X1' AND Step = '1 transfer B T1 -> A');
EXEC #TS_Check 'X1 transfer -> Status 1, 10 eaches, old plan flag 0', '| St 1 | eaches 10 | old planned 0', @V;
SET @V = (SELECT Info FROM #XLog WHERE CaseId = 'X1' AND Step = '2 state');
EXEC #TS_Check 'X1 tote on P1; P1 3 totes, P2 1; OUT / IN closed; status row; log rows',
     'tote parent P1 root P1 | P1 stock (root view) 30 | P2 stock 10 | P1 totes 3 | P2 totes 1 | P2 HU_TRANSFER_OUT closed 1 | P1 HU_TRANSFER_IN closed 1 | tote status rows HU_TRANSFER 1 | log rows 3', @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('| St', Info), 100) FROM #XLog WHERE CaseId = 'X1' AND Step = '3 tote pick of moved tote');
EXEC #TS_Check 'X1 pick of the moved tote books against P1', '| St 1 | parent P1', @V;
SET @V = (SELECT LEFT(Info, 1) FROM #XLog WHERE CaseId = 'X1' AND Step LIKE '4 QC reasons%');
EXEC #TS_Check 'X1 P2 has no open QC reason', '0', @V;
SET @V = (SELECT STRING_AGG(CONCAT(LEFT(Step, 1), ':', SUBSTRING(Info, CHARINDEX('| St ', Info) + 5, 1)), ',') WITHIN GROUP (ORDER BY Seq) FROM #XLog WHERE CaseId = 'X2' AND Step LIKE '[1-5] %');
EXEC #TS_Check 'X2 in storage / already on target / unknown / picked / pallet as tote -> all refused', '1:0,2:0,3:0,4:0,5:0', @V;
SET @V = (SELECT Info FROM #XLog WHERE CaseId = 'X2' AND Step = '6 nothing written');
EXEC #TS_Check 'X2 nothing written', 'ExceptionLog rows 0', @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX('| St', Info), 100) FROM #XLog WHERE CaseId = 'X3' AND Step = '1 planned P2 tote -> P1');
EXEC #TS_Check 'X3 planned P2 tote moved -> OldPalletPlanned 1', '| St 1 | eaches 10 | old planned 1', @V;
SET @V = (SELECT CASE WHEN Info LIKE '%expect a short%' THEN 'yes' ELSE 'no' END FROM #XLog WHERE CaseId = 'X3' AND Step = '1 planned P2 tote -> P1');
EXEC #TS_Check 'X3 message says short', 'yes', @V;
SET @N = (SELECT COUNT(*) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZTR%');
EXEC #TS_Check 'no test data left after rollback', 0, @N;
GO
:r _common\_end.sql
