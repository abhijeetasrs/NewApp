-- Test    : P1 ASRS_HA_Wave_Receive (new wave, resend, partial reject, refusals), P2 ASRS_HA_Wave_SetPriority, P3 ASRS_HA_Wave_Cancel
-- Area    : ha_repl
-- Type    : ROLLBACK
-- Ref     : 07_HA_Replenishment.sql section A/B (P1-P3); design guide sec 8 tests T1, T2, T3, T6, T7, T17
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\test_12_wave.sql (V2-era, BlinkIt_Asrs data) - ported to V3 / fixture data
/* Everything in ONE transaction, rolled back. P1-P3 use a savepoint inside a caller transaction (no sweep start).
   SKUs: fixture SKUs 33 (000200040) and 605 (000420360); fixture pallets P0100001 / P0100002 (SKU 33) for the task / mark rows.
   P1 returns two result sets (summary + rejected lines), so its outcome is read from the tables; P2 / P3 Status from their result row.
     G1  new wave, 2 orders, no priority / order sequence -> RECEIVED, priority 3, order sequence 1, 3 lines
     G2  resend the same wave -> no duplicates (2 orders, 3 lines, 900 eaches)
     G2b resend with changes (ORD-1 500 -> 600, ORD-2 only SKU 33, new ORD-3) -> 3 orders, 3 lines
     G2c resend after a pick (ORD-1 picked 192) -> ORD-1 not updated (600), ORD-2 updated to 350
     G3  bad lines rejected one by one, good lines kept -> TST-W2: ORD-4 1 line (200), ORD-5 50; ORD-1 (open in TST-W1) rejected
     G3b same SKU twice in one order -> one line of 120
     G4  wave-level refusals (unknown SKU only, no orders, priority 7, no WaveSequence, order twice, not JSON) -> nothing stored
     G6  rank: TST-W3 (High) before TST-W2 (Medium) before TST-W1 (Normal)
     G7  P2 TST-W1 -> priority 1: ranks W1, W3, W2; ORDERED task -> priority 1, COMMANDED task keeps 3; invalid priority / unknown wave -> Status 0
     G17 P3 cancel TST-W2 (PLANNED + RELEASED mark) -> CANCELLED, orders cancelled, PLANNED -> CANCELLED, RELEASED unchanged, out of the rank view;
         its order can be received in a new wave
     G18 cancelled / closed wave: priority change, cancel, resend refused (Status 0 / not stored)
     G19 refused P1 call inside a caller transaction keeps the caller transaction (@@TRANCOUNT 1) */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
DECLARE @Before INT = (SELECT COUNT(*) FROM ASRS_HA_Wave) + (SELECT COUNT(*) FROM ASRS_HA_WaveOrder) + (SELECT COUNT(*) FROM ASRS_HA_WaveOrderItem)
                    + (SELECT COUNT(*) FROM ASRS_HA_PalletMark) + (SELECT COUNT(*) FROM ASRS_HA_Task);
DECLARE @S NVARCHAR(1000), @N INT;
DECLARE @R TABLE (Msg NVARCHAR(1000), [Status] INT);
DECLARE @HU1 BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'P0100001'),
        @HU4 BIGINT = (SELECT HUEntryId FROM HU_Entry WHERE HUBarcode = 'P0100002');
BEGIN TRANSACTION;

PRINT '=== G1 wave with two orders, no priority / order sequence -> RECEIVED, priority 3, order sequence 1';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[
     {"HostOrderId":"TST-ORD-1","Customer":"C1","LineItems":[{"SKU":"000200040","OrderEaches":500}]},
     {"HostOrderId":"TST-ORD-2","Customer":"C2","LineItems":[{"SKU":"000200040","OrderEaches":300},{"SKU":"000420360","OrderEaches":100}]}]}';
