-- Test    : DMS / HA replenishment Agent jobs: IsAutoExec, run interval, time window, HA job started by the wave trigger
-- Area    : jobs_alerts
-- Type    : REAL
-- Ref     : M05-F07 / M06-F05 (SQL\V3\M05-F07_M06-F05_Replenishment_Jobs.sql)
-- Owner   : Abhijeet            Created: 24-11-2026
-- Was     : tests\v3\test_v3_m05f07_m06f05_jobs.sql   (see _common\rename_map.txt)
/* Test M05-F07 / M06-F05 (SQL\V3\M05-F07_M06-F05_Replenishment_Jobs.sql) - V3 test copy only, REAL runs of the Agent jobs.
   Run the jobs file on the test copy first. Restore the test copy afterwards (RunLog / HA wave rows stay).
   J1 IsAutoExec 0: both jobs run, write no RunLog row        J2 IsAutoExec 1: DMS + HA RunLog row each
   J3 DMS again within RunIntervalMin: no new row              J4 DMS outside the time window: no new row
   J5 HA job enabled, P1 receives a wave: trigger starts the job at once -> new HA RunLog row */
:r _common\_begin.sql
SET NOCOUNT ON;
DECLARE @DJ sysname = N'ASRS_DMS_Replenishment_Scheduler_' + DB_NAME(), @HJ sysname = N'ASRS_HA_Replenishment_Sweep_' + DB_NAME();
DECLARE @R TABLE (Step VARCHAR(5), Expect VARCHAR(60), DMSRows INT, HARows INT);
DECLARE @d0 INT, @h0 INT;
-- suite 14-12-2026: the jobs file is not deployed on the test DBs -> the test makes both jobs for DB_NAME() (disabled, no schedule,
-- same step as SQL\V3\M05-F07_M06-F05_Replenishment_Jobs.sql) and deletes the ones it made at the end. DMS row inactive on V3
-- since 14-Dec -> active for the test; DMS time window set around now (was: test relied on running between 13:00 and 21:00).
DECLARE @Made TABLE (Name sysname);
DECLARE @Db sysname = DB_NAME(), @JobId UNIQUEIDENTIFIER;
IF NOT EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = @DJ)
BEGIN
    EXEC msdb.dbo.sp_add_job @job_name = @DJ, @enabled = 0, @description = N'Test suite (jobs_alerts\replenishment_jobs.sql) - deleted by the test', @job_id = @JobId OUTPUT;
    EXEC msdb.dbo.sp_add_jobstep @job_id = @JobId, @step_name = N'Run ASRS_Replenishment_Scheduler_DMS', @subsystem = N'TSQL', @database_name = @Db,
         @command = N'EXEC dbo.ASRS_Replenishment_Scheduler_DMS @IsManualRun = 0;', @on_success_action = 1, @on_fail_action = 2;
    EXEC msdb.dbo.sp_add_jobserver @job_id = @JobId, @server_name = N'(local)';
    INSERT @Made VALUES (@DJ);
END
IF NOT EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = @HJ)
BEGIN
    SET @JobId = NULL;
    EXEC msdb.dbo.sp_add_job @job_name = @HJ, @enabled = 0, @description = N'Test suite (jobs_alerts\replenishment_jobs.sql) - deleted by the test', @job_id = @JobId OUTPUT;
    EXEC msdb.dbo.sp_add_jobstep @job_id = @JobId, @step_name = N'Run ASRS_HA_Sweep', @subsystem = N'TSQL', @database_name = @Db,
         @command = N'EXEC dbo.ASRS_HA_Sweep @IsManualRun = 0;', @on_success_action = 1, @on_fail_action = 2;
    EXEC msdb.dbo.sp_add_jobserver @job_id = @JobId, @server_name = N'(local)';
    INSERT @Made VALUES (@HJ);
