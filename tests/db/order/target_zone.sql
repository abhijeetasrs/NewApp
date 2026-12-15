-- Test    : Order_Add optional order field TargetLogicalZoneId: stored for a zone-transfer order type, ignored for DEF, unknown zone rejected
-- Area    : order
-- Type    : ROLLBACK
-- Ref     : audit fix F1 of 03-11-2026 (Order_Add HA-04, pack D2 / guide S1)
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\test_audit_fixes.sql (F1a-F1c; V2-era test rewritten for V3)
/* Cases (expected result):
     T1 HAT order (zone-transfer type, IsLogicalZoneReshuffle 1) with "TargetLogicalZoneId":4 -> order created, TargetLogicalZoneId 4
     T2 DEF order with "TargetLogicalZoneId":4                                              -> order created, TargetLogicalZoneId NULL
     T3 HAT order with an unknown zone 999 -> rejected "TargetLogicalZoneId is not an active logical zone", no order row
   Test data: SKU 605 (000420360, fixture), host orders TST-AD-TZ-*. Everything rolled back. */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE #TZ_Add @Host VARCHAR(40), @Type VARCHAR(10), @Zone INT, @Msg NVARCHAR(400) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @j NVARCHAR(MAX) = CONCAT('[{"HostOrderId":"', @Host, '","Customer":"Internal","Priority":"Low","StoreOutRequestType":"', @Type,
        '","TargetLogicalZoneId":', @Zone, ',"StoreCode":"ST01","StoreDesc":"Store 1","Route":"R1","DispatchSlot":"2026-12-14 21:00:00",',
        '"LineItems":[{"SKU":"000420360","OrderQty":1,"Batch":"","IsHUQty":0,"LineItemSequence":1}]}]');
    CREATE TABLE #TZ_Out (Msg NVARCHAR(4000), [Status] INT);
    BEGIN TRY INSERT INTO #TZ_Out EXEC dbo.ASRS_StoreOUT_Order_Add @j, 0, '2', 0, 1, 0; END TRY
    BEGIN CATCH INSERT INTO #TZ_Out VALUES (CONCAT('CALL ERROR ', ERROR_MESSAGE()), 0); END CATCH
    SELECT TOP 1 @Msg = CONCAT([Status], ' ', Msg) FROM #TZ_Out;
END
GO
DECLARE @M1 NVARCHAR(400), @M2 NVARCHAR(400), @M3 NVARCHAR(400), @T1 VARCHAR(30), @T2 VARCHAR(30), @T3 VARCHAR(100), @Left INT,
        @HATZoneType INT = (SELECT CAST(ISNULL(IsLogicalZoneReshuffle, 0) AS INT) FROM ASRS_Master_StoreOutRequestType WHERE StoreOutRequestType = 'HAT');
BEGIN TRAN;
UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
EXEC #TZ_Add 'TST-AD-TZ-HAT', 'HAT', 4, @M1 OUTPUT;
EXEC #TZ_Add 'TST-AD-TZ-DEF', 'DEF', 4, @M2 OUTPUT;
SELECT @T1 = CONCAT('created, zone ', ISNULL(CAST(TargetLogicalZoneId AS VARCHAR(10)), 'NULL')) FROM ASRS_StoreOut_Order WHERE HostOrderId = 'TST-AD-TZ-HAT';
SELECT @T2 = CONCAT('created, zone ', ISNULL(CAST(TargetLogicalZoneId AS VARCHAR(10)), 'NULL')) FROM ASRS_StoreOut_Order WHERE HostOrderId = 'TST-AD-TZ-DEF';
SELECT 'T1/T2' T, HostOrderId, Ref_StoreOutRequestType, TargetLogicalZoneId FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'TST-AD-TZ-%';
IF @@TRANCOUNT > 0 ROLLBACK;

BEGIN TRAN;
EXEC #TZ_Add 'TST-AD-TZ-BAD', 'HAT', 999, @M3 OUTPUT;
SET @T3 = CONCAT((SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId = 'TST-AD-TZ-BAD'), ' order(s)',
                 CASE WHEN @M3 LIKE '%TargetLogicalZoneId is not an active logical zone%' THEN ', not an active logical zone' ELSE CONCAT(', ', @M3) END);
IF @@TRANCOUNT > 0 ROLLBACK;
SET @Left = (SELECT COUNT(*) FROM ASRS_StoreOut_Order WHERE HostOrderId LIKE 'TST-AD-TZ-%');

EXEC #TS_Check 'setup: HAT is a zone-transfer order type (IsLogicalZoneReshuffle)', 1, @HATZoneType;
EXEC #TS_Check 'T1 HAT with target zone 4 -> stored', 'created, zone 4', @T1, @M1;
EXEC #TS_Check 'T2 DEF with target zone 4 -> ignored (NULL)', 'created, zone NULL', @T2, @M2;
EXEC #TS_Check 'T3 HAT with unknown zone 999 -> rejected, no order', '0 order(s), not an active logical zone', @T3;
EXEC #TS_Check 'no test orders left after rollback', 0, @Left;
GO
:r _common\_end.sql
