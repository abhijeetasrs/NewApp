/* Test suite helper - include at the END of every test:   :r _common\_end.sql
   Marks that the script ran to the end (the runner reports ABORTED when this line is missing). */
SET NOEXEC OFF;
GO
IF @@TRANCOUNT > 0 BEGIN PRINT '##WARN|transaction left open - rolled back by the suite'; ROLLBACK; END
GO
PRINT '##END';
GO