END
UPDATE dbo.ASRS_Master_Replenishment SET IsActive = 1, TimeSlotFrom = '00:00:00', TimeSlotTo = '23:59:59' WHERE ReplenishmentType = 'DMS';
-- J1
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 0 WHERE ReplenishmentType IN ('DMS', 'HA');
SELECT @d0 = COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS'; SELECT @h0 = COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA';
EXEC msdb.dbo.sp_start_job @job_name = @DJ; EXEC msdb.dbo.sp_start_job @job_name = @HJ; WAITFOR DELAY '00:00:20';
INSERT INTO @R SELECT 'J1', 'DMS 0, HA 0 (auto off)', (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS') - @d0, (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA') - @h0;
-- J2
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 1 WHERE ReplenishmentType IN ('DMS', 'HA');
UPDATE dbo.ASRS_Master_Replenishment SET LastRunOn = NULL WHERE ReplenishmentType = 'DMS';
SELECT @d0 = COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS'; SELECT @h0 = COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA';
EXEC msdb.dbo.sp_start_job @job_name = @DJ; EXEC msdb.dbo.sp_start_job @job_name = @HJ; WAITFOR DELAY '00:00:25';
INSERT INTO @R SELECT 'J2', 'DMS 1, HA 1 (now inside 13-21)', (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS') - @d0, (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA') - @h0;
-- J3
SELECT @d0 = COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS';
EXEC msdb.dbo.sp_start_job @job_name = @DJ; WAITFOR DELAY '00:00:15';
INSERT INTO @R SELECT 'J3', 'DMS 0 (30 min not elapsed)', (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS') - @d0, NULL;
-- J4
DECLARE @f time(0), @t time(0); SELECT @f = TimeSlotFrom, @t = TimeSlotTo FROM dbo.ASRS_Master_Replenishment WHERE ReplenishmentType = 'DMS';
UPDATE dbo.ASRS_Master_Replenishment SET LastRunOn = NULL, TimeSlotFrom = DATEADD(HOUR, 2, CAST(GETDATE() AS time(0))), TimeSlotTo = DATEADD(HOUR, 3, CAST(GETDATE() AS time(0))) WHERE ReplenishmentType = 'DMS';
SELECT @d0 = COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS';
EXEC msdb.dbo.sp_start_job @job_name = @DJ; WAITFOR DELAY '00:00:15';
INSERT INTO @R SELECT 'J4', 'DMS 0 (outside window)', (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS') - @d0, NULL;
UPDATE dbo.ASRS_Master_Replenishment SET TimeSlotFrom = @f, TimeSlotTo = @t WHERE ReplenishmentType = 'DMS';
-- J5
EXEC msdb.dbo.sp_update_job @job_name = @HJ, @enabled = 1;
WAITFOR DELAY '00:00:05';
SELECT @h0 = COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA';
DECLARE @w NVARCHAR(MAX) = N'{"HostWaveId":"ZZJOB-W1","WaveSequence":1,"Priority":"High","Orders":[{"HostOrderId":"ZZJOB-O1","Customer":"T","OrderSequence":1,"LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":10}]}]}';
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = @w, @UserId = 1;
WAITFOR DELAY '00:00:20';
INSERT INTO @R SELECT 'J5', 'HA >= 1 (started by P1 trigger)', NULL, (SELECT COUNT(*) FROM dbo.ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA') - @h0;
EXEC msdb.dbo.sp_update_job @job_name = @HJ, @enabled = 0;
UPDATE dbo.ASRS_Master_Replenishment SET IsAutoExec = 0 WHERE ReplenishmentType IN ('DMS', 'HA');
SELECT * FROM @R;
SELECT TOP 4 ReplenishmentType, IsManualRun, RunStatus, LEFT([Message], 120) Msg FROM dbo.ASRS_Replenishment_RunLog ORDER BY 1 DESC;
SELECT TOP 6 j.name, h.run_status, LEFT(h.message, 150) msg FROM msdb.dbo.sysjobhistory h JOIN msdb.dbo.sysjobs j ON j.job_id = h.job_id
WHERE j.name IN (@DJ, @HJ) AND h.step_id = 1 ORDER BY h.instance_id DESC;
DECLARE @V NVARCHAR(100);
SET @V = (SELECT CONCAT(DMSRows, '/', HARows) FROM @R WHERE Step = 'J1');  EXEC #TS_Check 'J1 IsAutoExec 0: no DMS / HA RunLog row', '0/0', @V;
SET @V = (SELECT CONCAT(DMSRows, '/', HARows) FROM @R WHERE Step = 'J2');  EXEC #TS_Check 'J2 IsAutoExec 1: one DMS + one HA RunLog row', '1/1', @V;
SET @V = (SELECT DMSRows FROM @R WHERE Step = 'J3');                         EXEC #TS_Check 'J3 DMS again within RunIntervalMin: no row', '0', @V;
SET @V = (SELECT DMSRows FROM @R WHERE Step = 'J4');                         EXEC #TS_Check 'J4 DMS outside the time window: no row', '0', @V;
SET @V = (SELECT CASE WHEN HARows >= 1 THEN 'yes' ELSE CONCAT('no (', HARows, ')') END FROM @R WHERE Step = 'J5');
EXEC #TS_Check 'J5 wave received -> trigger starts the HA job -> HA RunLog row', 'yes', @V;
-- suite: remove the jobs this test made
WAITFOR DELAY '00:00:05';
DECLARE @Del sysname;
WHILE EXISTS (SELECT 1 FROM @Made)
BEGIN
    SELECT TOP 1 @Del = Name FROM @Made;
    BEGIN TRY EXEC msdb.dbo.sp_delete_job @job_name = @Del; END TRY BEGIN CATCH PRINT CONCAT('##WARN|job ', @Del, ' not deleted: ', ERROR_MESSAGE()); END CATCH
    DELETE @Made WHERE Name = @Del;
END
GO
:r _common\_end.sql