SELECT @S = CONCAT(MAX(W.PlanStatus), ' prio ', MAX(W.Priority), ' seq ', MAX(O.OrderSequence), ' orders ', COUNT(DISTINCT O.HAWaveOrderId), ' lines ', COUNT(*))
FROM ASRS_HA_Wave W JOIN ASRS_HA_WaveOrder O ON O.Ref_HAWaveId = W.HAWaveId JOIN ASRS_HA_WaveOrderItem I ON I.Ref_HAWaveOrderId = O.HAWaveOrderId
WHERE W.HostWaveId = 'TST-W1';
EXEC #TS_Check 'G1 new wave -> RECEIVED, priority 3, order sequence 1, 2 orders, 3 lines', 'RECEIVED prio 3 seq 1 orders 2 lines 3', @S;

PRINT '=== G2 resend the same wave -> no duplicates, quantities unchanged';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[
     {"HostOrderId":"TST-ORD-1","Customer":"C1","LineItems":[{"SKU":"000200040","OrderEaches":500}]},
     {"HostOrderId":"TST-ORD-2","Customer":"C2","LineItems":[{"SKU":"000200040","OrderEaches":300},{"SKU":"000420360","OrderEaches":100}]}]}';
SELECT @S = CONCAT('orders ', COUNT(DISTINCT O.HAWaveOrderId), ' lines ', COUNT(*), ' eaches ', SUM(I.OrderEaches))
FROM ASRS_HA_Wave W JOIN ASRS_HA_WaveOrder O ON O.Ref_HAWaveId = W.HAWaveId JOIN ASRS_HA_WaveOrderItem I ON I.Ref_HAWaveOrderId = O.HAWaveOrderId
WHERE W.HostWaveId = 'TST-W1';
EXEC #TS_Check 'G2 resend same content -> no duplicates', 'orders 2 lines 3 eaches 900', @S;

PRINT '=== G2b resend with changes: ORD-1 500 -> 600, ORD-2 only SKU 000200040, new ORD-3 -> 3 orders, 3 lines';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[
     {"HostOrderId":"TST-ORD-1","Customer":"C1","LineItems":[{"SKU":"000200040","OrderEaches":600}]},
     {"HostOrderId":"TST-ORD-2","Customer":"C2","LineItems":[{"SKU":"000200040","OrderEaches":300}]},
     {"HostOrderId":"TST-ORD-3","LineItems":[{"SKU":"000420360","OrderEaches":40}]}]}';
SELECT @S = STRING_AGG(CONCAT(O.HostOrderId, ' ', I.SKU, ' ', I.OrderEaches), ', ') WITHIN GROUP (ORDER BY O.HostOrderId, I.SKU)
FROM ASRS_HA_Wave W JOIN ASRS_HA_WaveOrder O ON O.Ref_HAWaveId = W.HAWaveId JOIN ASRS_HA_WaveOrderItem I ON I.Ref_HAWaveOrderId = O.HAWaveOrderId
WHERE W.HostWaveId = 'TST-W1';
EXEC #TS_Check 'G2b resend with changes -> lines replaced, new order added',
     'TST-ORD-1 000200040 600, TST-ORD-2 000200040 300, TST-ORD-3 000420360 40', @S;

PRINT '=== G2c resend after a pick: ORD-1 picked 192 -> ORD-1 rejected "already picked", ORD-2 updated to 350';
UPDATE I SET PickedEaches = 192 FROM ASRS_HA_WaveOrderItem I JOIN ASRS_HA_WaveOrder O ON O.HAWaveOrderId = I.Ref_HAWaveOrderId WHERE O.HostOrderId = 'TST-ORD-1';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W1","WaveSequence":10,"Orders":[
     {"HostOrderId":"TST-ORD-1","Customer":"C1","LineItems":[{"SKU":"000200040","OrderEaches":900}]},
     {"HostOrderId":"TST-ORD-2","Customer":"C2","LineItems":[{"SKU":"000200040","OrderEaches":350}]}]}';
SELECT @S = STRING_AGG(CONCAT(O.HostOrderId, ' ', I.OrderEaches, '/', I.PickedEaches), ', ') WITHIN GROUP (ORDER BY O.HostOrderId)
FROM ASRS_HA_WaveOrder O JOIN ASRS_HA_WaveOrderItem I ON I.Ref_HAWaveOrderId = O.HAWaveOrderId WHERE O.HostOrderId IN ('TST-ORD-1', 'TST-ORD-2');
EXEC #TS_Check 'G2c picked order not updated, other order updated (ordered/picked)', 'TST-ORD-1 600/192, TST-ORD-2 350/0', @S;

