-- Test    : Dispatch totes credit their order line per tote picked at GTP (DEF), DMSR credit at OP, DMS tote for DEF, edge cases D-H
-- Area    : dispatch
-- Type    : ROLLBACK
-- Ref     : M11-B02 / B03 / B04 / B05 (+ M11-SO 30-11-2026)
-- Owner   : Abhijeet            Created: 27-11-2026
-- Was     : tests\v3\test_v3_m11_dispatch_tote.sql
/* =====================================================================================
   Test M11-B02 / B03 / B04 / B05 (27-Nov-2026) - dispatch totes go to PTL and credit their order line per tote.
   V3 test copy only. Each case in its own transaction, ROLLED BACK (nothing kept). SKU BLK_SKU_A01 (8061), totes of 10 eaches.
   Real flow: order + wave + marking (ZZTEST_HM21_Cycle) -> Observer (ASRS_SO4_Run) -> pick-up TO (ASRS_HU_Entry_Status_Add)
              -> OP at GTP / SO -> tote pick (ASRS_ChildHUPicking_Confirmation).
   A  DEF order 15, 4D pallet with 2 totes:
      expected new: OP -> credit 0; tote 1 -> OP zone 4, ToteDispatch credit 10; tote 2 -> credit 5 (capped), line IZ, order OZ;
                    pallet empty -> SO. Old: OP credits 15 at once, totes RG.
   B  DMSR order 15, same pallet: totes RG, credit 15 at OP (unchanged).
   C  DEF order 10, DMS tote (articles on the tote) in zone 2: TO -> SO request
      expected new: tote OP (open) in zone 4, ToteDispatch (source DMS) credit 10, line IZ; status row OP / OP_DMS_DISPATCH, one SAP SO row.
      Old: tote SO, closed, credit 10.
   Edge cases (after B02-B05):
   D  DEF order 15, pallet 2 totes: tote 1 picked, pallet returned to storage (PO) -> line credited 10 only, stays open (IS).
   E  two DEF orders of 10 on one pallet (2 totes): each tote credits its own order -> both IZ / OZ.
   F  DEF HU-count line (IsHUQty 1, 1 pallet): credited 1 at OP as before; totes OP with credit 0.
   G  DEF pallet leaves whole (TO -> SO, no picking): credited 15 as before, pallet SO.
   H  tote pick fails after the link row (forced CHECK error on ASRS_StoreOut_ToteDispatch): Status 0, tote still SI on the pallet,
      no pick-log row, no link row, no credit.
   Each step also shows the M11-B06 view rows of the test units (expected after B02-B05: GTP pallet Allocated, DEF totes PTL / Picked
   with their order, DMSR totes IN_TRANSIT_DMS / Blocked, DMS tote for DEF PTL / Picked).
   Run before and after the deploy and compare.
   30-11-2026 M11-SO (SO as confirmed with Mrunal ma'am): DEF = SO -> DEF totes (GTP and DMS) are SO / CLOSED instead of OP, status row
   SO / SO_DMS_DISPATCH, no PTL view rows for them; credits, line / order / wave unchanged. Log table renamed #L -> #T11Log (the marking
   engine has its own #L: clash gave error 3930).
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
IF OBJECT_ID('tempdb..#T11Log') IS NOT NULL DROP TABLE #T11Log;
CREATE TABLE #T11Log (Seq INT IDENTITY, CaseId VARCHAR(2), Step VARCHAR(30), Info NVARCHAR(1000));
GO
CREATE OR ALTER PROCEDURE #Snap @CaseId VARCHAR(2), @Step VARCHAR(30), @Host VARCHAR(50), @Pre VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    INSERT #T11Log (CaseId, Step, Info)
    SELECT @CaseId, @Step,
           CONCAT(O.HostOrderId, ' line ', SI.[Status], ' exec ', ISNULL(S.ExecutedSOQty, 0), '/', S.ExecutionQty, CASE WHEN I.IsHUQty = 1 THEN ' (HU-count line)' ELSE '' END, ' | order ', SO.[Status], ' | wave ', SW.[Status])
    FROM dbo.ASRS_StoreOut_Order O
    JOIN dbo.ASRS_StoreOut_OrderItem I ON I.Ref_StoreOutOrderId = O.StoreOutOrderId
    LEFT JOIN dbo.ASRS_StoreOut_Wave_SKU S ON S.Ref_StoreOutOrderItemId = I.StoreOutOrderItemId
    LEFT JOIN dbo.ASRS_StoreOut_Wave W ON W.WaveId = S.WaveId
    LEFT JOIN dbo.ASRS_Master_Status SI ON SI.StatusId = I.Ref_StatusId
    LEFT JOIN dbo.ASRS_Master_Status SO ON SO.StatusId = O.Ref_StatusId
    LEFT JOIN dbo.ASRS_Master_Status SW ON SW.StatusId = W.Ref_StatusId
    WHERE O.HostOrderId LIKE @Host + '%';
    -- units (ToteDispatch part only when the table exists: the test also runs before the deploy)
    DECLARE @Sql NVARCHAR(MAX) = N'INSERT #T11Log (CaseId, Step, Info)
    SELECT @CaseId, @Step,
           CONCAT(''   '', H.HUBarcode, '': '', S.[Status], '' zone '', ISNULL(CAST(H.Ref_Current_PhysicalZone AS VARCHAR(5)), ''-''), CASE WHEN H.IsClose = 1 THEN '' CLOSED'' ELSE '''' END'
        + CASE WHEN OBJECT_ID('dbo.ASRS_StoreOut_ToteDispatch') IS NOT NULL THEN N',
                  ISNULL((SELECT STRING_AGG(CONCAT('' | TD '', T.Source, '' qty '', T.Qty, '' credited '', ISNULL(CAST(T.CreditedQty AS VARCHAR(10)), ''-''), '' '', T.[Status]), '''')
                          FROM dbo.ASRS_StoreOut_ToteDispatch T WHERE T.Ref_ToteHUEntryId = H.HUEntryId), '''')' ELSE N'' END + N')
    FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId
    WHERE H.HUBarcode LIKE @Pre + ''%'';';
    EXEC sp_executesql @Sql, N'@CaseId VARCHAR(2), @Step VARCHAR(30), @Pre VARCHAR(20)', @CaseId, @Step, @Pre;
    -- M11-B06 view: where the stock of the test units shows up (area, SBX status, order)
    INSERT #T11Log (CaseId, Step, Info)
    SELECT @CaseId, @Step, CONCAT('   view: ', V.HUBarcode, ' ', V.Area, ' / ', V.SBXStatus, ' / ', V.Reason, ' qty ', V.Qty, ' order ', ISNULL(V.HostOrderId, '-'))
    FROM dbo.ASRS_View_Inventory_Zone V WHERE V.HUBarcode LIKE @Pre + '%';
END
GO
-- one case: @Type order type, @Qty order qty, @Pre unit barcode prefix, @DMS 1 = DMS tote (else 4D pallet with 2 totes), @Ends 'OP' or 'SO'
CREATE OR ALTER PROCEDURE #RunCase @CaseId VARCHAR(2), @Type VARCHAR(10), @Qty INT, @Pre VARCHAR(20), @DMS BIT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @P BIGINT, @L VARCHAR(30), @Loc VARCHAR(50), @J NVARCHAR(MAX), @Out NVARCHAR(MAX), @W BIGINT, @RJ NVARCHAR(MAX),
            @Host VARCHAR(50) = CONCAT('ZZT11D-', @CaseId), @E NVARCHAR(2000), @Cmd NVARCHAR(400), @Json NVARCHAR(200);
    BEGIN TRAN;
    BEGIN TRY
        UPDATE dbo.Common_Master_Rule SET DefaultValue = 'ExecuteAvailableQty' WHERE RuleName = 'StoreOutOrderExecutionPolicy';
        -- other stock of the SKU on hold for this case, so the marking takes the test unit
        UPDATE H SET IsHold = 1 FROM dbo.HU_Entry H
        WHERE H.IsClose = 0 AND H.HUBarcode NOT LIKE @Pre + '%'
          AND EXISTS (SELECT 1 FROM dbo.HU_Article A JOIN dbo.HU_Entry C ON C.HUEntryId = A.Ref_HUEntryId
                      WHERE A.Ref_SKUId = 8061 AND (C.HUEntryId = H.HUEntryId OR C.RootHUEntryId = H.HUEntryId));
        IF @DMS = 1
        BEGIN
            EXEC dbo.ZZTEST_HM21_Pallet @Barcode = @Pre, @Totes = '[{"S":8061,"Q":10}]', @NoChild = 1, @Id = @P OUTPUT, @Loc = @L OUTPUT;
            SELECT TOP 1 @Loc = SL.LocationId FROM dbo.ASRS_StorageLocation SL
            WHERE SL.[Zone] = 2 AND SL.Deep = 1 AND SL.Ref_HUEntryId IS NULL AND SL.Ref_LocationConfigStatusId = 26
              AND NOT EXISTS (SELECT 1 FROM dbo.ASRS_StorageLocation S2 WHERE S2.Ref_AisleId = SL.Ref_AisleId AND S2.Side = SL.Side AND S2.Bay = SL.Bay AND S2.[Level] = SL.[Level] AND S2.Ref_HUEntryId IS NOT NULL)
            ORDER BY SL.Id;
            EXEC dbo.ZZTEST_11_Place @P, @Loc;
        END
        ELSE
        BEGIN
            EXEC dbo.ZZTEST_HM21_Pallet @Barcode = @Pre, @Totes = '[{"S":8061,"Q":10},{"S":8061,"Q":10}]', @Id = @P OUTPUT, @Loc = @L OUTPUT;
            UPDATE A SET TotalEachesQty = A.Qty, EachesPerCaseSnapshot = 10 FROM dbo.HU_Article A JOIN dbo.HU_Entry H ON H.HUEntryId = A.Ref_HUEntryId WHERE H.RootHUEntryId = @P;
        END
        UPDATE dbo.HU_Entry SET Ref_Current_PhysicalZone = CASE WHEN @DMS = 1 THEN 2 ELSE 1 END WHERE HUEntryId = @P;

        SET @J = CONCAT('[{"HostOrderId":"', @Host, '","HostOrderDate":"2026-11-27","StoreOutRequestType":"', @Type, '","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":', @Qty, '}]}]');
        EXEC dbo.ZZTEST_HM21_Cycle @Json = @J, @Validate = 1, @Out = @Out OUTPUT, @WaveId = @W OUTPUT;
        INSERT #T11Log (CaseId, Step, Info) VALUES (@CaseId, '0 order+wave', LEFT(CONCAT('wave ', @W, ' | ', @Out), 1000));
        EXEC #Snap @CaseId, '1 marked', @Host, @Pre;

        EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;
        SELECT @Cmd = CONCAT('command ', C.OperationType, ' ', C.FromLocationId, ' -> ', C.ToLocationId, ', dispatch rows ',
                             (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_Pallet_DispatchDetail D WHERE D.Ref_HUEntryId = @P))
        FROM dbo.ASRS_HUCommands C WHERE C.Ref_HU_EntryId = @P;
        INSERT #T11Log (CaseId, Step, Info) VALUES (@CaseId, '2 observer', ISNULL(@Cmd, 'NO COMMAND for the unit'));

        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;
        EXEC #Snap @CaseId, '3 TO', @Host, @Pre;

        IF @DMS = 1
        BEGIN
            EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'SO', @Remark = 'test DMS out', @UserId = 1;
            EXEC #Snap @CaseId, '4 SO request', @Host, @Pre;
            INSERT #T11Log (CaseId, Step, Info)
            SELECT @CaseId, '5 history + SAP', CONCAT('last status row ', S.[Status], ' / ', ES.MovementType, ' | SAP SO staging rows ',
                   (SELECT COUNT(*) FROM dbo.ASRS_HUEntry_Stagging G WHERE G.HUEntryId = @P AND G.TransactionType = 'SO'),
                   ' | dispatch rows dropped ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_Pallet_DispatchDetail D WHERE D.Ref_HUEntryId = @P AND D.DropedAtSOStationOn IS NOT NULL))
            FROM (SELECT TOP 1 * FROM dbo.HU_Entry_Status WHERE Ref_HUEntryId = @P ORDER BY HUEntryStatusId DESC) ES
            JOIN dbo.ASRS_Master_Status S ON S.StatusId = ES.Ref_StatusId;
        END
        ELSE
        BEGIN
            EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'OP', @Remark = 'test at GTP', @UserId = 1;
            EXEC #Snap @CaseId, '4 OP at GTP', @Host, @Pre;
            SET @Json = CONCAT(N'{"HUBarcode":"', @Pre, N'T1","UserId":1,"StationId":3}');
            EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = @Json;
            EXEC #Snap @CaseId, '5 tote 1 picked', @Host, @Pre;
            SET @Json = CONCAT(N'{"HUBarcode":"', @Pre, N'T2","UserId":1,"StationId":3}');
            EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = @Json;
            EXEC #Snap @CaseId, '6 tote 2 picked', @Host, @Pre;
        END
    END TRY
    BEGIN CATCH
        SET @E = CONCAT('ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ':', ERROR_LINE(), ' ', ERROR_MESSAGE());
    END CATCH
    DECLARE @Keep TABLE (CaseId VARCHAR(2), Step VARCHAR(30), Info NVARCHAR(1000));
    IF XACT_STATE() <> -1
        INSERT @Keep SELECT CaseId, Step, Info FROM #T11Log WHERE CaseId = @CaseId;   -- table variable survives the rollback
    WHILE @@TRANCOUNT > 0 ROLLBACK;
    DELETE #T11Log WHERE CaseId = @CaseId;
    INSERT #T11Log (CaseId, Step, Info) SELECT CaseId, Step, Info FROM @Keep;
    IF @E IS NOT NULL INSERT #T11Log (CaseId, Step, Info) VALUES (@CaseId, 'ERROR', @E);
END
GO
-- edge cases D-H (one transaction each, rolled back)
CREATE OR ALTER PROCEDURE #RunEdge @CaseId VARCHAR(2)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @P BIGINT, @L VARCHAR(30), @J NVARCHAR(MAX), @Out NVARCHAR(MAX), @W BIGINT, @RJ NVARCHAR(MAX), @E NVARCHAR(2000),
            @Pre VARCHAR(20) = CONCAT('ZZT11D', @CaseId), @Host VARCHAR(50) = CONCAT('ZZT11D-', @CaseId), @Json NVARCHAR(200), @Info NVARCHAR(1000);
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

        SET @J = CASE @CaseId
            WHEN 'E' THEN CONCAT('[{"HostOrderId":"', @Host, '1","HostOrderDate":"2026-11-27","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":10}]},',
                                  '{"HostOrderId":"', @Host, '2","HostOrderDate":"2026-11-27","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":10}]}]')
            WHEN 'F' THEN CONCAT('[{"HostOrderId":"', @Host, '","HostOrderDate":"2026-11-27","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":1,"IsHUQty":1}]}]')
            ELSE CONCAT('[{"HostOrderId":"', @Host, '","HostOrderDate":"2026-11-27","StoreOutRequestType":"DEF","LineItems":[{"SKU":"BLK_SKU_A01","OrderQty":15}]}]') END;
        EXEC dbo.ZZTEST_HM21_Cycle @Json = @J, @Validate = 1, @Out = @Out OUTPUT, @WaveId = @W OUTPUT;
        INSERT #T11Log (CaseId, Step, Info) VALUES (@CaseId, '0 order+wave', LEFT(CONCAT('wave ', @W, ' | ', @Out), 1000));
        EXEC #Snap @CaseId, '1 marked', @Host, @Pre;
        EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;
        INSERT #T11Log (CaseId, Step, Info)
        SELECT @CaseId, '2 observer', ISNULL((SELECT TOP 1 CONCAT('command ', C.OperationType, ' -> ', C.ToLocationId, ', dispatch rows ',
                                              (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_Pallet_DispatchDetail D WHERE D.Ref_HUEntryId = @P))
                                              FROM dbo.ASRS_HUCommands C WHERE C.Ref_HU_EntryId = @P), 'NO COMMAND for the unit');
        EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'TO', @Remark = 'test pick-up', @UserId = 1;

        IF @CaseId = 'G'
        BEGIN
            EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'SO', @Remark = 'test whole pallet out', @UserId = 1;
            EXEC #Snap @CaseId, '3 SO (whole pallet)', @Host, @Pre;
        END
        ELSE
        BEGIN
            EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'OP', @Remark = 'test at GTP', @UserId = 1;
            EXEC #Snap @CaseId, '3 OP at GTP', @Host, @Pre;
            IF @CaseId = 'H'
                -- force the link-row insert to fail (constraint only inside this rolled-back transaction)
                EXEC ('ALTER TABLE dbo.ASRS_StoreOut_ToteDispatch WITH NOCHECK ADD CONSTRAINT CK_ZZT_ForceFail CHECK (Qty < 0)');
            SET @Json = CONCAT(N'{"HUBarcode":"', @Pre, N'T1","UserId":1,"StationId":3}');
            EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = @Json;
            EXEC #Snap @CaseId, '4 tote 1 picked', @Host, @Pre;
            IF @CaseId = 'H'
            BEGIN
                SELECT @Info = CONCAT('after failed pick: tote ', S.[Status], ', parent ', ISNULL(CAST(H.ParentHUEntryId AS VARCHAR(20)), 'none'),
                                      ', pick-log rows ', (SELECT COUNT(*) FROM dbo.ASRS_ChildHUPicking_Log WHERE ChildHUEntryId = H.HUEntryId),
                                      ', link rows ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_ToteDispatch WHERE Ref_ToteHUEntryId = H.HUEntryId),
                                      ', tran count ', @@TRANCOUNT, ', xact state ', XACT_STATE())
                FROM dbo.HU_Entry H JOIN dbo.ASRS_Master_Status S ON S.StatusId = H.Ref_StatusId WHERE H.HUBarcode = @Pre + 'T1';
                INSERT #T11Log (CaseId, Step, Info) VALUES (@CaseId, '5 check', @Info);
            END
            ELSE IF @CaseId = 'D'
            BEGIN
                EXEC dbo.ASRS_HU_Entry_Status_Add @HUEntryId = @P, @Status = 'PO', @Remark = 'test partial pallet back', @UserId = 1;
                EXEC #Snap @CaseId, '5 pallet back (PO)', @Host, @Pre;
            END
            ELSE
            BEGIN
                SET @Json = CONCAT(N'{"HUBarcode":"', @Pre, N'T2","UserId":1,"StationId":3}');
                EXEC dbo.ASRS_ChildHUPicking_Confirmation @Json = @Json;
                EXEC #Snap @CaseId, '5 tote 2 picked', @Host, @Pre;
            END
        END
    END TRY
    BEGIN CATCH
        SET @E = CONCAT('ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ':', ERROR_LINE(), ' ', ERROR_MESSAGE());
    END CATCH
    DECLARE @Keep TABLE (CaseId VARCHAR(2), Step VARCHAR(30), Info NVARCHAR(1000));
    IF XACT_STATE() <> -1
        INSERT @Keep SELECT CaseId, Step, Info FROM #T11Log WHERE CaseId = @CaseId;
    WHILE @@TRANCOUNT > 0 ROLLBACK;
    DELETE #T11Log WHERE CaseId = @CaseId;
    INSERT #T11Log (CaseId, Step, Info) SELECT CaseId, Step, Info FROM @Keep;
    IF @E IS NOT NULL INSERT #T11Log (CaseId, Step, Info) VALUES (@CaseId, 'ERROR', @E);
END
GO
-- (suite 14-12-2026) check helpers: compact state of an order line / a unit at a step, read from the log
CREATE OR ALTER PROCEDURE #LineAt @CaseId VARCHAR(2), @Step VARCHAR(30), @Host VARCHAR(50), @Out VARCHAR(200) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP 1 @Out = REPLACE(LEFT(Info, CHARINDEX(' | wave', Info + ' | wave') - 1), CONCAT(@Host, ' '), '')
    FROM #T11Log WHERE CaseId = @CaseId AND Step = @Step AND Info LIKE @Host + ' line %' ORDER BY Seq;
    SET @Out = ISNULL(REPLACE(@Out, ' | ', ' '), '(no row)');
END
GO
CREATE OR ALTER PROCEDURE #UnitAt @CaseId VARCHAR(2), @Step VARCHAR(30), @Barcode VARCHAR(50), @Out VARCHAR(200) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @I NVARCHAR(1000) = (SELECT TOP 1 LTRIM(Info) FROM #T11Log WHERE CaseId = @CaseId AND Step = @Step AND LTRIM(Info) LIKE @Barcode + ': %' ORDER BY Seq);
    -- "<barcode>: <status> zone z[ CLOSED][ | TD <src> qty q credited c st]" -> "<status>[ CLOSED][ credited c]"
    SET @Out = CASE WHEN @I IS NULL THEN '(no row)' ELSE CONCAT(
                   SUBSTRING(@I, LEN(@Barcode) + 3, CHARINDEX(' zone', @I) - LEN(@Barcode) - 3),
                   CASE WHEN @I LIKE '% CLOSED%' THEN ' CLOSED' ELSE '' END,
                   CASE WHEN @I LIKE '%credited %' THEN CONCAT(' credited ', SUBSTRING(@I, CHARINDEX('credited ', @I) + 9, CHARINDEX(' ', @I + ' ', CHARINDEX('credited ', @I) + 9) - CHARINDEX('credited ', @I) - 9)) ELSE '' END) END;
END
GO
EXEC #RunCase 'A', 'DEF', 15, 'ZZT11DA', 0;
EXEC #RunCase 'B', 'DMSR', 15, 'ZZT11DB', 0;
EXEC #RunCase 'C', 'DEF', 10, 'ZZT11DC', 1;
EXEC #RunEdge 'D';
EXEC #RunEdge 'E';
EXEC #RunEdge 'F';
EXEC #RunEdge 'G';
EXEC #RunEdge 'H';
SELECT CaseId, Step, Info FROM #T11Log ORDER BY CaseId, Step, Seq;
SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZT11D%')
                 OR EXISTS (SELECT 1 FROM dbo.ASRS_StoreOut_Order WHERE HostOrderId LIKE 'ZZT11D-%') THEN 'NOT ROLLED BACK' ELSE 'clean: test data rolled back' END AS AfterRollback;
DECLARE @w VARCHAR(200), @v VARCHAR(200), @Err NVARCHAR(1000) = (SELECT STRING_AGG(CONCAT(CaseId, ': ', Info), ' ## ') FROM #T11Log WHERE Step = 'ERROR');
-- A DEF 15, 4D pallet 2 totes (B02-B05 + M11-SO 30-11: DEF totes SO / CLOSED when picked; DEF-079/083 10-12: credit per tote picked)
EXEC #LineAt 'A', '4 OP at GTP', 'ZZT11D-A', @v OUTPUT;   EXEC #TS_Check 'A OP at GTP -> no credit yet', 'line OW exec 0/15 order OW', @v, @Err;
EXEC #UnitAt 'A', '5 tote 1 picked', 'ZZT11DAT1', @v OUTPUT; EXEC #TS_Check 'A tote 1 picked -> SO closed, credit 10', 'SO CLOSED credited 10', @v;
EXEC #LineAt 'A', '5 tote 1 picked', 'ZZT11D-A', @v OUTPUT; EXEC #TS_Check 'A after tote 1 -> line exec 10/15', 'line IS exec 10/15 order OW', @v;
EXEC #UnitAt 'A', '6 tote 2 picked', 'ZZT11DAT2', @v OUTPUT; EXEC #TS_Check 'A tote 2 picked -> credit 5 (capped)', 'SO CLOSED credited 5', @v;
EXEC #LineAt 'A', '6 tote 2 picked', 'ZZT11D-A', @v OUTPUT; EXEC #TS_Check 'A after tote 2 -> line IZ, order OZ', 'line IZ exec 15/15 order OZ', @v;
EXEC #UnitAt 'A', '6 tote 2 picked', 'ZZT11DA', @v OUTPUT;   SET @w = LEFT(@v, 2); EXEC #TS_Check 'A empty pallet -> SO', 'SO', @w;
-- B DMSR 15: totes RG, credit 15 at OP
EXEC #LineAt 'B', '4 OP at GTP', 'ZZT11D-B', @v OUTPUT; SET @w = SUBSTRING(@v, CHARINDEX('exec', @v), 10); EXEC #TS_Check 'B DMSR OP -> credit 15 at once', 'exec 15/15', @w;
EXEC #UnitAt 'B', '5 tote 1 picked', 'ZZT11DBT1', @v OUTPUT; SET @w = LEFT(@v, 2); EXEC #TS_Check 'B DMSR tote picked -> RG', 'RG', @w;
-- C DEF 10, DMS tote: SO request -> SO closed, credit 10 (source DMS), line IZ; status row SO / SO_DMS_DISPATCH, one SAP SO row
EXEC #UnitAt 'C', '4 SO request', 'ZZT11DC', @v OUTPUT; EXEC #TS_Check 'C DMS tote SO request -> SO closed, credit 10', 'SO CLOSED credited 10', @v;
EXEC #LineAt 'C', '4 SO request', 'ZZT11D-C', @v OUTPUT; EXEC #TS_Check 'C line IZ', 'line IZ exec 10/10 order OZ', @v;
SET @v = (SELECT TOP 1 LEFT(Info, CHARINDEX(' | dispatch', Info + ' | dispatch') - 1) FROM #T11Log WHERE CaseId = 'C' AND Step = '5 history + SAP');
EXEC #TS_Check 'C status row SO / SO_DMS_DISPATCH, one SAP SO row', 'last status row SO / SO_DMS_DISPATCH | SAP SO staging rows 1', @v;
-- D tote 1 picked, pallet back (PO) -> line credited 10, stays open (IS)
EXEC #LineAt 'D', '5 pallet back (PO)', 'ZZT11D-D', @v OUTPUT; EXEC #TS_Check 'D pallet back after 1 tote -> line IS 10/15', 'line IS exec 10/15 order OW', @v;
-- E two DEF orders of 10 on one pallet -> each tote credits its own order
EXEC #LineAt 'E', '5 tote 2 picked', 'ZZT11D-E1', @v OUTPUT; EXEC #TS_Check 'E order 1 credited by its tote -> IZ / OZ', 'line IZ exec 10/10 order OZ', @v;
EXEC #LineAt 'E', '5 tote 2 picked', 'ZZT11D-E2', @v OUTPUT; EXEC #TS_Check 'E order 2 credited by its tote -> IZ / OZ', 'line IZ exec 10/10 order OZ', @v;
-- F HU-count line: credited 1 at OP as before
EXEC #LineAt 'F', '3 OP at GTP', 'ZZT11D-F', @v OUTPUT; SET @w = SUBSTRING(@v, CHARINDEX('exec', @v), 8); EXEC #TS_Check 'F HU-count line credited 1 at OP', 'exec 1/1', @w;
-- G whole pallet out (TO -> SO): credited 15, pallet SO
EXEC #LineAt 'G', '3 SO (whole pallet)', 'ZZT11D-G', @v OUTPUT; SET @w = SUBSTRING(@v, CHARINDEX('exec', @v), 10); EXEC #TS_Check 'G whole pallet out -> credited 15', 'exec 15/15', @w;
EXEC #UnitAt 'G', '3 SO (whole pallet)', 'ZZT11DG', @v OUTPUT; SET @w = LEFT(@v, 2); EXEC #TS_Check 'G pallet SO', 'SO', @w;
-- H tote pick fails after the link row -> tote still SI on the pallet, no pick-log row, no link row, no credit
SET @v = (SELECT TOP 1 CASE WHEN Info LIKE 'after failed pick: tote SI, parent [0-9]%, pick-log rows 0, link rows 0%' THEN 'tote SI on pallet, no log, no link' ELSE Info END
          FROM #T11Log WHERE CaseId = 'H' AND Step = '5 check');
EXEC #TS_Check 'H failed pick -> tote SI on the pallet, no pick log, no link row', 'tote SI on pallet, no log, no link', @v;
EXEC #LineAt 'H', '4 tote 1 picked', 'ZZT11D-H', @v OUTPUT; SET @w = SUBSTRING(@v, CHARINDEX('exec', @v), 9); EXEC #TS_Check 'H failed pick -> no credit', 'exec 0/15', @w;
GO
:r _common\_end.sql
