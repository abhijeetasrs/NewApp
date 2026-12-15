-- Test    : Two Observer V4 runs at once: no location reserved twice, no deadlock, a run that meets a busy zone lock skips and the next run serves the pallet
-- Area    : observer
-- Type    : REAL
-- Ref     : Developer Handover Pack sec. 8 test 7 (R14 Observer, 03-11-2026); now Observer V4 (ASRS_SO4_*)
-- Owner   : Abhijeet            Created: 14-12-2026
-- Was     : tests\test_pack7_concurrency.sql + tests\run_pack7_concurrency.sh (V2-era, R14 Observer)
/* =====================================================================================
   MANUAL PROCEDURE - this file has no test steps and is NOT in suite_list.txt.
   Why: both cases need two sessions at the same time. A single sqlcmd script is one session; an application lock owned by
   that session is re-entrant for the same session, so the Observer started in it would simply take the lock again
   (case 7a cannot fail), and two Observer runs "at the same moment" (7b) are impossible in one session.
   The old scripts (tests\test_pack7_concurrency.sql + run_pack7_concurrency.sh) still show the mechanics; on V3 adapt them as below.

   Preparation (test copy only, e.g. AD_A1636_ASRS_Dev_V3_T3_Tests reverted to its snapshot):
     - open store-out waves closed, markings off, leftover commands removed:
         UPDATE ASRS_StoreOut_Wave_Orders SET IsClosed = 1 WHERE ISNULL(IsClosed, 0) = 0;
         UPDATE ASRS_StoreOut_HUMarking SET IsActive = 0 WHERE IsActive = 1;
         DELETE FROM ASRS_HUCommands;            -- leftover V3 commands hold the Observer's lift capacity
     - test pallets: one pallet (root HU + 2 totes x 50, SKU 29 / 30 of the fixture, expiry in the future) at the deepest
       location of an empty lane, level 1, aisle >= 2 (second pallet aisle >= 6), then a HAT order with auto wave:
         EXEC ASRS_StoreOUT_Order_Add @StoreOutOrderJSON = '[{"HostOrderId":"TST-P7-O..","StoreOutRequestType":"HAT",
              "LineItems":[{"HUBarcodes":"TST-P7-.."}]}]', @IsWaveExec = 1, @Station = '2', @ISExecOnRS = 0, @UserId = 1, @IsValidateStock = 0;
       (the pallet builder of observer\blockers_and_location_taken.sql, #MakePalletAt + #FreeLane, can be copied.)
     - Observer V4 entry point: EXEC dbo.ASRS_Job_StoreOutPalletObserver @EmitDiagnostics = 0;

   7a  zone location lock held by another session
       Session 1:  DECLARE @r INT; EXEC @r = sp_getapplock @Resource = 'ASRS_SO_ZONE_LOC_4', @LockMode = 'Exclusive',
                   @LockOwner = 'Session', @LockTimeout = 0;  WAITFOR DELAY '00:00:15';
                   EXEC sp_releaseapplock @Resource = 'ASRS_SO_ZONE_LOC_4', @LockOwner = 'Session';
                   (V4: ASRS_SO4_Commit_HU takes 'ASRS_SO_ZONE_LOC_<target zone>' before it reserves the HA location)
       Session 2 (within the 15 s): run the Observer.
       Expected: no command for the pallet; its marking stays active with LastAttemptResult = 'LOCK_BUSY'
                 (R14 wrote the reason to ASRS_StoreOut_ObserverLineBlock - that table is not used by V4).
       After the release: run the Observer again -> one R command to an HA location (IsLogicalZoneReshuffle 1).

   7b  two Observer runs started at the same moment, 5 rounds
       Per round: two pallets in different aisles (level 1) + HAT orders; start two sessions with the Observer together
       (Git Bash: two sqlcmd calls with '&', then 'wait'); run the Observer once more; simulate Edge (command status 2 +
       pallet moved, see #EdgeDone in observer\blockers_and_location_taken.sql); run the Observer once more.
       Checks after every round (all must be 0):
         SELECT COUNT(*) FROM (SELECT ToLocationId FROM ASRS_HUCommands WHERE CommandStauts IN (0, 1) GROUP BY ToLocationId HAVING COUNT(*) > 1) X;      -- location reserved twice
         SELECT COUNT(*) FROM (SELECT Ref_HU_EntryId FROM ASRS_HUCommands WHERE CommandStauts IN (0, 1) GROUP BY Ref_HU_EntryId HAVING COUNT(*) > 1) X;   -- HU with two open commands
         SELECT COUNT(*) FROM (SELECT LocationId FROM ASRS_StorageLocation WHERE Ref_LogicalZoneId = 4 AND Ref_HUEntryId IS NOT NULL GROUP BY LocationId HAVING COUNT(*) > 1) X;
       and no "Msg 1205" (deadlock) in the session outputs. A run that meets a busy lock reports LOCK_BUSY / RESOURCE_BUSY for the
       pallet; the pallet must get its command in a later cycle.
   ===================================================================================== */