PRINT '=== G3 bad lines rejected one by one; good lines stored';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W2","WaveSequence":11,"Priority":"Medium","Orders":[
     {"HostOrderId":"TST-ORD-4","LineItems":[{"SKU":"000200040","OrderEaches":200},{"SKU":"NO-SUCH-SKU","OrderEaches":5},{"SKU":"000420360","OrderEaches":0}]},
     {"HostOrderId":"TST-ORD-5","LineItems":[{"SKU":"000420360","OrderEaches":50}]},
     {"HostOrderId":"TST-ORD-1","LineItems":[{"SKU":"000200040","OrderEaches":10}]}]}';
SELECT @S = CONCAT(MAX(W.Priority), ': ', STRING_AGG(CONCAT(O.HostOrderId, ' ', I.SKU, ' ', I.OrderEaches), ', ') WITHIN GROUP (ORDER BY O.HostOrderId, I.SKU))
FROM ASRS_HA_Wave W JOIN ASRS_HA_WaveOrder O ON O.Ref_HAWaveId = W.HAWaveId JOIN ASRS_HA_WaveOrderItem I ON I.Ref_HAWaveOrderId = O.HAWaveOrderId
WHERE W.HostWaveId = 'TST-W2';
EXEC #TS_Check 'G3 TST-W2 (Medium = 2): 2 good lines kept, 2 bad lines + ORD-1 (open in TST-W1) rejected',
     '2: TST-ORD-4 000200040 200, TST-ORD-5 000420360 50', @S;

PRINT '=== G3b same SKU twice in one order -> one line of 120';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W3","WaveSequence":12,"Priority":"High","Orders":[{"HostOrderId":"TST-ORD-6","LineItems":[{"SKU":"000200040","OrderEaches":100},{"SKU":"000200040","OrderEaches":20}]}]}';
SELECT @S = STRING_AGG(CONCAT(I.SKU, ' ', I.OrderEaches), ', ') FROM ASRS_HA_WaveOrderItem I JOIN ASRS_HA_WaveOrder O ON O.HAWaveOrderId = I.Ref_HAWaveOrderId WHERE O.HostOrderId = 'TST-ORD-6';
EXEC #TS_Check 'G3b same SKU twice -> one line with the total', '000200040 120', @S;

PRINT '=== G4 wave-level refusals -> nothing stored';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-BAD1","WaveSequence":1,"Orders":[{"HostOrderId":"TST-B1","LineItems":[{"SKU":"NO-SUCH-SKU","OrderEaches":5}]}]}';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-BAD2","WaveSequence":1,"Orders":[]}';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-BAD3","WaveSequence":1,"Priority":7,"Orders":[{"HostOrderId":"TST-B3","LineItems":[{"SKU":"000200040","OrderEaches":5}]}]}';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-BAD4","Orders":[{"HostOrderId":"TST-B4","LineItems":[{"SKU":"000200040","OrderEaches":5}]}]}';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-BAD5","WaveSequence":1,"Orders":[{"HostOrderId":"TST-B5","LineItems":[{"SKU":"000200040","OrderEaches":5}]},{"HostOrderId":"TST-B5","LineItems":[{"SKU":"000200040","OrderEaches":5}]}]}';
EXEC ASRS_HA_Wave_Receive N'not json';
SET @N = (SELECT COUNT(*) FROM ASRS_HA_Wave WHERE HostWaveId LIKE 'TST-BAD%');
EXEC #TS_Check 'G4 refused waves (unknown SKU only, no orders, priority 7, no WaveSequence, order twice) -> none stored', 0, @N;
SET @N = @@TRANCOUNT;
EXEC #TS_Check 'G4 refusals keep the caller transaction', 1, @N;

