-- Test    : Observer V4 load test (DEV): 200 4D pallets / 200 DMS totes, 6 cycles each; run time per cycle and at most one new command per resource per run
-- Area    : observer
-- Type    : ROLLBACK
-- Ref     : review M09-F03 (Observer speed) + M09-F04 (one command per resource per run)
-- Owner   : Abhijeet            Created: 27-11-2026
-- Was     : tests\v3\test_v3_m09f03f04_load.sql
-- (suite_list tier manual: slow, 400 units and 12 Observer cycles)
/* =====================================================================================
   Test M09-F03 (Observer speed) + M09-F04 (one command per resource per run) - DEV load test, 27-Nov.
   V3 test copy only, one transaction ROLLED BACK (nothing kept). Uses the team's ZZTEST helpers (same set-up as ZZTEST_11_PerfL).
   A  4D : @N pallets spread over 30 zone-1 aisles, one order each, wave + marking; then @Cycles4D cycles of
           Observer run -> "move finished" (commands status 2, pallet picked up, location freed)  = what Edge does when a move ends.
           Shows: run time per cycle, new commands per cycle (= free 4D levels), lines left.
   B  DMS: @N totes (articles on the tote) spread over 30 zone-2 aisles, same cycles (resource = aisle).
   Run: in the suite (manual tier) with Parts = ALL; set @Parts below to 4D or DMS to run one part.
   C  Missing-index suggestions of SQL Server for this database after the runs (index review part of M09-F03).
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
DECLARE @N INT = 200, @Cycles4D INT = 6, @CyclesDMS INT = 6, @Parts VARCHAR(10) = 'ALL';   -- was sqlcmd -v Parts=4D | DMS | ALL; the suite passes no -v, so fixed ALL (edit here to run one part)
DECLARE @Res TABLE (Seq INT IDENTITY, Part VARCHAR(10), Cycle INT, RunMs INT, Lines INT, Cands INT, [Committed] INT, NewCmd INT, Resources INT, Phases NVARCHAR(MAX), Note NVARCHAR(MAX));
DECLARE @i INT, @k INT, @BC VARCHAR(30), @P BIGINT, @L VARCHAR(30), @A INT, @Loc VARCHAR(50), @J NVARCHAR(MAX), @Out NVARCHAR(MAX), @W BIGINT,
        @RJ NVARCHAR(MAX), @t DATETIME2(3), @ms INT, @c0 INT, @c1 INT, @Part VARCHAR(10), @Zone INT, @Pre VARCHAR(10), @Cyc INT, @E NVARCHAR(2000);
DECLARE @HU TABLE (HUEntryId BIGINT PRIMARY KEY, Part VARCHAR(10));

BEGIN TRAN;
BEGIN TRY
UPDATE Common_Master_Rule SET DefaultValue = 'ExecuteAvailableQty' WHERE RuleName = 'StoreOutOrderExecutionPolicy';

DECLARE parts CURSOR LOCAL FAST_FORWARD FOR SELECT p, z, pre, cyc FROM (VALUES ('4D', 1, 'ZZT9L4', @Cycles4D), ('DMS', 2, 'ZZT9LD', @CyclesDMS)) v(p, z, pre, cyc) WHERE @Parts IN ('ALL', p);
OPEN parts; FETCH parts INTO @Part, @Zone, @Pre, @Cyc;
WHILE @@FETCH_STATUS = 0
BEGIN
    -- set-up: @N units, one per order, round robin over 30 aisles of the zone, front deep, empty bay
    SET @i = 1;
    WHILE @i <= @N
    BEGIN
        SET @BC = CONCAT(@Pre, RIGHT(CONCAT('0000', @i), 4));
        IF @Part = '4D'
            EXEC dbo.ZZTEST_HM21_Pallet @Barcode = @BC, @Totes = '[{"S":8061,"Q":10,"E":"2027-12-01","E1":"2027-06-01","E2":"2027-09-01"}]', @Id = @P OUTPUT, @Loc = @L OUTPUT;
        ELSE
            EXEC dbo.ZZTEST_HM21_Pallet @Barcode = @BC, @Totes = '[{"S":8061,"Q":10,"E":"2027-12-01","E1":"2027-06-01","E2":"2027-09-01"}]', @NoChild = 1, @Id = @P OUTPUT, @Loc = @L OUTPUT;
        INSERT @HU VALUES (@P, @Part);
        SET @A = ((@i - 1) % 30) + 1; SET @Loc = NULL;
        SELECT TOP 1 @Loc = SL.LocationId FROM dbo.ASRS_StorageLocation SL
        WHERE SL.[Zone] = @Zone AND SL.Ref_AisleId = (SELECT AisleId FROM (SELECT AisleId, ROW_NUMBER() OVER (ORDER BY AisleId) rn FROM dbo.ASRS_Aisle WHERE [Zone] = @Zone) x WHERE rn = @A)
          AND SL.Deep = 1 AND SL.Ref_HUEntryId IS NULL AND SL.Ref_LocationConfigStatusId = 26
          AND NOT EXISTS (SELECT 1 FROM dbo.ASRS_StorageLocation S2 WHERE S2.Ref_AisleId = SL.Ref_AisleId AND S2.Side = SL.Side AND S2.Bay = SL.Bay AND S2.[Level] = SL.[Level] AND S2.Ref_HUEntryId IS NOT NULL)
        ORDER BY SL.[Level], SL.Bay, SL.Side;
        IF @Loc IS NOT NULL EXEC dbo.ZZTEST_11_Place @P, @Loc;
        SET @i += 1;
    END
    SET @J = (SELECT CONCAT(@Pre, '-O', RIGHT(CONCAT('0000', v.n), 4)) AS HostOrderId, '2026-11-27' AS HostOrderDate, 'INVHU' AS StoreOutRequestType,
                     JSON_QUERY('[{"SKU":"BLK_SKU_A01","OrderQty":10}]') AS LineItems
              FROM (SELECT TOP (@N) ROW_NUMBER() OVER (ORDER BY (SELECT 1)) n FROM sys.all_objects) v FOR JSON PATH);
    -- only this part's units may be used: units of the other part go on hold during the wave
    UPDATE H SET IsHold = 1 FROM dbo.HU_Entry H JOIN @HU U ON U.HUEntryId = H.HUEntryId WHERE U.Part <> @Part;
    EXEC dbo.ZZTEST_HM21_Cycle @Json = @J, @Validate = 1, @Out = @Out OUTPUT, @WaveId = @W OUTPUT;
    UPDATE H SET IsHold = 0 FROM dbo.HU_Entry H JOIN @HU U ON U.HUEntryId = H.HUEntryId WHERE U.Part <> @Part;
    INSERT @Res (Part, Cycle, Note) VALUES (@Part, 0, CONCAT('wave ', @W, ', marked ', (SELECT COUNT(*) FROM dbo.ASRS_StoreOut_HUMarking M JOIN @HU U ON U.HUEntryId = M.Ref_HUEntryId AND U.Part = @Part WHERE M.IsActive = 1),
                                                     ' of ', @N, ', aisles used ', (SELECT COUNT(DISTINCT SL.Ref_AisleId) FROM dbo.ASRS_StorageLocation SL JOIN @HU U ON U.HUEntryId = SL.Ref_HUEntryId AND U.Part = @Part),
                                                     ', levels used ', (SELECT COUNT(DISTINCT SL.[Level]) FROM dbo.ASRS_StorageLocation SL JOIN @HU U ON U.HUEntryId = SL.Ref_HUEntryId AND U.Part = @Part)));
    -- cycles: Observer run, then every open command of this part finishes
    SET @k = 0;
    WHILE @k < @Cyc
    BEGIN
        SET @k += 1;
        SET @c0 = (SELECT COUNT(*) FROM dbo.ASRS_HUCommands C JOIN @HU U ON U.HUEntryId = C.Ref_HU_EntryId AND U.Part = @Part);
        SET @t = SYSDATETIME();
        EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;
        SET @ms = DATEDIFF(MILLISECOND, @t, SYSDATETIME());
        SET @c1 = (SELECT COUNT(*) FROM dbo.ASRS_HUCommands C JOIN @HU U ON U.HUEntryId = C.Ref_HU_EntryId AND U.Part = @Part);
        INSERT @Res (Part, Cycle, RunMs, Lines, Cands, [Committed], NewCmd, Resources, Phases)
        VALUES (@Part, @k, @ms, JSON_VALUE(@RJ, '$.summary.Lines'), JSON_VALUE(@RJ, '$.summary.Candidates'), JSON_VALUE(@RJ, '$.summary.Committed'), @c1 - @c0,
                (SELECT COUNT(DISTINCT JSON_VALUE(value, '$.ResourceKey')) FROM OPENJSON(@RJ, '$.units')), JSON_QUERY(@RJ, '$.ms'));
        UPDATE @Res SET Note = CONCAT('lines of this wave: ', (SELECT STRING_AGG(CONCAT(st, ' ', n), ', ') FROM (SELECT JSON_VALUE(value, '$.State') + '/' + ISNULL(JSON_VALUE(value, '$.ReasonCode'), '-') st, COUNT(*) n FROM OPENJSON(@RJ, '$.lines') WHERE JSON_VALUE(value, '$.WaveId') = CAST(@W AS VARCHAR(20)) GROUP BY JSON_VALUE(value, '$.State') + '/' + ISNULL(JSON_VALUE(value, '$.ReasonCode'), '-')) x),
                                      ' | commit outcomes: ', ISNULL((SELECT STRING_AGG(CONCAT(o, ' ', n), ', ') FROM (SELECT ISNULL(JSON_VALUE(value, '$.Outcome'), '-') o, COUNT(*) n FROM OPENJSON(@RJ, '$.candidates') WHERE JSON_VALUE(value, '$.CommitSeq') IS NOT NULL GROUP BY ISNULL(JSON_VALUE(value, '$.Outcome'), '-')) y), '-'))
        WHERE Seq = SCOPE_IDENTITY();
        -- "move finished" (Edge): command done, pallet left its location
        UPDATE M SET IsPickedup = 1 FROM dbo.ASRS_StoreOut_HUMarking M
        WHERE M.IsActive = 1 AND M.Ref_HUEntryId IN (SELECT C.Ref_HU_EntryId FROM dbo.ASRS_HUCommands C JOIN @HU U ON U.HUEntryId = C.Ref_HU_EntryId AND U.Part = @Part WHERE C.CommandStauts IN (0, 1));
        UPDATE SL SET Ref_HUEntryId = NULL, Ref_InventoryStatusId = 21 FROM dbo.ASRS_StorageLocation SL
        WHERE SL.Ref_HUEntryId IN (SELECT C.Ref_HU_EntryId FROM dbo.ASRS_HUCommands C JOIN @HU U ON U.HUEntryId = C.Ref_HU_EntryId AND U.Part = @Part WHERE C.CommandStauts IN (0, 1));
        UPDATE C SET CommandStauts = 2 FROM dbo.ASRS_HUCommands C JOIN @HU U ON U.HUEntryId = C.Ref_HU_EntryId AND U.Part = @Part WHERE C.CommandStauts IN (0, 1);
    END
    FETCH parts INTO @Part, @Zone, @Pre, @Cyc;
END
CLOSE parts; DEALLOCATE parts;
END TRY
BEGIN CATCH
    SET @E = CONCAT('ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ':', ERROR_LINE(), ' ', ERROR_MESSAGE());
END CATCH
WHILE @@TRANCOUNT > 0 ROLLBACK;

IF @E IS NOT NULL SELECT @E AS Error;
SELECT Part, Cycle, RunMs, Lines, Cands, [Committed], NewCmd, Resources, Note, Phases FROM @Res ORDER BY Seq;
SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZT9L%') THEN 'NOT ROLLED BACK' ELSE 'clean: test data rolled back' END AS AfterRollback;
DECLARE @kErr NVARCHAR(2000) = ISNULL(@E, 'none'), @kS4 NVARCHAR(400), @kSD NVARCHAR(400), @kExp NVARCHAR(100) = CONCAT('marked ', @N, ' of ', @N),
        @kO4 INT, @kOD INT, @kC4 INT, @kCD INT, @kLeft INT = (SELECT COUNT(*) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZT9L%');
SELECT @kS4 = SUBSTRING(MAX(CASE WHEN Part = '4D' AND Cycle = 0 THEN Note END), CHARINDEX('marked', MAX(CASE WHEN Part = '4D' AND Cycle = 0 THEN Note END) + 'marked'), LEN(@kExp)),
       @kSD = SUBSTRING(MAX(CASE WHEN Part = 'DMS' AND Cycle = 0 THEN Note END), CHARINDEX('marked', MAX(CASE WHEN Part = 'DMS' AND Cycle = 0 THEN Note END) + 'marked'), LEN(@kExp)),
       @kO4 = SUM(CASE WHEN Part = '4D' AND Cycle > 0 AND NewCmd > Resources THEN 1 ELSE 0 END), @kOD = SUM(CASE WHEN Part = 'DMS' AND Cycle > 0 AND NewCmd > Resources THEN 1 ELSE 0 END),
       @kC4 = SUM(CASE WHEN Part = '4D' AND Cycle > 0 THEN NewCmd ELSE 0 END), @kCD = SUM(CASE WHEN Part = 'DMS' AND Cycle > 0 THEN NewCmd ELSE 0 END)
FROM @Res;
SET @kO4 = ISNULL(@kO4, 0); SET @kOD = ISNULL(@kOD, 0);
SET @kC4 = CASE WHEN @kC4 > 0 THEN 1 ELSE 0 END; SET @kCD = CASE WHEN @kCD > 0 THEN 1 ELSE 0 END;
EXEC #TS_Check 'no error', 'none', @kErr;
EXEC #TS_Check '4D set-up: every pallet marked', @kExp, @kS4;
EXEC #TS_Check 'DMS set-up: every tote marked', @kExp, @kSD;
EXEC #TS_Check '4D: cycles with more new commands than resources (M09-F04)', 0, @kO4;
EXEC #TS_Check 'DMS: cycles with more new commands than resources (M09-F04)', 0, @kOD;
EXEC #TS_Check '4D: commands made (1 = yes)', 1, @kC4;
EXEC #TS_Check 'DMS: commands made (1 = yes)', 1, @kCD;
EXEC #TS_Check 'no test data left after rollback', 0, @kLeft;

-- C  missing-index suggestions for this database (since the last SQL Server restart)
SELECT TOP 15 CAST(ROUND(S.avg_total_user_cost * S.avg_user_impact * (S.user_seeks + S.user_scans), 0) AS BIGINT) AS Score,
       S.user_seeks + S.user_scans AS Uses, CAST(S.avg_user_impact AS INT) AS ImpactPct,
       REPLACE(D.[statement], QUOTENAME(DB_NAME()) + '.[dbo].', '') AS [Table], D.equality_columns, D.inequality_columns, D.included_columns
FROM sys.dm_db_missing_index_details D
JOIN sys.dm_db_missing_index_groups G ON G.index_handle = D.index_handle
JOIN sys.dm_db_missing_index_group_stats S ON S.group_handle = G.index_group_handle
WHERE D.database_id = DB_ID()
ORDER BY Score DESC;
GO
:r _common\_end.sql
