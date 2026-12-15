-- Test    : Orphan move commands (not started, unit no longer waiting) closed by the Observer housekeeping; new / running / blocker commands kept
-- Area    : observer
-- Type    : ROLLBACK
-- Ref     : review M09-F05 (ASRS_SO4_Command_Housekeeping, called by ASRS_SO4_Finish)
-- Owner   : Abhijeet            Created: 30-11-2026
-- Was     : tests\v3\test_v3_m09f05_orphan_commands.sql
/* =====================================================================================
   Test M09-F05 (30-Nov-2026) - orphan move commands closed by the Observer (ASRS_SO4_Command_Housekeeping, called by ASRS_SO4_Finish).
   V3 test copy only. One transaction, ROLLED BACK (nothing kept). Test units from ZZTEST_HM21_Pallet, commands inserted directly.
   Case  command                         unit                     expected
   A     O, status 0, 20 min old         SI (put back)            CLOSED (row gone, log row)
   B     O, status 0, 2 min old          SI                       kept (too new: Edge may be starting it)
   C     O, status 0, 20 min old         RO (still waiting)       kept
   D     O, status 1, 20 min old         SI                       kept (Edge is moving it)
   E     R blocker (no zone), 0, 20 min  SI                       kept (reshuffle of a blocker)
   F     R zone transfer, 0, 20 min      SI, target RI for it     CLOSED, target location EM / free
   G     O, status 0, 20 min old         closed (SO, IsClose 1)   CLOSED
   H     O, status 0, 20 min old         SI; closed by a full Observer run (ASRS_SO4_Run -> Finish step 6), message ORPHAN_COMMANDS_CLOSED
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
DECLARE @R TABLE (CaseId CHAR(1), Info NVARCHAR(600));
DECLARE @P BIGINT, @L VARCHAR(30), @Lvl INT, @Ais INT, @Zone INT, @c CHAR(1), @Closed INT, @RJ NVARCHAR(MAX), @FreeLoc VARCHAR(25),
        @SI INT = dbo.ASRS_StatusId_Get('SI'), @RO INT = dbo.ASRS_StatusId_Get('RO'), @SO INT = dbo.ASRS_StatusId_Get('SO'),
        @RI INT = dbo.ASRS_StatusId_Get('RI'), @AV INT = dbo.ASRS_StatusId_Get('EM'), @E NVARCHAR(2000);
DECLARE @U TABLE (CaseId CHAR(1) PRIMARY KEY, HU BIGINT, Loc VARCHAR(30), ToLoc VARCHAR(30));

BEGIN TRAN;
BEGIN TRY
    DECLARE @Cases VARCHAR(10) = 'ABCDEFGH', @i INT = 1;
    WHILE @i <= LEN(@Cases)
    BEGIN
        SET @c = SUBSTRING(@Cases, @i, 1);
        DECLARE @Bc VARCHAR(20) = CONCAT('ZZT0905', @c);
        EXEC dbo.ZZTEST_HM21_Pallet @Barcode = @Bc, @Totes = '[{"S":8061,"Q":10}]', @Id = @P OUTPUT, @Loc = @L OUTPUT;
        INSERT @U (CaseId, HU, Loc) VALUES (@c, @P, @L);
        SET @i += 1;
    END

    -- unit states
    UPDATE H SET Ref_StatusId = CASE U.CaseId WHEN 'C' THEN @RO WHEN 'G' THEN @SO ELSE @SI END,
                 IsClose = CASE WHEN U.CaseId = 'G' THEN 1 ELSE H.IsClose END
    FROM dbo.HU_Entry H JOIN @U U ON U.HU = H.HUEntryId;

    -- free target location for F, reserved (RI) for its unit as the Observer does for a zone transfer
    SELECT TOP 1 @FreeLoc = LocationId FROM dbo.ASRS_StorageLocation
    WHERE Ref_HUEntryId IS NULL AND Ref_InventoryStatusId = @AV AND ISNULL(IsOccupied, 0) = 0 ORDER BY Id DESC;
    UPDATE dbo.ASRS_StorageLocation SET Ref_HUEntryId = (SELECT HU FROM @U WHERE CaseId = 'F'), Ref_InventoryStatusId = @RI WHERE LocationId = @FreeLoc;
    UPDATE @U SET ToLoc = CASE WHEN CaseId IN ('E', 'F') THEN ISNULL(@FreeLoc, 'X') ELSE 'DOCK' END;
    IF @FreeLoc IS NULL RAISERROR('no free (EM) location for case F', 16, 1);

    INSERT INTO dbo.ASRS_HUCommands (Ref_HU_EntryId, FromLocationId, Ref_Level, Ref_AisleId, CommandStauts, ToLocationId, OperationType,
                                     IsLogicalZoneReshuffle, IsFromPickFaces, ZoneId, CreatedOn)
    SELECT U.HU, U.Loc, SL.[Level], SL.Ref_AisleId, CASE WHEN U.CaseId = 'D' THEN 1 ELSE 0 END, U.ToLoc,
           CASE WHEN U.CaseId IN ('E', 'F') THEN 'R' ELSE 'O' END, CASE WHEN U.CaseId = 'F' THEN 1 ELSE 0 END, 0, 1,
           DATEADD(MINUTE, CASE WHEN U.CaseId = 'B' THEN -2 ELSE -20 END, GETUTCDATE())
    FROM @U U LEFT JOIN dbo.ASRS_StorageLocation SL ON SL.LocationId = U.Loc;

    INSERT @R SELECT U.CaseId, CONCAT('before: command ', HC.OperationType, ' status ', HC.CommandStauts, ' to ', HC.ToLocationId)
    FROM @U U JOIN dbo.ASRS_HUCommands HC ON HC.Ref_HU_EntryId = U.HU;

    -- 1. housekeeping alone, cases A-G (H is left for the Observer run: made too new for now)
    UPDATE dbo.ASRS_HUCommands SET CreatedOn = GETUTCDATE() WHERE Ref_HU_EntryId = (SELECT HU FROM @U WHERE CaseId = 'H');
    EXEC dbo.ASRS_SO4_Command_Housekeeping @UserId = 1, @Closed = @Closed OUTPUT;
    INSERT @R VALUES ('-', CONCAT('housekeeping closed ', @Closed, ' command(s) in total (other units of the test DB included)'));

    -- 2. H through a full Observer run
    UPDATE dbo.ASRS_HUCommands SET CreatedOn = DATEADD(MINUTE, -20, GETUTCDATE()) WHERE Ref_HU_EntryId = (SELECT HU FROM @U WHERE CaseId = 'H');
    EXEC dbo.ASRS_SO4_Run @NoResultSets = 1, @ResultJson = @RJ OUTPUT, @AllowInTran = 1;
    INSERT @R VALUES ('H', CONCAT('Observer run message: ', CASE WHEN @RJ LIKE '%ORPHAN_COMMANDS_CLOSED%' THEN 'ORPHAN_COMMANDS_CLOSED found' ELSE 'not found' END,
                                  CASE WHEN @RJ LIKE '%ORPHAN_COMMANDS_FAILED%' THEN ' / FAILED found' ELSE '' END));

    INSERT @R
    SELECT U.CaseId, CONCAT('after: command ', CASE WHEN HC.SequenceNo IS NULL THEN 'CLOSED' ELSE CONCAT('kept (status ', HC.CommandStauts, ')') END,
                            ' | log rows ', (SELECT COUNT(*) FROM dbo.HU_Transaction_Log T WHERE T.Ref_HUEntryId = U.HU AND T.TransactionName = 'Orphan command closed'),
                            CASE WHEN U.CaseId = 'F' THEN CONCAT(' | target ', U.ToLoc, ' status ', MS.[Status], ', unit ', ISNULL(CAST(SL.Ref_HUEntryId AS VARCHAR(20)), 'none')) ELSE '' END)
    FROM @U U
    LEFT JOIN dbo.ASRS_HUCommands HC ON HC.Ref_HU_EntryId = U.HU
    LEFT JOIN dbo.ASRS_StorageLocation SL ON U.CaseId = 'F' AND SL.LocationId = U.ToLoc
    LEFT JOIN dbo.ASRS_Master_Status MS ON MS.StatusId = SL.Ref_InventoryStatusId;
    INSERT @R SELECT 'F', CONCAT('log: ', TransactionDetails) FROM dbo.HU_Transaction_Log WHERE Ref_HUEntryId = (SELECT HU FROM @U WHERE CaseId = 'F') AND TransactionName = 'Orphan command closed';
END TRY
BEGIN CATCH
    SET @E = CONCAT('ERR ', ERROR_NUMBER(), ' ', ERROR_PROCEDURE(), ':', ERROR_LINE(), ' ', ERROR_MESSAGE());
END CATCH
WHILE @@TRANCOUNT > 0 ROLLBACK;
IF @E IS NOT NULL INSERT @R VALUES ('!', @E);
SELECT CaseId, Info FROM @R ORDER BY CaseId, Info;
SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZT0905%') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
-- per case: the "after:" row reduced to CLOSED / kept (status n), plus log rows
DECLARE @X TABLE (CaseId CHAR(1), Res VARCHAR(40), Info NVARCHAR(600));
INSERT @X SELECT CaseId, CASE WHEN Info LIKE 'after: command CLOSED%' THEN 'CLOSED' ELSE SUBSTRING(Info, 16, CHARINDEX(')', Info + ')') - 15) END, Info
FROM @R WHERE Info LIKE 'after:%';
DECLARE @kA VARCHAR(40) = (SELECT Res FROM @X WHERE CaseId = 'A'), @kB VARCHAR(40) = (SELECT Res FROM @X WHERE CaseId = 'B'),
        @kC VARCHAR(40) = (SELECT Res FROM @X WHERE CaseId = 'C'), @kD VARCHAR(40) = (SELECT Res FROM @X WHERE CaseId = 'D'),
        @kEc VARCHAR(40) = (SELECT Res FROM @X WHERE CaseId = 'E'), @kF VARCHAR(40) = (SELECT Res FROM @X WHERE CaseId = 'F'),
        @kG VARCHAR(40) = (SELECT Res FROM @X WHERE CaseId = 'G'), @kH VARCHAR(40) = (SELECT Res FROM @X WHERE CaseId = 'H'),
        @kAlog VARCHAR(10) = (SELECT CASE WHEN Info LIKE '%| log rows 1%' THEN 'log row' ELSE 'no log row' END FROM @X WHERE CaseId = 'A'),
        @kFt VARCHAR(100) = (SELECT CASE WHEN Info LIKE '%status EM, unit none%' THEN 'target EM, free' ELSE SUBSTRING(Info, CHARINDEX('| target', Info + '| target'), 100) END FROM @X WHERE CaseId = 'F'),
        @kHm VARCHAR(100) = (SELECT TOP 1 SUBSTRING(Info, 23, 80) FROM @R WHERE CaseId = 'H' AND Info LIKE 'Observer run message:%'),
        @kErr NVARCHAR(600) = (SELECT TOP 1 Info FROM @R WHERE CaseId = '!'),
        @kLeft INT = (SELECT COUNT(*) FROM dbo.HU_Entry WHERE HUBarcode LIKE 'ZZT0905%');
EXEC #TS_Check 'A O, 0, 20 min, unit SI -> closed', 'CLOSED', @kA, @kErr;
EXEC #TS_Check 'A log row written', 'log row', @kAlog;
EXEC #TS_Check 'B O, 0, 2 min (too new) -> kept', 'kept (status 0)', @kB;
EXEC #TS_Check 'C O, 0, unit RO (waiting) -> kept', 'kept (status 0)', @kC;
EXEC #TS_Check 'D O, status 1 (Edge moving) -> kept', 'kept (status 1)', @kD;
EXEC #TS_Check 'E R blocker reshuffle -> kept', 'kept (status 0)', @kEc;
EXEC #TS_Check 'F R zone transfer -> closed', 'CLOSED', @kF;
EXEC #TS_Check 'F target location freed (EM)', 'target EM, free', @kFt;
EXEC #TS_Check 'G unit closed (SO) -> closed', 'CLOSED', @kG;
EXEC #TS_Check 'H closed by a full Observer run', 'CLOSED', @kH;
EXEC #TS_Check 'H Observer message ORPHAN_COMMANDS_CLOSED', 'ORPHAN_COMMANDS_CLOSED found', @kHm;
EXEC #TS_Check 'no test data left after rollback', 0, @kLeft;
GO
:r _common\_end.sql