PRINT '=== G6 rank: TST-W3 (prio 1), TST-W2 (prio 2), TST-W1 (prio 3)';
SELECT @S = STRING_AGG(HostWaveId, ',') WITHIN GROUP (ORDER BY WaveRank) FROM ASRS_View_HA_WaveRank WHERE HostWaveId LIKE 'TST-W%';
EXEC #TS_Check 'G6 rank order of the test waves', 'TST-W3,TST-W2,TST-W1', @S;

PRINT '=== G7 P2: TST-W1 -> priority 1 -> ranks W1, W3, W2; ORDERED task -> priority 1, COMMANDED task keeps 3';
INSERT INTO ASRS_HA_Task (TaskType, Ref_HAWaveId, Ref_SKUId, Ref_HUEntryId, PalletEaches, Priority, TaskStatus, CreatedBy)
SELECT 'REPLEN', HAWaveId, 33, @HU1, 384, 3, 'ORDERED', 1   FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-W1' UNION ALL
SELECT 'REPLEN', HAWaveId, 33, @HU4, 384, 3, 'COMMANDED', 1 FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-W1';
DELETE @R; INSERT INTO @R EXEC ASRS_HA_Wave_SetPriority 'TST-W1', 1;
SET @N = (SELECT MAX([Status]) FROM @R);
EXEC #TS_Check 'G7 P2 TST-W1 priority 1 -> Status 1', 1, @N;
SELECT @S = STRING_AGG(HostWaveId, ',') WITHIN GROUP (ORDER BY WaveRank) FROM ASRS_View_HA_WaveRank WHERE HostWaveId LIKE 'TST-W%';
EXEC #TS_Check 'G7 rank after the change', 'TST-W1,TST-W3,TST-W2', @S;
SELECT @S = STRING_AGG(CONCAT(T.TaskStatus, ' ', T.Priority), ', ') WITHIN GROUP (ORDER BY T.TaskStatus DESC)
FROM ASRS_HA_Task T JOIN ASRS_HA_Wave W ON W.HAWaveId = T.Ref_HAWaveId WHERE W.HostWaveId = 'TST-W1';
EXEC #TS_Check 'G7 ORDERED task -> 1, COMMANDED task keeps 3', 'ORDERED 1, COMMANDED 3', @S;
DELETE @R; INSERT INTO @R EXEC ASRS_HA_Wave_SetPriority 'TST-W1', 5;
INSERT INTO @R EXEC ASRS_HA_Wave_SetPriority 'TST-NONE', 1;
SELECT @S = STRING_AGG(CAST([Status] AS VARCHAR(2)), ',') FROM @R;
EXEC #TS_Check 'G7 invalid priority / unknown wave -> Status 0, 0', '0,0', @S;

PRINT '=== G17 P3: cancel TST-W2 with a PLANNED and a RELEASED mark';
INSERT INTO ASRS_HA_PalletMark (Ref_HAWaveId, Ref_SKUId, Ref_HUEntryId, HUBarcode, PalletEaches, MarkStatus)
SELECT HAWaveId, 33, @HU1, 'P0100001', 384, 'PLANNED'  FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-W2' UNION ALL
SELECT HAWaveId, 33, @HU4, 'P0100002', 384, 'RELEASED' FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-W2';
DELETE @R; INSERT INTO @R EXEC ASRS_HA_Wave_Cancel 'TST-W2', 'WMS cancelled wave';
SET @N = (SELECT MAX([Status]) FROM @R);
EXEC #TS_Check 'G17 P3 cancel -> Status 1', 1, @N;
SELECT @S = CONCAT(MAX(W.PlanStatus), ' / ', MAX(W.Remark), ' / ', STRING_AGG(CONCAT(M.HUBarcode, ':', M.MarkStatus), ',') WITHIN GROUP (ORDER BY M.HUBarcode))
FROM ASRS_HA_Wave W JOIN ASRS_HA_PalletMark M ON M.Ref_HAWaveId = W.HAWaveId WHERE W.HostWaveId = 'TST-W2';
EXEC #TS_Check 'G17 wave CANCELLED with reason, PLANNED mark CANCELLED, RELEASED unchanged',
     'CANCELLED / WMS cancelled wave / P0100001:CANCELLED,P0100002:RELEASED', @S;
