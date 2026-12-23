-- =========================================================
-- FS25 Workplace Triggers - NetworkSync bridge
-- =========================================================
-- Optional bridge to FS25_NetworkSync. Routes all 9 original
-- WorkplaceMultiplayerEvent types through NetworkSync:
--
--   State-sync module (server->client): full trigger list +
--   settings (wageMultiplier) + active shifts. Server marks
--   dirty on any mutation; NetworkSync batches at 1Hz.
--   Client join receives the full snapshot automatically.
--
--   Action channel (client->server): shift_start, shift_end,
--   create_trigger, update_trigger, delete_trigger. Admin
--   gating for trigger CRUD; farm-scoped shift actions.
--
-- Delegate-when-present:
--   * NetworkSync installed -> this bridge handles all MP sync
--   * NetworkSync absent    -> single player and a listen host run every action
--                              locally; a pure client has no transport
-- =========================================================

WTNetworkSyncBridge = WTNetworkSyncBridge or {}

WTNetworkSyncBridge.MODULE_ID = "WorkplaceTriggers"
WTNetworkSyncBridge.CHANNEL   = "WorkplaceTriggers_Sync"
WTNetworkSyncBridge.ACTION_ID = "WorkplaceTriggers_Request"

WTNetworkSyncBridge.active      = false
WTNetworkSyncBridge.stateActive = false
WTNetworkSyncBridge._ns         = nil

local function wtLog(msg)
    print("[WorkplaceTriggers] NetworkSyncBridge: " .. tostring(msg))
end

