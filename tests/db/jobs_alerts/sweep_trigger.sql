-- Test    : P1 / P2 / P3 start the HA sweep job at once (ASRS_HA_Sweep_Trigger); sweep re-runs when a wave changed while it ran; no overlapping sweeps
-- Area    : jobs_alerts
-- Type    : REAL
-- Ref     : open point Q13 (ASRS_HA_Sweep_Trigger), M06-F04
-- Owner   : Abhijeet            Created: 05-11-2026
-- Was     : tests\test_q13_sweep_trigger.sql (V2 era; ported to V3 data 14-12-2026, the old file is kept)
/* Cases (expected result):
     T1  P1 (ASRS_HA_Wave_Receive) receives a wave       -> the job starts at once (no schedule): new HA RunLog row with IsManualRun 0,
                                                            the wave is planned (no longer RECEIVED)
     T2  P2 (ASRS_HA_Wave_SetPriority), no sweep running  -> the job starts: new HA RunLog row (IsManualRun 0)
     T3  P3 (ASRS_HA_Wave_Cancel), no sweep running       -> the job starts: new HA RunLog row; the wave is CANCELLED
     T4  50 waves, sweep started, P2 changes a wave 1 s later (its own job start is skipped: already running)
                                                          -> that sweep's RunLog message contains "RE-RUN"
     T5  no two sweeps of this test overlapped; every job run succeeded
   Temporary Agent job TEST_HA_Sweep_<DB_NAME()> (enabled, no schedule) - removed at the end. Other HA waves are closed first.
   Test data: TST-Q13- pallets (2 per HA class SKU) and waves; the runner reverts the database afterwards. */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
/* ---------------------------------------------------------------- setup */
DECLARE @Job SYSNAME = CONCAT(N'TEST_HA_Sweep_', DB_NAME()), @Db SYSNAME = DB_NAME(), @JobId UNIQUEIDENTIFIER;
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = @Job) EXEC msdb.dbo.sp_delete_job @job_name = @Job;   -- left over by an aborted run
EXEC msdb.dbo.sp_add_job @job_name = @Job, @enabled = 1, @description = N'Test suite jobs_alerts\sweep_trigger.sql - removed by the test', @job_id = @JobId OUTPUT;
EXEC msdb.dbo.sp_add_jobstep @job_id = @JobId, @step_name = N'Run ASRS_HA_Sweep', @subsystem = N'TSQL',
     @database_name = @Db, @command = N'EXEC dbo.ASRS_HA_Sweep @IsManualRun = 0;';
EXEC msdb.dbo.sp_add_jobserver @job_id = @JobId, @server_name = N'(local)';
-- test data is created with IsAutoExec = 0 (no job start), switched on per case
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 0, IsActive = 1 WHERE ReplenishmentType = 'HA';
UPDATE dbo.ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');

-- HA class SKUs (HA slotting row by moving category), 2 test pallets of 2 totes x 50 each
CREATE TABLE #Q13S (n INT IDENTITY, SKUId INT, SKU VARCHAR(50));
INSERT #Q13S (SKUId, SKU)
SELECT TOP 10 S.SKUId, S.SKU FROM ASRS_Master_SKU S
WHERE S.Ref_SKUMovingCategoryId IN (SELECT Ref_SKUMovingCategoryId FROM ASRS_Master_Slotting WHERE SlotType = 'HA' AND IsActive = 1)
  AND S.SKU NOT IN ('EMPTY_PALLET', 'DUMMY_SKU') AND ISNULL(S.SKU, '') NOT LIKE '%"%' AND LEN(S.SKU) BETWEEN 1 AND 40