SELECT @S = CONCAT(COUNT(*), ' orders, ', SUM(CAST(O.IsCancelled AS INT)), ' cancelled') FROM ASRS_HA_WaveOrder O JOIN ASRS_HA_Wave W ON W.HAWaveId = O.Ref_HAWaveId WHERE W.HostWaveId = 'TST-W2';
EXEC #TS_Check 'G17 all orders of the wave cancelled', '2 orders, 2 cancelled', @S;
SET @N = (SELECT COUNT(*) FROM ASRS_View_HA_WaveRank WHERE HostWaveId = 'TST-W2');
EXEC #TS_Check 'G17 cancelled wave not in the rank view', 0, @N;
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W4","WaveSequence":13,"Orders":[{"HostOrderId":"TST-ORD-4","LineItems":[{"SKU":"000200040","OrderEaches":200}]}]}';
SET @N = (SELECT COUNT(*) FROM ASRS_HA_WaveOrder O JOIN ASRS_HA_Wave W ON W.HAWaveId = O.Ref_HAWaveId WHERE W.HostWaveId = 'TST-W4' AND O.HostOrderId = 'TST-ORD-4');
EXEC #TS_Check 'G17 order of a cancelled wave accepted in a new wave', 1, @N;

PRINT '=== G18 cancelled / closed wave: priority change, cancel and resend refused';
DELETE @R;
INSERT INTO @R EXEC ASRS_HA_Wave_SetPriority 'TST-W2', 1;
INSERT INTO @R EXEC ASRS_HA_Wave_Cancel 'TST-W2';
UPDATE ASRS_HA_Wave SET PlanStatus = 'CLOSED' WHERE HostWaveId = 'TST-W3';
INSERT INTO @R EXEC ASRS_HA_Wave_SetPriority 'TST-W3', 2;
INSERT INTO @R EXEC ASRS_HA_Wave_Cancel 'TST-W3';
SELECT @S = STRING_AGG(CAST([Status] AS VARCHAR(2)), ',') FROM @R;
EXEC #TS_Check 'G18 priority / cancel of a cancelled and a closed wave -> Status 0 x4', '0,0,0,0', @S;
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-W2","WaveSequence":11,"Orders":[{"HostOrderId":"TST-ORD-9","LineItems":[{"SKU":"000200040","OrderEaches":1}]}]}';
SET @N = (SELECT COUNT(*) FROM ASRS_HA_WaveOrder WHERE HostOrderId = 'TST-ORD-9');
EXEC #TS_Check 'G18 resend to a cancelled wave refused (order not stored)', 0, @N;
SELECT @S = CONCAT((SELECT Priority FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-W3'), ' ', (SELECT PlanStatus FROM ASRS_HA_Wave WHERE HostWaveId = 'TST-W3'));
EXEC #TS_Check 'G18 closed wave unchanged (priority 1, CLOSED)', '1 CLOSED', @S;

PRINT '=== G19 a refused call inside a caller transaction keeps the caller transaction';
EXEC ASRS_HA_Wave_Receive N'{"HostWaveId":"TST-BAD8","WaveSequence":1,"Orders":[{"HostOrderId":"TST-B8","LineItems":[{"SKU":"NO-SUCH-SKU","OrderEaches":5}]}]}';
SET @N = @@TRANCOUNT;
EXEC #TS_Check 'G19 caller transaction still open after a refused P1', 1, @N;

ROLLBACK TRANSACTION;
DECLARE @After INT = (SELECT COUNT(*) FROM ASRS_HA_Wave) + (SELECT COUNT(*) FROM ASRS_HA_WaveOrder) + (SELECT COUNT(*) FROM ASRS_HA_WaveOrderItem)
                   + (SELECT COUNT(*) FROM ASRS_HA_PalletMark) + (SELECT COUNT(*) FROM ASRS_HA_Task);
SET @N = @After - @Before;
EXEC #TS_Check 'nothing left after rollback (HA wave / order / line / mark / task rows)', 0, @N;
GO
:r _common\_end.sql
