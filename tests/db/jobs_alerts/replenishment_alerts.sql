-- Test    : Replenishment alerts in ASRS_Notification_Outbox: HA wave short (raise / dedupe / close), HA task failed, sweep step error, DMS run failed
-- Area    : jobs_alerts
-- Type    : REAL
-- Ref     : FSD-5.4 (SQL\V3\FSD-5.4_Replenishment_Alerts.sql)
-- Owner   : Abhijeet            Created: 02-12-2026
-- Was     : tests\v3\test_v3_fsd54_alerts.sql   (see _common\rename_map.txt)
/* =====================================================================================
   Test FSD-5.4 (02-12-2026) - replenishment alerts (SQL\V3\FSD-5.4_Replenishment_Alerts.sql)
   V3 test copy only. Alerts are rows in ASRS_Notification_Outbox (KeyName, TriggerId, Action).
   PART 1 (rolled back):
     A1 HA wave SHORT                      -> RAISE HA_Wave_Short, case = HostWaveId        (old: no row)
     A2 P9 again, still SHORT              -> no new row (ASRS_Notify dedupe)
     A3 wave covered -> FULL               -> CLOSE HA_Wave_Short                            (old: no row)
     T1 HA task COMMANDED, command gone    -> task FAILED + RAISE HA_Task_Failed REPLEN-<id> (old: no row)
   PART 2 (REAL runs, restore V3_Tests afterwards):
     S1 HA sweep with a failing step (P8, command archive renamed) -> RAISE HA_Sweep_StepError 'HA'
     S2 next clean sweep                                           -> CLOSE HA_Sweep_StepError
     D1 DMS scheduler run fails (test trigger on RunLogDetail)     -> RunLog Failed + RAISE DMS_Repl_RunFailed 'DMS'
     D2 next run without the trigger                               -> CLOSE DMS_Repl_RunFailed
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
/* ================================================================== PART 1 (rolled back) */
BEGIN TRANSACTION;
DECLARE @Ob0 BIGINT = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);
DECLARE @R TABLE (T VARCHAR(5), Info VARCHAR(200));
CREATE TABLE #sinkW (Msg NVARCHAR(4000), [Status] INT, WavesUpdated INT, NewShortWaves INT, NewShortWaveIds VARCHAR(1000));
CREATE TABLE #sinkT (Msg NVARCHAR(4000), [Status] INT, Commanded INT, Completed INT, Failed INT);

UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE PlanStatus NOT IN ('CLOSED', 'CANCELLED');
UPDATE ASRS_HA_Task SET TaskStatus = 'COMPLETED' WHERE TaskStatus IN ('ORDERED', 'COMMANDED');

INSERT INTO ASRS_HA_Wave (HostWaveId, WaveSequence, [Priority], PlanStatus, ClassSnapshotOn) VALUES ('TST-A5-W1', 1, 1, 'IN_REPLEN', GETUTCDATE());
DECLARE @W BIGINT = SCOPE_IDENTITY();
INSERT INTO ASRS_HA_WaveSKUPlan (Ref_HAWaveId, Ref_SKUId, DemandEaches, PlanStatus, SkipReason) VALUES (@W, 33, 300, 'SHORT', 'NO_STOCK');

INSERT INTO #sinkW EXEC ASRS_HA_Wave_Status;
INSERT INTO @R SELECT 'A1', CONCAT((SELECT PlanStatus FROM ASRS_HA_Wave WHERE HAWaveId = @W), ' | outbox: ',
       (SELECT STRING_AGG(CONCAT([Action], ' ', KeyName, ' ', TriggerId, ' ', ParamsJson), ' / ') FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob0));
DECLARE @Ob1 BIGINT = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);

INSERT INTO #sinkW EXEC ASRS_HA_Wave_Status;
INSERT INTO @R SELECT 'A2', CONCAT('new outbox rows: ', (SELECT COUNT(*) FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob1));

UPDATE ASRS_HA_WaveSKUPlan SET PlanStatus = 'COVERED', SkipReason = NULL WHERE Ref_HAWaveId = @W;
INSERT INTO #sinkW EXEC ASRS_HA_Wave_Status;
INSERT INTO @R SELECT 'A3', CONCAT((SELECT PlanStatus FROM ASRS_HA_Wave WHERE HAWaveId = @W), ' | outbox: ',
       (SELECT STRING_AGG(CONCAT([Action], ' ', KeyName, ' ', TriggerId), ' / ') FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob1));
