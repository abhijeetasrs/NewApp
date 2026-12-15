-- Test    : P1 ASRS_HA_Wave_Receive stores OrderType, StoreCode, DispatchTime, Batch; rejects bad values; resend updates
-- Area    : ha_repl
-- Type    : ROLLBACK
-- Ref     : M06-F03 step 1 (SQL\V3\M06-F03_HA_Wave_Fields.sql)
-- Owner   : Abhijeet            Created: 24-11-2026
-- Was     : tests\v3\test_v3_m06f03.sql
/* Test M06-F03 step 1 (SQL\V3\M06-F03_HA_Wave_Fields.sql): P1 stores OrderType, StoreCode, DispatchTime, Batch.
   V3 test copy only. Everything in one transaction, ALWAYS rolled back (P1 uses a savepoint inside it, no sweep start).
   F1 old JSON without the new keys -> accepted, new columns NULL
   F2 all keys -> stored (DispatchTime ISO, Batch B1)       F3 DispatchTime with +05:30 -> clock time kept
   F4 DispatchTime 'tomorrow' -> order rejected (listed)    F5 same SKU + same batch twice -> one line, total
   F6 same SKU, different batches -> both lines rejected, other SKU of the order accepted
   F7 resend of F2 with new batch / store / time -> updated F8 OrderType > 20 -> order rejected
   F9 Batch > 50 -> that line rejected */
:r _common\_begin.sql
SET NOCOUNT ON;
BEGIN TRAN;
DECLARE @j NVARCHAR(MAX);
PRINT '--- F1-F6, F8, F9: one wave';
SET @j = N'{"HostWaveId":"ZZF3-W1","WaveSequence":1,"Priority":"High","Orders":[
 {"HostOrderId":"ZZF3-F1","Customer":"C","OrderSequence":1,"LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":10}]},
 {"HostOrderId":"ZZF3-F2","Customer":"C","OrderSequence":2,"OrderType":"NORMAL","StoreCode":"ST-12","DispatchTime":"2026-11-24T22:00:00",
   "LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":20,"Batch":"B1"}]},
 {"HostOrderId":"ZZF3-F3","Customer":"C","OrderSequence":3,"DispatchTime":"2026-11-24T23:30:00+05:30","LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":5}]},
 {"HostOrderId":"ZZF3-F4","Customer":"C","OrderSequence":4,"DispatchTime":"tomorrow","LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":5}]},
 {"HostOrderId":"ZZF3-F5","Customer":"C","OrderSequence":5,"LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":7,"Batch":"B2"},{"SKU":"BLK_SKU_A01","OrderEaches":3,"Batch":"B2"}]},
 {"HostOrderId":"ZZF3-F6","Customer":"C","OrderSequence":6,"LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":4,"Batch":"B1"},{"SKU":"BLK_SKU_A01","OrderEaches":6,"Batch":"B9"},{"SKU":"BLK_SKU_A02","OrderEaches":8}]},
 {"HostOrderId":"ZZF3-F8","Customer":"C","OrderSequence":8,"OrderType":"THIS-ORDER-TYPE-IS-TOO-LONG","LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":5}]},
 {"HostOrderId":"ZZF3-F9","Customer":"C","OrderSequence":9,"LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":5,"Batch":"B123456789012345678901234567890123456789012345678901"},{"SKU":"BLK_SKU_A02","OrderEaches":2}]}
]}';
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = @j, @UserId = 1;
PRINT '--- F7: resend F2 with new batch, store, time';
SET @j = N'{"HostWaveId":"ZZF3-W1","Orders":[{"HostOrderId":"ZZF3-F2","Customer":"C","OrderSequence":2,"OrderType":"NORMAL","StoreCode":"ST-99","DispatchTime":"2026-11-25 01:15",
   "LineItems":[{"SKU":"BLK_SKU_A01","OrderEaches":20,"Batch":"B7"}]}]}';
