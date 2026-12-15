/* TEMP-115 15-12-2026: rollback of database/TEMP-115_ASRS_KitTest_RuleValue_Get.sql.
   The procedure is new (it did not exist on AD_A1636_ASRS_Dev_V3 on 15-12-2026), so the rollback drops it.
   Safe to run twice. */
DROP PROCEDURE IF EXISTS dbo.ASRS_KitTest_RuleValue_Get;