DECLARE @Ob2 BIGINT = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);

INSERT INTO ASRS_HA_Task (TaskType, Ref_SKUId, Ref_HUEntryId, PalletEaches, TaskStatus, Ref_HAWaveId) VALUES ('REPLEN', 33, 1, 384, 'COMMANDED', @W);
DECLARE @Tk BIGINT = SCOPE_IDENTITY();
INSERT INTO #sinkT EXEC ASRS_HA_Task_Sync;
INSERT INTO @R SELECT 'T1', CONCAT('task ', @Tk, ' ', (SELECT TaskStatus FROM ASRS_HA_Task WHERE HATaskId = @Tk), ' | outbox: ',
       (SELECT STRING_AGG(CONCAT([Action], ' ', KeyName, ' ', TriggerId, ' ', ParamsJson), ' / ') FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob2));

ROLLBACK TRANSACTION;
PRINT '=== Expect: A1 SHORT + RAISE HA_Wave_Short TST-A5-W1 | A2 0 | A3 FULL + CLOSE HA_Wave_Short TST-A5-W1 | T1 FAILED + RAISE HA_Task_Failed REPLEN-<id>';
SELECT * FROM @R;
SELECT CASE WHEN EXISTS (SELECT 1 FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-A5-W1') THEN 'NOT CLEAN' ELSE 'clean: rolled back' END AS AfterRollback;
DECLARE @V NVARCHAR(1000), @E NVARCHAR(200);
SET @V = (SELECT LEFT(Info, 46) FROM @R WHERE T = 'A1');
EXEC #TS_Check 'A1 HA wave SHORT -> RAISE HA_Wave_Short, case = HostWaveId', 'SHORT | outbox: RAISE HA_Wave_Short TST-A5-W1', @V;
SET @V = (SELECT Info FROM @R WHERE T = 'A2');
EXEC #TS_Check 'A2 still SHORT -> no new row (dedupe)', 'new outbox rows: 0', @V;
SET @V = (SELECT Info FROM @R WHERE T = 'A3');
EXEC #TS_Check 'A3 wave covered -> FULL + CLOSE HA_Wave_Short', 'FULL | outbox: CLOSE HA_Wave_Short TST-A5-W1', @V;
SET @V = (SELECT SUBSTRING(Info, CHARINDEX(' ', Info, 6) + 1, CHARINDEX(' {', Info + ' {') - CHARINDEX(' ', Info, 6) - 1) FROM @R WHERE T = 'T1');
SET @E = CONCAT('FAILED | outbox: RAISE HA_Task_Failed REPLEN-', @Tk);
EXEC #TS_Check 'T1 COMMANDED task, command gone -> FAILED + RAISE HA_Task_Failed REPLEN-<id>', @E, @V;
SET @V = CASE WHEN EXISTS (SELECT 1 FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-A5-W1') THEN 'NOT CLEAN' ELSE 'clean' END;
EXEC #TS_Check 'part 1 rolled back', 'clean', @V;
GO
/* ================================================================== PART 2 (REAL runs) */
DECLARE @Ob BIGINT = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);
CREATE TABLE #S (Msg NVARCHAR(4000), [Status] INT, RunId BIGINT);
UPDATE ASRS_Master_Replenishment SET IsActive = 1 WHERE ReplenishmentType = 'HA';

EXEC sp_rename 'dbo.ASRS_HU_Commands_Archive', 'ASRS_HU_Commands_Archive_A5';
BEGIN TRY EXEC ASRS_HA_Sweep @IsManualRun = 1; END TRY BEGIN CATCH PRINT CONCAT('S1 sweep raised: ', ERROR_MESSAGE()); END CATCH
EXEC sp_rename 'dbo.ASRS_HU_Commands_Archive_A5', 'ASRS_HU_Commands_Archive';
SELECT TOP 1 'S1' T, RunStatus, LEFT(Message, 150) Message FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA' ORDER BY RunId DESC;
SELECT 'S1' T, [Action], KeyName, TriggerId, ParamsJson FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob AND KeyName = 'HA_Sweep_StepError';
DECLARE @V NVARCHAR(1000);
SET @V = (SELECT TOP 1 RunStatus FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA' ORDER BY RunId DESC);
EXEC #TS_Check 'S1 sweep with a failing step -> CompletedWithErrors', 'CompletedWithErrors', @V;
SET @V = (SELECT STRING_AGG(CONCAT([Action], ' ', TriggerId), ',') FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob AND KeyName = 'HA_Sweep_StepError');
EXEC #TS_Check 'S1 RAISE HA_Sweep_StepError HA', 'RAISE HA', @V;
SET @Ob = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);

BEGIN TRY EXEC ASRS_HA_Sweep @IsManualRun = 1; END TRY BEGIN CATCH PRINT CONCAT('S2 sweep raised: ', ERROR_MESSAGE()); END CATCH
SELECT TOP 1 'S2' T, RunStatus, LEFT(Message, 150) Message FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA' ORDER BY RunId DESC;
SELECT 'S2' T, [Action], KeyName, TriggerId FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob AND KeyName = 'HA_Sweep_StepError';
SET @V = (SELECT TOP 1 RunStatus FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'HA' ORDER BY RunId DESC);
EXEC #TS_Check 'S2 next clean sweep -> Completed', 'Completed', @V;
SET @V = (SELECT STRING_AGG(CONCAT([Action], ' ', TriggerId), ',') FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob AND KeyName = 'HA_Sweep_StepError');
EXEC #TS_Check 'S2 CLOSE HA_Sweep_StepError', 'CLOSE HA', @V;
SET @Ob = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);
GO
CREATE OR ALTER TRIGGER dbo.TR_Test_A5_FailDetail ON dbo.ASRS_Replenishment_RunLogDetail AFTER INSERT AS
BEGIN RAISERROR('A5 test: forced failure in RunLogDetail', 16, 1); END
GO
DECLARE @Ob BIGINT = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);
UPDATE ASRS_Master_Replenishment SET IsActive = 1 WHERE ReplenishmentType = 'DMS';
BEGIN TRY EXEC ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1; END TRY BEGIN CATCH PRINT CONCAT('D1 scheduler raised (expected): ', ERROR_MESSAGE()); END CATCH
SELECT TOP 1 'D1' T, RunStatus, LEFT(Message, 150) Message FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS' ORDER BY RunId DESC;
SELECT 'D1' T, [Action], KeyName, TriggerId, ParamsJson FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob AND KeyName = 'DMS_Repl_RunFailed';
DECLARE @V NVARCHAR(1000);
SET @V = (SELECT TOP 1 RunStatus FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS' ORDER BY RunId DESC);
EXEC #TS_Check 'D1 DMS run fails -> RunLog Failed', 'Failed', @V;
SET @V = (SELECT STRING_AGG(CONCAT([Action], ' ', TriggerId), ',') FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob AND KeyName = 'DMS_Repl_RunFailed');
EXEC #TS_Check 'D1 RAISE DMS_Repl_RunFailed DMS', 'RAISE DMS', @V;
DROP TRIGGER dbo.TR_Test_A5_FailDetail;
SET @Ob = ISNULL((SELECT MAX(OutboxId) FROM ASRS_Notification_Outbox), 0);
BEGIN TRY EXEC ASRS_Replenishment_Scheduler_DMS @IsManualRun = 1; END TRY BEGIN CATCH PRINT CONCAT('D2 scheduler raised: ', ERROR_MESSAGE()); END CATCH
SELECT TOP 1 'D2' T, RunStatus, LEFT(Message, 150) Message FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS' ORDER BY RunId DESC;
SELECT 'D2' T, [Action], KeyName, TriggerId FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob AND KeyName = 'DMS_Repl_RunFailed';
SET @V = (SELECT TOP 1 RunStatus FROM ASRS_Replenishment_RunLog WHERE ReplenishmentType = 'DMS' ORDER BY RunId DESC);
EXEC #TS_Check 'D2 next run without the trigger -> Completed', 'Completed', @V;
SET @V = (SELECT STRING_AGG(CONCAT([Action], ' ', TriggerId), ',') FROM ASRS_Notification_Outbox WHERE OutboxId > @Ob AND KeyName = 'DMS_Repl_RunFailed');
EXEC #TS_Check 'D2 CLOSE DMS_Repl_RunFailed', 'CLOSE DMS', @V;
PRINT '=== Expect: S1 CompletedWithErrors + RAISE HA_Sweep_StepError HA | S2 Completed + CLOSE | D1 Failed + RAISE DMS_Repl_RunFailed DMS | D2 Completed + CLOSE';
GO
:r _common\_end.sql
