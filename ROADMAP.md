# Roadmap: FS25_WorkplaceTriggers

> Ecosystem role: **Labor** · Part of the Realistic Farming connected suite
> Status: FILLED from the ecosystem audit/baseline.
> Forward-looking only. Shipped history lives in CHANGELOG.md and the releases.

## How to use this file
- Populate the milestones below from the audit baseline once it lands.
- Each item should be small enough to map to a `TODO.md` entry.
- Keep it honest: near-term is committed, mid-term is intended, long-term is aspirational.

## Current baseline
- Version at baseline: v1.1.1.1
- Audit reference: ecosystem-dev-tracking Point 1-5 (FS25_WorkplaceTriggers, 2026-06-30)
- Baseline date: 2026-06-30 (updated 2026-07-25)

## Near-term (next release cycle)
- [x] Fast-track BL17: cooldown cap on triggers to stop spam. DONE.
- [x] MP wage exploit (9f0845f): the UPDATE_TRIGGER multiplayer event now requires an admin. DONE.
- [ ] Fix the detection violations: NPCFavorIntegration and WorkerCostsIntegration must use `g_currentMission.npcFavorSystem` and `g_currentMission.workerCostsManager`, not getfenv globals.
- [ ] Remove the wrong-direction WorkerCosts calls (registerOffFarmJob / deregisterOffFarmJob / recordJobIncome); replace the `g_WorkplaceSystem` getfenv export with the mission handle.
- [x] 2026-07-26 bug sweep: WT-001 / WT-002 / WT-003 fixed and merged to main.

## Mid-term (this season)
- [~] Bedrock migration: StateLedger + MasterHUD + SettingsHub bridged (939f701, c98a876, delegate-when-present). NetworkSync (WorkplaceMultiplayerEvent) deferred - a money-authority-class request/response protocol (shifts pay wages server-side), needs the NS build-brief.
- [ ] Expose the companion read surface WorkerCosts consumes.
- [x] Trigger purpose designation (2026-08-05, ruled yes by Tyson): optional `purpose` string, server-gated `set_trigger_purpose` bridge action, `getTriggersByPurpose`. First consumer: the Co-Op Home Ladder rung 3 (PS-3).

## Long-term / aspirational
- [ ] Richer workplace types and job variety.

## Cross-mod / ecosystem dependencies
- [ ] Reads NPCFavor (`npcFavorSystem`) and WorkerCosts (`workerCostsManager`).
- [ ] Read by WorkerCosts (via the WorkplaceTriggers companion API).
- [~] Bedrock 3/4 done (StateLedger + MasterHUD + SettingsHub); NetworkSync deferred (money-authority class).

## Deferred / parked
- TYPE_REQUEST_SYNC / TYPE_SYNC_SETTINGS join handshake: parked for removal once NetworkSync getFullState replaces it.

## 2026-08-07 (Fred): three small fixes (admin nil-host guard, trigger id de-dup, rotY restore)
- [x] F145 id de-dup, F144 rotY restore, and the nil-userId admin guard, all built and deployed. In-game verification pending on the reload path.

## 2026-08-31 (Fred): double payout fixed (issue #29)
- [x] Shift end no longer pays twice. Root cause: the NetworkSync bridge's `onShiftEnd` paid once via `endShiftForFarm`, then cleared the local farm's single-slot mirror by calling `endShift()`/`endShiftPenalty()`, which paid a second time via `addMoney` (server-gated, so both fired on the host). `endShift`/`endShiftPenalty` now take a `skipPayout` flag; the bridge's mirror-clear and the trigger-delete finish pass `true`, so they reset state and update the host HUD without a second payment or duplicate history/integration row. In-game verification pending.

## 2026-10-14 (Fred (via Desk)): keyboard defaults (Wizard, #39)

