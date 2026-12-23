# TODO: FS25_WorkplaceTriggers

> Ecosystem role: **Labor** · Part of the Realistic Farming connected suite
> Status: FILLED from the ecosystem audit/baseline, kept current.
> Convention: `[ ]` open · `[~]` in progress · `[x]` done · `[!]` blocked. Newest at the top of each section.

## Bugs
- [x] 2026-08-31: **DOUBLE PAYOUT fixed (issue #29).** `onShiftEnd` in the NetworkSync bridge paid via `endShiftForFarm`, then cleared the local farm's single-slot mirror by calling `endShift()`/`endShiftPenalty()`, which paid a second time (`addMoney` is server-gated, so both fired on the host). `endShift`/`endShiftPenalty` now accept `skipPayout`; the bridge mirror-clear and the trigger-delete finish pass `true`. In-game verification pending.

- [x] 2026-07-30: `src/integrations/WTNetworkSyncBridge.lua:192` failed to COMPILE - `g_currentMission:getFarmId and ...`. The `:` call syntax requires an immediate argument list, so Lua stopped at `and` ("expected '(', '{' or <string>"). The whole file was rejected and the NetworkSync bridge was dead in every session. Resolved with the suite's proven local-farm-id order (`g_localPlayer.farmId`, then `g_currentMission.player.farmId`) rather than a one-character patch: `getFarmId` is not in the Community LUADOC, so a guarded probe on it alone would have compiled and then silently always yielded -1, leaving the host's own shift state permanently un-updated.
- [ ] **ROOT CAUSE, still open: `build.sh` has NO Lua 5.1 syntax gate**, which is the only reason the above reached the game. SoilFertilizer catches this class before it ships (pre-commit `luaparse` pinned to 5.1 across all sources, plus lint). Port that gate here or into `build.sh` as a build-failing step.

## From the ecosystem audit (Arissani)
- [x] Fast-track BL17: cooldown cap on triggers to stop spam. DONE.
- [ ] Fix detection: `g_NPCFavorSystem` -> `g_currentMission.npcFavorSystem`; `g_WorkerCostsSystem` -> `g_currentMission.workerCostsManager`.
- [ ] Remove wrong-direction WorkerCosts calls (registerOffFarmJob / deregisterOffFarmJob / recordJobIncome); replace the `g_WorkplaceSystem` getfenv export with the mission handle.

## Bugs
- [x] MP wage exploit (9f0845f): the UPDATE_TRIGGER multiplayer event now requires an admin. Closes a path where a non-admin client could push wage/trigger changes.
- [!] Detection violations in both companion integrations (getfenv instead of mission handles).
- [!] Wrong API direction: WorkerCostsIntegration calls functions that do not exist in WorkerCosts.
- [x] WT-001 / WT-002 / WT-003: additional WorkplaceTriggers bugs fixed in 2026-07-26 bug sweep, merged to main.

## Features / enhancements
- [~] BL17 cooldown DONE; the companion read surface for WorkerCosts still open.
- [x] Trigger purpose designation (2026-08-05): optional `purpose` on the trigger record, server-gated `set_trigger_purpose` bridge action under the existing admin gate, `getTriggersByPurpose`. Persisted through own XML + StateLedger bridge + NetworkSync snapshot/actions. First consumer: Co-Op Home Ladder rung 3. Non-breaking both directions (loader defaults every read).

## Cross-mod integration
- [x] StateLedger: `WorkplaceTriggers_Data` bridge live (trigger definitions + HUD layout; commit c98a876, delegate-when-present, own XML kept as the safety copy, force-parseFile timing). Settings go to SettingsHub, NOT a second SL module (state-to-SL / settings-to-SettingsHub split).
- [!] NetworkSync: **DEFERRED, bundled with the NPCFavor money-authority session.** On source inspection (2026-07-11) WorkplaceMultiplayerEvent is not a state broadcast but a hardened request/response protocol: the client-initiated shift start/end PAY WAGES server-side (endShiftForFarm -> addMoney), with per-farm shift slots, listen-server vs dedicated branches, admin guards, optimistic client registration, and documented MP fixes (#17). So its NS migration is the SAME money-authority-refactor class as NPCFavor (route money-carrying actions through NS Path 3 with validation), not a mechanical swap. Needs the NS build-brief + two-machine MP test. Point-2's `ns:sendCommand` API is stale vs live NS v2 (registerAction / requestAction).
- [x] MasterHUD: `WorkplaceTriggers_HUD` bridged (commit 939f701); own FSBaseMission.draw stands down when active. Edit-mode mouse (addModEventListener) stays on the own input path.
- [x] SettingsHub: `WorkplaceTriggers` module bridged (bare name, selfPersisted, 7 settings; commit 939f701). Wage/schedule adminOnly, HUD/notification prefs player-local. ESC section kept as the standalone fallback.
- [ ] Reads NPCFavor (`npcFavorSystem`) + WorkerCosts (`workerCostsManager`); read by WorkerCosts.

## Docs / localization
- [ ] Keep all 26 languages in step for any new setting.
- [ ] Update README/version on each release.

## Blocked / waiting on
- [~] Bedrock migrations: StateLedger + SettingsHub + MasterHUD DONE (commits 939f701, c98a876). Only the NetworkSync transactional bridge remains (deferred - needs the NS build-brief, see Cross-mod integration).

## Fast-track fixes (2026-08-07)
- [x] F145: registerTrigger id de-dup. The placeable and standalone-XML load both registered the same trigger; the purpose designation landed on the purposeless duplicate. Replaces in place so the newest data wins.
- [x] F144: rotY was saved but never read on load, so trigger orientation reset on reload. Read and restore it.
- [x] Action-guard nil-userId: the trigger CRUD admin check skipped the guard when userId == nil (listen-server host). Nil now resolves as host-admin (SettingsHub pattern).

## 2026-10-14 (Fred (via Desk)): keyboard defaults (Wizard, #39)

- [x] `modDesc.xml`: WT_INTERACT on Right Ctrl + K, WT_MENU on Right Shift + Y, WT_TOGGLE_HUD on Right Ctrl + I; the de, en, fr, it, nl and pl translation files.
- [ ] The localized Help pages and shop text still name E for the interact in de, fr, it, nl and pl (MAINTENANCE row 301, parked: later, not queued).
- [~] In game (owed): TESTING row 543.

## 2026-10-14 (Fred (via Desk)): build packaging (MAINTENANCE row 314)

- [x] `build.sh`: keeps the `.git` file out of the zip on both paths, and its Python fallback (taken when there is no `zip` command, as in Git Bash) names the zip `FS25_WorkplaceTriggers.zip` instead of after the folder, so `--deploy` copies the zip it just built rather than a missing or stale one.
- [x] Built from a worktree (Python fallback; this machine's Git Bash has no `zip`) before and after this change: development wrote `bf-WorkplaceTriggers.zip`, named after the folder, with 45 entries, one of them the worktree `.git` file; this branch writes `FS25_WorkplaceTriggers.zip` with 44, exactly that file removed, every other entry byte-identical (CRC), nothing added. The `zip` command path gets the same `.git` exclusion but was not run here.
- Build tooling only, no in-game check (TESTING row 576).

## 2026-12-12: shift pay carries a money type (audit WT-T5)

- [x] `WorkplaceFinanceIntegration:addMoney` pays with `g_currentMission:addMoney(..., MoneyType.OTHER, true, true)` (server only, as before). `MoneyType.OTHER` was chosen because the engine's `MoneyType.AI` is the helper-wage expense line (`wagePayment`) and the base game's own cash credits use `OTHER` (`FSBaseMission.lua`, `MoneyType.lua`). `farm:changeBalance(amount)` stays as the fallback when `addMoney`, `MoneyType` or `MoneyType.OTHER` is missing or `addMoney` errors; the old `updateFunds` path stays last.
- [x] An amount that floors to 0 returns before any payment. If addMoney raises after the balance already moved, the fallback does not pay a second time. An unknown farm id logs a warning.
- [~] Owed: finance screen row and popup in game; a dedicated server with a joined client.
- [ ] Gap: `updateFunds` does not exist in the FS25 engine source read; the last fallback is dead code, left alone to keep this PR to one item.

## 2026-12-10: works without NetworkSync in single player and on a listen host (#44)

- [x] `WTNetworkSyncBridge.requestAction` runs the handler on the server (single player and listen host) whether or not NetworkSync is active, and returns its result; only a pure client sends through NetworkSync. The server call is wrapped in pcall (an error returns false); `onAction` returns an explicit false when nothing ran (no system, bad args, unknown action, admin denial); `sendCreateTrigger` removes its optimistic client trigger again when the send fails.
- [x] The "NetworkSync not detected" log line no longer says NetworkSync is required.
- [x] `tools/test/lua/WT-44-no_networksync_need_test.lua` (45 rows) and `tools/test/mutate_wt44_no_networksync.py` (15 mutants).
- [~] Owed: in game with no NetworkSync installed; a two-machine multiplayer run with NetworkSync.
- [ ] A pure multiplayer client with no NetworkSync still has no transport (the old event class was removed). Not part of this item.
- [ ] Follow-ups decided on #44: wage default and limit, flat and daily rules, game hours counted as they pass.
- [ ] A pure client with no NetworkSync still gets no warning from the edit and delete dialogs (they ignore the result; only create checks it). Existing gap, not part of this item.

## 2026-12-10: default wage 20 an hour, limit of 100 an hour (#44)

- [x] `WorkplaceShiftTracker`: `DEFAULT_WAGE = 20`, `WAGE_MAX = 100`, `clampWage(wage)` (nil, text and NaN give 20; negative gives 0; whole numbers).
- [x] The limit is applied in `registerTrigger` (create, load, placeable, ledger, client copy), `onUpdateTrigger`, `applyPendingRestore`, `setHourlyWage`, and when a shift starts (both the per-farm slot and the host slot).
- [x] `clampPaySchedule` and `clampTimeMultiplier` (0, 1, 3, 5, 10) are applied in `registerTrigger` and `onUpdateTrigger`: found by review, a crafted multiplier of 100000 made the wage limit worth nothing.
- [x] Editor: new workplaces start at 20; the plus button stops at the limit; a saved wage over the limit shows cut.
- [x] Defaults of 500 replaced with 20 in the save file read, the placeable, the bridge, the ledger bridge and the WorkerCosts hand-over. English help text updated (the other languages keep the old text until translated).
- [x] `tools/test/lua/WT-44-wage_limit_test.lua` and `tools/test/mutate_wt44_wage_limit.py` (22 mutants). The `WT-44-no_networksync_need_test.lua` rows now use a 100 an hour wage (500 is no longer allowed).
- [ ] The other language files still describe the old range and default 500 in their help text.
- [ ] The Wage Multiplier (0.1 to 5.0 in `WorkplaceSettings.lua`) can raise the pay above the limit; the decision does not say whether it should.

## 2026-12-10: Flat pay needs a 4 game hour shift and pays once per workplace per game day (#44)

- [x] `WorkplaceShiftTracker`: `FLAT_MIN_SHIFT_HOURS = 4`, `getFlatEarnings`, `isFlatPaidToday`, `markFlatPaid` (key "farmId:triggerId", value the game day from `environment.currentMonotonicDay`; entries of earlier days are dropped when a new one is written). Used by the per-farm slot, the host slot, and both penalty ends.
- [x] The host-slot clear after the per-farm pay reports what the per-farm path paid (`_lastFarmPaid`), so the host HUD does not show 0 after the day was used.
- [x] `WorkplaceSaveLoad`: the paid days are saved and loaded (`workplaceTriggers.flatPay.entry`).
- [x] `tools/test/lua/WT-44-flat_min_shift_test.lua` (52 rows) and `tools/test/mutate_wt44_flat_min_shift.py` (20 mutants).
- [ ] Two farms at one workplace: one pay per farm per day (the decision does not say). Ask if the maintainers want one pay per workplace in all.
- [ ] The Flat hours still use the time scale at clock-out until the "count game hours as they pass" PR lands.

## 2026-12-10: game hours counted as they pass; Daily pays the full day rate for 8 game hours (#44)

- [x] `WorkplaceShiftTracker:update` calls `countGameHours(dtSec)` first; every per-farm shift and the host-slot shift adds `dtSec x scale / 3600` game hours per frame. `gameHoursInFrame` uses the workplace's fixed multiplier when it has one, else `getMissionTimeScale()` (now `g_currentMission:getEffectiveTimeScale()` first, then `missionInfo.timeScale`, then 120).
- [x] Hours are no longer derived from `g_currentMission.time` at clock-out (`shiftStartTime` is still stored but no longer read for hours).
- [x] Daily: wage x hours / `NORMAL_SHIFT_HOURS` (8) instead of hours / 24.
- [x] `tools/test/lua/WT-44-game_hours_test.lua` (34 rows) and `tools/test/mutate_wt44_game_hours.py` (20 mutants). The earlier WT-44 bars move the clock with a small `advanceTo` helper that counts the frame.
- [ ] Open number: "about 8 game hours" is 8 here. Not from a measured source; it is the figure in the decision and in the audit table (a day rate is the full rate for about 8 hours).
- [ ] Not decided: what a Daily shift shorter or longer than 8 hours pays (in proportion here), and any once-a-day limit for Daily.
- [ ] To check in game: what `getEffectiveTimeScale` returns while the game is paused.
- [ ] The other language files still describe the old Daily rule and the old wage range.

## Ledger path restores rotY (2026-12-11)
- [x] One line in `applyState`, with a bar and a battery.
- [ ] Not part of this change: an active shift is not saved through either path; the ledger block wins over the own file, so an edit made in a session without StateLedger is ignored later.

## A client sees its own shift (2026-12-12)
- [x] `buildStateArray` appends `shiftCount` and, per farm, `farmId, triggerId, gameHours` after the wage multiplier; `applyStateArray` reads them on a client (`applyShiftList`) and mirrors the local farm's shift.
- [x] `sendShiftEnd` on a client sets `_endPending`, so a stale snapshot does not restart the shift; a snapshot without the farm's shift clears it.
- [x] The end request expires after 10 s so a refused request cannot freeze the mirror; a cut-off list is ignored, not read as no shift.
- [ ] Not part of this change: the penalty message of an abandoned shift is not shown on a client (the clear uses the normal end text); a client that joins in the middle of a shift gets the "shift started" notice once.
## Flat paid day in the ledger block (2026-12-12)
- [x] `buildState` writes `flatPay` (key and day per entry); `applyState` restores it into the shift tracker, skipping malformed entries.
- [x] `tools/test/lua/WT-E1-flat_paid_day_ledger_test.lua` (24 rows) and `tools/test/mutate_wt_e1_flat_paid_day_ledger.py` (17 mutants).
- [~] Owed: an in-game save and reload with StateLedger installed.
- [ ] Not part of this change: the fixed time multiplier question (a maintainer decision).

## Shift actions take the farm from the sender (2026-12-23)
- [x] `senderFarmId(userId, ctx)` in `WTNetworkSyncBridge`: the connection's farm (`ctx.farmId`), else `g_farmManager:getFarmByUserId`, else the local player's farm for a call with no user; refuses farm 0, no farm and a farm out of range. `onShiftStart` and `onShiftEnd` use it and ignore `args[2]`; the action is registered with both `onAction` and `onRequest`.
- [x] `tools/test/lua/WT-53-shift_farm_from_sender_test.lua` (53 rows) and `tools/test/mutate_wt53_shift_farm_from_sender.py` (14 mutants).
- [~] Owed: an in-game run with two farms and a second player.
- [ ] Not part of this change: the server-side distance check and the server-decided leave penalty (#53, second part).