EXEC dbo.ASRS_HA_Wave_Receive @WaveJSON = @j, @UserId = 1;
PRINT '=== Expect: F1 NULLs | F2 NORMAL / ST-99 / 2026-11-25 01:15 / B7 (after F7) | F3 23:30 | F4, F8 missing | F5 one line 10 B2 | F6 only A02 8 | F9 only A02 2';
SELECT O.HostOrderId, O.OrderType, O.StoreCode, CONVERT(VARCHAR(16), O.DispatchTime, 120) AS DispatchTime, I.SKU, I.OrderEaches, I.BatchId
FROM dbo.ASRS_HA_WaveOrder O INNER JOIN dbo.ASRS_HA_Wave W ON W.HAWaveId = O.Ref_HAWaveId
LEFT JOIN dbo.ASRS_HA_WaveOrderItem I ON I.Ref_HAWaveOrderId = O.HAWaveOrderId
WHERE W.HostWaveId = 'ZZF3-W1' ORDER BY O.HostOrderId, I.SKU;
DECLARE @O TABLE (HostOrderId VARCHAR(50), V NVARCHAR(400));
INSERT INTO @O SELECT O.HostOrderId, CONCAT(ISNULL(O.OrderType, 'NULL'), ' / ', ISNULL(O.StoreCode, 'NULL'), ' / ', ISNULL(CONVERT(VARCHAR(16), O.DispatchTime, 120), 'NULL'), ' / ',
       (SELECT STRING_AGG(CONCAT(I.SKU, ' ', I.OrderEaches, ' ', ISNULL(I.BatchId, '-')), ', ') WITHIN GROUP (ORDER BY I.SKU, I.BatchId)
        FROM dbo.ASRS_HA_WaveOrderItem I WHERE I.Ref_HAWaveOrderId = O.HAWaveOrderId))
FROM dbo.ASRS_HA_WaveOrder O INNER JOIN dbo.ASRS_HA_Wave W ON W.HAWaveId = O.Ref_HAWaveId WHERE W.HostWaveId = 'ZZF3-W1';
ROLLBACK;
DECLARE @V NVARCHAR(400);
SET @V = (SELECT V FROM @O WHERE HostOrderId = 'ZZF3-F1');
EXEC #TS_Check 'F1 old JSON without new keys -> accepted, new columns NULL', 'NULL / NULL / NULL / BLK_SKU_A01 10 -', @V;
SET @V = (SELECT V FROM @O WHERE HostOrderId = 'ZZF3-F2');
EXEC #TS_Check 'F2+F7 all keys stored, resend updated batch / store / time', 'NORMAL / ST-99 / 2026-11-25 01:15 / BLK_SKU_A01 20 B7', @V;
SET @V = (SELECT V FROM @O WHERE HostOrderId = 'ZZF3-F3');
EXEC #TS_Check 'F3 DispatchTime +05:30 -> clock time kept', 'NULL / NULL / 2026-11-24 23:30 / BLK_SKU_A01 5 -', @V;
SET @V = ISNULL((SELECT V FROM @O WHERE HostOrderId = 'ZZF3-F4'), 'missing');
EXEC #TS_Check 'F4 DispatchTime tomorrow -> order rejected', 'missing', @V;
SET @V = (SELECT V FROM @O WHERE HostOrderId = 'ZZF3-F5');
EXEC #TS_Check 'F5 same SKU + batch twice -> one line, total 10', 'NULL / NULL / NULL / BLK_SKU_A01 10 B2', @V;
SET @V = (SELECT V FROM @O WHERE HostOrderId = 'ZZF3-F6');
EXEC #TS_Check 'F6 same SKU 2 batches -> both rejected, A02 kept', 'NULL / NULL / NULL / BLK_SKU_A02 8 -', @V;
SET @V = ISNULL((SELECT V FROM @O WHERE HostOrderId = 'ZZF3-F8'), 'missing');
EXEC #TS_Check 'F8 OrderType > 20 -> order rejected', 'missing', @V;
SET @V = (SELECT V FROM @O WHERE HostOrderId = 'ZZF3-F9');
EXEC #TS_Check 'F9 Batch > 50 -> that line rejected, A02 kept', 'NULL / NULL / NULL / BLK_SKU_A02 2 -', @V;
DECLARE @Left INT = (SELECT COUNT(*) FROM dbo.ASRS_HA_Wave WHERE HostWaveId LIKE 'ZZF3%');
EXEC #TS_Check 'nothing left after rollback', 0, @Left;
SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.ASRS_HA_Wave WHERE HostWaveId LIKE 'ZZF3%') THEN 'LEFTOVER TEST DATA' ELSE 'clean: nothing left' END AS AfterRollback;
GO
:r _common\_end.sql
