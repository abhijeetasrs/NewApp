/* =====================================================================================
   Test suite helper - include at the TOP of every test (after the header):   :r _common\_begin.sql
   Run sqlcmd from the tests folder (the runner does this), so the relative path works.
   Creates #TS_Check. Each check PRINTs one line; PRINT output is kept even when the test rolls back:
     ##RESULT|<case>|PASS or FAIL|<expected>|<actual>|<note>
   Usage:  EXEC #TS_Check 'L1 DEF 100 -> pallet A', 'ZZLSD-A', @Actual;           -- compare as text
           EXEC #TS_Check 'L4 total', '200', @Total, 'C refused (past LSD)';     -- numbers: pass them, they become text
   NULL is compared as the text <NULL>.
   ===================================================================================== */
IF DB_NAME() NOT LIKE '%[_]Tests' OR DB_NAME() = 'AD_A1636_ASRS_Dev_V3'
BEGIN RAISERROR('Test suite: run only on a test copy (database name ending in _Tests).', 16, 1); SET NOEXEC ON; END
GO
IF OBJECT_ID('tempdb..#TS_Check') IS NOT NULL DROP PROCEDURE #TS_Check;
GO
CREATE PROCEDURE #TS_Check @Case NVARCHAR(200), @Expected SQL_VARIANT, @Actual SQL_VARIANT, @Note NVARCHAR(400) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @E NVARCHAR(1000) = ISNULL(CONVERT(NVARCHAR(1000), @Expected), N'<NULL>'),
            @A NVARCHAR(1000) = ISNULL(CONVERT(NVARCHAR(1000), @Actual), N'<NULL>');
    PRINT CONCAT(N'##RESULT|', REPLACE(@Case, N'|', N'/'), N'|', CASE WHEN @E = @A THEN N'PASS' ELSE N'FAIL' END, N'|',
                 REPLACE(@E, N'|', N'/'), N'|', REPLACE(@A, N'|', N'/'), N'|', REPLACE(ISNULL(@Note, N''), N'|', N'/'));
END
GO
PRINT '##BEGIN';
GO