-- =========================================================
-- State serialization (server -> client full snapshot)
-- =========================================================
-- Flat array: [triggerCount, ...per trigger fields..., wageMultiplier,
--              shiftCount, ...per shift: farmId, triggerId, gameHours]
-- Schema v2.  13 fields per trigger (added purpose, appended after playerInside).
-- The shift list (WT-T2) is appended after the wage multiplier, so a reader that stops
-- at the wage multiplier still reads the rest of the array as before.
local function buildStateArray()
    local arr = {}
    local sys = g_WorkplaceSystem
    local triggers = (sys and sys.triggerManager) and sys.triggerManager:getAllTriggers() or {}

    arr[#arr + 1] = #triggers
    for _, t in ipairs(triggers) do
        arr[#arr + 1] = tostring(t.id or "")
        arr[#arr + 1] = t.workplaceName or "Workplace"
        arr[#arr + 1] = t.hourlyWage or WorkplaceShiftTracker.DEFAULT_WAGE
        arr[#arr + 1] = t.triggerRadius or 4
        arr[#arr + 1] = t.posX or 0
        arr[#arr + 1] = t.posY or 0
        arr[#arr + 1] = t.posZ or 0
        arr[#arr + 1] = t.rotY or 0
        arr[#arr + 1] = t.paySchedule or "hourly"
        arr[#arr + 1] = t.timeMultiplier or 0
        arr[#arr + 1] = t.endShiftOnLeave ~= false
        arr[#arr + 1] = t.playerInside or false
        arr[#arr + 1] = t.purpose or ""
    end

    -- Settings (server-authoritative wage multiplier)
    local s = sys and sys.settings
    arr[#arr + 1] = s and s.wageMultiplier or 1.0

    -- Running shifts, one per farm (server table). A client has no other way to learn that
    -- its own farm is on a shift: the per-farm table exists on the server only.
    local farmIds = {}
    local shifts = (sys and sys.shiftTracker and sys.shiftTracker._farmShifts) or {}
    for farmId in pairs(shifts) do farmIds[#farmIds + 1] = farmId end
    table.sort(farmIds)
    arr[#arr + 1] = #farmIds
    for _, farmId in ipairs(farmIds) do
        local entry = shifts[farmId]
        arr[#arr + 1] = farmId
        arr[#arr + 1] = tostring(entry.triggerId or "")
        arr[#arr + 1] = entry.gameHours or 0
    end

    return arr
end

-- A client sent a shift end and has not seen the answer yet: a snapshot that was already
-- on its way must not start the shift again.
WTNetworkSyncBridge._endPending = false
WTNetworkSyncBridge._endPendingAt = 0
-- A refused or lost end request must not freeze the mirror: after this many ms the flag no
-- longer counts. A snapshot is on its way within a second or two of the server's answer.
WTNetworkSyncBridge.END_PENDING_MS = 10000

local function endIsPending()
    if not WTNetworkSyncBridge._endPending then return false end
    local now = (g_currentMission and g_currentMission.time) or 0
    if now - (WTNetworkSyncBridge._endPendingAt or 0) > WTNetworkSyncBridge.END_PENDING_MS then
        WTNetworkSyncBridge._endPending = false
        return false
    end
    return true
end

-- Client side of the shift list: the running shift of the local farm is mirrored into the
-- single slot that the HUD, the interact key and the zone check read. Nothing is paid here:
-- the server pays when it ends the shift.
-- `shifts` is a list of { farmId, triggerId, gameHours } or nil when the sender is an older
-- build that wrote no list (then nothing changes).
local function applyShiftList(sys, shifts)
    if shifts == nil then return end
    if g_currentMission == nil or g_currentMission:getIsServer() then return end
    local tracker = sys.shiftTracker
    if tracker == nil then return end

    -- The same expression the send helpers use, so the farm that started the shift on the
    -- server is the farm that is matched here.
    local localFarmId = (g_currentMission:getFarmId()) or 1
    local mine
    for _, sh in ipairs(shifts) do
        if sh.farmId == localFarmId then mine = sh end
    end

    if mine == nil then
        WTNetworkSyncBridge._endPending = false
        if tracker:isShiftActive() then
            wtLog("shift of farm " .. tostring(localFarmId) .. " is over on the server; clearing the local copy")
            tracker:endShift(true)
        elseif tracker.activeWorkplaceName ~= nil then
            -- The zone-leave path cleared only the id before it sent the end: reset the rest.
            tracker.activeWorkplaceName = nil
            tracker.activeHourlyWage    = 0
            tracker.activePaySchedule   = WorkplaceShiftTracker.PAY_HOURLY
            tracker.activeTimeMultiplier = 0
            tracker.activeFarmId        = 1
            tracker.shiftStartTime      = nil
            tracker.shiftGameHours      = 0
            tracker.shiftOwnerIsLocal   = true
        end
        return
    end

    if endIsPending() then return end

    local trigger = sys.triggerManager and sys.triggerManager:getTriggerById(mine.triggerId)
    if trigger == nil then return end

    if tracker:isShiftActive() and tostring(tracker.activeTriggerId) ~= tostring(mine.triggerId) then
        tracker:endShift(true)
    end
    if not tracker:isShiftActive() then
        tracker:startShift(trigger)
        tracker.activeFarmId = mine.farmId
    end
    tracker.shiftOwnerIsLocal = true
    tracker.shiftGameHours = mine.gameHours or 0
end

-- Reads the shift list that starts at arr[i]; nil when the array has none.
local function readShiftList(arr, i)
    local count = tonumber(arr[i])
    if count == nil then return nil end
    local shifts = {}
    i = i + 1
    for _ = 1, count do
        -- A cut-off list is not "no shift": do not apply it.
        if arr[i] == nil or arr[i + 1] == nil or arr[i + 2] == nil then return nil end
        shifts[#shifts + 1] = {
            farmId    = tonumber(arr[i]),
            triggerId = tostring(arr[i + 1] or ""),
            gameHours = tonumber(arr[i + 2]) or 0,
        }
        i = i + 3
    end
    return shifts
end

-- =========================================================
-- State deserialization (client applies full snapshot)
-- =========================================================
local function applyStateArray(arr)
    if type(arr) ~= "table" then return end
    local sys = g_WorkplaceSystem
    if sys == nil or sys.triggerManager == nil then return end

    local i = 1
    local count = tonumber(arr[i]) or 0; i = i + 1

    -- BUILD 17:59: an empty snapshot is not a reason to tear the manager down. NetworkSync
    -- reapplies state on a 30s floor, and during a long join that turned into a loop of
    -- delete + initialize + "Applied 0 trigger(s)" every half minute while the i3ds were
    -- still streaming. delete() unsubscribes MessageCenter and destroys markers and
    -- hotspots; initialize() resubscribes. Doing both to arrive back where we started is
    -- pure load hitch.
    --
    -- Nothing to apply, and the manager is already up and empty: keep the settings line
    -- below and leave. Nothing to apply and not yet initialized: initialize only, no
    -- teardown of something that was never built. A snapshot with triggers in it still
    -- rebuilds exactly as before, because that is a real change and the player needs it.
    local mgr = sys.triggerManager
    local alreadyEmpty = mgr.isInitialized == true
        and (type(mgr.triggers) ~= "table" or next(mgr.triggers) == nil)

    if count == 0 and alreadyEmpty then
        if sys.settings then
            sys.settings.wageMultiplier = tonumber(arr[i]) or sys.settings.wageMultiplier or 1.0
        end
        applyShiftList(sys, readShiftList(arr, i + 1))
        return
    end

    if count == 0 then
        if not mgr.isInitialized then
            mgr:initialize()
        end
    else
        mgr:delete()
        mgr:initialize()
    end

    for _ = 1, count do
        local triggerData = {
            id              = tostring(arr[i] or ""),
            workplaceName   = arr[i + 1] or "Workplace",
            hourlyWage      = arr[i + 2] or WorkplaceShiftTracker.DEFAULT_WAGE,
            triggerRadius   = arr[i + 3] or 4,
            posX            = arr[i + 4] or 0,
            posY            = arr[i + 5] or 0,
            posZ            = arr[i + 6] or 0,
            rotY            = arr[i + 7] or 0,
            paySchedule     = arr[i + 8] or "hourly",
            timeMultiplier  = arr[i + 9] or 0,
            endShiftOnLeave = arr[i + 10] ~= false,
            playerInside    = arr[i + 11] or false,
            purpose         = arr[i + 12] or "",
        }
        sys.triggerManager:registerTrigger(triggerData)
        i = i + 13
    end

    -- Apply settings
    if sys.settings then
        sys.settings.wageMultiplier = tonumber(arr[i]) or 1.0
    end

    applyShiftList(sys, readShiftList(arr, i + 1))

    wtLog(string.format("Applied %d trigger(s) from NetworkSync", count))
end

-- =========================================================
-- NetworkSync callbacks (no self; called by NetworkSync)
-- =========================================================
function WTNetworkSyncBridge._onWriteState()
    return buildStateArray()
end

function WTNetworkSyncBridge._onReadState(arr)
    applyStateArray(arr)
end

-- =========================================================
-- Server-side action handler
-- =========================================================
local TRIGGER_ACTIONS = {
    create_trigger       = true,
    update_trigger       = true,
    delete_trigger       = true,
    set_trigger_purpose  = true,
}

-- BUILD 10:17 (George TASK 09:32, Brian TEST 09:03). Forward declarations, and they are
-- the whole bug: the handlers below are `local function`s defined AFTER onAction, so
-- onAction's calls compiled as GLOBAL lookups that resolve to nil at runtime - every
-- create/update/delete/shift action died with "attempt to call a nil value" inside the
-- caller's pcall, which is why the log showed a swallowed error and the Manager list
-- stayed at 0 triggers. With the names declared local BEFORE onAction, its calls close
-- over these locals and the `name = function` definitions below fill them in.
local onShiftStart, onShiftEnd, onCreateTrigger, onUpdateTrigger, onDeleteTrigger, onSetTriggerPurpose

-- Issue #53: the farm of a shift action is the farm of the SENDER, never a farm the message
-- names. Before, a client could end another farm's running shift with the penalty flag (that
-- farm was paid 20 percent) and start shifts for any farm. `ctx` is the NetworkSync request
-- context of a build with onRequest: its farmId is read on the server from the connection.
-- Without it the farm comes from the sender's user id, or from the local player when userId is
-- nil (single player, and the listen host's own call). A sender with no player farm (a
-- spectator, no farm yet) has no shift to start or end: nil.
local function senderFarmId(userId, ctx)
    local farmId
    if ctx ~= nil then
        farmId = ctx.farmId
    elseif userId == nil then
        local m = g_currentMission
        if m ~= nil and type(m.getFarmId) == "function" then farmId = m:getFarmId() end
    elseif g_farmManager ~= nil and type(g_farmManager.getFarmByUserId) == "function" then
        local farm = g_farmManager:getFarmByUserId(userId)
        farmId = farm ~= nil and farm.farmId or nil
    end
    if type(farmId) ~= "number" or farmId < 1 then return nil end
    local maxFarm = (FarmManager ~= nil and FarmManager.MAX_FARM_ID) or 8
    if farmId > maxFarm then return nil end
    return farmId
end

local function onAction(userId, args, ctx)
    -- An explicit false means "nothing ran": the synchronous caller (the host's editor)
    -- reports it instead of closing as if the action had worked.
    if type(args) ~= "table" then return false end
    local actionType = args[1]
    if actionType == nil then return false end

    local sys = g_WorkplaceSystem
    if sys == nil then return false end

    -- Trigger CRUD: admin only
    if TRIGGER_ACTIONS[actionType] then
        -- userId == nil means the local host (listen-server / single-player host).
        -- The host holds admin rights without belonging to a specific farm, so it
        -- passes the admin gate directly (SettingsHub AdminControlRegistry pattern).
        -- A nil id must not silently skip the guard or silently fail; it gets an
        -- explicit host-admin verdict instead.
        if userId ~= nil then
            local user = g_currentMission.userManager
                and g_currentMission.userManager:getUserByUserId(userId)
            if user == nil or not (user.isMasterUser == true or user.isAdmin == true) then
                wtLog("action '" .. tostring(actionType) .. "' denied: not admin")
                return false
            end
        end
    end

    -- BUILD 10:17: handler results propagate so a synchronous caller (the listen-host
    -- SAVE path) can give Sam's success/fail feel. nil counts as success - only an
    -- explicit false is a refusal (legacy handlers return nothing).
    local result
    if actionType == "shift_start" then
        result = onShiftStart(sys, userId, args, ctx)
    elseif actionType == "shift_end" then
        result = onShiftEnd(sys, userId, args, ctx)
    elseif actionType == "create_trigger" then
        result = onCreateTrigger(sys, userId, args)
    elseif actionType == "update_trigger" then
        result = onUpdateTrigger(sys, userId, args)
    elseif actionType == "delete_trigger" then
        result = onDeleteTrigger(sys, userId, args)
    elseif actionType == "set_trigger_purpose" then
        result = onSetTriggerPurpose(sys, userId, args)
    else
        return false
    end

    -- Mark state dirty so the next 1Hz batch includes the change
    if WTNetworkSyncBridge.stateActive and WTNetworkSyncBridge._ns ~= nil then
        WTNetworkSyncBridge._ns:markDirty(WTNetworkSyncBridge.MODULE_ID)
    end
    return result
end

-- =========================================================
-- Shift action handlers
-- =========================================================
onShiftStart = function(sys, userId, args, ctx)
    -- args[2] is the farm the client says it plays for: read by older servers, ignored here (#53).
    local farmId   = senderFarmId(userId, ctx)
    local triggerId = tostring(args[3] or "")

    if farmId == nil then
        wtLog("SHIFT_START refused: the sender has no player farm")
        return false
    end

    local trigger = sys.triggerManager:getTriggerById(triggerId)
    if trigger == nil then
        wtLog("SHIFT_START rejected: trigger not found: " .. triggerId)
        return
    end

    if sys.shiftTracker:isShiftActiveForFarm(farmId) then
        wtLog("SHIFT_START rejected: farm " .. tostring(farmId) .. " already active")
        return
    end

    sys.shiftTracker:startShiftForFarm(farmId, trigger)

    -- Listen-server: also update single-slot state for the host's own shift
    if g_currentMission and g_currentMission:getIsServer() then
        -- `g_currentMission:getFarmId and ...` was a COMPILE error: the `:` call syntax
        -- requires an immediate argument list, so Lua stopped at `and` ("expected '(',
        -- '{' or <string>"). The whole file failed to load, taking this bridge with it.
        --
        -- Resolved with the order proven across the suite (SoilFertilizer, NPCFavor,
        -- WorkerCosts) rather than a one-character syntax patch: `getFarmId` is not in
        -- the Community LUADOC, so a guarded probe on it alone would have compiled and
        -- then silently always yielded -1, meaning the host's own shift state never
        -- updated. It stays as a last-resort probe, correctly guarded with `.`.
        local localFarmId = -1
        if g_localPlayer ~= nil and g_localPlayer.farmId ~= nil then
            localFarmId = g_localPlayer.farmId
        elseif g_currentMission.player ~= nil and g_currentMission.player.farmId ~= nil then
            localFarmId = g_currentMission.player.farmId
        elseif type(g_currentMission.getFarmId) == "function" then
            localFarmId = g_currentMission:getFarmId() or -1
        end
        if farmId == localFarmId then
            pcall(function() sys.shiftTracker:startShift(trigger, true) end)
            sys.shiftTracker.activeFarmId      = farmId
            sys.shiftTracker.shiftOwnerIsLocal = true
        else
            sys.shiftTracker.shiftOwnerIsLocal = false
        end
    end

    wtLog(string.format("SHIFT_START: farm=%d trigger='%s'", farmId, trigger.workplaceName or "?"))
end

onShiftEnd = function(sys, userId, args, ctx)
    -- args[2] is ignored for the same reason as in onShiftStart (#53). The penalty flag is still
    -- the client's: the server does not track where the player stands, and it can now only
    -- reduce the sender's own farm's pay.
    local farmId    = senderFarmId(userId, ctx)
    local isPenalty = args[3] == true

    if farmId == nil then
        wtLog("SHIFT_END refused: the sender has no player farm")
        return false
    end

    if not sys.shiftTracker:isShiftActiveForFarm(farmId) then
        wtLog("SHIFT_END: farm " .. tostring(farmId) .. " not active")
        return
    end

    local earned, name
    if isPenalty then
        earned, name = sys.shiftTracker:endShiftPenaltyForFarm(farmId)
    else
        earned, name = sys.shiftTracker:endShiftForFarm(farmId)
    end

    -- Clear mirrored single-slot state if this farm owned it. The per-farm path
    -- above already paid and recorded this shift, so the single-slot clear must run
    -- in skipPayout mode: it resets the host's active shift and HUD without paying a
    -- second time (issue #29 double payout) or writing a duplicate history row.
    if sys.shiftTracker.activeFarmId == farmId
       and sys.shiftTracker:isShiftActive() then
        pcall(function()
            if isPenalty then sys.shiftTracker:endShiftPenalty(true)
            else              sys.shiftTracker:endShift(true) end
        end)
    end

    wtLog(string.format("SHIFT_END: farm=%d earned=$%d '%s'", farmId, earned or 0, name or "?"))
end

-- =========================================================
-- Trigger CRUD action handlers
-- =========================================================
local _serverIdCounter = 0

local function generateStableId()
    _serverIdCounter = _serverIdCounter + 1
    local t = g_currentMission and math.floor(g_currentMission.time) or 0
    return string.format("wt_%d_%d", t, _serverIdCounter)
end

onCreateTrigger = function(sys, userId, args)
    local stableId = (args[2] and args[2] ~= "") and tostring(args[2]) or generateStableId()

    local triggerData = {
        id              = stableId,
        workplaceName   = args[3] or "Workplace",
        hourlyWage      = args[4] or WorkplaceShiftTracker.DEFAULT_WAGE,
        triggerRadius   = args[5] or 4,
        posX            = args[6] or 0,
        posY            = args[7] or 0,
        posZ            = args[8] or 0,
        paySchedule     = args[9] or "hourly",
        timeMultiplier  = args[10] or 0,
        endShiftOnLeave = args[11] ~= false,
        purpose         = args[12] or "",
        playerInside    = false,
    }

    local ok, err = pcall(function()
        sys.triggerManager:registerTrigger(triggerData)
    end)
    if not ok then
        wtLog("CREATE_TRIGGER error: " .. tostring(err))
        -- BUILD 10:17: an explicit false travels back through onAction/requestAction so
        -- the SAVE dialog can keep the form open and warn instead of closing onto an
        -- empty list (Sam DESIGN 09:56 hard-fail feel).
        return false
    end

    wtLog("CREATE_TRIGGER: id=" .. stableId .. " name='" .. (triggerData.workplaceName or "?") .. "'")
    return true
end

onUpdateTrigger = function(sys, userId, args)
    local triggerId = tostring(args[2] or "")
    local trigger = sys.triggerManager:getTriggerById(triggerId)
    if trigger == nil then
        wtLog("UPDATE_TRIGGER rejected: not found: " .. triggerId)
        return
    end

    trigger.workplaceName   = args[3] or trigger.workplaceName
    trigger.triggerRadius   = args[5] or trigger.triggerRadius
    trigger.paySchedule     = WorkplaceShiftTracker.clampPaySchedule(args[6] or trigger.paySchedule)
    -- The server limit on the wage (#44), for the schedule the workplace has after this update.
    trigger.hourlyWage      = WorkplaceShiftTracker.clampWage(args[4] or trigger.hourlyWage, trigger.paySchedule)
    trigger.timeMultiplier  = WorkplaceShiftTracker.clampTimeMultiplier(args[7] or trigger.timeMultiplier)
    trigger.endShiftOnLeave = args[8] ~= false

    if sys.triggerManager then
        sys.triggerManager:updateMapHotspotName(trigger)
    end

    wtLog("UPDATE_TRIGGER: " .. (trigger.workplaceName or "?"))
end

onDeleteTrigger = function(sys, userId, args)
    local triggerId = tostring(args[2] or "")

    -- End any active shifts using this trigger. The local farm's shift lives in both
    -- the single-slot mirror and _farmShifts, so the mirror clear must run in
    -- skipPayout mode (it only resets state/HUD); endShiftForFarm below does the
    -- single payment and history row (issue #29 double payout).
    if sys.shiftTracker then
        if sys.shiftTracker:isShiftActive()
           and tostring(sys.shiftTracker.activeTriggerId) == triggerId then
            sys.shiftTracker:endShift(true)
        end
        if sys.shiftTracker._farmShifts then
            for farmId, entry in pairs(sys.shiftTracker._farmShifts) do
                if tostring(entry.triggerId) == triggerId then
                    sys.shiftTracker:endShiftForFarm(farmId)
                end
            end
        end
    end

    if sys.triggerManager then
        sys.triggerManager:deregisterTrigger(triggerId)
    end

    wtLog("DELETE_TRIGGER: id=" .. triggerId)
end

onSetTriggerPurpose = function(sys, userId, args)
    local triggerId = tostring(args[2] or "")
    -- Distinguish an explicit clear (empty string) from an absent value:
    -- args[3] is the purpose; nil means "no value supplied", "" means "clear".
    if args[3] == nil then
        wtLog("SET_TRIGGER_PURPOSE rejected: no purpose value: id=" .. triggerId)
        return
    end

    local ok = sys.triggerManager:setTriggerPurpose(triggerId, args[3])
    if not ok then
        wtLog("SET_TRIGGER_PURPOSE rejected: trigger not found: id=" .. triggerId)
        return
    end

    wtLog("SET_TRIGGER_PURPOSE: id=" .. triggerId .. " purpose='" .. tostring(args[3]) .. "'")
end

-- =========================================================
-- Public: send a client->server action through NetworkSync
-- =========================================================
-- On the server (listen-host or dedicated): runs onAction directly, then marks dirty.
-- On a client: sends via NetworkSync requestAction for server-side execution.

-- The server branch does not need NetworkSync: single player and a listen host run the
-- handler directly whether or not the mod is installed. Only a pure client needs it as
-- the transport. The handler result is returned: an explicit false is a refusal (the
-- editor keeps its form open); nil counts as success, as in onAction.
function WTNetworkSyncBridge.requestAction(args)
    if g_currentMission ~= nil and g_currentMission:getIsServer() then
        -- pcall: before this, single player without NetworkSync never reached the
        -- handlers, and the callers (key, list dialog, zone-leave penalty) do not guard.
        local ok, result = pcall(onAction, nil, args)
        if not ok then
            wtLog("action failed: " .. tostring(result))
            return false
        end
        return result ~= false
    end
    if WTNetworkSyncBridge.active and WTNetworkSyncBridge._ns ~= nil then
        WTNetworkSyncBridge._ns:requestAction(WTNetworkSyncBridge.ACTION_ID, args)
        return true
    end
    return false
end

-- =========================================================
-- Public send helpers (replace WorkplaceMultiplayerEvent.send*)
-- Each returns true when the action ran here (single player, host) or was sent through
-- NetworkSync (pure client), and false when it was refused or there is no transport.
-- =========================================================

function WTNetworkSyncBridge.sendShiftStart(triggerId)
    -- The farm in the message is read only by an older server; a current server takes the
    -- sender's own farm (#53). The wire format is unchanged.
    local farmId = (g_currentMission and g_currentMission:getFarmId()) or 1
    return WTNetworkSyncBridge.requestAction({ "shift_start", farmId, tostring(triggerId) })
end

function WTNetworkSyncBridge.sendShiftEnd(isPenalty)
    if g_currentMission ~= nil and not g_currentMission:getIsServer() then
        WTNetworkSyncBridge._endPending = true
        WTNetworkSyncBridge._endPendingAt = g_currentMission.time or 0
    end
    local farmId = (g_currentMission and g_currentMission:getFarmId()) or 1
    return WTNetworkSyncBridge.requestAction({ "shift_end", farmId, isPenalty == true })
end

function WTNetworkSyncBridge.sendCreateTrigger(data)
    local farmId = (g_currentMission and g_currentMission:getFarmId()) or 1
    local clientId = string.format("wt_%d_%d",
        math.floor((g_currentMission and g_currentMission.time) or 0),
        math.floor(math.random() * 100000))

    -- Optimistic local registration on a client, before the send so a same-frame echo
    -- finds it (registerTrigger replaces by id). Rolled back below when the send fails.
    if g_currentMission and not g_currentMission:getIsServer() then
        local sys = g_WorkplaceSystem
        if sys and sys.triggerManager then
            pcall(function()
                sys.triggerManager:registerTrigger({
                    id              = clientId,
                    workplaceName   = data.workplaceName or "Workplace",
                    hourlyWage      = data.hourlyWage    or WorkplaceShiftTracker.DEFAULT_WAGE,
                    triggerRadius   = data.triggerRadius or 4,
                    posX            = data.posX          or 0,
                    posY            = data.posY          or 0,
                    posZ            = data.posZ          or 0,
                    paySchedule     = data.paySchedule   or "hourly",
                    timeMultiplier  = data.timeMultiplier or 0,
                    endShiftOnLeave = data.endShiftOnLeave ~= false,
                    purpose         = data.purpose       or "",
                    playerInside    = false,
                })
            end)
        end
    end

    local sent = WTNetworkSyncBridge.requestAction({
        "create_trigger", clientId,
        data.workplaceName   or "Workplace",
        data.hourlyWage      or WorkplaceShiftTracker.DEFAULT_WAGE,
        data.triggerRadius   or 4,
        data.posX            or 0,
        data.posY            or 0,
        data.posZ            or 0,
        data.paySchedule     or "hourly",
        data.timeMultiplier  or 0,
        data.endShiftOnLeave ~= false,
        data.purpose         or "",
    })

    if not sent and g_currentMission and not g_currentMission:getIsServer() then
        local sys = g_WorkplaceSystem
        if sys and sys.triggerManager then
            pcall(function() sys.triggerManager:deregisterTrigger(clientId) end)
        end
    end

    return sent
end

function WTNetworkSyncBridge.sendUpdateTrigger(triggerId, data)
    return WTNetworkSyncBridge.requestAction({
        "update_trigger", tostring(triggerId),
        data.workplaceName,
        data.hourlyWage,
        data.triggerRadius,
        data.paySchedule,
        data.timeMultiplier or 0,
        data.endShiftOnLeave ~= false,
    })
end

function WTNetworkSyncBridge.sendDeleteTrigger(triggerId)
    return WTNetworkSyncBridge.requestAction({ "delete_trigger", tostring(triggerId) })
end

-- Server-authoritative designation. Safe to call on both server and client:
-- requestAction runs locally on the server (under the admin gate) and forwards
-- on a client. Pass purpose = "" to clear the designation.
function WTNetworkSyncBridge.sendSetTriggerPurpose(triggerId, purpose)
    if purpose == nil then return false end
    return WTNetworkSyncBridge.requestAction({
        "set_trigger_purpose", tostring(triggerId), tostring(purpose),
    })
end

function WTNetworkSyncBridge.sendSyncSettings()
    if not WTNetworkSyncBridge.stateActive or WTNetworkSyncBridge._ns == nil then
        return false
    end
    WTNetworkSyncBridge._ns:markDirty(WTNetworkSyncBridge.MODULE_ID)
    return true
end

-- =========================================================
-- Registration (called from WorkplaceSystem:onMissionLoaded)
-- =========================================================
function WTNetworkSyncBridge.register()
    WTNetworkSyncBridge.active      = false
    WTNetworkSyncBridge.stateActive = false
    WTNetworkSyncBridge._ns         = nil
    WTNetworkSyncBridge._endPending = false

    local ns = (g_currentMission ~= nil and g_currentMission.networkSync) or g_networkSync
    if ns == nil then
        wtLog("NetworkSync not detected; single player and host actions run locally, multiplayer client sync is off")
        return
    end

    local ok, err = pcall(function()
        ns:registerModule(WTNetworkSyncBridge.MODULE_ID, {
            channel      = WTNetworkSyncBridge.CHANNEL,
            onWriteState = WTNetworkSyncBridge._onWriteState,
            onReadState  = WTNetworkSyncBridge._onReadState,
        })
        ns:registerAction(WTNetworkSyncBridge.ACTION_ID, {
            adminOnly = false,
            onAction  = onAction,
            -- A NetworkSync build with onRequest gives the handler the sender's farm (#53); an
            -- older build ignores this field and calls onAction as before.
            onRequest = function(ctx, args) return onAction(ctx.userId, args, ctx) end,
        })
    end)

    if ok then
        WTNetworkSyncBridge.active      = true
        WTNetworkSyncBridge.stateActive = true
        WTNetworkSyncBridge._ns         = ns
        wtLog("Registered with NetworkSync (state module + action channel)")
    else
        wtLog("Registration failed: " .. tostring(err))
    end
end

print("[WorkplaceTriggers] WTNetworkSyncBridge loaded")
