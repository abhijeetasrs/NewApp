-- Test    : ASRS_Mark_Suspicious_Location locks the bay and records the caller's @UserId (default 1 when Edge sends only @jsondata)
-- Area    : observer
-- Type    : ROLLBACK
-- Ref     : review M09-F02 UserId part (SQL\V3\M09-F02_ASRS_Mark_Suspicious_Location_UserId.sql)
-- Owner   : Abhijeet            Created: 20-11-2026
-- Was     : tests\v3\test_v3_m09f02_userid.sql
/* =====================================================================================
   Test for review M09-F02, UserId part (SQL\V3\M09-F02_ASRS_Mark_Suspicious_Location_UserId.sql). V3 test copy only, after
   tests\v3\00_V3_TestData.sql. Every case is rolled back. Without the fix file the same script shows the "before" behaviour.
     S1 ASRS_Mark_Suspicious_Location BO, called as Edge calls it today (@jsondata only) -> bay locked, user 1 (as before)
     S2 same with @UserId = 7 -> bay locked by user 7 (before: refused, the procedure had no @UserId)
   ===================================================================================== */
:r _common\_begin.sql
SET NOCOUNT ON;
GO
PRINT '=== S1 Mark_Suspicious_Location BO, @jsondata only -> expect bay locked, TransactionBy 1';
DECLARE @Loc VARCHAR(25) = (SELECT TOP 1 LocationId FROM ASRS_StorageLocation WHERE [Zone] = 1 AND Ref_LogicalZoneId IS NULL AND Ref_HUEntryId IS NULL
                            AND Ref_AisleId = 3 AND [Level] = 1 ORDER BY LocationId);
DECLARE @J VARCHAR(MAX) = CONCAT('[{"HUENTRYID":1,"HUBarcode":"P0100001","EventCode":"BO","FINAL_LOCATION":"', @Loc, '","INITIALLOCATION":"C0016","DESTINATION_LOCATION":"', @Loc, '"}]');
BEGIN TRAN;
EXEC dbo.ASRS_Mark_Suspicious_Location @J;
SELECT 'S1' T, @Loc AS Location, B.IsLocked, B.LockType, B.TransactionBy
FROM ASRS_StorageLocation SL JOIN ASRS_Bay B ON B.Ref_AisleId = SL.Ref_AisleId AND B.Side = SL.Side AND B.Bay = SL.Bay AND B.[Level] = SL.[Level]
WHERE SL.LocationId = @Loc;
DECLARE @S1 VARCHAR(50) = (SELECT TOP 1 CONCAT('locked ', B.IsLocked, ' by ', B.TransactionBy)
    FROM ASRS_StorageLocation SL JOIN ASRS_Bay B ON B.Ref_AisleId = SL.Ref_AisleId AND B.Side = SL.Side AND B.Bay = SL.Bay AND B.[Level] = SL.[Level]
    WHERE SL.LocationId = @Loc), @S2 VARCHAR(300);
ROLLBACK;
EXEC #TS_Check 'S1 @jsondata only -> bay locked, user 1', 'locked 1 by 1', @S1;
PRINT '=== S2 same with @UserId = 7 -> expect TransactionBy 7';
BEGIN TRAN;
BEGIN TRY
    EXEC dbo.ASRS_Mark_Suspicious_Location @jsondata = @J, @UserId = 7;
    SELECT 'S2' T, @Loc AS Location, B.IsLocked, B.LockType, B.TransactionBy
    FROM ASRS_StorageLocation SL JOIN ASRS_Bay B ON B.Ref_AisleId = SL.Ref_AisleId AND B.Side = SL.Side AND B.Bay = SL.Bay AND B.[Level] = SL.[Level]
    WHERE SL.LocationId = @Loc;
    SELECT TOP 1 @S2 = CONCAT('locked ', B.IsLocked, ' by ', B.TransactionBy)
    FROM ASRS_StorageLocation SL JOIN ASRS_Bay B ON B.Ref_AisleId = SL.Ref_AisleId AND B.Side = SL.Side AND B.Bay = SL.Bay AND B.[Level] = SL.[Level]
    WHERE SL.LocationId = @Loc;
END TRY BEGIN CATCH SELECT 'S2' T, CONCAT('ERROR ', ERROR_NUMBER(), ': ', ERROR_MESSAGE()) AS R;
    SET @S2 = CONCAT('ERROR ', ERROR_NUMBER(), ': ', ERROR_MESSAGE()); END CATCH
IF @@TRANCOUNT > 0 ROLLBACK;
EXEC #TS_Check 'S2 @UserId = 7 -> bay locked by user 7', 'locked 1 by 7', @S2;
GO
:r _common\_end.sql
