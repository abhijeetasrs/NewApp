/* -------------------------------------------------------------------------------------
   ASRS_KitTest_RuleValue_Get - value of one rule from Common_Master_Rule (read-only)
   TEMP-115 15-12-2026: new procedure (AI workflow kit v3 test object). Only reads data.
     @RuleName  name of the rule; leading / trailing blanks are ignored.
   One result row: Msg, Status, RuleName, RuleValue
     known active rule       -> 'OK', 1, <RuleName>, <DefaultValue>
     unknown or inactive     -> 'Rule not found', 0, <name asked>, NULL   (inactive = not set, as the product reads rules)
     NULL / empty / blanks   -> 'Rule name required', 0, <name asked>, NULL
   Rollback: database/TEMP-115_ASRS_KitTest_RuleValue_Get_rollback.sql (drops the procedure).
   ------------------------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.ASRS_KitTest_RuleValue_Get       -- TEMP-115 15-12-2026: new procedure
    @RuleName VARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Name VARCHAR(100) = LTRIM(RTRIM(@RuleName));
    DECLARE @FoundName VARCHAR(125), @Value NVARCHAR(100);

    IF ISNULL(@Name, '') = ''
    BEGIN
        SELECT CAST('Rule name required' AS VARCHAR(50)) AS Msg, CAST(0 AS INT) AS [Status],
               CAST(@RuleName AS VARCHAR(125)) AS RuleName, CAST(NULL AS NVARCHAR(100)) AS RuleValue;
        RETURN;
    END

    SELECT @FoundName = R.RuleName, @Value = R.DefaultValue
    FROM   dbo.Common_Master_Rule R
    WHERE  R.RuleName = @Name AND ISNULL(R.IsActive, 1) = 1;

    IF @FoundName IS NULL
        SELECT CAST('Rule not found' AS VARCHAR(50)) AS Msg, CAST(0 AS INT) AS [Status],
               CAST(@Name AS VARCHAR(125)) AS RuleName, CAST(NULL AS NVARCHAR(100)) AS RuleValue;
    ELSE
        SELECT CAST('OK' AS VARCHAR(50)) AS Msg, CAST(1 AS INT) AS [Status],
               @FoundName AS RuleName, @Value AS RuleValue;
END