ORDER BY S.SKUId;
DECLARE @i INT = 1, @k INT, @Sk INT, @Bc VARCHAR(40), @L VARCHAR(25), @HU BIGINT, @Tote BIGINT, @Pallets INT = 2 * (SELECT COUNT(*) FROM #Q13S);
WHILE @i <= @Pallets
BEGIN
    SELECT @Sk = SKUId FROM #Q13S WHERE n = (@i + 1) / 2;
    SET @Bc = CONCAT('TST-Q13-P', @i);
    SET @L = NULL;
    SELECT TOP 1 @L = SL.LocationId FROM ASRS_StorageLocation SL
    WHERE SL.[Zone] = 1 AND SL.Ref_LogicalZoneId IS NULL AND SL.Deep > 0 AND SL.Ref_AisleId >= 2 AND SL.Ref_HUEntryId IS NULL
      AND SL.Ref_InventoryStatusId = 21 AND SL.Ref_LocationConfigStatusId = 26
      AND NOT EXISTS (SELECT 1 FROM ASRS_StorageLocation X WHERE X.Ref_AisleId = SL.Ref_AisleId AND X.[Level] = SL.[Level] AND X.Bay = SL.Bay
                      AND X.Side = SL.Side AND X.[Zone] = SL.[Zone] AND X.Ref_HUEntryId IS NOT NULL)
      AND NOT EXISTS (SELECT 1 FROM ASRS_Bay B WHERE B.IsLocked = 1 AND B.Ref_AisleId = SL.Ref_AisleId AND B.Bay = SL.Bay AND B.Side = SL.Side)
      AND NOT EXISTS (SELECT 1 FROM ASRS_Aisle A WHERE A.AisleId = SL.Ref_AisleId AND (A.IsHault = 1 OR A.Mode = 'RS'))
    ORDER BY SL.Ref_AisleId, SL.[Level], SL.Bay, SL.Side, SL.Deep DESC;
    INSERT INTO HU_Entry (HUBarcode, StorageLocation, Ref_StatusId, IsHold, IsClose, StoreInTime, Ref_HUTypeId, IsHavingChildHUs, CreatedOn, CreatedBy)
    VALUES (@Bc, @L, 7, 0, 0, GETDATE(), 1, 1, GETDATE(), 1);
    SET @HU = SCOPE_IDENTITY();
    UPDATE HU_Entry SET RootHUEntryId = @HU WHERE HUEntryId = @HU;
    SET @k = 1;
    WHILE @k <= 2
    BEGIN
        INSERT INTO HU_Entry (HUBarcode, Ref_StatusId, IsHold, IsClose, Ref_HUTypeId, ParentHUEntryId, RootHUEntryId, CreatedOn, CreatedBy)
        VALUES (CONCAT(@Bc, '-T', @k), 1, 0, 0, 2, @HU, @HU, GETDATE(), 1);
        SET @Tote = SCOPE_IDENTITY();
        INSERT INTO HU_Article (Ref_HUEntryId, Ref_SKUId, BatchId, BatchDateTimeStamp, ExpiryDate, NearByExpDate, ExpiringDate, TotalEachesQty, ArticleQty, Qty,
                                InitialQTY, PickedQTY, IsHold, CreatedOn, CreatedBy)
        VALUES (@Tote, @Sk, 'B-Q13', '2026-06-01', '2028-01-01', '2027-12-01', '2028-01-01', 50, 1, 50, 50, 0, 0, GETDATE(), 1);
        SET @k += 1;
    END
    UPDATE ASRS_StorageLocation SET Ref_HUEntryId = @HU, Ref_InventoryStatusId = dbo.ASRS_StatusId_Get('OC') WHERE LocationId = @L;
    SET @i += 1;
END
-- context for the later batches
CREATE TABLE #Q13 (Run0 BIGINT, T0 DATETIME);
INSERT #Q13 SELECT ISNULL(MAX(RunId), 0), GETDATE() FROM dbo.ASRS_Replenishment_RunLog;
DECLARE @N INT = (SELECT COUNT(*) FROM HU_Entry WHERE HUBarcode LIKE 'TST-Q13-P%' AND ParentHUEntryId IS NULL AND StorageLocation IS NOT NULL);
SELECT 'SETUP' T, (SELECT COUNT(*) FROM #Q13S) SKUs, @N Pallets, (SELECT name FROM msdb.dbo.sysjobs WHERE name = @Job) TestJob;
EXEC #TS_Check 'setup: 2 test pallets per HA SKU stored', @Pallets, @N;
GO
-- waits until the test job is no longer running (max @Seconds)
CREATE OR ALTER PROCEDURE #WaitJob @Seconds INT = 90
AS
BEGIN
    DECLARE @n INT = 0, @JobId UNIQUEIDENTIFIER = (SELECT job_id FROM msdb.dbo.sysjobs WHERE name = CONCAT(N'TEST_HA_Sweep_', DB_NAME()));
    WAITFOR DELAY '00:00:03';                                  -- give Agent time to start the job
    WHILE @n < @Seconds AND EXISTS (SELECT 1 FROM msdb.dbo.sysjobactivity A
                                     WHERE A.job_id = @JobId AND A.start_execution_date IS NOT NULL AND A.stop_execution_date IS NULL
                                       AND A.session_id = (SELECT MAX(session_id) FROM msdb.dbo.syssessions))
    BEGIN
        WAITFOR DELAY '00:00:01';
        SET @n += 1;
    END
END
GO
/* ---------------------------------------------------------------- T1 P1 */
DECLARE @Run0 BIGINT = (SELECT ISNULL(MAX(RunId), 0) FROM dbo.ASRS_Replenishment_RunLog), @J NVARCHAR(MAX), @T0 DATETIME = GETDATE(), @N INT, @V VARCHAR(30);
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 1 WHERE ReplenishmentType = 'HA';
SELECT @J = CONCAT(N'{"HostWaveId":"TST-Q13-W1","WaveSequence":1,"Priority":"High","Orders":[{"HostOrderId":"TST-Q13-O1","Customer":"T","OrderSequence":1,"LineItems":[',
                   STRING_AGG(CONCAT(N'{"SKU":"', SKU, N'","OrderEaches":20}'), N','), N']}]}')
FROM #Q13S WHERE n <= 3;
PRINT '=== T1 P1 receives TST-Q13-W1 -> expect the job to start at once, 1 RunLog row (IsManualRun 0), wave no longer RECEIVED';
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = @J, @UserId = 1;
SELECT 'T1 P1 returned after (ms)' T, DATEDIFF(MILLISECOND, @T0, GETDATE()) ms;
EXEC #WaitJob;
SELECT 'T1 RUNLOG' T, RunId, IsManualRun, RunStatus, DATEDIFF(MILLISECOND, @T0, StartedOn) StartedAfterP1ms, DATEDIFF(MILLISECOND, StartedOn, EndedOn) ms, LEFT(Message, 160) Msg
FROM dbo.ASRS_Replenishment_RunLog WHERE RunId > @Run0 AND ReplenishmentType = 'HA' ORDER BY RunId;
SELECT 'T1 WAVE' T, HostWaveId, PlanStatus, ClassSnapshotOn FROM dbo.ASRS_HA_Wave WHERE HostWaveId = 'TST-Q13-W1';
SET @N = (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE RunId > @Run0 AND ReplenishmentType = 'HA' AND IsManualRun = 0);
EXEC #TS_Check 'T1 P1 starts the job: 1 HA RunLog row (IsManualRun 0)', 1, @N;
SET @V = (SELECT CASE WHEN PlanStatus = 'RECEIVED' THEN 'RECEIVED' WHEN PlanStatus IS NULL THEN 'no wave' ELSE 'planned' END FROM dbo.ASRS_HA_Wave WHERE HostWaveId = 'TST-Q13-W1');
EXEC #TS_Check 'T1 wave planned by that sweep (not RECEIVED)', 'planned', @V;
GO
/* ---------------------------------------------------------------- T2 P2 */
DECLARE @Run0 BIGINT = (SELECT ISNULL(MAX(RunId), 0) FROM dbo.ASRS_Replenishment_RunLog), @N INT;
PRINT '=== T2 P2 changes the priority of TST-Q13-W1, no sweep running -> expect the job to start: 1 RunLog row';
EXEC dbo.ASRS_HA_Wave_SetPriority @HostWaveId = 'TST-Q13-W1', @Priority = 2;
EXEC #WaitJob;
SET @N = (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE RunId > @Run0 AND ReplenishmentType = 'HA' AND IsManualRun = 0);
EXEC #TS_Check 'T2 P2 starts the job: 1 HA RunLog row (IsManualRun 0)', 1, @N;
GO
/* ---------------------------------------------------------------- T3 P3 */
DECLARE @Run0 BIGINT, @J NVARCHAR(MAX), @N INT, @V VARCHAR(30);
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 0 WHERE ReplenishmentType = 'HA';     -- receive without a job start
SELECT @J = CONCAT(N'{"HostWaveId":"TST-Q13-W2","WaveSequence":2,"Priority":"High","Orders":[{"HostOrderId":"TST-Q13-O2","Customer":"T","OrderSequence":1,"LineItems":[',
                   STRING_AGG(CONCAT(N'{"SKU":"', SKU, N'","OrderEaches":20}'), N','), N']}]}')
FROM #Q13S WHERE n BETWEEN 4 AND 5;
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = @J, @UserId = 1;
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 1 WHERE ReplenishmentType = 'HA';
SET @Run0 = (SELECT ISNULL(MAX(RunId), 0) FROM dbo.ASRS_Replenishment_RunLog);
PRINT '=== T3 P3 cancels TST-Q13-W2, no sweep running -> expect the job to start: 1 RunLog row, wave CANCELLED';
EXEC dbo.ASRS_HA_Wave_Cancel @HostWaveId = 'TST-Q13-W2', @Reason = 'Q13 test', @UserId = 1;
EXEC #WaitJob;
SET @N = (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE RunId > @Run0 AND ReplenishmentType = 'HA' AND IsManualRun = 0);
EXEC #TS_Check 'T3 P3 starts the job: 1 HA RunLog row (IsManualRun 0)', 1, @N;
SET @V = (SELECT PlanStatus FROM dbo.ASRS_HA_Wave WHERE HostWaveId = 'TST-Q13-W2');
EXEC #TS_Check 'T3 wave cancelled', 'CANCELLED', @V;
GO
/* ---------------------------------------------------------------- T4 RE-RUN */
DECLARE @Run0 BIGINT = (SELECT ISNULL(MAX(RunId), 0) FROM dbo.ASRS_Replenishment_RunLog), @J NVARCHAR(MAX), @i INT = 1, @N INT, @V VARCHAR(30), @S INT = (SELECT COUNT(*) FROM #Q13S);
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 0 WHERE ReplenishmentType = 'HA';     -- no job start while loading
WHILE @i <= 50
BEGIN
    SELECT @J = CONCAT(N'{"HostWaveId":"TST-Q13-L', @i, N'","WaveSequence":', 10 + @i, N',"Priority":"', CASE @i % 3 WHEN 0 THEN 'High' WHEN 1 THEN 'Medium' ELSE 'Low' END,
                       N'","Orders":[{"HostOrderId":"TST-Q13-LO', @i, N'","Customer":"T","OrderSequence":1,"LineItems":[',
                       STRING_AGG(CONCAT(N'{"SKU":"', SKU, N'","OrderEaches":20}'), N','), N']}]}')
    FROM #Q13S WHERE (n - 1) % @S IN ((@i * 5) % @S, (@i * 5 + 1) % @S, (@i * 5 + 2) % @S, (@i * 5 + 3) % @S, (@i * 5 + 4) % @S);
    EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = @J, @UserId = 1;
    SET @i += 1;
END
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 1 WHERE ReplenishmentType = 'HA';
PRINT '=== T4 50 waves loaded; sweep started; 1 s later P2 changes TST-Q13-W1 -> expect "RE-RUN" in that sweep';
EXEC dbo.ASRS_HA_Sweep_Trigger;
WAITFOR DELAY '00:00:01';
EXEC dbo.ASRS_HA_Wave_SetPriority @HostWaveId = 'TST-Q13-W1', @Priority = 1;
EXEC #WaitJob;
SELECT 'T4 RUNLOG' T, RunId, IsManualRun, RunStatus, DATEDIFF(MILLISECOND, StartedOn, EndedOn) ms,
       CASE WHEN Message LIKE '%RE-RUN%' THEN 'RE-RUN' ELSE '-' END AS ReRun, LEFT(Message, 200) Msg
FROM dbo.ASRS_Replenishment_RunLog WHERE RunId > @Run0 AND ReplenishmentType = 'HA' ORDER BY RunId;
SET @V = (SELECT TOP 1 CASE WHEN Message LIKE '%RE-RUN%' THEN 'RE-RUN' ELSE CONCAT('no RE-RUN (', DATEDIFF(MILLISECOND, StartedOn, EndedOn), ' ms)') END
          FROM dbo.ASRS_Replenishment_RunLog WHERE RunId > @Run0 AND ReplenishmentType = 'HA' ORDER BY RunId);
EXEC #TS_Check 'T4 wave changed while the sweep ran -> that sweep runs its steps again (RE-RUN)', 'RE-RUN', @V;
GO
/* ---------------------------------------------------------------- T5 overlap */
DECLARE @N INT, @Runs INT, @JobRuns INT, @JobOk INT;
PRINT '=== T5 no overlap: every test run starts after the previous one ended';
WITH R AS (SELECT RunId, StartedOn, EndedOn, LAG(EndedOn) OVER (ORDER BY RunId) PrevEnd
           FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA' AND RunId > (SELECT Run0 FROM #Q13))
SELECT @Runs = COUNT(*), @N = SUM(CASE WHEN PrevEnd IS NOT NULL AND StartedOn < PrevEnd THEN 1 ELSE 0 END) FROM R;
SELECT @JobRuns = COUNT(*), @JobOk = SUM(CASE WHEN H.run_status = 1 THEN 1 ELSE 0 END)
FROM msdb.dbo.sysjobhistory H JOIN msdb.dbo.sysjobs J ON J.job_id = H.job_id
WHERE J.name = CONCAT(N'TEST_HA_Sweep_', DB_NAME()) AND H.step_id = 0;
SELECT 'T5' T, @Runs Runs, @N Overlaps, @JobRuns JobRuns, @JobOk Succeeded;
EXEC #TS_Check 'T5 no two sweeps overlapped', 0, @N;
EXEC #TS_Check 'T5 every job run succeeded', @JobRuns, @JobOk;
GO
/* ---------------------------------------------------------------- cleanup (job; the runner reverts the data) */
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 0 WHERE ReplenishmentType = 'HA';
EXEC #WaitJob 30;
DECLARE @Job SYSNAME = CONCAT(N'TEST_HA_Sweep_', DB_NAME()), @N INT;
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = @Job) EXEC msdb.dbo.sp_delete_job @job_name = @Job;
SET @N = (SELECT COUNT(*) FROM msdb.dbo.sysjobs WHERE name = @Job);
EXEC #TS_Check 'cleanup: test job removed', 0, @N;
GO
:r _common\_end.sql