- [x] Interact moves from E to Right Ctrl + K, the menu is bound to Right Shift + Y (it was unbound), and Toggle HUD moves from Right Shift + K (Soil's Scout) to Right Ctrl + I; HUD edit stays on Right Shift + C. The in-world prompts drop their '[E]' in German, French, Italian, Dutch and Polish, and the mod description names the control; three rf_live_key_* strings are added with no reader in this mod. (Wizard's #39, merged at fc9c9340 on 2026-10-11, one PR of his keyboard-defaults wave.)
- The in-game check is TESTING row 543. Docs by Fred's catch-up (R-51), on Tyson's word of 2026-10-14.

## 2026-10-14 (Fred (via Desk)): the build script packs only the mod (MAINTENANCE row 314)

- [x] `build.sh` keeps the `.git` file out of the zip on both paths, and its Python fallback (taken when there is no `zip` command, as in Git Bash) names the zip `FS25_WorkplaceTriggers.zip` instead of after the folder, so `--deploy` copies the zip it just built rather than a missing or stale one.
- Build tooling only, no in-game check (TESTING row 576). Found by a fleet sweep that built every mod once from development in a throwaway worktree, on Tyson's word of 2026-10-14.

## 2026-12-12: shift pay carries a money type (audit WT-T5)

- [x] A shift payout goes through `g_currentMission:addMoney(amount, farmId, MoneyType.OTHER, true, true)` on the server, so the pay shows on the finance screen under Other, raises the money-change popup, and reaches other mods that wrap `addMoney`. Before, it called `farm:changeBalance(amount)` with no money type: the balance moved and no finance line did.
- [x] A pay that floors to 0 (an amount under 1) is skipped instead of booking a 0 line.
- [x] Tests: `WT-T5-pay-money-type_test.lua`, 26 rows, 11 fail on development. A 15-version mutation battery is all killed (one more version is equivalent and not counted).
- [~] Not proved: the finance screen row, the popup and a dedicated-server client in game.

## 2026-12-10: works without NetworkSync in single player and on a listen host (#44)

- [x] In single player and on a listen host, a workplace can be created, edited, deleted and given a purpose, and a shift can be started and ended with the interact key, whether or not NetworkSync is installed. Before, with no NetworkSync the interact key did nothing and the editor showed "Save failed".
- [x] With NetworkSync the behaviour is the same as before, with one change: a refused create on the server now returns false, so the editor keeps its form open.
- [x] A multiplayer client with no NetworkSync still has no way to send; it now leaves no phantom workplace behind.
- [x] 45 offline rows in `WT-44-no_networksync_need_test.lua` (18 fail on development), and a battery of 15 wrong versions that the rows all catch.
- [~] Not proved: in game, and a two-machine multiplayer run.
- The wage rules decided on #44 (default 20 an hour, limit of 100 an hour, minimum shift and one flat pay a day, full day rate, game hours counted as they pass) follow in their own PRs.

## 2026-12-10: default wage 20 an hour, limit of 100 an hour (#44)

- [x] A new workplace pays 20 an hour (it was 500). The editor starts at 20.
- [x] The editor and the server limit the wage to 100 (an hour for Hourly; the same number for a Flat or Daily rate, as the issue asks: "100 an hour, or the same for each shift"). The server applies the limit when a workplace is created, updated, loaded from a save, restored for a placeable, or when a shift starts.
- [x] The server also holds the pay schedule to hourly, flat or daily, and a fixed time multiplier to 0 (Auto), 1, 3, 5 or 10, so a crafted request cannot get round the wage limit with a huge multiplier.
- [x] Existing saves: a stored wage above the limit is cut to it when the save loads (a saved 500 an hour pays 100) and the next save writes the cut value; a wage at or under the limit is kept as it is; a save with no wage gets 20.
- [~] Not proved: in game with a real save; a two-machine multiplayer run.
- Open: the decision names the limit "100 an hour". For Flat and Daily the same 100 is used, the literal reading of the issue ("or the same for each shift"). If a higher per-shift or per-day limit is wanted (for example 100 an hour over 8 game hours, 800), it is one constant. The global Wage Multiplier (up to 5.0 in the settings code) still applies on top of the limit; the decision does not mention it.

## 2026-12-10: Flat pay needs a 4 game hour shift and pays once per workplace per game day (#44)

- [x] A Flat workplace pays its wage only when the shift lasted at least 4 game hours, and only once per workplace per game day (for each farm). A shorter shift, or a second shift the same day, ends with no pay. Before, two presses of the interact key paid the full wage with no limit.
- [x] The day of a shift is the game day at clock-out. A short shift does not use up the day. The zone-leave penalty (20 percent) follows the same two rules and uses the day when it pays.
- [x] The day already paid is saved with the workplaces, so a save and load on the same game day does not open a second pay.
- [x] The live earnings in the HUD and the console show 0 until the 4 hours are done.
- [~] Not proved: in game with a real save; a two-machine multiplayer run.
- Open: the decision says "once per workplace per game day" and does not say what happens when two farms use the same workplace. This keeps one pay per farm per workplace per day. The hours of the shift are still counted the old way (real time times the time scale at clock-out); the next PR counts them as they pass.

## 2026-12-10: game hours counted as they pass; Daily pays the full day rate for 8 game hours (#44)

- [x] The game hours of a shift are counted frame by frame at the time scale in force in that frame (the engine's effective time scale, which also covers the sleep speed), or at the fixed multiplier of a workplace set to x1, x3, x5 or x10. Raising or lowering the speed before clock-out no longer re-rates the shift. Game hours only, never a wall clock.
- [x] Daily: the wage is the full day rate for a normal shift of 8 game hours. Before, 8 hours paid a third of it (hours over 24).
- [x] The 4 game hour minimum of Flat pay now uses the counted hours, so raising the speed at clock-out cannot meet it.
- [~] Not proved: in game with a real save; how a paused game reports its time scale; a two-machine multiplayer run.
- Open: the decision gives "about 8 game hours", so 8 is used as a constant. It does not say what a shorter or longer Daily shift pays; this PR pays in proportion (4 hours half the rate, 16 hours two rates) and puts no once-a-day limit on Daily.

## 2026-12-11: a workplace keeps its rotation when StateLedger carries the state (no issue)

- [x] `WorkplaceStateLedgerBridge.applyState` now restores `rotY`. `buildState` saved it and the own-file loader restored it, but the ledger path dropped it, so with StateLedger every workplace came back facing 0 after each load.
- [x] Bar `WT-ledger_restores_rotY_test.lua` (development fails 5 of 10) and `mutate_wt_ledger_rotY.py` (13 mutants, all killed).
- [~] Not proved: in game. Stacked on #48 (it changes the lines beside this one).

## 2026-12-12: a client sees its own shift (audit WT-T2, no issue)

- [x] The NetworkSync snapshot now lists the running shift of each farm (farm, workplace, game hours counted so far), after the wage multiplier. A client mirrors the shift of its own farm into the slot that the HUD, the interact key and the zone check read, and clears it when the next snapshot has none. Before, a client never learned that its shift had started: no HUD, and the interact key sent a second shift start (refused as already active), so the shift could not be ended with the key.
- [x] The client pays nothing; the server pays when it ends the shift. A snapshot that was already on its way when the client asked to end a shift does not start it again.
- [x] Bar `WT-T2-shift_state_to_clients_test.lua` (the parent branch fails 16 of 29 rows) and `mutate_wt_t2_shift_sync.py` (24 mutants, all killed).
- [~] Not proved: a real two-machine multiplayer run. Stacked on #49 (the parent PRs change lines in the same file).
## 2026-12-12: the Flat paid day survives a save and load when StateLedger carries the state (no issue)

- [x] The StateLedger block now carries the Flat paid days (`flatPay`), and `applyState` restores them. Before, only the own-file loader read them, so with StateLedger a save and load on the same game day opened a second Flat pay.
- [x] A block saved before this field existed loads with nothing marked paid, no error.
- [x] Bar `WT-E1-flat_paid_day_ledger_test.lua` (development fails 8 of 24) and `mutate_wt_e1_flat_paid_day_ledger.py` (17 mutants, all killed).
- [~] Not proved: in game with a real save and StateLedger installed. Stacked on #47 and #49.

## 2026-12-23: shift start and end take the farm from the sender (#53, the farm part)

- [x] `shift_start` and `shift_end` take the farm from the sender, never from the message: the farm of the connection on a NetworkSync build that gives the handler a request context, else the farm the farm manager lists for the sender's user id, and the local player's farm for the host's own call. A sender with no player farm (a spectator) is refused. Before, a client could end another farm's running shift with the penalty flag (that farm was paid 20 percent) and start shifts for any farm; a farm of 0 or none fell back to farm 1.
- [x] The wire format is unchanged: a client still sends its farm and the penalty flag, so an older server keeps working; this server ignores the farm in the message.
- [x] Bar `WT-53-shift_farm_from_sender_test.lua` (development fails 19 rows, then stops on the missing request context) and `mutate_wt53_shift_farm_from_sender.py` (14 mutants, all killed).
- [ ] Not in this change (a decision, #53 second part): the server checking that the player stands in the trigger when a shift starts and while it runs, and deciding the leave penalty itself. The penalty flag is still the client's, so a client can now only lower its own farm's pay.
- [~] Not proved: in game, multiplayer with a second farm.
