-- =========================================================
-- WorkplaceShiftTracker.lua
-- Tracks the active shift: start/stop, elapsed game time,
-- and earnings calculation.
-- =========================================================
-- Uses g_currentMission.time (milliseconds since mission start)
-- Never use os.time() - forbidden in FS25 Lua 5.1 sandbox.
-- =========================================================

WorkplaceShiftTracker = WorkplaceShiftTracker or {}
WorkplaceShiftTracker_mt = Class(WorkplaceShiftTracker)

-- Pay schedule types
WorkplaceShiftTracker.PAY_HOURLY = "hourly"   -- wage * in-game hours elapsed
WorkplaceShiftTracker.PAY_FLAT   = "flat"     -- fixed amount paid at end of shift
WorkplaceShiftTracker.PAY_DAILY  = "daily"    -- the full day rate for a normal shift of 8 game hours

-- Game hours of a shift are COUNTED AS THEY PASS (#44, sasha-rf 2026-12-10): every update adds
--   dtMs * timeScaleNow / 3600000
-- to the shift, where timeScaleNow is the scale in force during that frame (the engine's
-- effective time scale: it follows the speed the player sets and the sleep speed), or the fixed
-- multiplier of the workplace (x1, x3, x5, x10). A change of the time scale later in the shift,
-- or at clock-out, does not re-rate the hours already worked. Game hours only, never a wall clock.

-- Wage rules decided on #44 (R-124, R-134): a new workplace pays 20 an hour, and the editor
-- and the server limit the wage to 100 an hour. The stored number is capped at its per-hour
-- equivalent for its pay schedule: Hourly at 100, Flat at 100 times the 4 game hours of its
-- minimum shift, Daily at 100 times the about 8 game hours of a normal shift.
WorkplaceShiftTracker.DEFAULT_WAGE = 20
WorkplaceShiftTracker.WAGE_MAX     = 100
WorkplaceShiftTracker.FLAT_CAP_HOURS  = 4
WorkplaceShiftTracker.DAILY_CAP_HOURS = 8

-- A normal shift is about 8 game hours (the decision on #44 gives "about 8 game hours"; no
-- measured source). Daily pays the full day rate for it.
WorkplaceShiftTracker.NORMAL_SHIFT_HOURS = 8

function WorkplaceShiftTracker.wageLimitForSchedule(schedule)
    if schedule == WorkplaceShiftTracker.PAY_FLAT then
        return WorkplaceShiftTracker.WAGE_MAX * WorkplaceShiftTracker.FLAT_CAP_HOURS
    end
    if schedule == WorkplaceShiftTracker.PAY_DAILY then
        return WorkplaceShiftTracker.WAGE_MAX * WorkplaceShiftTracker.DAILY_CAP_HOURS
    end
    return WorkplaceShiftTracker.WAGE_MAX
end

-- Returns a whole wage between 0 and the schedule limit. nil, NaN and text give the default
-- wage; a negative number gives 0; infinity gives the limit.
function WorkplaceShiftTracker.clampWage(wage, schedule)
    local n = tonumber(wage)
    if n == nil or n ~= n then
        return WorkplaceShiftTracker.DEFAULT_WAGE
    end
    if n < 0 then return 0 end
    local limit = WorkplaceShiftTracker.wageLimitForSchedule(schedule)
    if n > limit then return limit end
    return math.floor(n)
end

-- Flat pay rules decided on #44 (sasha-rf, 2026-12-10): a Flat shift pays only after a minimum
-- shift of 4 game hours, and only once per workplace per game day.
WorkplaceShiftTracker.FLAT_MIN_SHIFT_HOURS = 4

-- The server also holds the other two inputs of the pay to the values the editor offers:
-- the pay schedule (hourly, flat, daily) and the fixed time multiplier (0 Auto, 1, 3, 5, 10).
-- A multiplier of 100000 would otherwise make the wage limit worth nothing.
function WorkplaceShiftTracker.clampPaySchedule(schedule)
    if schedule == WorkplaceShiftTracker.PAY_FLAT or schedule == WorkplaceShiftTracker.PAY_DAILY then
        return schedule
    end
    return WorkplaceShiftTracker.PAY_HOURLY
end

function WorkplaceShiftTracker.clampTimeMultiplier(multiplier)
    if multiplier == 1 or multiplier == 3 or multiplier == 5 or multiplier == 10 then
        return multiplier
    end
    return 0
end

local function wtLog(msg)
    print("[WorkplaceTriggers] ShiftTracker: " .. tostring(msg))
end

function WorkplaceShiftTracker.new(system)
    local self = setmetatable({}, WorkplaceShiftTracker_mt)
    self.system = system

    self.activeTriggerId    = nil
    self.activeWorkplaceName = nil
    self.activeHourlyWage   = 0
    self.activePaySchedule  = WorkplaceShiftTracker.PAY_HOURLY
    self.activeTimeMultiplier = 0     -- 0=Auto, 1=x1(real), 3=x3, 5=x5, 10=x10
    self.activeFarmId       = 1     -- farm to pay when shift ends (set from shift-start event)
    self.shiftStartTime     = nil   -- g_currentMission.time at shift start (ms)
    self.shiftElapsedMs     = 0     -- kept for reset/compat; not accumulated during play
    self.shiftGameHours     = 0     -- game hours of the host-slot shift, counted as they pass
    self.shiftOwnerIsLocal  = true  -- false when shift belongs to a remote MP client
    self.totalEarned        = 0     -- lifetime earnings this session

    -- -------------------------------------------------------
    -- Per-farm shift table (SERVER ONLY).
    -- Keyed by farmId (integer).  Each entry mirrors the single-
    -- slot fields above so multiple farms can have concurrent
    -- active shifts without clobbering each other.
    -- Structure per entry:
    --   { triggerId, workplaceName, hourlyWage, paySchedule,
    --     timeMultiplier, shiftStartTime }
    -- -------------------------------------------------------
    self._farmShifts = {}

    -- Game day of the last Flat pay, keyed "farmId:triggerId". Saved with the workplaces so a
    -- save and load on the same game day does not allow a second pay. Entries of earlier days
    -- are dropped when a new one is written.
    self._flatPaidDay = {}

    -- Shift history log (capped at 50 entries)
    self.shiftHistory      = {}
    self.MAX_HISTORY       = 50

    self.isInitialized = false
    return self
end

function WorkplaceShiftTracker:initialize()
    self.isInitialized = true
    wtLog("Initialized")
end

-- =========================================================
-- Per-farm shift helpers (SERVER ONLY)
-- These allow multiple farms to have concurrent active shifts
-- without the single-slot fields interfering with each other.
-- =========================================================

function WorkplaceShiftTracker:startShiftForFarm(farmId, trigger)
    if trigger == nil then
        wtLog("startShiftForFarm: nil trigger for farm " .. tostring(farmId))
        return
    end
    local fid = farmId or 1
    -- End any previously active shift for this same farm first
    if self._farmShifts[fid] then
        wtLog("startShiftForFarm: farm " .. tostring(fid) .. " already has a shift — ending it first")
        self:endShiftForFarm(fid)
    end
    self._farmShifts[fid] = {
        triggerId      = trigger.id,
        workplaceName  = trigger.workplaceName  or "Workplace",
        hourlyWage     = WorkplaceShiftTracker.clampWage(trigger.hourlyWage, trigger.paySchedule),
        paySchedule    = trigger.paySchedule    or WorkplaceShiftTracker.PAY_HOURLY,
        timeMultiplier = trigger.timeMultiplier or 0,
        shiftStartTime = self:getCurrentMissionTime(),
        gameHours      = 0,   -- counted as they pass, see update()
    }
    wtLog(string.format("startShiftForFarm: farm=%d trigger='%s' $%d/hr",
        fid, trigger.workplaceName or "?", self._farmShifts[fid].hourlyWage))
end

-- The current game day (a whole day count that rises at midnight of game time).
function WorkplaceShiftTracker:getGameDay()
    local env = g_currentMission and g_currentMission.environment
    if env == nil then return 0 end
    return env.currentMonotonicDay or env.currentDay or 0
end

local function flatKey(farmId, triggerId)
    return tostring(farmId or 1) .. ":" .. tostring(triggerId)
end

function WorkplaceShiftTracker:isFlatPaidToday(farmId, triggerId)
    return self._flatPaidDay[flatKey(farmId, triggerId)] == self:getGameDay()
end

function WorkplaceShiftTracker:markFlatPaid(farmId, triggerId)
    local today = self:getGameDay()
    for k, day in pairs(self._flatPaidDay) do
        if day ~= today then self._flatPaidDay[k] = nil end
    end
    self._flatPaidDay[flatKey(farmId, triggerId)] = today
end

-- Flat pay for a shift of `hours` game hours: the wage after the minimum shift, once per
-- workplace per game day, else 0.
function WorkplaceShiftTracker:getFlatEarnings(farmId, triggerId, wage, hours, mult)
    if (hours or 0) < WorkplaceShiftTracker.FLAT_MIN_SHIFT_HOURS then return 0 end
    if self:isFlatPaidToday(farmId, triggerId) then return 0 end
    return math.floor(wage * mult)
end

function WorkplaceShiftTracker:isShiftActiveForFarm(farmId)
    return self._farmShifts[farmId or 1] ~= nil
end

-- Returns current earnings for a specific farm's active shift (server-side).
function WorkplaceShiftTracker:getCurrentEarningsForFarm(farmId)
    local fid    = farmId or 1
    local entry  = self._farmShifts[fid]
    if entry == nil then return 0 end

    local mult   = (self.system and self.system.settings and self.system.settings.wageMultiplier) or 1.0
    local sched  = entry.paySchedule or WorkplaceShiftTracker.PAY_HOURLY

    -- Game hours this farm's shift has counted so far
    local hours = entry.gameHours or 0

    if sched == WorkplaceShiftTracker.PAY_FLAT then
        return self:getFlatEarnings(fid, entry.triggerId, entry.hourlyWage, hours, mult)
    elseif sched == WorkplaceShiftTracker.PAY_DAILY then
        return math.floor(entry.hourlyWage * (hours / WorkplaceShiftTracker.NORMAL_SHIFT_HOURS) * mult)
    else
        return math.floor(entry.hourlyWage * hours * mult)
    end
end

-- Ends a specific farm's shift, pays them, and returns the amount earned.
-- Does NOT touch the single-slot fields used by client-side logic.
function WorkplaceShiftTracker:endShiftForFarm(farmId)
    local fid   = farmId or 1
    local entry = self._farmShifts[fid]
    if entry == nil then
        wtLog("endShiftForFarm: no active shift for farm " .. tostring(fid))
        return 0
    end

    local earnings     = self:getCurrentEarningsForFarm(fid)
    local elapsedHours = entry.gameHours or 0

    wtLog(string.format("endShiftForFarm: farm=%d '%s' %.2f hrs $%d",
        fid, entry.workplaceName or "?", elapsedHours, earnings))

    -- Record in history
    self:recordHistory(entry.workplaceName, elapsedHours, earnings, entry.paySchedule)

    -- Pay the farm
    if earnings > 0 then
        self.system.financeIntegration:addMoney(earnings, entry.workplaceName, fid)
        if entry.paySchedule == WorkplaceShiftTracker.PAY_FLAT then
            self:markFlatPaid(fid, entry.triggerId)
        end
    end
    self.totalEarned = self.totalEarned + earnings

    -- Integration hooks
    local activeTrigger = self.system.triggerManager
        and self.system.triggerManager:getTriggerById(entry.triggerId)
    if self.system.npcFavorIntegration then
        self.system.npcFavorIntegration:onShiftCompleted(activeTrigger, elapsedHours)
    end
    if self.system.workerCostsInteg then
        self.system.workerCostsInteg:onShiftCompleted(activeTrigger, earnings)
    end

    -- Remove from table
    local workplaceName = entry.workplaceName
    self._farmShifts[fid] = nil
    self._lastFarmPaid = { farm = fid, amount = earnings, full = earnings }
    return earnings, workplaceName
end

-- Penalty variant: pays 20% and clears the slot.
function WorkplaceShiftTracker:endShiftPenaltyForFarm(farmId)
    local fid   = farmId or 1
    local entry = self._farmShifts[fid]
    if entry == nil then
        wtLog("endShiftPenaltyForFarm: no active shift for farm " .. tostring(fid))
        return 0
    end

    local fullEarnings = self:getCurrentEarningsForFarm(fid)
    local penaltyPay   = math.floor(fullEarnings * WorkplaceShiftTracker.ABANDON_PAY_FRACTION)

    local elapsedHours = entry.gameHours or 0

    wtLog(string.format("endShiftPenaltyForFarm: farm=%d '%s' %.2f hrs full=$%d penalty=$%d",
        fid, entry.workplaceName or "?", elapsedHours, fullEarnings, penaltyPay))

    self:recordHistory(entry.workplaceName, elapsedHours, penaltyPay, entry.paySchedule)

    if penaltyPay > 0 then
        self.system.financeIntegration:addMoney(penaltyPay, entry.workplaceName, fid)
        if entry.paySchedule == WorkplaceShiftTracker.PAY_FLAT then
            self:markFlatPaid(fid, entry.triggerId)
        end
    end
    self.totalEarned = self.totalEarned + penaltyPay

    local activeTrigger = self.system.triggerManager
        and self.system.triggerManager:getTriggerById(entry.triggerId)
    if self.system.npcFavorIntegration then
        self.system.npcFavorIntegration:onShiftCompleted(activeTrigger, elapsedHours)
    end
    if self.system.workerCostsInteg then
        self.system.workerCostsInteg:onShiftCompleted(activeTrigger, penaltyPay)
    end

    local workplaceName = entry.workplaceName
    self._farmShifts[fid] = nil
    self._lastFarmPaid = { farm = fid, amount = penaltyPay, full = fullEarnings }
    return penaltyPay, workplaceName
end

-- =========================================================
-- Shift Control
-- =========================================================
-- silentStart=true suppresses the HUD notification (used by the server on a listen-server
-- so the host player doesn't see a shift-started popup for a remote farm's shift; the owning
-- client gets its HUD update via the TYPE_SHIFT_CONFIRM broadcast instead).
function WorkplaceShiftTracker:startShift(trigger, silentStart)
    if trigger == nil then
        wtLog("startShift: nil trigger")
        return
    end

    if self:isShiftActive() then
        wtLog("startShift: shift already active, ending first")
        self:endShift()
    end

    self._lastFarmPaid       = nil   -- what an earlier per-farm shift paid is not this shift's
    self.activeTriggerId     = trigger.id
    self.activeWorkplaceName = trigger.workplaceName or "Workplace"
    self.activePaySchedule   = trigger.paySchedule or WorkplaceShiftTracker.PAY_HOURLY
    self.activeHourlyWage    = WorkplaceShiftTracker.clampWage(trigger.hourlyWage, trigger.paySchedule)
    self.activeTimeMultiplier = trigger.timeMultiplier or 0
    self.shiftStartTime      = self:getCurrentMissionTime()
    self.shiftElapsedMs      = 0
    self.shiftGameHours      = 0     -- counted as they pass, see update()
    self.shiftOwnerIsLocal   = true  -- caller sets false for remote-client shifts

    wtLog(string.format("Shift started at '%s' | $%d/hr", self.activeWorkplaceName, self.activeHourlyWage))

    -- Notify HUD (client-only: dedicated server has no g_i18n / rendering context)
    -- Suppressed when silentStart=true (listen-server serving a remote farm's shift)
    if not silentStart and self.system.hud and g_currentMission and g_currentMission:getIsClient() then
        self.system.hud:onShiftStarted(self.activeWorkplaceName, self.activeHourlyWage)
    end
end

function WorkplaceShiftTracker:endShift(skipPayout)
    if not self:isShiftActive() then
        wtLog("endShift: no active shift")
        return
    end

    local earnings = self:getCurrentEarnings()
    -- The per-farm path has paid already and marked a Flat pay as taken for the day, so the
    -- host-slot clear reports what that path paid, not a fresh 0.
    local lp = self._lastFarmPaid
    if skipPayout and lp ~= nil and lp.farm == self.activeFarmId then earnings = lp.amount end
    self._lastFarmPaid = nil
    local elapsedHours = self:getElapsedHours()

    wtLog(string.format("Shift ended at '%s' | %.2f hrs | $%d earned",
        self.activeWorkplaceName, elapsedHours, earnings))

    -- skipPayout=true is used by the NetworkSync bridge when endShiftForFarm has
    -- already paid this farm (issue #29 double payout). It clears the single-slot
    -- mirror state and updates the host HUD without paying a second time and without
    -- writing a duplicate history row or firing the integration hooks twice.
    if not skipPayout then
        -- Record in history
        self:recordHistory(self.activeWorkplaceName, elapsedHours, earnings, self.activePaySchedule)

        -- Pay the farm (use activeFarmId set at shift start from the client's event)
        if earnings > 0 then
            self.system.financeIntegration:addMoney(earnings, self.activeWorkplaceName, self.activeFarmId)
            if self.activePaySchedule == WorkplaceShiftTracker.PAY_FLAT then
                self:markFlatPaid(self.activeFarmId, self.activeTriggerId)
            end
        end

        self.totalEarned = self.totalEarned + earnings
    end

    -- Notify HUD (client-only: dedicated server has no g_i18n / rendering context)
    if self.system.hud and g_currentMission and g_currentMission:getIsClient() then
        self.system.hud:onShiftEnded(self.activeWorkplaceName, earnings)
    end

    -- Notify integrations (skipped when the per-farm path already fired them)
    if not skipPayout then
        local activeTrigger = self.system.triggerManager
            and self.system.triggerManager:getTriggerById(self.activeTriggerId)
        if self.system.npcFavorIntegration then
            self.system.npcFavorIntegration:onShiftCompleted(activeTrigger, elapsedHours)
        end
        if self.system.workerCostsInteg then
            self.system.workerCostsInteg:onShiftCompleted(activeTrigger, earnings)
        end
    end

    -- Reset state
    self.activeTriggerId     = nil
    self.activeWorkplaceName = nil
    self.activeHourlyWage    = 0
    self.activePaySchedule    = WorkplaceShiftTracker.PAY_HOURLY
    self.activeTimeMultiplier = 0
    self.activeFarmId         = 1
    self.shiftStartTime      = nil
    self.shiftElapsedMs      = 0
    self.shiftGameHours      = 0
    self.shiftOwnerIsLocal   = true
end

-- =========================================================
-- Penalty End (player abandoned zone during countdown)
-- Pays 20% of what would have been earned and notifies player
-- =========================================================
WorkplaceShiftTracker.ABANDON_PAY_FRACTION = 0.20  -- 20% payout on abandon

function WorkplaceShiftTracker:endShiftPenalty(skipPayout)
    if not self:isShiftActive() then
        wtLog("endShiftPenalty: no active shift")
        return
    end

    local fullEarnings = self:getCurrentEarnings()
    local penaltyPay   = math.floor(fullEarnings * self.ABANDON_PAY_FRACTION)
    local lp = self._lastFarmPaid
    if skipPayout and lp ~= nil and lp.farm == self.activeFarmId then
        fullEarnings, penaltyPay = lp.full, lp.amount
    end
    self._lastFarmPaid = nil
    local elapsedHours = self:getElapsedHours()

    wtLog(string.format(
        "Shift ABANDONED at '%s' | %.2f hrs | full=$%d | penalty pay=$%d (20%%)",
        self.activeWorkplaceName, elapsedHours, fullEarnings, penaltyPay))

    -- skipPayout=true is used by the NetworkSync bridge when endShiftPenaltyForFarm
    -- has already paid this farm (issue #29 double payout). It clears the mirror
    -- state and notifies the host HUD without paying or recording a second time.
    if not skipPayout then
        -- Record in history with the reduced amount
        self:recordHistory(self.activeWorkplaceName, elapsedHours, penaltyPay, self.activePaySchedule)

        -- Pay only the penalty fraction
        if penaltyPay > 0 then
            self.system.financeIntegration:addMoney(penaltyPay, self.activeWorkplaceName, self.activeFarmId)
            if self.activePaySchedule == WorkplaceShiftTracker.PAY_FLAT then
                self:markFlatPaid(self.activeFarmId, self.activeTriggerId)
            end
        end

        self.totalEarned = self.totalEarned + penaltyPay
    end

    -- Notify HUD with the penalty message (client-only)
    if self.system.hud and g_currentMission and g_currentMission:getIsClient() then
        self.system.hud:onShiftAbandonedPenalty(self.activeWorkplaceName, penaltyPay, fullEarnings)
    end

    -- Notify integrations (pass reduced earnings); skipped when the per-farm path
    -- already fired them (skipPayout=true from the NetworkSync bridge).
    if not skipPayout then
        local activeTrigger = self.system.triggerManager
            and self.system.triggerManager:getTriggerById(self.activeTriggerId)
        if self.system.npcFavorIntegration then
            self.system.npcFavorIntegration:onShiftCompleted(activeTrigger, elapsedHours)
        end
        if self.system.workerCostsInteg then
            self.system.workerCostsInteg:onShiftCompleted(activeTrigger, penaltyPay)
        end
    end

    -- Reset state
    self.activeTriggerId     = nil
    self.activeWorkplaceName = nil
    self.activeHourlyWage    = 0
    self.activePaySchedule    = WorkplaceShiftTracker.PAY_HOURLY
    self.activeTimeMultiplier = 0
    self.activeFarmId         = 1
    self.shiftStartTime      = nil
    self.shiftElapsedMs      = 0
    self.shiftGameHours      = 0
    self.shiftOwnerIsLocal   = true
end

-- =========================================================
-- Update
-- =========================================================
-- Grace period before shift is auto-cancelled when player leaves zone
WorkplaceShiftTracker.WARN_GRACE_SECONDS = 10.0   -- seconds to return before cancel
WorkplaceShiftTracker.WARN_EXTRA_RADIUS  = 8.0    -- metres beyond trigger radius before countdown starts

function WorkplaceShiftTracker:update(dtSec)
    if not self.isInitialized then return end

    -- Count the game hours of every running shift for this frame, at the time scale of this
    -- frame. The per-farm shifts exist on the server; the host slot also runs on a client.
    self:countGameHours(dtSec)

    if not self:isShiftActive() then return end
    self:updateZoneCheck(dtSec)
end

-- Adds dtSec real seconds at the time scale in force now to every running shift.
function WorkplaceShiftTracker:countGameHours(dtSec)
    if dtSec == nil or dtSec ~= dtSec or dtSec <= 0 then return end
    for _, entry in pairs(self._farmShifts) do
        entry.gameHours = (entry.gameHours or 0) + self:gameHoursInFrame(dtSec, entry.timeMultiplier)
    end
    if self:isShiftActive() then
        self.shiftGameHours = (self.shiftGameHours or 0) + self:gameHoursInFrame(dtSec, self.activeTimeMultiplier)
    end
end

-- Game hours that dtSec real seconds are worth at the time scale of this moment. A workplace with
-- a fixed multiplier (x1, x3, x5, x10) uses it; 0 (Auto) uses the engine's time scale now.
function WorkplaceShiftTracker:gameHoursInFrame(dtSec, timeMultiplier)
    local scale
    if (timeMultiplier or 0) > 0 then
        scale = timeMultiplier
    else
        scale = self:getMissionTimeScale()
    end
    if scale == nil or scale ~= scale or scale < 0 then return 0 end
    return (dtSec * scale) / 3600.0
end

function WorkplaceShiftTracker:updateZoneCheck(dtSec)
    -- Zone tracking must run on the player's own client machine only.
    -- On a headless dedicated server there is no local player at all.
    -- On a listen-server (getIsServer() AND getIsClient()), the host's local player
    -- would be used for zone checks, but the active shift may belong to a remote client
    -- (Dafke, etc.) — using the host's position for their zone would cause false
    -- penalties and prevent them from stopping the shift with the E key.
    -- Remote clients track their own zone and send TYPE_SHIFT_END when needed.
    if not g_currentMission:getIsClient() then return end
    if self.shiftOwnerIsLocal == false then return end

    local tm = self.system.triggerManager
    if not tm then return end

    local activeTrigger = tm:getTriggerById(self.activeTriggerId)

    -- Respect the endShiftOnLeave setting on the active trigger.
    -- Falls back to the global setting for triggers created before this field existed.
    local endOnLeave = true
    if activeTrigger and activeTrigger.endShiftOnLeave ~= nil then
        endOnLeave = activeTrigger.endShiftOnLeave ~= false
    else
        local settings = self.system and self.system.settings
        if settings and settings.endShiftOnLeave == false then
            endOnLeave = false
        end
    end
    if not endOnLeave then
        if self.leaveWarnActive then
            self.leaveWarnActive = false
            self.leaveWarnTimer  = 0
            if self.system.hud then self.system.hud:hideLeaveWarning() end
        end
        return
    end
    if not activeTrigger then return end

    local playerPos = tm:getPlayerPosition()
    if not playerPos then return end

    local dx   = (activeTrigger.posX or 0) - playerPos.x
    local dz   = (activeTrigger.posZ or 0) - playerPos.z
    local dist = math.sqrt(dx * dx + dz * dz)
    local radius = activeTrigger.triggerRadius or 4.0

    if dist <= radius then
        -- Back inside zone - cancel warning and reset timer
        if self.leaveWarnActive then
            self.leaveWarnActive = false
            self.leaveWarnTimer  = 0
            if self.system.hud then self.system.hud:hideLeaveWarning() end
        end
    else
        -- Outside zone - countdown starts immediately on leaving the radius
        if not self.leaveWarnActive then
            self.leaveWarnActive = true
            self.leaveWarnTimer  = 0
        end
        self.leaveWarnTimer = (self.leaveWarnTimer or 0) + dtSec
        if self.system.hud then
            self.system.hud:showLeaveWarning(self.WARN_GRACE_SECONDS - self.leaveWarnTimer)
        end
        if self.leaveWarnTimer >= self.WARN_GRACE_SECONDS then
            wtLog("Player left zone too long - auto-ending shift with penalty")
            self.leaveWarnActive = false
            self.leaveWarnTimer  = 0
            if self.system.hud then self.system.hud:hideLeaveWarning() end
            -- Clear activeTriggerId immediately so zone check stops while the
            -- penalty event travels to the server and SHIFT_CONFIRM comes back.
            self.activeTriggerId = nil
            WTNetworkSyncBridge.sendShiftEnd(true)
        end
    end
end

-- =========================================================
-- Queries
-- =========================================================
function WorkplaceShiftTracker:isShiftActive()
    return self.activeTriggerId ~= nil
end

function WorkplaceShiftTracker:getActiveWorkplaceName()
    return self.activeWorkplaceName
end

function WorkplaceShiftTracker:getElapsedHours()
    if not self:isShiftActive() then return 0 end
    -- Game hours counted so far (counted as they pass, see update()).
    return self.shiftGameHours or 0
end

function WorkplaceShiftTracker:getElapsedMinutes()
    return self:getElapsedHours() * 60.0
end

-- Returns current shift earnings based on pay schedule
function WorkplaceShiftTracker:getCurrentEarnings()
    if not self:isShiftActive() then return 0 end
    local mult  = (self.system and self.system.settings and self.system.settings.wageMultiplier) or 1.0
    local sched = self.activePaySchedule or WorkplaceShiftTracker.PAY_HOURLY

    if sched == WorkplaceShiftTracker.PAY_FLAT then
        -- Flat rate: the wage IS the payout, paid in full at the end of a shift of at least
        -- 4 game hours, once per workplace per game day (#44)
        return self:getFlatEarnings(self.activeFarmId, self.activeTriggerId, self.activeHourlyWage,
            self:getElapsedHours(), mult)

    elseif sched == WorkplaceShiftTracker.PAY_DAILY then
        -- Daily rate: the wage is the full day rate for a normal shift of 8 game hours
        -- (#44); a shorter or longer shift pays in proportion
        local hours = self:getElapsedHours()
        return math.floor(self.activeHourlyWage * (hours / WorkplaceShiftTracker.NORMAL_SHIFT_HOURS) * mult)

    else
        -- Hourly (default)
        local hours = self:getElapsedHours()
        return math.floor(self.activeHourlyWage * hours * mult)
    end
end

-- =========================================================
-- Shift History
-- =========================================================
function WorkplaceShiftTracker:recordHistory(name, hours, earned, schedule)
    local entry = {
        workplaceName = name or "Workplace",
        elapsedHours  = hours or 0,
        earned        = earned or 0,
        paySchedule   = schedule or WorkplaceShiftTracker.PAY_HOURLY,
        gameDay       = (g_currentMission and g_currentMission.environment
                         and g_currentMission.environment.currentDay) or 0,
    }
    table.insert(self.shiftHistory, 1, entry)   -- newest first
    if #self.shiftHistory > self.MAX_HISTORY then
        table.remove(self.shiftHistory)
    end
end

function WorkplaceShiftTracker:getHistory()
    return self.shiftHistory
end

function WorkplaceShiftTracker:clearHistory()
    self.shiftHistory = {}
end

function WorkplaceShiftTracker:getActiveHourlyWage()
    return self.activeHourlyWage
end

-- =========================================================
-- Utility
-- =========================================================
function WorkplaceShiftTracker:getCurrentMissionTime()
    if g_currentMission and g_currentMission.time then
        return g_currentMission.time
    end
    return 0
end

-- FS25 time scale: g_currentMission.missionInfo.timeScale is the raw multiplier.
-- e.g. 120 means 120 in-game seconds pass per real second.
-- Returns the raw multiplier; getElapsedHours() handles the /3600 conversion.
function WorkplaceShiftTracker:getMissionTimeScale()
    -- The engine's effective time scale is what moves the game clock this frame: the speed the
    -- player set, or the sleep speed (g_currentMission:getEffectiveTimeScale, LUADOC
    -- BaleManager and MissionManager use it for game time).
    if g_currentMission and type(g_currentMission.getEffectiveTimeScale) == "function" then
        local ok, effective = pcall(g_currentMission.getEffectiveTimeScale, g_currentMission)
        if ok and type(effective) == "number" and effective == effective then
            return effective
        end
    end
    -- BUG FIX (issue #17): environment.timeScale does NOT exist in FS25.
    -- The correct authoritative field is missionInfo.timeScale.
    -- Using the wrong field returned nil, so the fallback of 120 was
    -- always used regardless of the server actual time setting, causing
    -- earnings to be miscalculated on servers running at non-120x speed.
    if g_currentMission and g_currentMission.missionInfo
       and g_currentMission.missionInfo.timeScale then
        return g_currentMission.missionInfo.timeScale
    end
    -- Fallback: FS25 default is 120x speed
    return 120.0
end

-- =========================================================
-- Cleanup
-- =========================================================
function WorkplaceShiftTracker:delete()
    if self:isShiftActive() then
        wtLog("delete: ending active shift")
        self:endShift()
    end
    self.isInitialized = false
    wtLog("Deleted")
end
